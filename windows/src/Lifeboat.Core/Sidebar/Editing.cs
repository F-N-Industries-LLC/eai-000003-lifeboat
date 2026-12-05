using System.Text.RegularExpressions;
using Lifeboat.Core.Backup;
using Lifeboat.Core.Model;
using Lifeboat.Core.Store;
using Lifeboat.Drivers;

namespace Lifeboat.Core.Sidebar;

public static class SidebarRules
{
    /// <summary>The favorites grid holds up to 12 (F4 requirement 1).</summary>
    public const int MaxFavorites = 12;
    /// <summary>Folders nest 3 levels deep (F4 requirement 6).</summary>
    public const int MaxFolderDepth = 3;
}

public enum EditError
{
    NotFound,
    /// <summary>The favorites grid already holds 12.</summary>
    FavoritesFull,
    /// <summary>The move or the new folder would nest folders more than 3 deep.</summary>
    TooDeep,
    /// <summary>A name is needed.</summary>
    NameRequired,
    /// <summary>Another Space already has this name.</summary>
    NameTaken,
    /// <summary>Not an http or https address.</summary>
    InvalidAddress,
    /// <summary>The move makes no sense: a folder into itself, a favorite into a folder, an item into another Space's folder.</summary>
    InvalidMove,
    /// <summary>Not #RRGGBB.</summary>
    InvalidColor,
    /// <summary>A rule needs an address part or a source app.</summary>
    EmptyRule,
    /// <summary>A Safari profile is never a destination.</summary>
    SafariProfile,
    /// <summary>The destination is missing or malformed.</summary>
    InvalidDestination,
}

/// <summary>An edit that was refused. Nothing was changed.</summary>
public sealed class EditException(EditError error, string? detail = null) : Exception(detail ?? error.ToString())
{
    public EditError Error { get; } = error;
}

/// <summary>Records removed by a delete, kept so that Undo can put them back.</summary>
public sealed record Removed(IReadOnlyList<Space> Spaces, IReadOnlyList<Item> Items, IReadOnlyList<Rule> Rules, IReadOnlyList<Boost> Boosts)
{
    public static Removed OfItems(IEnumerable<Item> items) => new([], items.ToArray(), [], []);
    public IEnumerable<string> Ids => Spaces.Select(s => s.Id).Concat(Items.Select(i => i.Id)).Concat(Rules.Select(r => r.Id)).Concat(Boosts.Select(b => b.Id));
}

/// <summary>Edits to Spaces (F3). Each works on the copy an edit sees and stamps what it changes.</summary>
public static partial class SpaceEditing
{
    [GeneratedRegex("^#[0-9A-Fa-f]{6}$")]
    private static partial Regex ColorPattern();

    public static Space Create(
        DocumentEditor editor, string name, string homeBrowser, string? color = null, string? icon = null,
        string? profile = null, string? profileName = null, ArchivePeriod archivePeriod = ArchivePeriod.Hours12)
    {
        var document = editor.Document;
        var trimmed = RequireName(document, name, exceptId: null);
        if (color is not null && !ColorPattern().IsMatch(color)) throw new EditException(EditError.InvalidColor);
        var safari = new BrowserId(homeBrowser).IsSafari;
        var space = new Space
        {
            Id = editor.NewId(),
            Name = trimmed,
            Color = color ?? Import.Palette.Fallback[document.Spaces.Count % Import.Palette.Fallback.Count],
            Icon = string.IsNullOrEmpty(icon) ? null : icon,
            HomeBrowser = homeBrowser,
            Profile = safari ? null : profile,
            ProfileName = safari ? null : profileName,
            ArchivePeriod = archivePeriod,
            Order = BackupMerger.NextOrder(document.Spaces.Select(s => s.Order)),
            UpdatedAt = editor.Now,
        };
        document.Spaces.Add(space);
        return space;
    }

    public static void Rename(DocumentEditor editor, string spaceId, string name)
    {
        var space = Find(editor, spaceId);
        space.Name = RequireName(editor.Document, name, spaceId);
        editor.Touch(space);
    }

    public static void Recolor(DocumentEditor editor, string spaceId, string color)
    {
        if (!ColorPattern().IsMatch(color)) throw new EditException(EditError.InvalidColor);
        var space = Find(editor, spaceId);
        space.Color = color;
        editor.Touch(space);
    }

