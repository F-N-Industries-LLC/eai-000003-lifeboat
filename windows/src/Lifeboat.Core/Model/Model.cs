using System.Text.Json;
using System.Text.Json.Serialization;

namespace Lifeboat.Core.Model;

// The data model, exactly as shared/schema/backup.schema.json describes it. Every record keeps the
// properties it does not know in Extra and writes them back, so a file from a newer build of any
// product survives a round trip (schema: "Unknown properties MUST be preserved").

public enum ItemKind { Favorite, Pin, Folder, SplitPair }

public enum ArchivePeriod
{
    [JsonStringEnumMemberName("12h")] Hours12,
    [JsonStringEnumMemberName("24h")] Hours24,
    [JsonStringEnumMemberName("7d")] Days7,
    [JsonStringEnumMemberName("30d")] Days30,
    [JsonStringEnumMemberName("never")] Never,
}

public enum MatchType { Contains, StartsWith, HostIs, HostEndsWith, Regex }

public enum DestinationKind { Space, Browser, Profile, MiniWindow }

public enum FallbackKind { MiniWindow, ActiveSpace }

public enum ArchiveReason { Auto, Manual, Clear, SpaceDeleted, MiniWindow }

public static class ArchivePeriods
{
    /// <summary>The period's length, or null for <see cref="ArchivePeriod.Never"/>.</summary>
    public static TimeSpan? Duration(this ArchivePeriod period) => period switch
    {
        ArchivePeriod.Hours12 => TimeSpan.FromSeconds(43_200),
        ArchivePeriod.Hours24 => TimeSpan.FromSeconds(86_400),
        ArchivePeriod.Days7 => TimeSpan.FromSeconds(604_800),
        ArchivePeriod.Days30 => TimeSpan.FromSeconds(2_592_000),
        _ => null,
    };
}

public sealed class LifeboatDocument
{
    public const string FormatName = "lifeboat-backup";
    public const int CurrentVersion = 1;

    [JsonPropertyName("format")] public string Format { get; set; } = FormatName;
    [JsonPropertyName("version")] public int Version { get; set; } = CurrentVersion;
    [JsonPropertyName("exportedAt")] public DateTimeOffset ExportedAt { get; set; }

