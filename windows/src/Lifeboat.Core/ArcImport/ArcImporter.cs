using System.Globalization;
using System.Text.Json;
using Lifeboat.Core.Import;
using Lifeboat.Core.Model;
using Lifeboat.Core.Sidebar;

namespace Lifeboat.Core.ArcImport;

/// <summary>The part of an Arc sidebar file that could not be read. A refused import changes nothing.</summary>
public enum ArcRefusalPart { Size, Json, Sidebar, Spaces }

/// <summary>What the summary names as not imported (F2 requirement 8, X1 item 1).</summary>
public sealed record ArcSkipped(int UnpinnedTabs, int Easels, int Boosts, int SplitViews, int Duplicates, int Orphans, int Other);

/// <summary>A Space of the file, for the preview.</summary>
/// <param name="ArcProfile">The Arc profile the Space was on: "Default", or the profile's folder name.</param>
/// <param name="ArcId">Arc's own id of the Space, kept so that a later import finds the same Space again.</param>
/// <param name="Note">Null, or <see cref="NoPinnedSection"/> when the file does not say where the Space's pinned tabs are.</param>
public sealed record ArcSpaceInfo(string Name, string Color, string? Icon, string ArcProfile = ArcSpaceInfo.DefaultProfile, string? ArcId = null, string? Note = null)
{
    public const string DefaultProfile = "Default";
    public const string NoPinnedSection = "noPinnedSection";

    /// <summary>What the preview says beside a Space that is imported empty (X1 item 2), or null.</summary>
    public string? NoteText => Note == NoPinnedSection
        ? "Arc's file does not say where this Space's pinned tabs are, so it is imported empty."
        : null;
}

/// <summary>What importing a sidebar file brings in, with every listed Space ticked or some left out.</summary>
public sealed class ArcImportResult
{
    public required ImportCounts Counts { get; init; }
    public required ArcSkipped Skipped { get; init; }
    public required IReadOnlyList<ArcSpaceInfo> Spaces { get; init; }
    public required IReadOnlyList<ImportRow> Items { get; init; }
    /// <summary>Favorites beyond the twelfth that had no ticked Space to become pinned tabs in. Zero unless every Space is unticked.</summary>
    public int FavoritesNotPlaced { get; init; }
    /// <summary>The same content as trees, for the planner.</summary>
    public required SidebarImport Import { get; init; }
}

/// <summary>A sidebar file that was read. Nothing has been imported yet.</summary>
public sealed class ArcSidebar
{
    internal sealed class SpaceData
    {
        public required ArcSpaceInfo Info;
        /// <summary>The pinned section as Arc has it, folders nested as deep as the reader went.</summary>
        public List<ImportNode> Pinned = [];
    }

    internal List<SpaceData> SpaceList { get; } = [];
    /// <summary>Every profile's favorites, the default profile first, each address once.</summary>
    internal List<ImportNode> FavoriteList { get; } = [];
    internal ArcSkipped BaseSkipped { get; set; } = new(0, 0, 0, 0, 0, 0, 0);

    /// <summary>Every Space in the file, in sidebar order, for the preview's tick list.</summary>
    public IReadOnlyList<ArcSpaceInfo> Spaces => SpaceList.Select(s => s.Info).ToArray();

    /// <summary>
    /// The import with the given Spaces left out (none by default). The first twelve favorites stay
    /// favorites; each extra becomes a pinned tab at the end of the first imported Space of its own
    /// Arc profile, or of the first imported Space when its profile has none.
    /// </summary>
    public ArcImportResult Resolve(IReadOnlySet<string>? untickedSpaces = null)
    {
        var ticked = SpaceList.Where(s => untickedSpaces is null || !untickedSpaces.Contains(s.Info.Name)).ToList();
        var duplicates = 0;

        var import = new SidebarImport { IdProperty = SourceIds.Arc };
        import.Favorites.AddRange(FavoriteList.Take(SidebarRules.MaxFavorites));
        var seen = new List<HashSet<string>>(ticked.Count);
        foreach (var space in ticked)
        {
            var addresses = new HashSet<string>(StringComparer.Ordinal);
            import.Spaces.Add(new ImportSpace
            {
                Name = space.Info.Name, Color = space.Info.Color, Icon = space.Info.Icon, SourceId = space.Info.ArcId,
                Profile = space.Info.ArcProfile, Nodes = SidebarImport.Shape(space.Pinned, addresses, ref duplicates),
            });
            seen.Add(addresses);
        }

        var notPlaced = 0;
        foreach (var extra in FavoriteList.Skip(SidebarRules.MaxFavorites))
        {
            var at = ticked.FindIndex(s => s.Info.ArcProfile == extra.Profile);
            if (at < 0) at = ticked.Count > 0 ? 0 : -1;
            if (at < 0) notPlaced++;
            else if (seen[at].Add(Address.Normalize(extra.Url))) import.Spaces[at].Nodes.Add(extra);
            else duplicates++;
        }

        var rows = import.Rows();
        return new ArcImportResult
        {
            Spaces = ticked.Select(s => s.Info).ToArray(),
            Items = rows,
            Counts = ImportCounts.Of(ticked.Count, rows),
            Skipped = BaseSkipped with { Duplicates = BaseSkipped.Duplicates + duplicates },
            FavoritesNotPlaced = notPlaced,
            Import = import,
        };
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
            ArcRefusalPart.Size => "This file is too large to be Arc's sidebar: it is over 64 MB. Nothing was changed.",
            ArcRefusalPart.Json => "Arc's sidebar file could not be read: the file itself is damaged or cut off. Nothing was changed.",
            ArcRefusalPart.Sidebar => "This file has no Arc sidebar in it: the sidebar part is missing. Nothing was changed.",
            _ => "Arc's sidebar file could not be imported: its list of Spaces is empty. Nothing was changed.",
        },
    };
}

