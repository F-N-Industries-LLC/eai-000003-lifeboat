using System.Globalization;
using System.Text;
using System.Text.Json;
using Lifeboat.Core.Model;
using Lifeboat.Core.Sidebar;

namespace Lifeboat.Core.Import;

/// <summary>The part of a search-spaces file that could not be read. A refused import changes nothing.</summary>
public enum SearchRefusalPart { Size, Json, Format, Version, Spaces }

/// <summary>What the summary names as not imported from a search-spaces file.</summary>
public sealed record SearchSkipped(int OpenTabs, int Duplicates, int Other);

/// <summary>A Space of the file, for the preview.</summary>
/// <param name="SearchProfile">The profile of the Search browser the Space was on.</param>
public sealed record SearchSpaceInfo(string Name, string Color, string? Icon, string SearchProfile);

/// <summary>What importing a search-spaces file brings in, with every Space ticked or some left out.</summary>
public sealed class SearchImportResult
{
    public required ImportCounts Counts { get; init; }
    public required SearchSkipped Skipped { get; init; }
    public required IReadOnlyList<SearchSpaceInfo> Spaces { get; init; }
    public required IReadOnlyList<ImportRow> Items { get; init; }
    /// <summary>Favorites beyond the twelfth that had no ticked Space to become pinned tabs in.</summary>
    public int FavoritesNotPlaced { get; init; }
    public required SidebarImport Import { get; init; }
}

/// <summary>What a search-spaces import would add to this device. Nothing has been changed yet.</summary>
public sealed class SearchImportPlan : SidebarImportPlan
{
    public required SearchImportResult Preview { get; init; }
}

/// <summary>A search-spaces file that was read, or the part that could not be. Nothing has been imported yet.</summary>
public sealed class SearchSpacesFile
{
    internal sealed class SpaceData
    {
        public required SearchSpaceInfo Info;
        public required int Profile;
        public List<ImportNode> Zone = [];
    }

    private SearchSpacesFile() { }

    public bool IsOk => RefusedPart is null;
    public SearchRefusalPart? RefusedPart { get; private init; }
    /// <summary>What to tell the user. It names the part that failed.</summary>
    public string? Message { get; private init; }

    internal List<SpaceData> SpaceList { get; private init; } = [];
    /// <summary>Every profile's "every Space" pins, profile by profile, repeats included.</summary>
    internal List<ImportNode> FavoriteList { get; private init; } = [];
    internal SearchSkipped BaseSkipped { get; private init; } = new(0, 0, 0);

    /// <summary>Every Space in the file, in file order, for the preview's tick list.</summary>
    public IReadOnlyList<SearchSpaceInfo> Spaces => SpaceList.Select(s => s.Info).ToArray();

    internal static SearchSpacesFile Ok(List<SpaceData> spaces, List<ImportNode> favorites, SearchSkipped skipped) =>
        new() { SpaceList = spaces, FavoriteList = favorites, BaseSkipped = skipped };

    internal static SearchSpacesFile Refused(SearchRefusalPart part) => new()
    {
        RefusedPart = part,
        Message = part switch
        {
            SearchRefusalPart.Size => "This file is too large to be a Spaces export: it is over 64 MB. Nothing was changed.",
            SearchRefusalPart.Json => "The Spaces export could not be read: the file itself is damaged or cut off. Nothing was changed.",
            SearchRefusalPart.Version => "This Spaces export was written by a newer version of Search than Lifeboat can read: its version is too new. Nothing was changed.",
            SearchRefusalPart.Spaces => "The Spaces export could not be imported: its list of Spaces is empty. Nothing was changed.",
            _ => "This is not a Spaces export from Search: its format is not “search-spaces”. Nothing was changed.",
        },
    };