    /// <param name="icon">One emoji, "symbol:&lt;name&gt;", or null for none.</param>
    public static void SetIcon(DocumentEditor editor, string spaceId, string? icon)
    {
        var space = Find(editor, spaceId);
        space.Icon = string.IsNullOrEmpty(icon) ? null : icon;
        editor.Touch(space);
    }

    /// <summary>Set the home browser and, for a browser that has profiles, the profile. A Safari never keeps a profile.</summary>
    public static void SetHome(DocumentEditor editor, string spaceId, string homeBrowser, string? profile = null, string? profileName = null)
    {
        var space = Find(editor, spaceId);
        var safari = new BrowserId(homeBrowser).IsSafari;
        space.HomeBrowser = homeBrowser;
        space.Profile = safari ? null : profile;
        space.ProfileName = safari || profile is null ? null : profileName;
        editor.Touch(space);
    }

    public static void SetArchivePeriod(DocumentEditor editor, string spaceId, ArchivePeriod period)
    {
        var space = Find(editor, spaceId);
        space.ArchivePeriod = period;
        editor.Touch(space);
    }

    /// <summary>Move a Space to a position among the Spaces, counted from 0 after it has been taken out.</summary>
    public static void Move(DocumentEditor editor, string spaceId, int index)
    {
        var space = Find(editor, spaceId);
        var others = editor.Document.SpacesInOrder().Where(s => s.Id != spaceId).ToList();
        space.Order = Ordering.Place(others.Select(s => s.Order).ToList(), index, renumber: orders =>
        {
            for (var i = 0; i < others.Count; i++)
            {
                others[i].Order = orders[i];
                editor.Touch(others[i]);
            }
        });
        editor.Touch(space);
    }

    /// <summary>Remove a Space and everything pinned in it. The caller archives its open tabs first.</summary>
    public static Removed Delete(DocumentEditor editor, string spaceId)
    {
        var space = Find(editor, spaceId);
        var items = editor.Document.Items.Where(i => i.SpaceId == spaceId).ToList();
        editor.Document.Spaces.Remove(space);
        editor.Tombstone(space.Id);
        foreach (var item in items)
        {
            editor.Document.Items.Remove(item);
            editor.Tombstone(item.Id);
        }
        return new Removed([space], items, [], []);
    }

    private static Space Find(DocumentEditor editor, string spaceId) =>
        editor.Document.Space(spaceId) ?? throw new EditException(EditError.NotFound, $"No Space {spaceId}.");

    private static string RequireName(LifeboatDocument document, string name, string? exceptId)
    {
        var trimmed = name.Trim();
        if (trimmed.Length == 0) throw new EditException(EditError.NameRequired);
        if (document.Spaces.Any(s => s.Id != exceptId && string.Equals(s.Name.Trim(), trimmed, StringComparison.OrdinalIgnoreCase)))
            throw new EditException(EditError.NameTaken, $"A Space named “{trimmed}” already exists.");
        return trimmed;
    }
}

/// <summary>Edits to favorites, pinned items and folders (F4).</summary>
public static class ItemEditing
{
    /// <param name="index">Position in the grid from 0, or null for the end.</param>
    public static Item AddFavorite(DocumentEditor editor, string url, string title, int? index = null)
    {
        RequireAddress(url);
        var favorites = editor.Document.Favorites().ToList();
        if (favorites.Count >= SidebarRules.MaxFavorites) throw new EditException(EditError.FavoritesFull);
        return Insert(editor, new Item { Kind = ItemKind.Favorite, Url = url, Title = TitleOr(title, url) }, favorites, index);
    }

    /// <param name="parentId">The folder to pin into, or null for the top level.</param>
    /// <param name="index">Position among the siblings from 0, or null for the end.</param>
    public static Item AddPin(DocumentEditor editor, string spaceId, string url, string title, string? parentId = null, int? index = null)
    {
        RequireAddress(url);
        RequirePlace(editor.Document, spaceId, parentId, isFolder: false);
        return Insert(editor, new Item { Kind = ItemKind.Pin, SpaceId = spaceId, ParentId = parentId, Url = url, Title = TitleOr(title, url) },
            editor.Document.Children(spaceId, parentId).ToList(), index);
    }