/// <summary>
/// Reads Arc's StorableSidebar.json (F2, X1). The format and every rule applied here are fixed by
/// shared/fixtures/arc/FORMAT.md. A real sidebar is never refused over one stray item: only a file
/// that is too large, is not JSON, holds no sidebar or holds no Space is refused; everything else
/// is imported, skipped and counted, or ignored exactly as that page says.
/// </summary>
public static class ArcImporter
{
    public const string DefaultSpaceId = "thebrowser.company.defaultPersonalSpaceID";

    public static IReadOnlyList<string> FallbackPalette => Palette.Fallback;

    /// <summary>Read a sidebar file from disk. The length is checked before the file is read, and the file is only ever opened for reading.</summary>
    /// <exception cref="IOException">The file could not be opened.</exception>
    public static ArcParseOutcome ReadFile(string path, string? boostsFolder = null)
    {
        var bytes = ImportLimits.ReadFile(path);
        return bytes is null ? ArcParseOutcome.Refused(ArcRefusalPart.Size) : Parse(bytes.AsMemory(), boostsFolder);
    }

    /// <param name="bytes">The file's bytes.</param>
    /// <param name="boostsFolder">Arc's Boosts folder, when one was found beside the file. Only counted, never read.</param>
    public static ArcParseOutcome Parse(ReadOnlySpan<byte> bytes, string? boostsFolder = null) =>
        bytes.Length > ImportLimits.MaxBytes ? ArcParseOutcome.Refused(ArcRefusalPart.Size) : Parse(bytes.ToArray().AsMemory(), boostsFolder);

    public static ArcParseOutcome Parse(ReadOnlyMemory<byte> bytes, string? boostsFolder = null)
    {
        if (bytes.Length > ImportLimits.MaxBytes) return ArcParseOutcome.Refused(ArcRefusalPart.Size);
        if (bytes.Span.StartsWith(System.Text.Encoding.UTF8.Preamble)) bytes = bytes[System.Text.Encoding.UTF8.Preamble.Length..];
        JsonDocument document;
        try
        {
            document = JsonDocument.Parse(bytes, new JsonDocumentOptions { MaxDepth = 1024 });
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

            // The main sidebar: the container object right after the first "global" marker; failing that, the one with the most Spaces.
            var list = containers.EnumerateArray().ToList();
            JsonElement? main = null;
            for (var i = 0; i < list.Count; i++)
            {
                if (list[i].ValueKind != JsonValueKind.Object || !list[i].TryGetProperty("global", out _)) continue;
                if (i + 1 < list.Count && IsContainer(list[i + 1])) main = list[i + 1];
                break;
            }
            if (main is null)
            {
                var most = -1;
                foreach (var candidate in list)
                {
                    if (!IsContainer(candidate)) continue;
                    var count = candidate.GetProperty("spaces").EnumerateArray().Count(e => e.ValueKind == JsonValueKind.Object);
                    if (count <= most) continue;
                    main = candidate;
                    most = count;
                }
            }
            if (main is not { } mainSidebar) return ArcParseOutcome.Refused(ArcRefusalPart.Sidebar);
            return new Reader(mainSidebar, mainSidebar.GetProperty("spaces"), mainSidebar.GetProperty("items"), boostsFolder).Read();
        }
    }

