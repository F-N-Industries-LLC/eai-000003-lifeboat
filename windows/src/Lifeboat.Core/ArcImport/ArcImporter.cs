using System.Globalization;
using System.Text.Json;
using Lifeboat.Core.Backup;
using Lifeboat.Core.Model;
using Lifeboat.Core.Sidebar;

namespace Lifeboat.Core.ArcImport;

/// <summary>The part of an Arc sidebar file that could not be read. A refused import changes nothing.</summary>
public enum ArcRefusalPart { Json, Sidebar, Spaces, Items }

public sealed record ArcCounts(int Spaces, int Folders, int PinnedTabs, int Favorites)
{
    /// <summary>What the preview reads, for example "3 Spaces, 40 pinned tabs".</summary>
    public string PreviewText()
    {
        var parts = new List<string> { Plural(Spaces, "Space", "Spaces"), Plural(PinnedTabs, "pinned tab", "pinned tabs") };
        if (Folders > 0) parts.Add(Plural(Folders, "folder", "folders"));
        if (Favorites > 0) parts.Add(Plural(Favorites, "favorite", "favorites"));
        return string.Join(", ", parts);
    }

    private static string Plural(int count, string one, string many) =>
        $"{count.ToString(CultureInfo.InvariantCulture)} {(count == 1 ? one : many)}";
}

/// <summary>What the summary names as not imported (F2 requirement 8).</summary>
public sealed record ArcSkipped(int UnpinnedTabs, int Easels, int Boosts, int SplitViews, int Duplicates, int Other);

public sealed record ArcSpaceInfo(string Name, string Color, string? Icon);

/// <summary>One imported item, in the shape of the shared expected-result files.</summary>
public sealed record ArcRow(string? Space, ItemKind Kind, string Title, string? CustomTitle, string? Url, IReadOnlyList<string> FolderPath)
{
    public bool Equals(ArcRow? other) =>
        other is not null && Space == other.Space && Kind == other.Kind && Title == other.Title &&
        CustomTitle == other.CustomTitle && Url == other.Url && FolderPath.SequenceEqual(other.FolderPath);

    public override int GetHashCode() => HashCode.Combine(Space, Kind, Title, Url);

    /// <summary>Every item of a document as rows: favorites first, then each Space depth first.</summary>
    public static IReadOnlyList<ArcRow> FromDocument(LifeboatDocument document) =>
        BackupMerger.InTreeOrder(document)
            .Select(item => new ArcRow(document.Space(item.SpaceId)?.Name, item.Kind, item.Title, item.CustomTitle, item.Url, document.FolderPath(item)))
            .ToArray();
}

/// <summary>What importing a sidebar file brings in, with every listed Space ticked or some left out.</summary>
public sealed class ArcImportResult
{
    public required ArcCounts Counts { get; init; }
    public required ArcSkipped Skipped { get; init; }
    public required IReadOnlyList<ArcSpaceInfo> Spaces { get; init; }
    public required IReadOnlyList<ArcRow> Items { get; init; }
    /// <summary>Favorites beyond the twelfth that had no ticked Space to become pinned tabs in. Zero unless every Space is unticked.</summary>
    public int FavoritesNotPlaced { get; init; }
}

/// <summary>A sidebar file that was read. Nothing has been imported yet.</summary>
public sealed class ArcSidebar
{
    internal sealed class Node
    {
        public required bool IsFolder;
        public required string Title;
        public string? CustomTitle;
        public string? Url;
        public List<Node> Children = [];
    }

    internal sealed class SpaceData
    {
        public required ArcSpaceInfo Info;
        public List<Node> Pinned = [];
    }

    internal List<SpaceData> SpaceList { get; } = [];
    internal List<Node> FavoriteList { get; } = [];
    internal ArcSkipped BaseSkipped { get; set; } = new(0, 0, 0, 0, 0, 0);

    /// <summary>Every Space in the file, in sidebar order, for the preview's tick list.</summary>
    public IReadOnlyList<ArcSpaceInfo> Spaces => SpaceList.Select(s => s.Info).ToArray();