    /// <summary>A split pair pinned as one item (E3 requirement 3).</summary>
    public static Item AddSplitPair(
        DocumentEditor editor, string spaceId, string url, string title, string secondUrl, string secondTitle,
        string? parentId = null, int? index = null)
    {
        RequireAddress(url);
        RequireAddress(secondUrl);
        RequirePlace(editor.Document, spaceId, parentId, isFolder: false);
        return Insert(editor, new Item
        {
            Kind = ItemKind.SplitPair, SpaceId = spaceId, ParentId = parentId, Url = url, Title = TitleOr(title, url),
            SecondUrl = secondUrl, SecondTitle = TitleOr(secondTitle, secondUrl),
        }, editor.Document.Children(spaceId, parentId).ToList(), index);
    }

    public static Item CreateFolder(DocumentEditor editor, string spaceId, string title, string? parentId = null, int? index = null)
    {
        RequirePlace(editor.Document, spaceId, parentId, isFolder: true);
        var name = title.Trim();
        return Insert(editor, new Item
        {
            Kind = ItemKind.Folder, SpaceId = spaceId, ParentId = parentId, Title = name.Length > 0 ? name : "Untitled Folder", Collapsed = false,
        }, editor.Document.Children(spaceId, parentId).ToList(), index);
    }

    /// <summary>
    /// Rename. A folder takes the name as its title. Any other item takes it as its custom title,
    /// which survives page title changes; null or blank removes the custom title.
    /// </summary>
    public static void Rename(DocumentEditor editor, string itemId, string? name)
    {
        var item = Find(editor, itemId);
        var trimmed = name?.Trim() ?? "";
        if (item.Kind == ItemKind.Folder)
        {
            if (trimmed.Length == 0) throw new EditException(EditError.NameRequired);
            item.Title = trimmed;
        }
        else item.CustomTitle = trimmed.Length == 0 ? null : trimmed;
        editor.Touch(item);
    }

    public static void SetCollapsed(DocumentEditor editor, string folderId, bool collapsed)
    {
        var item = Find(editor, folderId);
        if (item.Kind != ItemKind.Folder) throw new EditException(EditError.InvalidMove, "Only a folder collapses.");
        item.Collapsed = collapsed;
        editor.Touch(item);
    }

    public static void SetPeekDisabled(DocumentEditor editor, string itemId, bool disabled)
    {
        var item = Find(editor, itemId);
        item.PeekDisabled = disabled;
        editor.Touch(item);
    }

    /// <param name="icon">One emoji, "symbol:&lt;name&gt;", or null for the site's own icon.</param>
    public static void SetIcon(DocumentEditor editor, string itemId, string? icon)
    {
        var item = Find(editor, itemId);
        item.Icon = string.IsNullOrEmpty(icon) ? null : icon;
        editor.Touch(item);
    }

    /// <summary>Change the pinned address.</summary>
    public static void SetAddress(DocumentEditor editor, string itemId, string url)
    {
        RequireAddress(url);
        var item = Find(editor, itemId);
        if (item.Kind == ItemKind.Folder) throw new EditException(EditError.InvalidMove, "A folder has no address.");
        item.Url = url;
        editor.Touch(item);
    }

    /// <summary>Remember the page title last seen. Does not count as a change by the user, so nothing is stamped.</summary>
    public static void SetSeenTitle(DocumentEditor editor, string itemId, string title)
    {
        if (editor.Document.Item(itemId) is { } item && title.Length > 0) item.Title = title;
    }

