using System.Globalization;
using System.Text.Json;
using Lifeboat.Core.Backup;
using Lifeboat.Core.Model;
using Lifeboat.Core.Sidebar;

namespace Lifeboat.Core.Import;

// What the three importers share (build document F2, X1, X2): the size limit, the address rules,
// the shape of what a file holds, and the one planner that works out what bringing it in adds to
// this device. Every import goes through the same steps: read (changes nothing), plan (changes
// nothing), apply (one store write, one Undo).

public static class ImportLimits
{
    /// <summary>A file longer than this is refused before it is parsed (64 MB).</summary>
    public const long MaxBytes = 64L * 1024 * 1024;

    /// <summary>Folders are followed down to this level; a deeper one is not entered.</summary>
    public const int MaxWalkLevel = 64;

    /// <summary>
    /// Read a file for an importer, or return null when it is longer than <see cref="MaxBytes"/>. The
    /// length is checked before anything is read, and the file is opened read-only and shared, so
    /// reading never disturbs the app that owns it.
    /// </summary>
    public static byte[]? ReadFile(string path)
    {
        using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        if (stream.Length > MaxBytes) return null;
        var bytes = new byte[stream.Length];
        stream.ReadExactly(bytes);
        return bytes;
    }
}

/// <summary>The address rules every importer applies, textual so that all three products agree.</summary>
public static class ImportAddresses
{
    /// <summary>True only for an address that begins with http:// or https://, compared without case.</summary>
    public static bool IsImportable(string address) =>
        address.StartsWith("http://", StringComparison.OrdinalIgnoreCase) || address.StartsWith("https://", StringComparison.OrdinalIgnoreCase);

    /// <summary>
    /// Remove a user name and password: everything from the end of "://" up to and including the
    /// last "@" before the first "/", "?" or "#". Nothing else changes.
    /// </summary>
    public static string StripCredentials(string address)
    {
        var scheme = address.IndexOf("://", StringComparison.Ordinal);
        if (scheme < 0) return address;
        var start = scheme + 3;
        var end = address.IndexOfAny(['/', '?', '#'], start);
        if (end < 0) end = address.Length;
        var at = address.LastIndexOf('@', end - 1, end - start);
        return at < 0 ? address : string.Concat(address.AsSpan(0, start), address.AsSpan(at + 1));
    }
}

public sealed record ImportCounts(int Spaces, int Folders, int PinnedTabs, int Favorites)
{
    /// <summary>What the preview reads, for example "3 Spaces, 40 pinned tabs".</summary>
    public string PreviewText()
    {
        var parts = new List<string> { Plural(Spaces, "Space", "Spaces"), Plural(PinnedTabs, "pinned tab", "pinned tabs") };
        if (Folders > 0) parts.Add(Plural(Folders, "folder", "folders"));
        if (Favorites > 0) parts.Add(Plural(Favorites, "favorite", "favorites"));
        return string.Join(", ", parts);
    }

    /// <summary>The same without Spaces, for an import into one chosen Space: "12 pinned tabs, 3 folders".</summary>
    public string ItemsText()
    {
        var parts = new List<string> { Plural(PinnedTabs, "pinned tab", "pinned tabs") };
        if (Folders > 0) parts.Add(Plural(Folders, "folder", "folders"));
        if (Favorites > 0) parts.Add(Plural(Favorites, "favorite", "favorites"));
        return string.Join(", ", parts);
    }

    public static ImportCounts Of(int spaces, IEnumerable<ImportRow> rows)
    {
        int folders = 0, pins = 0, favorites = 0;
        foreach (var row in rows)
        {
            if (row.Kind == ItemKind.Folder) folders++;
            else if (row.Kind == ItemKind.Favorite) favorites++;
            else pins++;
        }
        return new ImportCounts(spaces, folders, pins, favorites);
    }

    private static string Plural(int count, string one, string many) =>
        $"{count.ToString(CultureInfo.InvariantCulture)} {(count == 1 ? one : many)}";
}

