using System.Text.Json.Nodes;
using Lifeboat.Core.Model;
using Lifeboat.Core.Sidebar;

namespace Lifeboat.Core.Backup;

public enum MergeMode
{
    /// <summary>
    /// A file the user chose to import with Merge. Records are matched by id and then by content
    /// (shared/schema/README.md, "Import: Merge"), and no Boost arrives with its JavaScript running.
    /// </summary>
    Import,
    /// <summary>The first exchange with a newly paired extension: the same matching as an import, but Boost switches are kept.</summary>
    FirstPairing,
    /// <summary>Every later exchange with a paired extension: ids are the only match key.</summary>
    PairedSync,
}

/// <summary>What a Merge or a Replace would do, for the preview and for the report afterwards.</summary>
public sealed record ImportSummary
{
    public int SpacesAdded { get; init; }
    public int SpacesUpdated { get; init; }
    public int ItemsAdded { get; init; }
    public int ItemsUpdated { get; init; }
    public int RulesAdded { get; init; }
    public int RulesUpdated { get; init; }
    public int BoostsAdded { get; init; }
    public int BoostsUpdated { get; init; }
    /// <summary>Records on this device that the import removes.</summary>
    public int Removed { get; init; }
    public int ArchiveEntriesAdded { get; init; }
    /// <summary>What the device holds afterwards.</summary>
    public required BackupCounts After { get; init; }
    /// <summary>Sites of Boosts whose JavaScript the import turned off.</summary>
    public IReadOnlyList<string> JavascriptTurnedOff { get; init; } = [];

    public bool ChangesNothing =>
        SpacesAdded + SpacesUpdated + ItemsAdded + ItemsUpdated + RulesAdded + RulesUpdated + BoostsAdded +
        BoostsUpdated + Removed + ArchiveEntriesAdded == 0;
}

/// <summary>The outcome of planning an import. Nothing has been changed yet; apply it through the session.</summary>
public sealed class ImportPlan
{
    public required bool IsMerge { get; init; }
    /// <summary>The device's document as it will be.</summary>
    public required LifeboatDocument Document { get; init; }
    public required ImportSummary Summary { get; init; }
    /// <summary>Ids of device records the import removes, in the order of the file's tombstones (Merge) or of the device (Replace).</summary>
    public required IReadOnlyList<string> DeletedDeviceIds { get; init; }
    /// <summary>Spaces the import removes. Their open tabs are archived before the plan is applied.</summary>
    public required IReadOnlyList<Space> DeletedSpaces { get; init; }
    /// <summary>Archive entries from the file. Those whose id the archive already holds are skipped when applied.</summary>
    public required IReadOnlyList<ArchiveEntry> ArchiveToAdd { get; init; }
    /// <summary>
    /// Spaces one side had deleted that stay or come back because something in them was changed
    /// after the deletion (pairing-protocol.md, Data), so the UI can say so.
    /// </summary>
    public IReadOnlyList<string> RevivedSpaceIds { get; init; } = [];
}