    /// <summary>
    /// Move an item: reorder it among its siblings, file it into a folder, take it out of one, or
    /// move it to another Space. A favorite only reorders within the grid.
    /// </summary>
    /// <param name="spaceId">The Space to end up in. Ignored for a favorite.</param>
    /// <param name="parentId">The folder to end up in, or null for the top level.</param>
    /// <param name="index">Position among the new siblings from 0, counted after the item has been taken out. Null for the end.</param>
    public static void Move(DocumentEditor editor, string itemId, string? spaceId, string? parentId, int? index)
    {
        var document = editor.Document;
        var item = Find(editor, itemId);
        List<Item> siblings;
        if (item.Kind == ItemKind.Favorite)
        {
            if (parentId is not null) throw new EditException(EditError.InvalidMove, "A favorite cannot go into a folder.");
            siblings = document.Favorites().Where(i => i.Id != itemId).ToList();
        }
        else
        {
            var target = spaceId ?? item.SpaceId ?? throw new EditException(EditError.InvalidMove);
            var subtree = document.Subtree(item).ToList();
            if (parentId is not null && subtree.Any(i => i.Id == parentId)) throw new EditException(EditError.InvalidMove, "A folder cannot go into itself.");
            RequirePlace(document, target, parentId, isFolder: false);
            if (item.Kind == ItemKind.Folder)
            {
                var parentLevel = parentId is null ? 0 : document.Level(document.Item(parentId)!);
                var height = subtree.Where(i => i.Kind == ItemKind.Folder).Max(i => document.Level(i)) - document.Level(item) + 1;
                if (parentLevel + height > SidebarRules.MaxFolderDepth) throw new EditException(EditError.TooDeep);
            }
            if (target != item.SpaceId)
                foreach (var inside in subtree.Where(i => i.Id != item.Id))
                {
                    inside.SpaceId = target;
                    editor.Touch(inside);
                }
            item.SpaceId = target;
            item.ParentId = parentId;
            siblings = document.Children(target, parentId).Where(i => i.Id != itemId).ToList();
        }
        Place(editor, item, siblings, index);
        editor.Touch(item);
    }

    /// <summary>Turn a pinned item into a favorite, or a favorite into a pinned item of a Space.</summary>
    public static void ChangeZone(DocumentEditor editor, string itemId, bool toFavorites, string? spaceId = null, string? parentId = null, int? index = null)
    {
        var document = editor.Document;
        var item = Find(editor, itemId);
        if (item.Kind is ItemKind.Folder or ItemKind.SplitPair) throw new EditException(EditError.InvalidMove, "Only a single page can be a favorite.");
        if (toFavorites)
        {
            if (item.Kind == ItemKind.Favorite) return;
            var favorites = document.Favorites().ToList();
            if (favorites.Count >= SidebarRules.MaxFavorites) throw new EditException(EditError.FavoritesFull);
            item.Kind = ItemKind.Favorite;
            item.SpaceId = null;
            item.ParentId = null;
            Place(editor, item, favorites, index);
        }
        else
        {
            if (item.Kind == ItemKind.Pin) return;
            var target = spaceId ?? throw new EditException(EditError.InvalidMove, "A pinned item needs a Space.");
            RequirePlace(document, target, parentId, isFolder: false);
            item.Kind = ItemKind.Pin;
            item.SpaceId = target;
            item.ParentId = parentId;
            Place(editor, item, document.Children(target, parentId).Where(i => i.Id != itemId).ToList(), index);
        }
        editor.Touch(item);
    }

    /// <summary>Remove an item. A folder goes with everything inside it.</summary>
    public static Removed Delete(DocumentEditor editor, string itemId)
    {
        var item = Find(editor, itemId);
        var removed = editor.Document.Subtree(item).ToList();
        foreach (var gone in removed)
        {
            editor.Document.Items.Remove(gone);
            editor.Tombstone(gone.Id);
        }
        return Removed.OfItems(removed);
    }

    /// <summary>
    /// Delete a folder and keep what is in it (X5 item 10): its contents move up to where the folder
    /// was, in their order, and only the folder goes.
    /// </summary>
    public static DissolvedFolder DeleteFolderKeepingContents(DocumentEditor editor, string folderId)
    {
        var folder = Find(editor, folderId);
        if (folder.Kind != ItemKind.Folder || folder.SpaceId is null) throw new EditException(EditError.InvalidMove, "Only a folder can be dissolved.");
        var document = editor.Document;
        var children = document.Children(folder.SpaceId, folder.Id).OrderBy(c => c.Order).ToList();
        var before = children.Select(c => new DissolvedFolder.Place(c.Id, c.Order)).ToArray();
        var next = document.Children(folder.SpaceId, folder.ParentId).Where(s => s.Order > folder.Order).Select(s => (double?)s.Order).Min();
        var gap = (next ?? folder.Order + 1) - folder.Order;
        for (var i = 0; i < children.Count; i++)
        {
            children[i].ParentId = folder.ParentId;
            children[i].Order = folder.Order + gap * i / children.Count;
            editor.Touch(children[i]);
        }
        document.Items.Remove(folder);
        editor.Tombstone(folder.Id);
        return new DissolvedFolder(LifeboatJson.Clone(folder), before);
    }