    /// <summary>
    /// The import with the given Spaces left out (none by default). Favorites beyond the twelfth
    /// become pinned tabs at the end of the first Space that is being imported.
    /// </summary>
    public ArcImportResult Resolve(IReadOnlySet<string>? untickedSpaces = null)
    {
        var ticked = SpaceList.Where(s => untickedSpaces is null || !untickedSpaces.Contains(s.Info.Name)).ToList();
        var rows = new List<ArcRow>();
        var duplicates = 0;

        var favorites = FavoriteList.Take(SidebarRules.MaxFavorites).ToList();
        var extra = FavoriteList.Skip(SidebarRules.MaxFavorites).ToList();
        rows.AddRange(favorites.Select(f => new ArcRow(null, ItemKind.Favorite, f.Title, f.CustomTitle, f.Url, [])));

        var notPlaced = ticked.Count == 0 ? extra.Count : 0;
        for (var index = 0; index < ticked.Count; index++)
        {
            var space = ticked[index];
            var spaceRows = new List<ArcRow>();
            Flatten(space.Info.Name, space.Pinned, [], spaceRows);
            if (index == 0)
            {
                var pinned = spaceRows.Where(r => r.Kind == ItemKind.Pin).Select(r => Address.Normalize(r.Url)).ToHashSet(StringComparer.Ordinal);
                foreach (var favorite in extra)
                {
                    if (!pinned.Add(Address.Normalize(favorite.Url)))
                    {
                        duplicates++;
                        continue;
                    }
                    spaceRows.Add(new ArcRow(space.Info.Name, ItemKind.Pin, favorite.Title, favorite.CustomTitle, favorite.Url, []));
                }
            }
            rows.AddRange(spaceRows);
        }

        return new ArcImportResult
        {
            Spaces = ticked.Select(s => s.Info).ToArray(),
            Items = rows,
            Counts = new ArcCounts(
                ticked.Count,
                rows.Count(r => r.Kind == ItemKind.Folder),
                rows.Count(r => r.Kind == ItemKind.Pin),
                rows.Count(r => r.Kind == ItemKind.Favorite)),
            Skipped = BaseSkipped with { Duplicates = BaseSkipped.Duplicates + duplicates },
            FavoritesNotPlaced = notPlaced,
        };
    }

    private static void Flatten(string space, List<Node> nodes, IReadOnlyList<string> path, List<ArcRow> rows)
    {
        foreach (var node in nodes)
        {
            if (node.IsFolder)
            {
                rows.Add(new ArcRow(space, ItemKind.Folder, node.Title, null, null, path));
                Flatten(space, node.Children, [.. path, node.Title], rows);
            }
            else rows.Add(new ArcRow(space, ItemKind.Pin, node.Title, node.CustomTitle, node.Url, path));
        }
    }
}

/// <summary>Either a sidebar that was read, or the part that could not be.</summary>
public sealed class ArcParseOutcome
{
    private ArcParseOutcome() { }

    public bool IsOk => Sidebar is not null;
    public ArcSidebar? Sidebar { get; private init; }
    public ArcRefusalPart? RefusedPart { get; private init; }
    /// <summary>What to tell the user. It names the part that failed (F2 acceptance scenario 3).</summary>
    public string? Message { get; private init; }

    internal static ArcParseOutcome Ok(ArcSidebar sidebar) => new() { Sidebar = sidebar };

    internal static ArcParseOutcome Refused(ArcRefusalPart part) => new()
    {
        RefusedPart = part,
        Message = part switch
        {
            ArcRefusalPart.Json => "Arc's sidebar file could not be read: the file itself is damaged or cut off. Nothing was changed.",
            ArcRefusalPart.Sidebar => "This file has no Arc sidebar in it: the sidebar part is missing. Nothing was changed.",
            ArcRefusalPart.Spaces => "Arc's sidebar file could not be imported: its list of Spaces is missing or incomplete. Nothing was changed.",
            _ => "Arc's sidebar file could not be imported: some tabs or folders in its list of items belong to a folder that is no longer there. Nothing was changed.",
        },
    };
}

/// <summary>
/// Reads Arc's StorableSidebar.json (F2). The format and every rule applied here are fixed by
/// shared/fixtures/arc/FORMAT.md; anything that page does not recognise is refused, skipped and
/// counted, or ignored exactly as it says.
/// </summary>
public static class ArcImporter
{
    public const string DefaultSpaceId = "thebrowser.company.defaultPersonalSpaceID";

    public static readonly IReadOnlyList<string> FallbackPalette =
        ["#3B82F6", "#EF4444", "#F59E0B", "#10B981", "#8B5CF6", "#EC4899", "#14B8A6", "#64748B"];