/// <summary>Import with Merge and with Replace, as pure functions of the device's document and the file's.</summary>
public static class BackupMerger
{
    /// <summary>
    /// Replace: the file's Spaces, items, rules, fallback, Boosts and settings replace the device's.
    /// The device's archive is kept and the file's archive entries are added to it.
    /// </summary>
    public static ImportPlan PlanReplace(LifeboatDocument device, LifeboatDocument incoming, int archiveEntriesAlreadyHeld = 0)
    {
        var result = incoming.Clone();
        result.Archive = null;
        result.Boosts ??= [];
        var turnedOff = new List<string>();
        foreach (var boost in result.Boosts.Where(b => b.JavascriptEnabled == true))
        {
            boost.JavascriptEnabled = false;
            turnedOff.Add(boost.Site);
        }

        // Keep what this device knows was deleted, unless the file brings the record back.
        var present = AllIds(result);
        var tombstones = (result.Tombstones ?? []).ToDictionary(t => t.Id, StringComparer.Ordinal);
        foreach (var tombstone in device.Tombstones ?? [])
            if (!present.Contains(tombstone.Id) &&
                (!tombstones.TryGetValue(tombstone.Id, out var existing) || existing.DeletedAt < tombstone.DeletedAt))
                tombstones[tombstone.Id] = LifeboatJson.Clone(tombstone);
        result.Tombstones = tombstones.Values.Where(t => !present.Contains(t.Id)).ToList();

        var deletedSpaces = device.Spaces.Where(s => result.Space(s.Id) is null).Select(LifeboatJson.Clone).ToList();
        var deleted = AllIdsInOrder(device).Where(id => !present.Contains(id)).ToList();
        var deviceIds = AllIds(device);
        var archive = (incoming.Archive ?? []).Select(LifeboatJson.Clone).ToList();

        return new ImportPlan
        {
            IsMerge = false,
            Document = result,
            DeletedDeviceIds = deleted,
            DeletedSpaces = deletedSpaces,
            ArchiveToAdd = archive,
            Summary = new ImportSummary
            {
                SpacesAdded = result.Spaces.Count(s => !deviceIds.Contains(s.Id)),
                ItemsAdded = result.Items.Count(i => !deviceIds.Contains(i.Id)),
                RulesAdded = result.Rules.Count(r => !deviceIds.Contains(r.Id)),
                BoostsAdded = result.Boosts.Count(b => !deviceIds.Contains(b.Id)),
                Removed = deleted.Count,
                ArchiveEntriesAdded = archive.Count,
                After = BackupCounts.Of(result) with { Archive = archiveEntriesAlreadyHeld + archive.Count },
                JavascriptTurnedOff = turnedOff,
            },
        };
    }