    /// <summary>Undo <see cref="DeleteFolderKeepingContents"/>: the folder comes back and takes back the contents that are still there.</summary>
    public static void RestoreFolder(DocumentEditor editor, DissolvedFolder dissolved)
    {
        Restoring.Restore(editor, Removed.OfItems([dissolved.Folder]));
        var folder = editor.Document.Item(dissolved.Folder.Id);
        if (folder is null) return;
        foreach (var place in dissolved.Children)
        {
            // Only what still sits where the folder left it goes back in; something the user has since moved stays put.
            if (editor.Document.Item(place.Id) is not { } child || child.SpaceId != folder.SpaceId || child.ParentId != folder.ParentId) continue;
            child.ParentId = folder.Id;
            child.Order = place.Order;
            editor.Touch(child);
        }
    }

    private static Item Find(DocumentEditor editor, string itemId) =>
        editor.Document.Item(itemId) ?? throw new EditException(EditError.NotFound, $"No item {itemId}.");

    private static string TitleOr(string title, string url) => string.IsNullOrWhiteSpace(title) ? url : title.Trim();

    private static void RequireAddress(string url)
    {
        if (!Address.IsWeb(url)) throw new EditException(EditError.InvalidAddress, $"“{url}” is not a web address.");
    }

    private static void RequirePlace(LifeboatDocument document, string spaceId, string? parentId, bool isFolder)
    {
        if (document.Space(spaceId) is null) throw new EditException(EditError.NotFound, $"No Space {spaceId}.");
        if (parentId is null) return;
        var parent = document.Item(parentId);
        if (parent is null || parent.Kind != ItemKind.Folder || parent.SpaceId != spaceId)
            throw new EditException(EditError.InvalidMove, "That folder is not in this Space.");
        if (isFolder && document.Level(parent) >= SidebarRules.MaxFolderDepth) throw new EditException(EditError.TooDeep);
    }

    private static Item Insert(DocumentEditor editor, Item item, List<Item> siblings, int? index)
    {
        item.Id = editor.NewId();
        editor.Document.Items.Add(item);
        Place(editor, item, siblings, index);
        editor.Touch(item);
        return item;
    }

    private static void Place(DocumentEditor editor, Item item, List<Item> siblings, int? index)
    {
        item.Order = Ordering.Place(siblings.Select(s => s.Order).ToList(), index ?? siblings.Count, renumber: orders =>
        {
            for (var i = 0; i < siblings.Count; i++)
            {
                siblings[i].Order = orders[i];
                editor.Touch(siblings[i]);
            }
        });
    }
}

/// <summary>Edits to routing rules and the fallback (F6).</summary>
public static class RuleEditing
{
    public static Rule Add(
        DocumentEditor editor, MatchType matchType, string matchValue, string? sourceApp, DestinationKind destinationKind,
        string? destinationValue, bool enabled = true, int? index = null)
    {
        var rule = new Rule { Id = editor.NewId() };
        Apply(editor.Document, rule, matchType, matchValue, sourceApp, destinationKind, destinationValue);
        rule.Enabled = enabled;
        var others = editor.Document.RulesInOrder().ToList();
        editor.Document.Rules.Add(rule);
        Place(editor, rule, others, index);
        editor.Touch(rule);
        return rule;
    }

    public static void Update(
        DocumentEditor editor, string ruleId, MatchType matchType, string matchValue, string? sourceApp,
        DestinationKind destinationKind, string? destinationValue)
    {
        var rule = Find(editor, ruleId);
        Apply(editor.Document, rule, matchType, matchValue, sourceApp, destinationKind, destinationValue);
        editor.Touch(rule);
    }

    public static void SetEnabled(DocumentEditor editor, string ruleId, bool enabled)
    {
        var rule = Find(editor, ruleId);
        rule.Enabled = enabled;
        editor.Touch(rule);
    }