    /// <param name="bytes">The file's bytes.</param>
    /// <param name="boostsFolder">Arc's Boosts folder, when one was found beside the file. Only counted, never read.</param>
    public static ArcParseOutcome Parse(ReadOnlySpan<byte> bytes, string? boostsFolder = null)
    {
        JsonDocument document;
        try
        {
            document = JsonDocument.Parse(LifeboatJson.WithoutBom(bytes).ToArray(), new JsonDocumentOptions { MaxDepth = 256 });
        }
        catch (JsonException)
        {
            return ArcParseOutcome.Refused(ArcRefusalPart.Json);
        }

        using (document)
        {
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object ||
                !root.TryGetProperty("sidebar", out var sidebarElement) || sidebarElement.ValueKind != JsonValueKind.Object ||
                !sidebarElement.TryGetProperty("containers", out var containers) || containers.ValueKind != JsonValueKind.Array)
                return ArcParseOutcome.Refused(ArcRefusalPart.Sidebar);

            JsonElement? main = null;
            var list = containers.EnumerateArray().ToList();
            for (var i = 0; i < list.Count; i++)
            {
                if (list[i].ValueKind != JsonValueKind.Object || !list[i].TryGetProperty("global", out _)) continue;
                if (i + 1 < list.Count) main = list[i + 1];
                break;
            }
            if (main is not { ValueKind: JsonValueKind.Object } mainSidebar ||
                !mainSidebar.TryGetProperty("spaces", out var spacesArray) || spacesArray.ValueKind != JsonValueKind.Array ||
                !mainSidebar.TryGetProperty("items", out var itemsArray) || itemsArray.ValueKind != JsonValueKind.Array)
                return ArcParseOutcome.Refused(ArcRefusalPart.Sidebar);

            return new Reader(mainSidebar, spacesArray, itemsArray, boostsFolder).Read();
        }
    }

    public static int CountBoosts(string? boostsFolder)
    {
        if (string.IsNullOrEmpty(boostsFolder) || !Directory.Exists(boostsFolder)) return 0;
        try
        {
            return Directory.EnumerateDirectories(boostsFolder).Count(folder =>
                File.Exists(Path.Combine(folder, "boost.config.json")) || File.Exists(Path.Combine(folder, "manifest.json")));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return 0;
        }
    }

    private enum Kind { Tab, Folder, LiveFolder, SplitView, Easel, Other }

    private sealed class Reader(JsonElement main, JsonElement spacesArray, JsonElement itemsArray, string? boostsFolder)
    {
        private readonly Dictionary<string, JsonElement> _items = new(StringComparer.Ordinal);
        private readonly List<(string Id, JsonElement Item)> _fileOrder = [];
        private readonly Dictionary<string, List<string>> _byParent = new(StringComparer.Ordinal);
        private readonly HashSet<string> _visited = new(StringComparer.Ordinal);
        private int _unpinned, _easels, _splitViews, _duplicates, _other;

        public ArcParseOutcome Read()
        {
            var spaces = spacesArray.EnumerateArray().Where(e => e.ValueKind == JsonValueKind.Object).ToList();
            if (spaces.Count == 0) return ArcParseOutcome.Refused(ArcRefusalPart.Spaces);

            var sectionIds = new HashSet<string>(StringComparer.Ordinal);
            var sections = new List<(string Pinned, string? Unpinned)>();
            foreach (var space in spaces)
            {
                string? pinned = null, unpinned = null;
                foreach (var key in (string[])["containerIDs", "newContainerIDs"])
                {
                    if (!space.TryGetProperty(key, out var array) || array.ValueKind != JsonValueKind.Array) continue;
                    var elements = array.EnumerateArray().ToList();
                    for (var i = 0; i + 1 < elements.Count; i++)
                    {
                        if (elements[i + 1].ValueKind != JsonValueKind.String) continue;
                        var id = elements[i + 1].GetString()!;
                        if (IsMarker(elements[i], "pinned"))
                        {
                            sectionIds.Add(id);
                            pinned ??= id;
                        }
                        else if (IsMarker(elements[i], "unpinned"))
                        {
                            sectionIds.Add(id);
                            unpinned ??= id;
                        }
                    }
                }
                if (pinned is null) return ArcParseOutcome.Refused(ArcRefusalPart.Spaces);
                sections.Add((pinned, unpinned));
            }

            var favoriteRoots = new List<string>();
            if (main.TryGetProperty("topAppsContainerIDs", out var topApps) && topApps.ValueKind == JsonValueKind.Array)
                foreach (var element in topApps.EnumerateArray())
                    if (element.ValueKind == JsonValueKind.String && !favoriteRoots.Contains(element.GetString()!))
                        favoriteRoots.Add(element.GetString()!);
            sectionIds.UnionWith(favoriteRoots);

            foreach (var element in itemsArray.EnumerateArray())
            {
                if (element.ValueKind != JsonValueKind.Object) continue;
                if (!element.TryGetProperty("id", out var idElement) || idElement.ValueKind != JsonValueKind.String) continue;
                var id = idElement.GetString()!;
                if (!_items.TryAdd(id, element)) continue;
                _fileOrder.Add((id, element));
            }
            foreach (var (id, item) in _fileOrder)
            {
                var parent = ParentOf(item);
                if (parent is null) continue;
                if (!_byParent.TryGetValue(parent, out var children)) _byParent[parent] = children = [];
                children.Add(id);
            }

            // A tab or folder whose parent is nowhere in the file would be lost without a word: refuse.
            foreach (var (_, item) in _fileOrder)
            {
                if (!item.TryGetProperty("data", out var data) || data.ValueKind != JsonValueKind.Object) continue;
                if (!data.TryGetProperty("tab", out _) && !data.TryGetProperty("list", out _)) continue;
                var parent = ParentOf(item);
                if (parent is not null && !_items.ContainsKey(parent) && !sectionIds.Contains(parent))
                    return ArcParseOutcome.Refused(ArcRefusalPart.Items);
            }

            var sidebar = new ArcSidebar();

            // Favorites: every profile's, in order, with repeats dropped.
            var candidates = new List<ArcSidebar.Node>();
            foreach (var root in favoriteRoots) WalkFavorites(root, candidates);
            var seen = new HashSet<string>(StringComparer.Ordinal);
            foreach (var favorite in candidates)
            {
                if (seen.Add(Address.Normalize(favorite.Url))) sidebar.FavoriteList.Add(favorite);
                else _duplicates++;
            }

            var names = new List<string>();
            for (var index = 0; index < spaces.Count; index++)
            {
                var space = spaces[index];
                var data = new ArcSidebar.SpaceData
                {
                    Info = new ArcSpaceInfo(NameOf(space, index, names), ColorOf(space, index), IconOf(space)),
                };
                names.Add(data.Info.Name);
                WalkPinned(sections[index].Pinned, 1, data.Pinned);
                var pinnedSeen = new HashSet<string>(StringComparer.Ordinal);
                DropRepeats(data.Pinned, pinnedSeen);
                if (sections[index].Unpinned is { } unpinned) WalkUnpinned(unpinned);
                sidebar.SpaceList.Add(data);
            }

            sidebar.BaseSkipped = new ArcSkipped(_unpinned, _easels, CountBoosts(boostsFolder), _splitViews, _duplicates, _other);
            return ArcParseOutcome.Ok(sidebar);
        }

        private void DropRepeats(List<ArcSidebar.Node> nodes, HashSet<string> seen)
        {
            for (var i = 0; i < nodes.Count; i++)
            {
                if (nodes[i].IsFolder) DropRepeats(nodes[i].Children, seen);
                else if (!seen.Add(Address.Normalize(nodes[i].Url)))
                {
                    nodes.RemoveAt(i--);
                    _duplicates++;
                }
            }
        }

        private static bool IsMarker(JsonElement element, string label) =>
            (element.ValueKind == JsonValueKind.String && element.GetString() == label) ||
            (element.ValueKind == JsonValueKind.Object && element.TryGetProperty(label, out _));

        private static string? ParentOf(JsonElement item) =>
            item.TryGetProperty("parentID", out var parent) && parent.ValueKind == JsonValueKind.String ? parent.GetString() : null;

        /// <summary>The children of a section or folder: <c>parentID</c> decides membership, <c>childrenIds</c> decides order.</summary>
        private List<string> Children(string parentId)
        {
            var result = new List<string>();
            var listed = new HashSet<string>(StringComparer.Ordinal);
            if (_items.TryGetValue(parentId, out var parent) &&
                parent.TryGetProperty("childrenIds", out var childrenIds) && childrenIds.ValueKind == JsonValueKind.Array)
            {
                foreach (var element in childrenIds.EnumerateArray())
                {
                    if (element.ValueKind != JsonValueKind.String) continue;
                    var id = element.GetString()!;
                    if (!_items.TryGetValue(id, out var child)) continue;
                    var childParent = ParentOf(child);
                    if (childParent is not null && childParent != parentId) continue;
                    if (listed.Add(id)) result.Add(id);
                }
            }
            if (_byParent.TryGetValue(parentId, out var others))
                foreach (var id in others)
                    if (listed.Add(id)) result.Add(id);
            return result;
        }

        private Kind KindOf(JsonElement item)
        {
            if (!item.TryGetProperty("data", out var data) || data.ValueKind != JsonValueKind.Object) return Kind.Other;
            if (data.TryGetProperty("tab", out _)) return Kind.Tab;
            if (data.TryGetProperty("list", out var list))
                return list.ValueKind == JsonValueKind.Object && list.TryGetProperty("automaticLiveFolderData", out _) ? Kind.LiveFolder : Kind.Folder;
            if (data.TryGetProperty("splitView", out _)) return Kind.SplitView;
            if (data.TryGetProperty("easel", out _)) return Kind.Easel;
            return Kind.Other;
        }

        /// <summary>Counts the kinds that are skipped wherever they are. True when the kind was one of them.</summary>
        private bool CountSkippedKind(Kind kind)
        {
            switch (kind)
            {
                case Kind.SplitView: _splitViews++; return true;
                case Kind.Easel: _easels++; return true;
                case Kind.LiveFolder or Kind.Other: _other++; return true;
                default: return false;
            }
        }

        private ArcSidebar.Node? TabNode(JsonElement item)
        {
            var tab = item.GetProperty("data").GetProperty("tab");
            var url = tab.ValueKind == JsonValueKind.Object ? Text(tab, "savedURL") : "";
            if (!url.StartsWith("http://", StringComparison.OrdinalIgnoreCase) && !url.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
                return null;
            var title = Text(tab, "savedTitle");
            if (title.Length == 0) title = url;
            var custom = Text(item, "title");
            return new ArcSidebar.Node { IsFolder = false, Title = title, Url = url, CustomTitle = custom.Length > 0 && custom != title ? custom : null };
        }

        private void WalkPinned(string parentId, int level, List<ArcSidebar.Node> into)
        {
            foreach (var id in Children(parentId))
            {
                if (!_visited.Add(id)) continue;
                var item = _items[id];
                var kind = KindOf(item);
                if (CountSkippedKind(kind)) continue;
                if (kind == Kind.Tab)
                {
                    if (TabNode(item) is { } node) into.Add(node);
                    else _other++;
                    continue;
                }
                if (level > SidebarRules.MaxFolderDepth)
                {
                    // Too deep to be a folder: its contents take its place.
                    WalkPinned(id, level + 1, into);
                    continue;
                }
                var name = Text(item, "title");
                var folder = new ArcSidebar.Node { IsFolder = true, Title = name.Length > 0 ? name : "Untitled Folder" };
                into.Add(folder);
                WalkPinned(id, level + 1, folder.Children);
            }
        }

        private void WalkUnpinned(string parentId)
        {
            foreach (var id in Children(parentId))
            {
                if (!_visited.Add(id)) continue;
                var item = _items[id];
                var kind = KindOf(item);
                if (CountSkippedKind(kind)) continue;
                if (kind == Kind.Tab) _unpinned++;
                else WalkUnpinned(id);
            }
        }

        private void WalkFavorites(string parentId, List<ArcSidebar.Node> into)
        {
            foreach (var id in Children(parentId))
            {
                if (!_visited.Add(id)) continue;
                var item = _items[id];
                var kind = KindOf(item);
                if (CountSkippedKind(kind)) continue;
                if (kind == Kind.Tab)
                {
                    if (TabNode(item) is { } node) into.Add(node);
                    else _other++;
                }
                else WalkFavorites(id, into);
            }
        }

        private static string Text(JsonElement owner, string property) =>
            owner.ValueKind == JsonValueKind.Object && owner.TryGetProperty(property, out var value) && value.ValueKind == JsonValueKind.String
                ? value.GetString()!.Trim()
                : "";

        private static string NameOf(JsonElement space, int index, List<string> taken)
        {
            var name = Text(space, "title");
            if (name.Length == 0)
                name = Text(space, "id") == DefaultSpaceId ? "Personal" : $"Space {(index + 1).ToString(CultureInfo.InvariantCulture)}";
            if (!taken.Contains(name, StringComparer.OrdinalIgnoreCase)) return name;
            for (var n = 2; ; n++)
            {
                var candidate = $"{name} {n.ToString(CultureInfo.InvariantCulture)}";
                if (!taken.Contains(candidate, StringComparer.OrdinalIgnoreCase)) return candidate;
            }
        }

        private static JsonElement? Path(JsonElement start, params string[] keys)
        {
            var current = start;
            foreach (var key in keys)
            {
                if (current.ValueKind != JsonValueKind.Object || !current.TryGetProperty(key, out var next)) return null;
                current = next;
            }
            return current;
        }

        private static string? ColorFrom(JsonElement? candidate)
        {
            if (candidate is not { ValueKind: JsonValueKind.Object } color) return null;
            Span<int> bytes = stackalloc int[3];
            string[] channels = ["red", "green", "blue"];
            for (var i = 0; i < 3; i++)
            {
                if (!color.TryGetProperty(channels[i], out var component) || component.ValueKind != JsonValueKind.Number) return null;
                var clamped = Math.Min(1.0, Math.Max(0.0, component.GetDouble()));
                bytes[i] = (int)Math.Floor(clamped * 255 + 0.5);
            }
            return $"#{bytes[0]:X2}{bytes[1]:X2}{bytes[2]:X2}";
        }

        private static string ColorOf(JsonElement space, int index)
        {
            var theme = Path(space, "customInfo", "windowTheme");
            if (theme is { } t)
            {
                if (ColorFrom(Path(t, "primaryColorPalette", "midTone")) is { } midTone) return midTone;
                var style = Path(t, "background", "single", "_0", "style", "color", "_0");
                if (style is { } s)
                {
                    if (ColorFrom(Path(s, "blendedSingleColor", "_0", "color")) is { } single) return single;
                    if (Path(s, "blendedGradient", "_0", "baseColors") is { ValueKind: JsonValueKind.Array } baseColors)
                        foreach (var element in baseColors.EnumerateArray())
                            if (ColorFrom(element) is { } gradient) return gradient;
                }
            }
            return FallbackPalette[index % FallbackPalette.Count];
        }

        private static string? IconOf(JsonElement space)
        {
            if (Path(space, "customInfo", "iconType") is not { ValueKind: JsonValueKind.Object } icon) return null;
            if (icon.TryGetProperty("emoji_v2", out var v2) && v2.ValueKind == JsonValueKind.String && v2.GetString()!.Length > 0)
                return v2.GetString();
            if (icon.TryGetProperty("emoji", out var emoji) && emoji.ValueKind == JsonValueKind.Number && emoji.TryGetInt32(out var codePoint) &&
                codePoint is >= 0 and <= 0x10FFFF and not (>= 0xD800 and <= 0xDFFF))
                return char.ConvertFromUtf32(codePoint);
            if (icon.TryGetProperty("icon", out var name) && name.ValueKind == JsonValueKind.String && name.GetString()!.Length > 0)
                return "symbol:" + name.GetString();
            return null;
        }
    }
}