/// <summary>One imported item, in the shape of the shared expected-result files.</summary>
/// <param name="Space">The Space's name, or null for a favorite (and for every row of a bookmarks file, whose Space the user picks).</param>
/// <param name="SourceId">The id the item had where it came from (Arc's id), or null when the source has none.</param>
public sealed record ImportRow(
    string? Space, ItemKind Kind, string Title, string? CustomTitle, string? Url, IReadOnlyList<string> FolderPath, string? SourceId = null)
{
    public bool Equals(ImportRow? other) =>
        other is not null && Space == other.Space && Kind == other.Kind && Title == other.Title && CustomTitle == other.CustomTitle &&
        Url == other.Url && SourceId == other.SourceId && FolderPath.SequenceEqual(other.FolderPath);

    public override int GetHashCode() => HashCode.Combine(Space, Kind, Title, Url);

    /// <summary>Every item of a document as rows: favorites first, then each Space depth first.</summary>
    /// <param name="idProperty">The record property that holds the source id ("arcId"), or null to leave ids out.</param>
    public static IReadOnlyList<ImportRow> FromDocument(LifeboatDocument document, string? idProperty = null) =>
        BackupMerger.InTreeOrder(document).Select(item => FromItem(document, item, idProperty)).ToArray();

    public static ImportRow FromItem(LifeboatDocument document, Item item, string? idProperty = null) =>
        new(document.Space(item.SpaceId)?.Name, item.Kind, item.Title, item.CustomTitle, item.Url, document.FolderPath(item),
            idProperty is null ? null : SourceIds.Get(item.Extra, idProperty));
}

/// <summary>A pin, a favorite or a folder read from a file, before anything is known about this device.</summary>
public sealed class ImportNode
{
    public required bool IsFolder { get; init; }
    public required string Title { get; init; }
    public string? CustomTitle { get; init; }
    public string? Url { get; init; }
    /// <summary>The id it had in the source file, when the source has ids.</summary>
    public string? SourceId { get; init; }
    /// <summary>The source's own profile this entry belongs to (a favorite's), when it has one.</summary>
    public string? Profile { get; init; }
    public List<ImportNode> Children { get; init; } = [];
}

/// <summary>A Space to import, or (with <see cref="TargetSpaceId"/>) a Space of this device to import into.</summary>
public sealed class ImportSpace
{
    public required string Name { get; init; }
    public string? Color { get; init; }
    public string? Icon { get; init; }
    public string? SourceId { get; init; }
    /// <summary>The source's own profile the Space was on, for placing extra favorites.</summary>
    public string? Profile { get; init; }
    /// <summary>Set to import into a Space that exists already (a bookmarks file), instead of matching or creating one.</summary>
    public string? TargetSpaceId { get; init; }
    /// <summary>The pinned zone, at most three folders deep, each address once.</summary>
    public List<ImportNode> Nodes { get; init; } = [];
}

/// <summary>What one import brings: favorites and Spaces, already cut to Lifeboat's shape.</summary>
public sealed class SidebarImport
{
    public List<ImportNode> Favorites { get; init; } = [];
    public List<ImportSpace> Spaces { get; init; } = [];
    /// <summary>The record property imported ids are kept in ("arcId"), or null when the source has no ids.</summary>
    public string? IdProperty { get; init; }

    /// <summary>The rows of this import in display order: favorites, then each Space top to bottom.</summary>
    public IReadOnlyList<ImportRow> Rows(bool withSpaceNames = true)
    {
        var rows = new List<ImportRow>();
        rows.AddRange(Favorites.Select(f => new ImportRow(null, ItemKind.Favorite, f.Title, f.CustomTitle, f.Url, [], f.SourceId)));
        foreach (var space in Spaces) Emit(withSpaceNames ? space.Name : null, space.Nodes, [], rows);
        return rows;
    }

    private static void Emit(string? space, List<ImportNode> nodes, IReadOnlyList<string> path, List<ImportRow> rows)
    {
        foreach (var node in nodes)
        {
            if (node.IsFolder)
            {
                rows.Add(new ImportRow(space, ItemKind.Folder, node.Title, null, null, path, node.SourceId));
                Emit(space, node.Children, [.. path, node.Title], rows);
            }
            else rows.Add(new ImportRow(space, ItemKind.Pin, node.Title, node.CustomTitle, node.Url, path, node.SourceId));
        }
    }