    /// <summary>Move a rule to a position from 0, counted after it has been taken out. The first match wins, so order matters.</summary>
    public static void Move(DocumentEditor editor, string ruleId, int index)
    {
        var rule = Find(editor, ruleId);
        Place(editor, rule, editor.Document.RulesInOrder().Where(r => r.Id != ruleId).ToList(), index);
        editor.Touch(rule);
    }

    public static Removed Delete(DocumentEditor editor, string ruleId)
    {
        var rule = Find(editor, ruleId);
        editor.Document.Rules.Remove(rule);
        editor.Tombstone(rule.Id);
        return new Removed([], [], [rule], []);
    }

    public static void SetFallback(DocumentEditor editor, FallbackKind kind) => editor.Document.RoutingFallback.Kind = kind;

    /// <summary>
    /// What a host typed into a hostIs or hostEndsWith rule is saved as (shared/schema/README.md,
    /// routing rules 5 and 9), as the Mac app's RuleHost.normalize does it: a scheme, a path, query or
    /// fragment, user info (up to the last '@'), a port, a leading "*." and a leading "www." are
    /// removed, the rest is lowercased and written in ASCII form ("café.example" is
    /// "xn--caf-dma.example", an IPv6 literal keeps its brackets). A trailing dot is kept.
    /// </summary>
    public static string NormalizeHost(string typed)
    {
        var host = typed.Trim();
        var scheme = host.IndexOf("://", StringComparison.Ordinal);
        if (scheme >= 0) host = host[(scheme + 3)..];
        var end = host.IndexOfAny(['/', '?', '#']);
        if (end >= 0) host = host[..end];
        var at = host.LastIndexOf('@');
        if (at >= 0) host = host[(at + 1)..];
        host = Address.WithoutPort(host).ToLowerInvariant();
        if (host.StartsWith("*.", StringComparison.Ordinal)) host = host[2..];
        if (host.StartsWith("www.", StringComparison.Ordinal)) host = host[4..];
        return Address.AsciiHost(host);
    }

    private static Rule Find(DocumentEditor editor, string ruleId) =>
        editor.Document.Rule(ruleId) ?? throw new EditException(EditError.NotFound, $"No rule {ruleId}.");

    private static void Apply(
        LifeboatDocument document, Rule rule, MatchType matchType, string matchValue, string? sourceApp,
        DestinationKind destinationKind, string? destinationValue)
    {
        var source = string.IsNullOrWhiteSpace(sourceApp) ? null : sourceApp.Trim();
        // A host is stored the way it is compared: "https://www.Example.com/x", "example.com" and "*.example.com" are all "example.com" (routing rule 9).
        if (matchType is MatchType.HostIs or MatchType.HostEndsWith) matchValue = NormalizeHost(matchValue);
        if (matchValue.Length == 0 && source is null) throw new EditException(EditError.EmptyRule);
        switch (destinationKind)
        {
            case DestinationKind.Space:
                if (document.Space(destinationValue) is null) throw new EditException(EditError.InvalidDestination, "Choose a Space.");
                break;
            case DestinationKind.Browser:
                if (string.IsNullOrEmpty(destinationValue)) throw new EditException(EditError.InvalidDestination, "Choose a browser.");
                break;
            case DestinationKind.Profile:
                var colon = destinationValue?.IndexOf(':') ?? -1;
                if (colon <= 0 || colon == destinationValue!.Length - 1) throw new EditException(EditError.InvalidDestination, "Choose a browser profile.");
                if (new BrowserId(destinationValue[..colon]).IsSafari) throw new EditException(EditError.SafariProfile);
                break;
            case DestinationKind.MiniWindow:
                destinationValue = null;
                break;
        }
        rule.MatchType = matchType;
        rule.MatchValue = matchValue;
        rule.SourceApp = source;
        rule.DestinationKind = destinationKind;
        rule.DestinationValue = destinationValue;
    }

    private static void Place(DocumentEditor editor, Rule rule, List<Rule> others, int? index)
    {
        rule.Order = Ordering.Place(others.Select(r => r.Order).ToList(), index ?? others.Count, renumber: orders =>
        {
            for (var i = 0; i < others.Count; i++)
            {
                others[i].Order = orders[i];
                editor.Touch(others[i]);
            }
        });
    }
}