/// <summary>The home browser the user chose for an imported Space (F2 requirement 4).</summary>
public sealed record SpaceHome(string Browser, string? Profile = null, string? ProfileName = null);

public sealed class ArcImportOptions
{
    /// <summary>Names of the Spaces the user unticked in the preview.</summary>
    public IReadOnlySet<string>? UntickedSpaces { get; init; }
    /// <summary>The home browser chosen per Space name. A Space not listed gets <see cref="DefaultHome"/>.</summary>
    public IReadOnlyDictionary<string, SpaceHome>? Homes { get; init; }
    /// <summary>The first connected browser.</summary>
    public required SpaceHome DefaultHome { get; init; }
}

/// <summary>What an import would add to this device. Nothing has been changed yet.</summary>
public sealed class ArcImportPlan
{
    /// <summary>The file's contents with the chosen Spaces, as the preview shows them.</summary>
    public required ArcImportResult Preview { get; init; }
    /// <summary>The device's document as it will be.</summary>
    public required LifeboatDocument Document { get; init; }
    /// <summary>What this import adds. Everything that was already there is left as it is.</summary>
    public required ArcCounts Added { get; init; }
    public required IReadOnlyList<ArcRow> AddedRows { get; init; }
    /// <summary>Ids of the Spaces and items this import creates, for Undo.</summary>
    public required IReadOnlyList<string> AddedIds { get; init; }
}