    private static bool IsContainer(JsonElement element) =>
        element.ValueKind == JsonValueKind.Object &&
        element.TryGetProperty("spaces", out var spaces) && spaces.ValueKind == JsonValueKind.Array &&
        element.TryGetProperty("items", out var items) && items.ValueKind == JsonValueKind.Array;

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

    /// <summary>"Default", or the folder name of a custom profile, written with or without the "_0" wrapper.</summary>
    internal static string ProfileName(JsonElement? value)
    {
        if (value is not { ValueKind: JsonValueKind.Object } profile ||
            !profile.TryGetProperty("custom", out var custom) || custom.ValueKind != JsonValueKind.Object)
            return ArcSpaceInfo.DefaultProfile;
        var inner = custom.TryGetProperty("_0", out var wrapped) && wrapped.ValueKind == JsonValueKind.Object ? wrapped : custom;
        return inner.TryGetProperty("directoryBasename", out var name) && name.ValueKind == JsonValueKind.String && name.GetString()!.Length > 0
            ? name.GetString()!
            : ArcSpaceInfo.DefaultProfile;
    }

    private enum Kind { Tab, Folder, LiveFolder, SplitView, Easel, Other }

    private enum Walk { Pinned, Favorites, Unpinned }

    private sealed class Reader(JsonElement main, JsonElement spacesArray, JsonElement itemsArray, string? boostsFolder)
    {
        private readonly Dictionary<string, JsonElement> _items = new(StringComparer.Ordinal);
        private readonly List<(string Id, JsonElement Item)> _fileOrder = [];
        private readonly Dictionary<string, List<string>> _byParent = new(StringComparer.Ordinal);
        private readonly HashSet<string> _visited = new(StringComparer.Ordinal);
        private int _unpinned, _easels, _splitViews, _duplicates, _orphans, _other;

        public ArcParseOutcome Read()
        {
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

            var spaces = spacesArray.EnumerateArray().Where(e => e.ValueKind == JsonValueKind.Object).ToList();
            if (spaces.Count == 0) return ArcParseOutcome.Refused(ArcRefusalPart.Spaces);

            // Sections: newContainerIDs first, containerIDs for what it lacks, label by label.
            var knownSections = new HashSet<string>(StringComparer.Ordinal);
            var sections = new List<(string? Pinned, string? Unpinned)>();
            foreach (var space in spaces)
            {
                string? pinned = null, unpinned = null;
                foreach (var key in (string[])["newContainerIDs", "containerIDs"])
                {
                    if (!space.TryGetProperty(key, out var array) || array.ValueKind != JsonValueKind.Array) continue;
                    var elements = array.EnumerateArray().ToList();
                    for (var i = 0; i + 1 < elements.Count; i++)
                    {
                        if (elements[i + 1].ValueKind != JsonValueKind.String) continue;
                        var id = elements[i + 1].GetString()!;
                        if (IsLabel(elements[i], "pinned"))
                        {
                            knownSections.Add(id);
                            pinned ??= id;
                        }
                        if (IsLabel(elements[i], "unpinned"))
                        {
                            knownSections.Add(id);
                            unpinned ??= id;
                        }
                    }
                }
                sections.Add((pinned, unpinned));
            }
            var profiles = spaces.Select(s => ProfileName(s.TryGetProperty("profile", out var p) ? p : null)).ToList();

            // Favorites roots, each on the profile written just before it.
            var favoriteRoots = new List<(string Id, string Profile)>();
            if (main.TryGetProperty("topAppsContainerIDs", out var topApps) && topApps.ValueKind == JsonValueKind.Array)
            {
                var elements = topApps.EnumerateArray().ToList();
                for (var i = 0; i < elements.Count; i++)
                {
                    if (elements[i].ValueKind != JsonValueKind.String) continue;
                    var id = elements[i].GetString()!;
                    if (favoriteRoots.Any(r => r.Id == id)) continue;
                    var profile = i > 0 && elements[i - 1].ValueKind == JsonValueKind.Object ? ProfileName(elements[i - 1]) : ArcSpaceInfo.DefaultProfile;
                    favoriteRoots.Add((id, profile));
                }
            }
            knownSections.UnionWith(favoriteRoots.Select(r => r.Id));
            var profileOrder = new List<string> { ArcSpaceInfo.DefaultProfile };
            foreach (var (_, profile) in favoriteRoots)
                if (!profileOrder.Contains(profile)) profileOrder.Add(profile);

            // A tab or folder whose parent is neither an item nor a section anyone names cannot be placed: counted, never a reason to refuse.
            foreach (var (_, item) in _fileOrder)
            {
                if (!item.TryGetProperty("data", out var data) || data.ValueKind != JsonValueKind.Object) continue;
                if (!data.TryGetProperty("tab", out _) && !data.TryGetProperty("list", out _)) continue;
                var parent = ParentOf(item);
                if (parent is not null && !_items.ContainsKey(parent) && !knownSections.Contains(parent)) _orphans++;
            }

            var sidebar = new ArcSidebar();

            // Favorites: profile by profile, the default profile first, each address once.
            var seen = new HashSet<string>(StringComparer.Ordinal);
            foreach (var profile in profileOrder)
            foreach (var (root, rootProfile) in favoriteRoots)
            {
                if (rootProfile != profile) continue;
                var found = new List<ImportNode>();
                WalkSection(root, Walk.Favorites, 1, found, profile);
                foreach (var favorite in found)
                {
                    if (seen.Add(Address.Normalize(favorite.Url))) sidebar.FavoriteList.Add(favorite);
                    else _duplicates++;
                }
            }

            var names = new List<string>();
            for (var index = 0; index < spaces.Count; index++)
            {
                var space = spaces[index];
                var (pinned, unpinned) = sections[index];
                var data = new ArcSidebar.SpaceData
                {
                    Info = new ArcSpaceInfo(
                        NameOf(space, index, names), ColorOf(space, index), IconOf(space), profiles[index],
                        space.TryGetProperty("id", out var spaceId) && spaceId.ValueKind == JsonValueKind.String ? spaceId.GetString() : null,
                        pinned is null ? ArcSpaceInfo.NoPinnedSection : null),
                };
                names.Add(data.Info.Name);
                if (pinned is not null) WalkSection(pinned, Walk.Pinned, 1, data.Pinned, null);
                if (unpinned is not null) WalkSection(unpinned, Walk.Unpinned, 1, [], null);
                sidebar.SpaceList.Add(data);
            }

            sidebar.BaseSkipped = new ArcSkipped(_unpinned, _easels, CountBoosts(boostsFolder), _splitViews, _duplicates, _orphans, _other);
            return ArcParseOutcome.Ok(sidebar);
        }