/// <summary>The Boost switches the app can flip. Boosts themselves are made in the extension (E4).</summary>
public static class BoostEditing
{
    public static void SetEnabled(DocumentEditor editor, string boostId, bool enabled)
    {
        var boost = editor.Document.Boost(boostId) ?? throw new EditException(EditError.NotFound, $"No Boost {boostId}.");
        boost.Enabled = enabled;
        editor.Touch(boost);
    }

    /// <summary>One command switches all Boosts off, or back on (E4 requirement 5).</summary>
    public static void SetAllEnabled(DocumentEditor editor, bool enabled)
    {
        foreach (var boost in editor.Document.Boosts ?? [])
        {
            if (boost.Enabled == enabled) continue;
            boost.Enabled = enabled;
            editor.Touch(boost);
        }
    }

    public static Removed Delete(DocumentEditor editor, string boostId)
    {
        var boost = editor.Document.Boost(boostId) ?? throw new EditException(EditError.NotFound, $"No Boost {boostId}.");
        editor.Document.Boosts!.Remove(boost);
        editor.Tombstone(boost.Id);
        return new Removed([], [], [], [boost]);
    }
}

/// <summary>Putting back what a delete removed.</summary>
public static class Restoring
{
    /// <summary>Re-add removed records that are not there, stamp them as changed now, and forget their tombstones.</summary>
    public static void Restore(DocumentEditor editor, Removed removed)
    {
        var document = editor.Document;
        foreach (var space in removed.Spaces.Where(s => document.Space(s.Id) is null))
        {
            var copy = LifeboatJson.Clone(space);
            copy.UpdatedAt = editor.Now;
            document.Spaces.Add(copy);
        }
        foreach (var item in removed.Items.Where(i => document.Item(i.Id) is null))
        {
            var copy = LifeboatJson.Clone(item);
            copy.UpdatedAt = editor.Now;
            // A parent or Space that has since gone leaves the item at the top level, never orphaned.
            if (copy.ParentId is not null && document.Item(copy.ParentId) is null && removed.Items.All(i => i.Id != copy.ParentId)) copy.ParentId = null;
            if (copy.Kind != ItemKind.Favorite && document.Space(copy.SpaceId) is null) continue;
            if (copy.Kind == ItemKind.Favorite && document.Favorites().Count() >= SidebarRules.MaxFavorites) continue;
            document.Items.Add(copy);
        }
        foreach (var rule in removed.Rules.Where(r => document.Rule(r.Id) is null))
        {
            var copy = LifeboatJson.Clone(rule);
            copy.UpdatedAt = editor.Now;
            document.Rules.Add(copy);
        }
        foreach (var boost in removed.Boosts.Where(b => document.Boost(b.Id) is null))
        {
            var copy = LifeboatJson.Clone(boost);
            copy.UpdatedAt = editor.Now;
            (document.Boosts ??= []).Add(copy);
        }
        foreach (var id in removed.Ids) editor.Revive(id);
    }
}

/// <summary>A folder that was deleted while its contents stayed, with where each child was inside it.</summary>
public sealed record DissolvedFolder(Item Folder, IReadOnlyList<DissolvedFolder.Place> Children)
{
    public sealed record Place(string Id, double Order);
}

/// <summary>Sort keys. An item moved between two others takes a key between theirs, so only it changes.</summary>
public static class Ordering
{
    /// <param name="others">The sort keys of the other siblings, ascending.</param>
    /// <param name="index">Where the moved one goes among them, from 0.</param>
    /// <param name="renumber">Called with new keys for the others when no room is left between two of them.</param>
    /// <returns>The key for the moved one.</returns>
    public static double Place(IReadOnlyList<double> others, int index, Action<IReadOnlyList<double>> renumber)
    {
        index = Math.Clamp(index, 0, others.Count);
        if (others.Count == 0) return 1;
        if (index == others.Count) return Math.Floor(others[^1]) + 1;
        var after = others[index];
        var before = index == 0 ? after - 2 : others[index - 1];
        var middle = index == 0 ? after - 1 : before + (after - before) / 2;
        if (middle > before && middle < after && after - before > 1e-9) return middle;

        // The gap is used up: give everyone whole numbers again, leaving a hole at the index.
        var fresh = new double[others.Count];
        for (var i = 0; i < others.Count; i++) fresh[i] = i < index ? i + 1 : i + 2;
        renumber(fresh);
        return index + 1;
    }
}