    /// <summary>
    /// Merge. A matched pair becomes one record and the later <c>updatedAt</c> wins it whole (a
    /// missing one counts as the oldest, and a tie leaves the device's copy). The device's id is
    /// kept. Unmatched records are added after the existing ones in their zone. Nothing on the device
    /// is deleted except what a later tombstone in the file names.
    ///
    /// Points the contract leaves open, decided here: a record matched by id takes the winner's
    /// position as well, a record matched by content keeps the device's position; a tombstone for a
    /// Space removes its items with it, except those changed after the deletion, which keep the Space
    /// (in either direction: an incoming item later than this device's tombstone brings its Space
    /// back; pairing-protocol.md, Data); a tombstone for a folder moves its contents up to where the
    /// folder was; a tombstone on the device that is later than the file's copy keeps that copy out;
    /// <c>shortcuts</c> and <c>modules</c> merge key by key; the device's fallback is kept.
    /// </summary>
    public static ImportPlan PlanMerge(LifeboatDocument device, LifeboatDocument incoming, MergeMode mode = MergeMode.Import, int archiveEntriesAlreadyHeld = 0)
    {
        var byContent = mode != MergeMode.PairedSync;
        var importing = mode == MergeMode.Import;
        var result = device.Clone();
        result.Boosts ??= [];
        var deviceTombstones = (device.Tombstones ?? []).GroupBy(t => t.Id).ToDictionary(g => g.Key, g => g.Max(t => t.DeletedAt), StringComparer.Ordinal);
        var revived = new HashSet<string>(StringComparer.Ordinal);
        var turnedOff = new List<string>();
        int spacesAdded = 0, spacesUpdated = 0, itemsAdded = 0, itemsUpdated = 0, rulesAdded = 0, rulesUpdated = 0, boostsAdded = 0, boostsUpdated = 0;

        // True when this device deleted the record after the file's copy was last changed.
        bool KeptOutByDevice(string id, DateTimeOffset? updatedAt)
        {
            if (!deviceTombstones.TryGetValue(id, out var deletedAt)) return false;
            if (updatedAt is null || deletedAt >= updatedAt) return true;
            revived.Add(id);
            return false;
        }

        // ---- Spaces ----
        var spaceMap = new Dictionary<string, string?>(StringComparer.Ordinal);
        var matchedSpaces = new HashSet<string>(StringComparer.Ordinal);
        foreach (var theirs in incoming.SpacesInOrder())
        {
            var mine = result.Spaces.FirstOrDefault(s => s.Id == theirs.Id && !matchedSpaces.Contains(s.Id));
            var byId = mine is not null;
            if (mine is null && byContent)
                mine = result.SpacesInOrder().FirstOrDefault(s => !matchedSpaces.Contains(s.Id) && SameName(s.Name, theirs.Name));
            if (mine is not null)
            {
                matchedSpaces.Add(mine.Id);
                spaceMap[theirs.Id] = mine.Id;
                if (!Later(theirs.UpdatedAt, mine.UpdatedAt)) continue;
                var winner = LifeboatJson.Clone(theirs);
                winner.Id = mine.Id;
                if (!byId) winner.Order = mine.Order;
                result.Spaces[result.Spaces.IndexOf(mine)] = winner;
                spacesUpdated++;
                continue;
            }
            if (KeptOutByDevice(theirs.Id, theirs.UpdatedAt))
            {
                spaceMap[theirs.Id] = null;
                continue;
            }
            var added = LifeboatJson.Clone(theirs);
            added.Order = NextOrder(result.Spaces.Select(s => s.Order));
            result.Spaces.Add(added);
            matchedSpaces.Add(added.Id);
            spaceMap[theirs.Id] = added.Id;
            spacesAdded++;
        }

        // A Space this device deleted comes back when the file holds something in it changed after
        // the deletion: only that, and the folders holding it, come back with it. Its tombstone goes,
        // and it is stamped with the child's time so the revival wins on the other side too. The
        // file's older children stay out and are tombstoned, so the other side drops them.
        var revivedSpaces = new List<string>();
        var revivalKeep = new Dictionary<string, (HashSet<string> Keep, DateTimeOffset DeletedAt)>(StringComparer.Ordinal);
        foreach (var theirs in incoming.SpacesInOrder())
        {
            if (!spaceMap.TryGetValue(theirs.Id, out var mapped) || mapped is not null) continue;
            if (!deviceTombstones.TryGetValue(theirs.Id, out var deletedAt) || result.Space(theirs.Id) is not null) continue;
            var children = incoming.Items.Where(i => i.SpaceId == theirs.Id && i.Kind != ItemKind.Favorite).ToList();
            var keep = Survivors(children, deletedAt);
            if (keep.Count == 0) continue;
            var back = LifeboatJson.Clone(theirs);
            back.Order = NextOrder(result.Spaces.Select(s => s.Order));
            var newest = children.Where(i => keep.Contains(i.Id)).Max(i => i.UpdatedAt);
            back.UpdatedAt = Later(theirs.UpdatedAt, newest) ? theirs.UpdatedAt : newest;
            result.Spaces.Add(back);
            matchedSpaces.Add(back.Id);
            spaceMap[theirs.Id] = back.Id;
            revivalKeep[theirs.Id] = (keep, deletedAt);
            revived.Add(back.Id);
            revivedSpaces.Add(back.Id);
            spacesAdded++;
        }
        var olderChildren = new List<Tombstone>();

        // ---- Items, parents before children ----
        var itemMap = new Dictionary<string, string?>(StringComparer.Ordinal);
        var matchedItems = new HashSet<string>(StringComparer.Ordinal);
        var firstSpace = result.SpacesInOrder().FirstOrDefault();
        foreach (var theirs in InTreeOrder(incoming))
        {
            string? spaceId = null;
            if (theirs.Kind != ItemKind.Favorite)
            {
                if (theirs.SpaceId is null) continue;
                if (revivalKeep.TryGetValue(theirs.SpaceId, out var revival) && !revival.Keep.Contains(theirs.Id))
                {
                    // In a Space deleted here that came back, but itself older than the deletion.
                    itemMap[theirs.Id] = null;
                    olderChildren.Add(new Tombstone { Id = theirs.Id, DeletedAt = revival.DeletedAt });
                    continue;
                }
                spaceId = spaceMap.TryGetValue(theirs.SpaceId, out var mapped) ? mapped : result.Space(theirs.SpaceId)?.Id;
                if (spaceId is null)
                {
                    itemMap[theirs.Id] = null;
                    continue;
                }
            }
            // A parent that was kept out hands its children to the nearest ancestor that was not.
            string? parentId = null;
            for (var ancestor = theirs.ParentId; ancestor is not null; ancestor = incoming.Item(ancestor)?.ParentId)
                if (itemMap.TryGetValue(ancestor, out var mappedParent) && mappedParent is not null)
                {
                    parentId = mappedParent;
                    break;
                }

            var mine = result.Items.FirstOrDefault(i => i.Id == theirs.Id && !matchedItems.Contains(i.Id));
            var byId = mine is not null;
            if (mine is null && byContent)
            {
                mine = theirs.Kind switch
                {
                    ItemKind.Favorite => result.Favorites().FirstOrDefault(i => !matchedItems.Contains(i.Id) && Address.Same(i.Url, theirs.Url)),
                    ItemKind.Folder => result.Children(spaceId!, parentId).FirstOrDefault(i =>
                        i.Kind == ItemKind.Folder && !matchedItems.Contains(i.Id) &&
                        string.Equals(i.Title, theirs.Title, StringComparison.OrdinalIgnoreCase)),
                    _ => result.Items.Where(i => i.Kind == theirs.Kind && i.SpaceId == spaceId && !matchedItems.Contains(i.Id) &&
                                                 Address.Same(i.Url, theirs.Url) &&
                                                 (theirs.Kind != ItemKind.SplitPair || Address.Same(i.SecondUrl, theirs.SecondUrl)))
                        .OrderBy(i => i.Order).FirstOrDefault(),
                };
            }
            if (mine is not null)
            {
                matchedItems.Add(mine.Id);
                itemMap[theirs.Id] = mine.Id;
                if (!Later(theirs.UpdatedAt, mine.UpdatedAt)) continue;
                var winner = LifeboatJson.Clone(theirs);
                winner.Id = mine.Id;
                if (byId && mine.Kind == theirs.Kind && !WouldLoop(result, mine.Id, parentId))
                {
                    winner.SpaceId = spaceId;
                    winner.ParentId = parentId;
                }
                else
                {
                    winner.SpaceId = mine.SpaceId;
                    winner.ParentId = mine.ParentId;
                    winner.Order = mine.Order;
                }
                result.Items[result.Items.IndexOf(mine)] = winner;
                itemsUpdated++;
                continue;
            }
            if (KeptOutByDevice(theirs.Id, theirs.UpdatedAt))
            {
                itemMap[theirs.Id] = null;
                continue;
            }

            var added = LifeboatJson.Clone(theirs);
            if (result.Item(added.Id) is not null) added.Id = LifeboatJson.NewId();
            added.SpaceId = spaceId;
            added.ParentId = parentId;
            if (added.Kind == ItemKind.Favorite && result.Favorites().Count() >= SidebarRules.MaxFavorites && firstSpace is not null)
            {
                // The grid is full: the favorite becomes a pinned tab at the end of the first Space,
                // unless that Space already pins the address.
                if (result.Items.Any(i => i.Kind == ItemKind.Pin && i.SpaceId == firstSpace.Id && Address.Same(i.Url, added.Url)))
                {
                    itemMap[theirs.Id] = null;
                    continue;
                }
                added.Kind = ItemKind.Pin;
                added.SpaceId = firstSpace.Id;
            }
            added.Order = added.Kind == ItemKind.Favorite
                ? NextOrder(result.Favorites().Select(i => i.Order))
                : NextOrder(result.Children(added.SpaceId!, added.ParentId).Select(i => i.Order));
            result.Items.Add(added);
            matchedItems.Add(added.Id);
            itemMap[theirs.Id] = added.Id;
            itemsAdded++;
        }

        // ---- Rules ----
        var matchedRules = new HashSet<string>(StringComparer.Ordinal);
        foreach (var theirs in incoming.RulesInOrder())
        {
            var destination = theirs.DestinationValue;
            if (theirs.DestinationKind == DestinationKind.Space && destination is not null && spaceMap.TryGetValue(destination, out var mappedSpace))
            {
                if (mappedSpace is null) continue;
                destination = mappedSpace;
            }
            var mine = result.Rules.FirstOrDefault(r => r.Id == theirs.Id && !matchedRules.Contains(r.Id));
            var byId = mine is not null;
            if (mine is null && byContent)
                mine = result.RulesInOrder().FirstOrDefault(r =>
                    !matchedRules.Contains(r.Id) && r.MatchType == theirs.MatchType && r.MatchValue == theirs.MatchValue &&
                    r.SourceApp == theirs.SourceApp && r.DestinationKind == theirs.DestinationKind && r.DestinationValue == destination);
            if (mine is not null)
            {
                matchedRules.Add(mine.Id);
                if (!Later(theirs.UpdatedAt, mine.UpdatedAt)) continue;
                var winner = LifeboatJson.Clone(theirs);
                winner.Id = mine.Id;
                winner.DestinationValue = destination;
                if (!byId) winner.Order = mine.Order;
                result.Rules[result.Rules.IndexOf(mine)] = winner;
                rulesUpdated++;
                continue;
            }
            if (KeptOutByDevice(theirs.Id, theirs.UpdatedAt)) continue;
            var added = LifeboatJson.Clone(theirs);
            if (result.Rule(added.Id) is not null) added.Id = LifeboatJson.NewId();
            added.DestinationValue = destination;
            added.Order = NextOrder(result.Rules.Select(r => r.Order));
            result.Rules.Add(added);
            matchedRules.Add(added.Id);
            rulesAdded++;
        }

        // ---- Boosts ----
        var matchedBoosts = new HashSet<string>(StringComparer.Ordinal);
        foreach (var theirs in incoming.Boosts ?? [])
        {
            var mine = result.Boosts.FirstOrDefault(b => b.Id == theirs.Id && !matchedBoosts.Contains(b.Id));
            if (mine is null && byContent)
                mine = result.Boosts.FirstOrDefault(b => !matchedBoosts.Contains(b.Id) && string.Equals(b.Site, theirs.Site, StringComparison.OrdinalIgnoreCase));
            if (mine is not null)
            {
                matchedBoosts.Add(mine.Id);
                if (!Later(theirs.UpdatedAt, mine.UpdatedAt)) continue;
                var winner = LifeboatJson.Clone(theirs);
                winner.Id = mine.Id;
                // Script that came from a file never arrives running. The device's own script, unchanged, keeps its switch.
                if (importing && winner.JavascriptEnabled == true &&
                    !(mine.JavascriptEnabled == true && (mine.Javascript ?? "") == (winner.Javascript ?? "")))
                {
                    winner.JavascriptEnabled = false;
                    turnedOff.Add(winner.Site);
                }
                result.Boosts[result.Boosts.IndexOf(mine)] = winner;
                boostsUpdated++;
                continue;
            }
            if (KeptOutByDevice(theirs.Id, theirs.UpdatedAt)) continue;
            var added = LifeboatJson.Clone(theirs);
            if (result.Boost(added.Id) is not null) added.Id = LifeboatJson.NewId();
            if (importing && added.JavascriptEnabled == true)
            {
                added.JavascriptEnabled = false;
                turnedOff.Add(added.Site);
            }
            result.Boosts.Add(added);
            matchedBoosts.Add(added.Id);
            boostsAdded++;
        }

        // ---- Tombstones from the file ----
        var deleted = new List<string>();
        var deletedSpaces = new List<Space>();
        var tombstones = (result.Tombstones ?? []).Where(t => !revived.Contains(t.Id)).ToDictionary(t => t.Id, StringComparer.Ordinal);
        void Bury(string id, Tombstone source)
        {
            if (tombstones.TryGetValue(id, out var existing) && existing.DeletedAt >= source.DeletedAt) return;
            var copy = LifeboatJson.Clone(source);
            copy.Id = id;
            tombstones[id] = copy;
        }
        foreach (var older in olderChildren) Bury(older.Id, older);
        foreach (var tombstone in incoming.Tombstones ?? [])
        {
            if (result.Space(tombstone.Id) is { } space)
            {
                if (!Later(tombstone.DeletedAt, space.UpdatedAt)) continue;
                // A Space's items go with it, except what was changed after the deletion: that, and
                // the folders holding it, stay and keep their Space, stamped with the newest such
                // change so the revival reaches the other side.
                var children = result.Items.Where(i => i.SpaceId == space.Id).ToList();
                var keep = Survivors(children, tombstone.DeletedAt);
                foreach (var item in children.Where(i => !keep.Contains(i.Id)))
                {
                    result.Items.Remove(item);
                    deleted.Add(item.Id);
                    Bury(item.Id, tombstone);
                }
                if (keep.Count > 0)
                {
                    space.UpdatedAt = children.Where(i => keep.Contains(i.Id)).Max(i => i.UpdatedAt);
                    revivedSpaces.Add(space.Id);
                    spacesUpdated++;
                    continue;
                }
                deletedSpaces.Add(space);
                deleted.Add(space.Id);
                result.Spaces.Remove(space);
            }
            else if (result.Item(tombstone.Id) is { } item)
            {
                if (!Later(tombstone.DeletedAt, item.UpdatedAt)) continue;
                if (item.Kind == ItemKind.Folder && item.SpaceId is not null) LiftChildren(result, item);
                result.Items.Remove(item);
                deleted.Add(item.Id);
            }
            else if (result.Rule(tombstone.Id) is { } rule)
            {
                if (!Later(tombstone.DeletedAt, rule.UpdatedAt)) continue;
                result.Rules.Remove(rule);
                deleted.Add(rule.Id);
            }
            else if (result.Boost(tombstone.Id) is { } boost)
            {
                if (!Later(tombstone.DeletedAt, boost.UpdatedAt)) continue;
                result.Boosts.Remove(boost);
                deleted.Add(boost.Id);
            }
            Bury(tombstone.Id, tombstone);
        }
        var alive = AllIds(result);
        result.Tombstones = tombstones.Values.Where(t => !alive.Contains(t.Id)).ToList();

        // ---- Settings: the file wins only for keys this device has never changed ----
        // Between a paired app and extension each key goes to whichever side changed it later (pairing protocol, "Loose ends, decided").
        if (importing) MergeSettings(result.Settings.Raw, incoming.Settings.Raw);
        else result.Settings.MergeFrom(incoming.Settings);

        // ---- Unknown top-level properties ----
        foreach (var (key, value) in incoming.Extra ?? [])
        {
            result.Extra ??= [];
            result.Extra.TryAdd(key, value.Clone());
        }

        // ---- Archive ----
        var archive = new List<ArchiveEntry>();
        foreach (var entry in incoming.Archive ?? [])
        {
            var copy = LifeboatJson.Clone(entry);
            if (copy.SpaceId is not null && spaceMap.TryGetValue(copy.SpaceId, out var mapped) && mapped is not null) copy.SpaceId = mapped;
            archive.Add(copy);
        }

        return new ImportPlan
        {
            IsMerge = true,
            Document = result,
            DeletedDeviceIds = deleted,
            DeletedSpaces = deletedSpaces,
            ArchiveToAdd = archive,
            RevivedSpaceIds = revivedSpaces,
            Summary = new ImportSummary
            {
                SpacesAdded = spacesAdded, SpacesUpdated = spacesUpdated,
                ItemsAdded = itemsAdded, ItemsUpdated = itemsUpdated,
                RulesAdded = rulesAdded, RulesUpdated = rulesUpdated,
                BoostsAdded = boostsAdded, BoostsUpdated = boostsUpdated,
                Removed = deleted.Count,
                ArchiveEntriesAdded = archive.Count,
                After = BackupCounts.Of(result) with { Archive = archiveEntriesAlreadyHeld + archive.Count },
                JavascriptTurnedOff = turnedOff,
            },
        };
    }