public static class ArcImportPlanner
{
    /// <summary>
    /// Work out what importing adds to a device. Importing twice creates no duplicates: a Space
    /// matches by name, a pinned tab by Space and address, a folder by Space, parent and name, and a
    /// favorite by address (F2 requirement 6). Import opens no tabs.
    /// </summary>
    public static ArcImportPlan Plan(LifeboatDocument device, ArcSidebar sidebar, ArcImportOptions options, DateTimeOffset now)
    {
        var preview = sidebar.Resolve(options.UntickedSpaces);
        var document = device.Clone();
        var stamp = LifeboatJson.Stamp(now);
        var addedRows = new List<ArcRow>();
        var addedIds = new List<string>();
        var spacesAdded = 0;

        var spaceIds = new Dictionary<string, string>(StringComparer.Ordinal);
        var matchedSpaces = new HashSet<string>(StringComparer.Ordinal);
        foreach (var info in preview.Spaces)
        {
            var existing = document.SpacesInOrder().FirstOrDefault(s =>
                !matchedSpaces.Contains(s.Id) && string.Equals(s.Name.Trim(), info.Name.Trim(), StringComparison.OrdinalIgnoreCase));
            if (existing is null)
            {
                var home = options.Homes is not null && options.Homes.TryGetValue(info.Name, out var chosen) ? chosen : options.DefaultHome;
                var isSafari = new Drivers.BrowserId(home.Browser).IsSafari;
                existing = new Space
                {
                    Id = LifeboatJson.NewId(),
                    Name = info.Name,
                    Color = info.Color,
                    Icon = info.Icon,
                    HomeBrowser = home.Browser,
                    Profile = isSafari ? null : home.Profile,
                    ProfileName = isSafari ? null : home.ProfileName,
                    ArchivePeriod = ArchivePeriod.Hours12,
                    Order = BackupMerger.NextOrder(document.Spaces.Select(s => s.Order)),
                    UpdatedAt = stamp,
                };
                document.Spaces.Add(existing);
                document.Tombstones?.RemoveAll(t => t.Id == existing.Id);
                addedIds.Add(existing.Id);
                spacesAdded++;
            }
            matchedSpaces.Add(existing.Id);
            spaceIds[info.Name] = existing.Id;
        }

        Item Add(ItemKind kind, string? spaceId, string? parentId, ArcRow row, ArcRow reported)
        {
            var item = new Item
            {
                Id = LifeboatJson.NewId(),
                Kind = kind,
                SpaceId = spaceId,
                ParentId = parentId,
                Title = row.Title,
                CustomTitle = kind == ItemKind.Folder ? null : row.CustomTitle,
                Url = kind == ItemKind.Folder ? null : row.Url,
                Collapsed = kind == ItemKind.Folder ? false : null,
                Order = kind == ItemKind.Favorite
                    ? BackupMerger.NextOrder(document.Favorites().Select(i => i.Order))
                    : BackupMerger.NextOrder(document.Children(spaceId!, parentId).Select(i => i.Order)),
                UpdatedAt = stamp,
            };
            document.Items.Add(item);
            addedIds.Add(item.Id);
            addedRows.Add(reported);
            return item;
        }

        // Favorites. One that does not fit the grid of twelve waits to become a pinned tab.
        var waiting = new List<ArcRow>();
        foreach (var row in preview.Items.Where(r => r.Kind == ItemKind.Favorite))
        {
            if (document.Favorites().Any(f => Address.Same(f.Url, row.Url))) continue;
            if (document.Favorites().Count() < SidebarRules.MaxFavorites) Add(ItemKind.Favorite, null, null, row, row);
            else waiting.Add(row);
        }

        // Each Space's pinned zone, top to bottom.
        var folderIds = new Dictionary<string, string>(StringComparer.Ordinal);
        var matchedFolders = new HashSet<string>(StringComparer.Ordinal);
        static string Key(string space, IEnumerable<string> path) => space + "\u0000" + string.Join("\u0000", path);
        foreach (var row in preview.Items.Where(r => r.Kind != ItemKind.Favorite))
        {
            var spaceId = spaceIds[row.Space!];
            var parentId = row.FolderPath.Count == 0 ? null : folderIds[Key(row.Space!, row.FolderPath)];
            if (row.Kind == ItemKind.Folder)
            {
                var folder = document.Children(spaceId, parentId).FirstOrDefault(i =>
                    i.Kind == ItemKind.Folder && !matchedFolders.Contains(i.Id) &&
                    string.Equals(i.Title, row.Title, StringComparison.OrdinalIgnoreCase));
                folder ??= Add(ItemKind.Folder, spaceId, parentId, row, row);
                matchedFolders.Add(folder.Id);
                folderIds[Key(row.Space!, [.. row.FolderPath, row.Title])] = folder.Id;
                continue;
            }
            if (document.Items.Any(i => i.Kind == ItemKind.Pin && i.SpaceId == spaceId && Address.Same(i.Url, row.Url))) continue;
            Add(ItemKind.Pin, spaceId, parentId, row, row);
        }

        // Favorites that did not fit, at the end of the first imported Space unless already pinned there.
        if (preview.Spaces.Count > 0)
        {
            var first = preview.Spaces[0].Name;
            var spaceId = spaceIds[first];
            foreach (var row in waiting)
            {
                if (document.Items.Any(i => i.Kind == ItemKind.Pin && i.SpaceId == spaceId && Address.Same(i.Url, row.Url))) continue;
                Add(ItemKind.Pin, spaceId, null, row, row with { Space = first, Kind = ItemKind.Pin });
            }
        }

        return new ArcImportPlan
        {
            Preview = preview,
            Document = document,
            AddedRows = addedRows,
            AddedIds = addedIds,
            Added = new ArcCounts(
                spacesAdded,
                addedRows.Count(r => r.Kind == ItemKind.Folder),
                addedRows.Count(r => r.Kind == ItemKind.Pin),
                addedRows.Count(r => r.Kind == ItemKind.Favorite)),
        };
    }
}