    [JsonPropertyName("app"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public AppInfo? App { get; set; }

    [JsonPropertyName("spaces")] public List<Space> Spaces { get; set; } = [];
    [JsonPropertyName("items")] public List<Item> Items { get; set; } = [];
    [JsonPropertyName("rules")] public List<Rule> Rules { get; set; } = [];
    [JsonPropertyName("routingFallback")] public RoutingFallback RoutingFallback { get; set; } = new();

    [JsonPropertyName("boosts"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public List<Boost>? Boosts { get; set; }

    [JsonPropertyName("settings")] public Settings Settings { get; set; } = new();

    /// <summary>Present only when the user asked for the archive to be included.</summary>
    [JsonPropertyName("archive"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public List<ArchiveEntry>? Archive { get; set; }

    [JsonPropertyName("tombstones"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public List<Tombstone>? Tombstones { get; set; }

    [JsonExtensionData] public Dictionary<string, JsonElement>? Extra { get; set; }

    // ---- Lookups. None of these is serialised. ----

    public Space? Space(string? id) => id is null ? null : Spaces.FirstOrDefault(s => s.Id == id);
    public Item? Item(string? id) => id is null ? null : Items.FirstOrDefault(i => i.Id == id);
    public Rule? Rule(string? id) => id is null ? null : Rules.FirstOrDefault(r => r.Id == id);
    public Boost? Boost(string? id) => id is null ? null : Boosts?.FirstOrDefault(b => b.Id == id);

    public IEnumerable<Space> SpacesInOrder() => Spaces.OrderBy(s => s.Order);
    public IEnumerable<Rule> RulesInOrder() => Rules.OrderBy(r => r.Order);

    /// <summary>The favorites, in display order.</summary>
    public IEnumerable<Item> Favorites() => Items.Where(i => i.Kind == ItemKind.Favorite).OrderBy(i => i.Order);

    /// <summary>The children of a folder, or the top level of a Space's pinned zone when <paramref name="parentId"/> is null.</summary>
    public IEnumerable<Item> Children(string spaceId, string? parentId) =>
        Items.Where(i => i.Kind != ItemKind.Favorite && i.SpaceId == spaceId && i.ParentId == parentId).OrderBy(i => i.Order);

    /// <summary>1 for a top-level item, 2 inside one folder, and so on.</summary>
    public int Level(Item item)
    {
        var level = 1;
        var guard = Items.Count + 1;
        for (var parent = Item(item.ParentId); parent is not null && guard-- > 0; parent = Item(parent.ParentId)) level++;
        return level;
    }

    /// <summary>The titles of the folders an item is inside, outermost first.</summary>
    public List<string> FolderPath(Item item)
    {
        var path = new List<string>();
        var guard = Items.Count + 1;
        for (var parent = Item(item.ParentId); parent is not null && guard-- > 0; parent = Item(parent.ParentId))
            path.Insert(0, parent.Title);
        return path;
    }

    /// <summary>An item and everything inside it, depth first.</summary>
    public IEnumerable<Item> Subtree(Item root)
    {
        yield return root;
        if (root.Kind != ItemKind.Folder || root.SpaceId is null) yield break;
        foreach (var child in Children(root.SpaceId, root.Id).ToList())
        foreach (var item in Subtree(child))
            yield return item;
    }

    public LifeboatDocument Clone() => LifeboatJson.Clone(this);

    /// <summary>An empty document, as a new installation starts with.</summary>
    public static LifeboatDocument Empty(DateTimeOffset now) => new()
    {
        ExportedAt = now,
        App = new AppInfo { Product = AppInfo.Windows, Version = AppInfo.CurrentVersion },
        Boosts = [],
        Tombstones = [],
    };
}

public sealed class AppInfo
{
    public const string Windows = "windows";
    public const string CurrentVersion = "1.0.0";

    [JsonPropertyName("product"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? Product { get; set; }

    [JsonPropertyName("version"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? Version { get; set; }

    [JsonExtensionData] public Dictionary<string, JsonElement>? Extra { get; set; }
}

public sealed class Space
{
    [JsonPropertyName("id")] public string Id { get; set; } = "";
    [JsonPropertyName("name")] public string Name { get; set; } = "";
    [JsonPropertyName("color")] public string Color { get; set; } = "#3B82F6";
    /// <summary>One emoji, or "symbol:&lt;name&gt;", or null.</summary>
    [JsonPropertyName("icon")] public string? Icon { get; set; }
    [JsonPropertyName("homeBrowser")] public string HomeBrowser { get; set; } = "";
    /// <summary>Chromium profile directory. Always null when the home browser is a Safari.</summary>
    [JsonPropertyName("profile")] public string? Profile { get; set; }
    /// <summary>The profile's name as the browser shows it, kept for display where the directory does not exist.</summary>
    [JsonPropertyName("profileName")] public string? ProfileName { get; set; }
    [JsonPropertyName("archivePeriod")] public ArchivePeriod ArchivePeriod { get; set; } = ArchivePeriod.Hours12;
    [JsonPropertyName("order")] public double Order { get; set; }

    [JsonPropertyName("updatedAt"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public DateTimeOffset? UpdatedAt { get; set; }

    [JsonExtensionData] public Dictionary<string, JsonElement>? Extra { get; set; }
}

public sealed class Item
{
    [JsonPropertyName("id")] public string Id { get; set; } = "";
    /// <summary>Null for a favorite, which is shared by all Spaces.</summary>
    [JsonPropertyName("spaceId")] public string? SpaceId { get; set; }
    /// <summary>The folder this item is in, or null at the top level of its zone.</summary>
    [JsonPropertyName("parentId")] public string? ParentId { get; set; }
    [JsonPropertyName("kind")] public ItemKind Kind { get; set; }
    /// <summary>The page title last seen, or the folder name.</summary>
    [JsonPropertyName("title")] public string Title { get; set; } = "";
    /// <summary>A name the user typed. It wins over the title and survives page title changes.</summary>
    [JsonPropertyName("customTitle")] public string? CustomTitle { get; set; }
    /// <summary>The pinned address. Null for a folder.</summary>
    [JsonPropertyName("url")] public string? Url { get; set; }

    [JsonPropertyName("secondUrl"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? SecondUrl { get; set; }

    [JsonPropertyName("secondTitle"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? SecondTitle { get; set; }

    [JsonPropertyName("icon"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? Icon { get; set; }

    [JsonPropertyName("collapsed"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public bool? Collapsed { get; set; }

    [JsonPropertyName("peekDisabled"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public bool? PeekDisabled { get; set; }

    [JsonPropertyName("order")] public double Order { get; set; }

    [JsonPropertyName("updatedAt"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public DateTimeOffset? UpdatedAt { get; set; }

    [JsonExtensionData] public Dictionary<string, JsonElement>? Extra { get; set; }

    /// <summary>What the sidebar shows: the custom title when there is one.</summary>
    [JsonIgnore] public string DisplayTitle => string.IsNullOrEmpty(CustomTitle) ? Title : CustomTitle;
    [JsonIgnore] public bool HasAddress => Kind != ItemKind.Folder;
}

public sealed class Rule
{
    [JsonPropertyName("id")] public string Id { get; set; } = "";
    [JsonPropertyName("matchType")] public MatchType MatchType { get; set; }
    /// <summary>May be empty only when <see cref="SourceApp"/> is set.</summary>
    [JsonPropertyName("matchValue")] public string MatchValue { get; set; } = "";
    /// <summary>Executable name or display name of the app the link came from, or null for any app.</summary>
    [JsonPropertyName("sourceApp")] public string? SourceApp { get; set; }
    [JsonPropertyName("destinationKind")] public DestinationKind DestinationKind { get; set; }
    /// <summary>space: the Space id. browser: a browser id. profile: "&lt;browserId&gt;:&lt;profile directory&gt;". miniWindow: null.</summary>
    [JsonPropertyName("destinationValue")] public string? DestinationValue { get; set; }
    [JsonPropertyName("enabled")] public bool Enabled { get; set; } = true;
    [JsonPropertyName("order")] public double Order { get; set; }

    [JsonPropertyName("updatedAt"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public DateTimeOffset? UpdatedAt { get; set; }

    [JsonExtensionData] public Dictionary<string, JsonElement>? Extra { get; set; }
}

public sealed class RoutingFallback
{
    [JsonPropertyName("kind")] public FallbackKind Kind { get; set; } = FallbackKind.MiniWindow;
    [JsonExtensionData] public Dictionary<string, JsonElement>? Extra { get; set; }
}

public sealed class Boost
{
    [JsonPropertyName("id")] public string Id { get; set; } = "";
    /// <summary>Host name the Boost belongs to, lowercase, without "www.".</summary>
    [JsonPropertyName("site")] public string Site { get; set; } = "";
    [JsonPropertyName("enabled")] public bool Enabled { get; set; }

    [JsonPropertyName("tint"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? Tint { get; set; }

    [JsonPropertyName("colorScheme"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? ColorScheme { get; set; }

    [JsonPropertyName("font"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? Font { get; set; }

    [JsonPropertyName("textSize"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public double? TextSize { get; set; }

    [JsonPropertyName("hiddenElements"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public List<string>? HiddenElements { get; set; }

    [JsonPropertyName("css"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? Css { get; set; }

    [JsonPropertyName("javascript"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? Javascript { get; set; }

    /// <summary>Always false on a Boost that has just been imported.</summary>
    [JsonPropertyName("javascriptEnabled"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public bool? JavascriptEnabled { get; set; }

    [JsonPropertyName("updatedAt"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public DateTimeOffset? UpdatedAt { get; set; }

    [JsonExtensionData] public Dictionary<string, JsonElement>? Extra { get; set; }
}

public sealed class ArchiveEntry
{
    [JsonPropertyName("id")] public string Id { get; set; } = "";
    [JsonPropertyName("title")] public string Title { get; set; } = "";
    [JsonPropertyName("url")] public string Url { get; set; } = "";
    [JsonPropertyName("spaceId")] public string? SpaceId { get; set; }
    /// <summary>Kept so an entry stays readable after its Space is deleted.</summary>
    [JsonPropertyName("spaceName")] public string? SpaceName { get; set; }
    [JsonPropertyName("browser")] public string? Browser { get; set; }
    [JsonPropertyName("closedAt")] public DateTimeOffset ClosedAt { get; set; }
    [JsonPropertyName("reason")] public ArchiveReason Reason { get; set; }
    [JsonExtensionData] public Dictionary<string, JsonElement>? Extra { get; set; }
}

public sealed class Tombstone
{
    [JsonPropertyName("id")] public string Id { get; set; } = "";
    [JsonPropertyName("deletedAt")] public DateTimeOffset DeletedAt { get; set; }
    [JsonExtensionData] public Dictionary<string, JsonElement>? Extra { get; set; }
}