    /// <summary>
    /// The import with the given Spaces left out (none by default). The first twelve "every Space"
    /// pins become favorites; each extra becomes a pinned tab at the end of the first imported Space
    /// of its own profile, or of the first imported Space.
    /// </summary>
    public SearchImportResult Resolve(IReadOnlySet<string>? untickedSpaces = null)
    {
        if (!IsOk) throw new InvalidOperationException("A refused file has nothing to import.");
        var ticked = SpaceList.Where(s => untickedSpaces is null || !untickedSpaces.Contains(s.Info.Name)).ToList();
        var duplicates = 0;
        var notPlaced = 0;
        var import = new SidebarImport();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var extras = new Dictionary<int, List<ImportNode>>();
        foreach (var favorite in FavoriteList)
        {
            if (!seen.Add(Address.Normalize(favorite.Url)))
            {
                duplicates++;
                continue;
            }
            if (import.Favorites.Count < SidebarRules.MaxFavorites)
            {
                import.Favorites.Add(favorite);
                continue;
            }
            var at = ticked.FindIndex(s => s.Profile.ToString(CultureInfo.InvariantCulture) == favorite.Profile);
            if (at < 0) at = ticked.Count > 0 ? 0 : -1;
            if (at < 0) notPlaced++;
            else if (extras.TryGetValue(at, out var list)) list.Add(favorite);
            else extras[at] = [favorite];
        }
        for (var position = 0; position < ticked.Count; position++)
        {
            var space = ticked[position];
            IReadOnlyList<ImportNode> zone = extras.TryGetValue(position, out var more) ? [.. space.Zone, .. more] : space.Zone;
            import.Spaces.Add(new ImportSpace
            {
                Name = space.Info.Name, Color = space.Info.Color, Icon = space.Info.Icon,
                Profile = space.Profile.ToString(CultureInfo.InvariantCulture),
                Nodes = SidebarImport.Shape(zone, new HashSet<string>(StringComparer.Ordinal), ref duplicates),
            });
        }
        var rows = import.Rows();
        return new SearchImportResult
        {
            Spaces = ticked.Select(s => s.Info).ToArray(), Items = rows, Counts = ImportCounts.Of(ticked.Count, rows),
            Skipped = BaseSkipped with { Duplicates = BaseSkipped.Duplicates + duplicates }, FavoritesNotPlaced = notPlaced, Import = import,
        };
    }
}

/// <summary>
/// Reads the "search-spaces" JSON export of the Search browser (X2), exactly as
/// shared/fixtures/search-spaces/README.md fixes it. Its "every Space" pins become favorites, a
/// Space's listed pins and folders become its Pinned zone, and its open tabs are not imported.
/// </summary>
public static class SearchSpacesImporter
{
    public const string FormatName = "search-spaces";

    /// <summary>The export's own palette, by its colour index. Index 0 is "no colour".</summary>
    private static readonly Dictionary<int, string> Colours = new()
    {
        [1] = "#4285F5", [2] = "#33A873", [3] = "#F59E33", [4] = "#E65466", [5] = "#9E66E6",
    };

    /// <exception cref="IOException">The file could not be opened.</exception>
    public static SearchSpacesFile ReadFile(string path) =>
        ImportLimits.ReadFile(path) is { } bytes ? Parse(bytes) : SearchSpacesFile.Refused(SearchRefusalPart.Size);

    public static SearchSpacesFile Parse(ReadOnlyMemory<byte> raw)
    {
        if (raw.Length > ImportLimits.MaxBytes) return SearchSpacesFile.Refused(SearchRefusalPart.Size);
        if (raw.Span.StartsWith(Encoding.UTF8.Preamble)) raw = raw[Encoding.UTF8.Preamble.Length..];
        JsonDocument document;
        try
        {
            document = JsonDocument.Parse(raw, new JsonDocumentOptions { MaxDepth = 512 });
        }
        catch (JsonException)
        {
            return SearchSpacesFile.Refused(SearchRefusalPart.Json);
        }
        using (document) return Read(document.RootElement);
    }

    /// <summary>Work out what importing adds to a device. Matching is by name and address: the file has no stable ids.</summary>
    public static SearchImportPlan Plan(LifeboatDocument device, SearchSpacesFile file, SidebarImportOptions options, DateTimeOffset now, IReadOnlySet<string>? untickedSpaces = null)
    {
        var preview = file.Resolve(untickedSpaces);
        var plan = SidebarImportPlanner.Plan(device, preview.Import, options, now);
        return new SearchImportPlan
        {
            Preview = preview, Document = plan.Document, Added = plan.Added, AddedRows = plan.AddedRows, AddedRowsAsInFile = plan.AddedRowsAsInFile,
            AddedIds = plan.AddedIds, Adopted = plan.Adopted, AlreadyHere = plan.AlreadyHere, PinsAlreadyHere = plan.PinsAlreadyHere,
            FavoritesNotPlaced = plan.FavoritesNotPlaced + preview.FavoritesNotPlaced, IdProperty = null,
        };
    }