    /// <summary>
    /// Cut a tree to Lifeboat's shape without recursion: a folder that would be at level 4 or deeper
    /// is not created and its contents take its place; a pin whose normalised address was already
    /// seen is dropped and counted.
    /// </summary>
    /// <param name="seen">The normalised addresses already pinned in this Space; added to.</param>
    /// <param name="duplicates">Incremented for every pin dropped.</param>
    public static List<ImportNode> Shape(IReadOnlyList<ImportNode> nodes, HashSet<string> seen, ref int duplicates)
    {
        var result = new List<ImportNode>();
        var todo = new Stack<(ImportNode Node, List<ImportNode> Into, int Level)>();
        for (var i = nodes.Count - 1; i >= 0; i--) todo.Push((nodes[i], result, 1));
        while (todo.Count > 0)
        {
            var (node, into, level) = todo.Pop();
            if (!node.IsFolder)
            {
                if (seen.Add(Address.Normalize(node.Url))) into.Add(node);
                else duplicates++;
                continue;
            }
            var target = into;
            var childLevel = level;
            if (level <= SidebarRules.MaxFolderDepth)
            {
                var folder = new ImportNode { IsFolder = true, Title = node.Title, SourceId = node.SourceId };
                into.Add(folder);
                target = folder.Children;
                childLevel = level + 1;
            }
            for (var i = node.Children.Count - 1; i >= 0; i--) todo.Push((node.Children[i], target, childLevel));
        }
        return result;
    }
}

/// <summary>The home browser the user chose for an imported Space (F2 requirement 4).</summary>
public sealed record SpaceHome(string Browser, string? Profile = null, string? ProfileName = null);

/// <summary>Reading and writing the id an imported record keeps from its source ("arcId"), an extra property of the record.</summary>
public static class SourceIds
{
    public const string Arc = "arcId";

    public static string? Get(Dictionary<string, JsonElement>? extra, string property) =>
        extra is not null && extra.TryGetValue(property, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;

    public static void Set(ref Dictionary<string, JsonElement>? extra, string property, string id) =>
        (extra ??= new Dictionary<string, JsonElement>(StringComparer.Ordinal))[property] = JsonSerializer.SerializeToElement(id);

    public static string? Of(Space space, string property) => Get(space.Extra, property);
    public static string? Of(Item item, string property) => Get(item.Extra, property);

    public static void Give(Space space, string property, string id)
    {
        var extra = space.Extra;
        Set(ref extra, property, id);
        space.Extra = extra;
    }

    public static void Give(Item item, string property, string id)
    {
        var extra = item.Extra;
        Set(ref extra, property, id);
        item.Extra = extra;
    }

    public static void Take(Space space, string property)
    {
        space.Extra?.Remove(property);
        if (space.Extra is { Count: 0 }) space.Extra = null;
    }

    public static void Take(Item item, string property)
    {
        item.Extra?.Remove(property);
        if (item.Extra is { Count: 0 }) item.Extra = null;
    }
}

/// <summary>A record that was already here and takes the source id of the entry it matched. Nothing else about it changes.</summary>
public sealed record AdoptedId(string RecordId, bool IsSpace, string SourceId);

/// <summary>What an import would add to this device. Nothing has been changed yet.</summary>
public class SidebarImportPlan
{
    /// <summary>The device's document as it will be.</summary>
    public required LifeboatDocument Document { get; init; }
    /// <summary>What this import adds. Everything that was already there is left as it is.</summary>
    public required ImportCounts Added { get; init; }
    /// <summary>The added items, named as they will appear (the Space and folder names of this device).</summary>
    public required IReadOnlyList<ImportRow> AddedRows { get; init; }
    /// <summary>Ids of the Spaces and items this import creates, for Undo.</summary>
    public required IReadOnlyList<string> AddedIds { get; init; }
    /// <summary>Records matched by name or address that take the incoming source id.</summary>
    public required IReadOnlyList<AdoptedId> Adopted { get; init; }
    /// <summary>The added items as the file names them: its own Space and folder names, whatever a matched folder is called here.</summary>
    public required IReadOnlyList<ImportRow> AddedRowsAsInFile { get; init; }
    /// <summary>Entries of the file that were already here and are left alone.</summary>
    public required int AlreadyHere { get; init; }
    /// <summary>Of those, links whose address was already pinned in their Space.</summary>
    public required int PinsAlreadyHere { get; init; }
    /// <summary>Favorites that fit neither the grid of twelve nor any imported Space.</summary>
    public required int FavoritesNotPlaced { get; init; }
    public required string? IdProperty { get; init; }