/// <summary>Finds Arc's sidebar file on this PC without the user searching for it (F2 requirement 1).</summary>
/// <param name="localAppData">
/// The folder to search under. Null means %LOCALAPPDATA%. Arc for Windows is a packaged app, and its
/// file is commonly reported at
/// <c>%LOCALAPPDATA%\Packages\TheBrowserCompany.Arc*\LocalCache\Local\Arc\StorableSidebar.json</c>.
/// That location comes from public third-party readers; it has not been verified against a real
/// installation. The user can always choose a file instead.
/// </param>
public sealed class ArcSidebarLocator(string? localAppData = null)
{
    public const string FileName = "StorableSidebar.json";

    private readonly string _root = localAppData ?? Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);

    /// <param name="SidebarPath">The sidebar file.</param>
    /// <param name="BoostsFolder">A folder named "boosts" beside it, if there is one. Its location is unconfirmed too.</param>
    public sealed record Found(string SidebarPath, string? BoostsFolder);

    /// <summary>Every sidebar file found, most recently written first. Empty when Arc was never installed or the folder cannot be read.</summary>
    public IReadOnlyList<Found> Find()
    {
        try
        {
            var packages = Path.Combine(_root, "Packages");
            if (!Directory.Exists(packages)) return [];
            return Directory.EnumerateDirectories(packages, "TheBrowserCompany.Arc*")
                .Select(package => Path.Combine(package, "LocalCache", "Local", "Arc"))
                .Select(folder => (Folder: folder, File: Path.Combine(folder, FileName)))
                .Where(candidate => File.Exists(candidate.File))
                .OrderByDescending(candidate => File.GetLastWriteTimeUtc(candidate.File))
                .ThenBy(candidate => candidate.File, StringComparer.OrdinalIgnoreCase)
                .Select(candidate => new Found(candidate.File, BoostsBeside(candidate.Folder)))
                .ToArray();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return [];
        }
    }

    public static string? BoostsBeside(string folder) =>
        Directory.Exists(folder)
            ? Directory.EnumerateDirectories(folder).FirstOrDefault(d => string.Equals(Path.GetFileName(d), "boosts", StringComparison.OrdinalIgnoreCase))
            : null;
}

/// <summary>F2 requirement 7: if Arc is running, the user is asked to quit it first, because Arc may be writing the file.</summary>
public static class ArcRunningCheck
{
    public const string ProcessName = "Arc";
    public const string Message = "Arc is running. Quit Arc before importing, because Arc may be writing its sidebar file.";

    /// <param name="isProcessRunning">Says whether a process of this name runs. Null asks the system.</param>
    public static bool IsArcRunning(Func<string, bool>? isProcessRunning = null) => (isProcessRunning ?? SystemCheck)(ProcessName);

    private static bool SystemCheck(string name)
    {
        var processes = System.Diagnostics.Process.GetProcessesByName(name);
        try
        {
            return processes.Length > 0;
        }
        finally
        {
            foreach (var process in processes) process.Dispose();
        }
    }
}