    private static SearchSpacesFile Read(JsonElement root)
    {
        if (root.ValueKind != JsonValueKind.Object || !root.TryGetProperty("format", out var format) ||
            format.ValueKind != JsonValueKind.String || format.GetString() != FormatName)
            return SearchSpacesFile.Refused(SearchRefusalPart.Format);
        // Checked before the rest of the shape, so a newer file is called newer, not damaged.
        if (root.TryGetProperty("version", out var version) && version.ValueKind == JsonValueKind.Number && version.GetDouble() > 1)
            return SearchSpacesFile.Refused(SearchRefusalPart.Version);
        if (!root.TryGetProperty("profiles", out var profilesElement) || profilesElement.ValueKind != JsonValueKind.Array)
            return SearchSpacesFile.Refused(SearchRefusalPart.Format);

        var profiles = Objects(profilesElement);
        var other = 0;
        var openTabs = 0;
        var found = new List<(int Profile, JsonElement Space)>();
        var profileNames = new List<string>();
        for (var n = 0; n < profiles.Count; n++)
        {
            var name = Text(profiles[n], "name");
            profileNames.Add(name.Length > 0 ? name : $"Profile {(n + 1).ToString(CultureInfo.InvariantCulture)}");
            foreach (var space in Objects(Property(profiles[n], "spaces"))) found.Add((n, space));
        }
        if (found.Count == 0) return SearchSpacesFile.Refused(SearchRefusalPart.Spaces);

        var favorites = new List<ImportNode>();
        for (var n = 0; n < profiles.Count; n++)
            foreach (var entry in Objects(Property(profiles[n], "everySpace")))
                if (Link(entry, ref other, n.ToString(CultureInfo.InvariantCulture)) is { } node) favorites.Add(node);

        var spaces = new List<SearchSpacesFile.SpaceData>();
        var taken = new HashSet<string>(StringComparer.Ordinal);
        for (var position = 0; position < found.Count; position++)
        {
            var (profile, space) = found[position];
            var wanted = Text(space, "name");
            if (wanted.Length == 0) wanted = $"Space {(position + 1).ToString(CultureInfo.InvariantCulture)}";
            var name = wanted;
            for (var k = 2; !taken.Add(name.ToLowerInvariant()); k++) name = $"{wanted} {k.ToString(CultureInfo.InvariantCulture)}";
            var icon = Text(space, "icon");
            spaces.Add(new SearchSpacesFile.SpaceData
            {
                Info = new SearchSpaceInfo(name, Colour(space, position), icon.Length > 0 ? "symbol:" + icon : null, profileNames[profile]),
                Profile = profile,
                Zone = PinnedZone(space, ref other),
            });
            openTabs += Objects(Property(space, "tabs")).Count;
        }
        return SearchSpacesFile.Ok(spaces, favorites, new SearchSkipped(openTabs, 0, other));
    }