    /// <summary>True when applying would change nothing at all.</summary>
    public bool ChangesNothing => AddedIds.Count == 0 && Adopted.Count == 0;
}

public sealed class SidebarImportOptions
{
    /// <summary>The home browser chosen per imported Space name. A Space not listed gets <see cref="DefaultHome"/>.</summary>
    public IReadOnlyDictionary<string, SpaceHome>? Homes { get; init; }
    /// <summary>The first connected browser.</summary>
    public required SpaceHome DefaultHome { get; init; }
}

/// <summary>
/// Works out what an import adds, so that importing twice creates no duplicates (F2 requirement 6,
/// X1 item 9, X2). Against what is already here, first hit wins:
/// a Space by source id, then by name; an item by source id wherever it now is and whatever it is
/// called; a pinned tab by Space and normalised address, in any folder; a folder by Space, matched
/// parent and name; a favorite by normalised address. A match is never modified, except that one
/// found by name or address takes the incoming source id when it has none. What does not match is
/// appended in its matched place. Import opens no tabs.
/// </summary>
public static class SidebarImportPlanner
{
    public static SidebarImportPlan Plan(LifeboatDocument device, SidebarImport import, SidebarImportOptions options, DateTimeOffset now)
    {
        var document = device.Clone();
        var stamp = LifeboatJson.Stamp(now);
        var idProperty = import.IdProperty;
        var addedRows = new List<(Item Item, bool AsOverflow)>();
        var asInFile = new List<ImportRow>();
        var pinsAlreadyHere = 0;
        var addedIds = new List<string>();
        var adopted = new List<AdoptedId>();
        var spacesAdded = 0;
        var alreadyHere = 0;

        var itemsBySource = new Dictionary<string, Item>(StringComparer.Ordinal);
        var spacesBySource = new Dictionary<string, Space>(StringComparer.Ordinal);
        if (idProperty is not null)
        {
            foreach (var item in document.Items)
                if (SourceIds.Of(item, idProperty) is { } id) itemsBySource.TryAdd(id, item);
            foreach (var space in document.SpacesInOrder())
                if (SourceIds.Of(space, idProperty) is { } id) spacesBySource.TryAdd(id, space);
        }

        void Adopt(Item item, string? sourceId)
        {
            if (idProperty is null || sourceId is null || SourceIds.Of(item, idProperty) is not null || itemsBySource.ContainsKey(sourceId)) return;
            SourceIds.Give(item, idProperty, sourceId);
            itemsBySource[sourceId] = item;
            adopted.Add(new AdoptedId(item.Id, false, sourceId));
        }

        // ---- Spaces ----
        var targets = new List<Space>(import.Spaces.Count);
        var matchedSpaces = new HashSet<string>(StringComparer.Ordinal);
        foreach (var incoming in import.Spaces)
        {
            Space? existing = null;
            if (incoming.TargetSpaceId is not null)
            {
                existing = document.Space(incoming.TargetSpaceId)
                           ?? throw new EditException(EditError.NotFound, "The Space chosen for this import no longer exists.");
            }
            else
            {
                if (idProperty is not null && incoming.SourceId is not null) spacesBySource.TryGetValue(incoming.SourceId, out existing);
                if (existing is null)
                {
                    existing = document.SpacesInOrder().FirstOrDefault(s =>
                        !matchedSpaces.Contains(s.Id) && string.Equals(s.Name.Trim(), incoming.Name.Trim(), StringComparison.OrdinalIgnoreCase));
                    if (existing is not null && idProperty is not null && incoming.SourceId is not null &&
                        SourceIds.Of(existing, idProperty) is null && !spacesBySource.ContainsKey(incoming.SourceId))
                    {
                        SourceIds.Give(existing, idProperty, incoming.SourceId);
                        spacesBySource[incoming.SourceId] = existing;
                        adopted.Add(new AdoptedId(existing.Id, true, incoming.SourceId));
                    }
                }
            }
            if (existing is null)
            {
                var home = options.Homes is not null && options.Homes.TryGetValue(incoming.Name, out var chosen) ? chosen : options.DefaultHome;
                var isSafari = new Drivers.BrowserId(home.Browser).IsSafari;
                existing = new Space
                {
                    Id = LifeboatJson.NewId(),
                    Name = UniqueName(document, incoming.Name),
                    Color = incoming.Color ?? Palette.Fallback[document.Spaces.Count % Palette.Fallback.Count],
                    Icon = incoming.Icon,
                    HomeBrowser = home.Browser,
                    Profile = isSafari ? null : home.Profile,
                    ProfileName = isSafari ? null : home.ProfileName,
                    ArchivePeriod = ArchivePeriod.Hours12,
                    Order = BackupMerger.NextOrder(document.Spaces.Select(s => s.Order)),
                    UpdatedAt = stamp,
                };
                if (idProperty is not null && incoming.SourceId is not null)
                {
                    SourceIds.Give(existing, idProperty, incoming.SourceId);
                    spacesBySource.TryAdd(incoming.SourceId, existing);
                }
                document.Spaces.Add(existing);
                document.Tombstones?.RemoveAll(t => t.Id == existing.Id);
                addedIds.Add(existing.Id);
                spacesAdded++;
            }
            matchedSpaces.Add(existing.Id);
            targets.Add(existing);
        }

        Item Add(ItemKind kind, string? spaceId, string? parentId, ImportNode node, string? fileSpace, IReadOnlyList<string> filePath, bool asOverflow = false)
        {
            asInFile.Add(new ImportRow(fileSpace, kind, node.Title, kind == ItemKind.Folder ? null : node.CustomTitle,
                kind == ItemKind.Folder ? null : node.Url, filePath, node.SourceId));
            var item = new Item
            {
                Id = LifeboatJson.NewId(),
                Kind = kind,
                SpaceId = spaceId,
                ParentId = parentId,
                Title = node.Title,
                CustomTitle = kind == ItemKind.Folder ? null : node.CustomTitle,
                Url = kind == ItemKind.Folder ? null : node.Url,
                Collapsed = kind == ItemKind.Folder ? false : null,
                Order = kind == ItemKind.Favorite
                    ? BackupMerger.NextOrder(document.Favorites().Select(i => i.Order))
                    : BackupMerger.NextOrder(document.Children(spaceId!, parentId).Select(i => i.Order)),
                UpdatedAt = stamp,
            };
            if (idProperty is not null && node.SourceId is not null)
            {
                SourceIds.Give(item, idProperty, node.SourceId);
                itemsBySource.TryAdd(node.SourceId, item);
            }
            document.Items.Add(item);
            addedIds.Add(item.Id);
            addedRows.Add((item, asOverflow));
            return item;
        }

        bool KnownBySource(ImportNode node) => idProperty is not null && node.SourceId is not null && itemsBySource.ContainsKey(node.SourceId);

        // ---- Favorites. One that does not fit the grid of twelve waits to become a pinned tab. ----
        var waiting = new List<ImportNode>();
        foreach (var favorite in import.Favorites)
        {
            if (KnownBySource(favorite))
            {
                alreadyHere++;
                continue;
            }
            if (document.Favorites().FirstOrDefault(f => Address.Same(f.Url, favorite.Url)) is { } same)
            {
                Adopt(same, favorite.SourceId);
                alreadyHere++;
                continue;
            }
            if (document.Favorites().Count() < SidebarRules.MaxFavorites) Add(ItemKind.Favorite, null, null, favorite, null, []);
            else waiting.Add(favorite);
        }

        // ---- Each Space's pinned zone, top to bottom. An explicit stack: depth is no limit. ----
        var pinnedBySpace = new Dictionary<string, HashSet<string>>(StringComparer.Ordinal);
        HashSet<string> PinnedIn(string spaceId)
        {
            if (pinnedBySpace.TryGetValue(spaceId, out var known)) return known;
            known = document.Items.Where(i => i.Kind == ItemKind.Pin && i.SpaceId == spaceId).Select(i => Address.Normalize(i.Url))
                .ToHashSet(StringComparer.Ordinal);
            return pinnedBySpace[spaceId] = known;
        }

        var matchedFolders = new HashSet<string>(StringComparer.Ordinal);
        for (var index = 0; index < import.Spaces.Count; index++)
        {
            var fileSpace = import.Spaces[index].Name;
            var todo = new Stack<(ImportNode Node, string SpaceId, Item? Parent, IReadOnlyList<string> Path)>();
            for (var i = import.Spaces[index].Nodes.Count - 1; i >= 0; i--) todo.Push((import.Spaces[index].Nodes[i], targets[index].Id, null, []));
            while (todo.Count > 0)
            {
                var (node, spaceId, parent, path) = todo.Pop();
                var bySource = idProperty is not null && node.SourceId is not null && itemsBySource.TryGetValue(node.SourceId, out var found) ? found : null;
                if (!node.IsFolder)
                {
                    if (bySource is not null)
                    {
                        alreadyHere++;
                        continue;
                    }
                    var key = Address.Normalize(node.Url);
                    if (PinnedIn(spaceId).Contains(key))
                    {
                        Adopt(document.Items.First(i => i.Kind == ItemKind.Pin && i.SpaceId == spaceId && Address.Normalize(i.Url) == key), node.SourceId);
                        alreadyHere++;
                        pinsAlreadyHere++;
                        continue;
                    }
                    Add(ItemKind.Pin, spaceId, parent?.Id, node, fileSpace, path);
                    PinnedIn(spaceId).Add(key);
                    continue;
                }

                // A folder. Its matched place decides where its contents go, even if the user has moved it to another Space.
                var folder = bySource is { Kind: ItemKind.Folder, SpaceId: not null } ? bySource : null;
                if (folder is null && bySource is null)
                {
                    folder = document.Children(spaceId, parent?.Id).FirstOrDefault(i =>
                        i.Kind == ItemKind.Folder && !matchedFolders.Contains(i.Id) &&
                        string.Equals(i.Title, node.Title, StringComparison.OrdinalIgnoreCase));
                    if (folder is not null) Adopt(folder, node.SourceId);
                }
                if (folder is not null) alreadyHere++;
                else if (bySource is null && (parent is null || document.Level(parent) < SidebarRules.MaxFolderDepth))
                    folder = Add(ItemKind.Folder, spaceId, parent?.Id, node, fileSpace, path);
                // Otherwise there is no room for another level here (or its id now belongs to something that is not a folder): its contents take its place.
                if (folder is not null) matchedFolders.Add(folder.Id);
                var inside = folder ?? parent;
                var insideSpace = folder?.SpaceId ?? spaceId;
                IReadOnlyList<string> insidePath = [.. path, node.Title];
                for (var i = node.Children.Count - 1; i >= 0; i--) todo.Push((node.Children[i], insideSpace, inside, insidePath));
            }
        }

        // ---- Favorites that did not fit: a pinned tab at the end of the first imported Space of their own profile. ----
        var notPlaced = 0;
        foreach (var favorite in waiting)
        {
            var at = import.Spaces.FindIndex(s => s.Profile is not null && s.Profile == favorite.Profile);
            if (at < 0) at = import.Spaces.Count > 0 ? 0 : -1;
            if (at < 0)
            {
                notPlaced++;
                continue;
            }
            var spaceId = targets[at].Id;
            var key = Address.Normalize(favorite.Url);
            if (PinnedIn(spaceId).Contains(key))
            {
                alreadyHere++;
                pinsAlreadyHere++;
                continue;
            }
            Add(ItemKind.Pin, spaceId, null, favorite, import.Spaces[at].Name, [], asOverflow: true);
            PinnedIn(spaceId).Add(key);
        }

        var rows = addedRows.Select(a => ImportRow.FromItem(document, a.Item, idProperty)).ToArray();
        return new SidebarImportPlan
        {
            Document = document,
            AddedRows = rows,
            AddedIds = addedIds,
            Adopted = adopted,
            AddedRowsAsInFile = asInFile,
            AlreadyHere = alreadyHere,
            PinsAlreadyHere = pinsAlreadyHere,
            FavoritesNotPlaced = notPlaced,
            IdProperty = idProperty,
            Added = ImportCounts.Of(spacesAdded, rows),
        };
    }

    /// <summary>A name no Space of the document has yet: the wanted one, or it with " 2", " 3" appended.</summary>
    private static string UniqueName(LifeboatDocument document, string wanted)
    {
        bool Taken(string name) => document.Spaces.Any(s => string.Equals(s.Name.Trim(), name.Trim(), StringComparison.OrdinalIgnoreCase));
        if (!Taken(wanted)) return wanted;
        for (var n = 2; ; n++)
        {
            var candidate = $"{wanted} {n.ToString(CultureInfo.InvariantCulture)}";
            if (!Taken(candidate)) return candidate;
        }
    }
}

/// <summary>The colours a Space takes when its source gives none, by position modulo 8.</summary>
public static class Palette
{
    public static readonly IReadOnlyList<string> Fallback =
        ["#3B82F6", "#EF4444", "#F59E0B", "#10B981", "#8B5CF6", "#EC4899", "#14B8A6", "#64748B"];
}