    /// <summary>Every item of a document: the favorites in order, then each Space in order, depth first.</summary>
    public static IEnumerable<Item> InTreeOrder(LifeboatDocument document)
    {
        foreach (var favorite in document.Favorites()) yield return favorite;
        foreach (var space in document.SpacesInOrder())
        foreach (var top in document.Children(space.Id, null).ToList())
        foreach (var item in document.Subtree(top))
            yield return item;
    }

    /// <summary>
    /// The items of one Space that a deletion at <paramref name="deletedAt"/> does not take: those
    /// changed after it, and every folder holding one of them.
    /// </summary>
    private static HashSet<string> Survivors(IReadOnlyCollection<Item> items, DateTimeOffset deletedAt)
    {
        var byId = new Dictionary<string, Item>(StringComparer.Ordinal);
        foreach (var item in items) byId.TryAdd(item.Id, item);
        var keep = new HashSet<string>(StringComparer.Ordinal);
        foreach (var item in items.Where(i => Later(i.UpdatedAt, deletedAt)))
            for (Item? node = item; node is not null && keep.Add(node.Id);)
                node = node.ParentId is { } parent && byId.TryGetValue(parent, out var up) ? up : null;
        return keep;
    }

    private static bool SameName(string a, string b) => string.Equals(a.Trim(), b.Trim(), StringComparison.OrdinalIgnoreCase);