    /// <summary>
    /// A Space's pinned zone as a tree, top to bottom: the squares first, then at each level the
    /// folders and after them the rows. No recursion: folders may nest to any depth, and a folder on
    /// a loop of parents sits at the top.
    /// </summary>
    private static List<ImportNode> PinnedZone(JsonElement space, ref int other)
    {
        var folders = new Dictionary<string, JsonElement>(StringComparer.Ordinal);
        var order = new List<string>();
        var live = new HashSet<string>(StringComparer.Ordinal);
        foreach (var folder in Objects(Property(space, "folders")))
        {
            if (Property(folder, "id") is not { ValueKind: JsonValueKind.String } idElement) continue;
            var id = idElement.GetString()!;
            if (id.Length == 0 || folders.ContainsKey(id) || live.Contains(id)) continue;
            if (Text(folder, "feed").Length > 0)
            {
                live.Add(id);
                other++;
                continue;
            }
            folders[id] = folder;
            order.Add(id);
        }

        string? RawParent(string id) =>
            Property(folders[id], "parent") is { ValueKind: JsonValueKind.String } p && folders.ContainsKey(p.GetString()!) ? p.GetString() : null;

        string? ParentOf(string id)
        {
            var parent = RawParent(id);
            if (parent is null) return null;
            var current = parent;
            for (var steps = 0; current is not null && steps <= folders.Count; steps++)
            {
                if (current == id) return null;
                current = RawParent(current);
            }
            return parent;
        }

        var top = new List<ImportNode>();
        var nodes = new Dictionary<string, ImportNode>(StringComparer.Ordinal);
        foreach (var id in order)
        {
            var name = Text(folders[id], "name");
            nodes[id] = new ImportNode { IsFolder = true, Title = name.Length > 0 ? name : "Untitled Folder" };
        }
        var squares = new List<ImportNode>();
        var topRows = new List<ImportNode>();
        var rows = new Dictionary<string, List<ImportNode>>(StringComparer.Ordinal);
        foreach (var pin in Objects(Property(space, "pins")))
        {
            if (Link(pin, ref other, null) is not { } node) continue;
            if (Property(pin, "listed") is not { ValueKind: JsonValueKind.True })
            {
                squares.Add(node);
                continue;
            }
            if (Property(pin, "folder") is { ValueKind: JsonValueKind.String } where && folders.ContainsKey(where.GetString()!))
            {
                if (!rows.TryGetValue(where.GetString()!, out var list)) rows[where.GetString()!] = list = [];
                list.Add(node);
            }
            else topRows.Add(node);
        }

        top.AddRange(squares);
        // Folders first, in list order, each under its parent; then every folder's own rows after its sub-folders.
        foreach (var id in order)
        {
            var parent = ParentOf(id);
            (parent is null ? top : nodes[parent].Children).Add(nodes[id]);
        }
        foreach (var id in order)
            if (rows.TryGetValue(id, out var inside)) nodes[id].Children.AddRange(inside);
        top.AddRange(topRows);
        return top;
    }

    /// <summary>A pin or favorite from {title, url}; null (and counted under other) when it is not a web address.</summary>
    private static ImportNode? Link(JsonElement entry, ref int other, string? profile)
    {
        var url = Text(entry, "url");
        if (url.Length == 0 || !ImportAddresses.IsImportable(url))
        {
            other++;
            return null;
        }
        url = ImportAddresses.StripCredentials(url);
        var title = Text(entry, "title");
        return new ImportNode { IsFolder = false, Title = title.Length > 0 ? title : url, Url = url, Profile = profile };
    }

    private static string Colour(JsonElement space, int position)
    {
        if (Property(space, "gradient") is { ValueKind: JsonValueKind.Object } gradient &&
            Property(gradient, "colours") is { ValueKind: JsonValueKind.Array } colours)
        {
            var readable = colours.EnumerateArray().Where(c => c.ValueKind == JsonValueKind.String && IsHex(c.GetString()!)).Select(c => c.GetString()!).ToList();
            if (readable.Count >= 2) return readable[0].ToUpperInvariant();
        }
        if (Property(space, "colour") is { ValueKind: JsonValueKind.Number } index && index.TryGetDouble(out var number) &&
            number == Math.Floor(number) && number is >= 1 and <= 5 && Colours.TryGetValue((int)number, out var colour))
            return colour;
        return Palette.Fallback[position % Palette.Fallback.Count];
    }

    private static bool IsHex(string text) => text.Length == 7 && text[0] == '#' && text.AsSpan(1).IndexOfAnyExcept("0123456789abcdefABCDEF") < 0;

    private static JsonElement? Property(JsonElement owner, string name) =>
        owner.ValueKind == JsonValueKind.Object && owner.TryGetProperty(name, out var value) ? value : null;

    private static List<JsonElement> Objects(JsonElement? list) =>
        list is { ValueKind: JsonValueKind.Array } array ? array.EnumerateArray().Where(e => e.ValueKind == JsonValueKind.Object).ToList() : [];

    private static string Text(JsonElement owner, string name) =>
        Property(owner, name) is { ValueKind: JsonValueKind.String } value ? value.GetString()!.Trim(' ', '\t', '\r', '\n') : "";
}