        private static bool IsLabel(JsonElement element, string label) =>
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

        private static Kind KindOf(JsonElement item)
        {
            if (!item.TryGetProperty("data", out var data) || data.ValueKind != JsonValueKind.Object) return Kind.Other;
            if (data.TryGetProperty("tab", out _)) return Kind.Tab;
            if (data.TryGetProperty("list", out var list))
                return list.ValueKind == JsonValueKind.Object && list.TryGetProperty("automaticLiveFolderData", out _) ? Kind.LiveFolder : Kind.Folder;
            if (data.TryGetProperty("splitView", out _)) return Kind.SplitView;
            if (data.TryGetProperty("easel", out _)) return Kind.Easel;
            return Kind.Other;
        }

        private static ImportNode? TabNode(string id, JsonElement item, string? profile)
        {
            var tab = item.GetProperty("data").GetProperty("tab");
            var url = tab.ValueKind == JsonValueKind.Object ? Text(tab, "savedURL") : "";
            if (url.Length == 0 || !ImportAddresses.IsImportable(url)) return null;
            url = ImportAddresses.StripCredentials(url);
            var title = Text(tab, "savedTitle");
            if (title.Length == 0) title = url;
            var custom = Text(item, "title");
            return new ImportNode
            {
                IsFolder = false, Title = title, Url = url, CustomTitle = custom.Length > 0 && custom != title ? custom : null,
                SourceId = id, Profile = profile,
            };
        }