    /// <summary>True when <paramref name="theirs"/> is strictly later. A missing time is the oldest.</summary>
    private static bool Later(DateTimeOffset? theirs, DateTimeOffset? mine) =>
        theirs is not null && (mine is null || theirs > mine);

    internal static double NextOrder(IEnumerable<double> existing)
    {
        var max = existing.DefaultIfEmpty(0).Max();
        return Math.Floor(max) + 1;
    }

    private static bool WouldLoop(LifeboatDocument document, string itemId, string? newParentId)
    {
        var guard = document.Items.Count + 1;
        for (var current = newParentId; current is not null && guard-- > 0; current = document.Item(current)?.ParentId)
            if (current == itemId) return true;
        return false;
    }

    /// <summary>Move a folder's children to where the folder was, keeping their order.</summary>
    internal static void LiftChildren(LifeboatDocument document, Item folder)
    {
        var children = document.Children(folder.SpaceId!, folder.Id).ToList();
        if (children.Count == 0) return;
        var next = document.Children(folder.SpaceId!, folder.ParentId).Where(i => i.Order > folder.Order).Select(i => (double?)i.Order).FirstOrDefault();
        var gap = (next ?? folder.Order + 1) - folder.Order;
        for (var i = 0; i < children.Count; i++)
        {
            children[i].ParentId = folder.ParentId;
            children[i].Order = folder.Order + gap * i / children.Count;
        }
    }

    private static void MergeSettings(JsonObject mine, JsonObject theirs)
    {
        foreach (var (key, value) in theirs)
        {
            // When a key changed is this device's own record; a file's times say nothing about it.
            if (key == Settings.UpdatedAtKey) continue;
            if (!mine.ContainsKey(key))
            {
                mine[key] = value?.DeepClone();
                continue;
            }
            if (key is "shortcuts" or "modules" && mine[key] is JsonObject myMap && value is JsonObject theirMap)
                foreach (var (name, entry) in theirMap)
                    if (!myMap.ContainsKey(name)) myMap[name] = entry?.DeepClone();
        }
    }

    private static HashSet<string> AllIds(LifeboatDocument document) => AllIdsInOrder(document).ToHashSet(StringComparer.Ordinal);

    private static IEnumerable<string> AllIdsInOrder(LifeboatDocument document) =>
        document.Spaces.Select(s => s.Id)
            .Concat(document.Items.Select(i => i.Id))
            .Concat(document.Rules.Select(r => r.Id))
            .Concat((document.Boosts ?? []).Select(b => b.Id));
}