        /// <summary>
        /// Walk a section. <paramref name="level"/> is the level of the parent's children: 1 for a
        /// section's own items. The recursion is bounded by <see cref="ImportLimits.MaxWalkLevel"/>
        /// and by each item being visited at most once.
        /// </summary>
        private void WalkSection(string parentId, Walk mode, int level, List<ImportNode> into, string? profile)
        {
            foreach (var id in Children(parentId))
            {
                if (!_visited.Add(id)) continue;
                var item = _items[id];
                switch (KindOf(item))
                {
                    case Kind.Tab:
                        if (mode == Walk.Unpinned) _unpinned++;
                        else if (TabNode(id, item, profile) is { } node) into.Add(node);
                        else _other++;
                        break;
                    case Kind.Folder:
                        if (level > ImportLimits.MaxWalkLevel)
                        {
                            // Too deep to follow: skipped whole, counted once.
                            _other++;
                            break;
                        }
                        if (mode == Walk.Pinned)
                        {
                            var name = Text(item, "title");
                            var folder = new ImportNode { IsFolder = true, Title = name.Length > 0 ? name : "Untitled Folder", SourceId = id };
                            into.Add(folder);
                            WalkSection(id, mode, level + 1, folder.Children, profile);
                        }
                        else WalkSection(id, mode, level + 1, into, profile);
                        break;
                    case Kind.SplitView:
                        _splitViews++;
                        break;
                    case Kind.Easel:
                        _easels++;
                        break;
                    default:
                        _other++;
                        break;
                }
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
                name = space.TryGetProperty("id", out var id) && id.ValueKind == JsonValueKind.String && id.GetString() == DefaultSpaceId
                    ? "Personal"
                    : $"Space {(index + 1).ToString(CultureInfo.InvariantCulture)}";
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
            return Palette.Fallback[index % Palette.Fallback.Count];
        }

        /// <summary>The emoji as Arc wrote it (variation selector included), the older code point, or "symbol:" and Arc's icon name. The emoji wins over a name.</summary>
        private static string? IconOf(JsonElement space)
        {
            if (Path(space, "customInfo", "iconType") is not { ValueKind: JsonValueKind.Object } icon) return null;
            if (icon.TryGetProperty("emoji_v2", out var v2) && v2.ValueKind == JsonValueKind.String && v2.GetString()!.Length > 0)
                return v2.GetString();
            if (icon.TryGetProperty("emoji", out var emoji) && emoji.ValueKind == JsonValueKind.Number && emoji.TryGetInt32(out var codePoint) &&
                codePoint is > 0 and <= 0x10FFFF and not (>= 0xD800 and <= 0xDFFF))
                return char.ConvertFromUtf32(codePoint);
            if (icon.TryGetProperty("icon", out var name) && name.ValueKind == JsonValueKind.String && name.GetString()!.Length > 0)
                return "symbol:" + name.GetString();
            return null;
        }
    }
}

/// <summary>Comparing icons: an emoji is the same with or without the variation selector U+FE0F (X1 item 8).</summary>
public static class Emoji
{
    public const char VariationSelector16 = '\uFE0F';

    /// <summary>The icon with every U+FE0F removed, for comparison only. What is stored keeps the selector.</summary>
    public static string? Comparable(string? icon) => icon?.Replace(VariationSelector16.ToString(), "", StringComparison.Ordinal);

    public static bool Same(string? a, string? b) => string.Equals(Comparable(a), Comparable(b), StringComparison.Ordinal);
}

public sealed class ArcImportOptions
{
    /// <summary>Names of the Spaces the user unticked in the preview.</summary>
    public IReadOnlySet<string>? UntickedSpaces { get; init; }
    /// <summary>The home browser chosen per Space name. A Space not listed gets <see cref="DefaultHome"/>.</summary>
    public IReadOnlyDictionary<string, SpaceHome>? Homes { get; init; }
    /// <summary>The first connected browser.</summary>
    public required SpaceHome DefaultHome { get; init; }
}

/// <summary>What an Arc import would add to this device. Nothing has been changed yet.</summary>
public sealed class ArcImportPlan : SidebarImportPlan
{
    /// <summary>The file's contents with the chosen Spaces, as the preview shows them.</summary>
    public required ArcImportResult Preview { get; init; }
}

public static class ArcImportPlanner
{
    /// <summary>
    /// Work out what importing adds to a device. Importing twice creates no duplicates, and a record
    /// that carries its Arc id is found again even after the user renamed, moved or re-addressed it
    /// (FORMAT.md, "Importing again"). Import opens no tabs.
    /// </summary>
    public static ArcImportPlan Plan(LifeboatDocument device, ArcSidebar sidebar, ArcImportOptions options, DateTimeOffset now)
    {
        var preview = sidebar.Resolve(options.UntickedSpaces);
        var plan = SidebarImportPlanner.Plan(device, preview.Import, new SidebarImportOptions { Homes = options.Homes, DefaultHome = options.DefaultHome }, now);
        return new ArcImportPlan
        {
            Preview = preview, Document = plan.Document, Added = plan.Added, AddedRows = plan.AddedRows, AddedIds = plan.AddedIds,
            Adopted = plan.Adopted, AlreadyHere = plan.AlreadyHere, AddedRowsAsInFile = plan.AddedRowsAsInFile, PinsAlreadyHere = plan.PinsAlreadyHere, FavoritesNotPlaced = plan.FavoritesNotPlaced + preview.FavoritesNotPlaced,
            IdProperty = plan.IdProperty,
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
    /// <summary>What goes with the Import Anyway choice (X1 item 10).</summary>
    public const string ImportAnywayNote = "You can also import anyway: Lifeboat only reads Arc's file and never changes it, but the copy it reads may be a few seconds old.";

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
