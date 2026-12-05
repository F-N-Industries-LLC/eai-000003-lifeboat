using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;

namespace Lifeboat.Core.Model;

/// <summary>Feature ids, as the schema lists them (constitution principle 13: every feature is a module).</summary>
public static class Modules
{
    public const string Spaces = "spaces";
    public const string Sidebar = "sidebar";
    public const string MiniWindow = "miniWindow";
    public const string Routing = "routing";
    public const string CommandBar = "commandBar";
    public const string QuickKeys = "quickKeys";
    public const string AutoArchive = "autoArchive";
    public const string ArcImport = "arcImport";
    public const string Backup = "backup";
    public const string Peek = "peek";
    public const string SplitView = "splitView";
    public const string Boosts = "boosts";
    public const string Media = "media";
    public const string Pairing = "pairing";
    // Build document section X. The ids are the ones all three products store under settings.modules.
    public const string RecentTabs = "recentTabs";
    public const string MultiSelect = "multiSelect";
    public const string OtherImports = "otherImports";
    public const string OpenInBrowser = "openInBrowser";
    public const string Guide = "guide";
    public const string Diagnostics = "diagnostics";

    public static IReadOnlyList<string> All { get; } =
    [
        Spaces, Sidebar, MiniWindow, Routing, CommandBar, QuickKeys, AutoArchive, ArcImport, Backup, Peek,
        SplitView, Boosts, Media, Pairing, RecentTabs, MultiSelect, OtherImports, OpenInBrowser, Guide, Diagnostics,
    ];
}

/// <summary>
/// The settings object of the data file. Every key is optional and a missing key means its default.
/// A key that is present is one this device has changed, which is what a Merge goes by ("settings in
/// the file win only for keys the device has never changed"), so the object keeps exactly the keys
/// that were set, plus any key it does not know.
/// </summary>
[JsonConverter(typeof(SettingsJsonConverter))]
public sealed class Settings
{
    public const string DefaultSearchEngine = "https://www.google.com/search?q=%s";

    public Settings() : this(new JsonObject()) { }
    public Settings(JsonObject raw) => Raw = raw;

    /// <summary>The stored keys, known and unknown.</summary>
    public JsonObject Raw { get; }

    /// <summary>True when the key has been set on this device (or came from a file).</summary>
    public bool Has(string key) => Raw.ContainsKey(key);

    /// <summary>Forget a key, returning it to its default.</summary>
    public void Reset(string key) => Raw.Remove(key);

    public Settings Clone() => new((JsonObject)Raw.DeepClone());

    /// <summary>system (default), light or dark.</summary>
    public string Appearance { get => GetString("appearance") ?? "system"; set => Raw["appearance"] = value; }

    /// <summary>floating (default), dockedLeft or dockedRight.</summary>
    public string SidebarMode { get => GetString("sidebarMode") ?? "floating"; set => Raw["sidebarMode"] = value; }

    public bool CompactSidebar { get => GetBool("compactSidebar") ?? false; set => Raw["compactSidebar"] = value; }

    /// <summary>In connection order. The first is "the first connected browser".</summary>
    public IReadOnlyList<string> ConnectedBrowsers
    {
        get => Raw["connectedBrowsers"] is JsonArray array
            ? array.Where(n => n is JsonValue v && v.GetValueKind() == JsonValueKind.String).Select(n => n!.GetValue<string>()).ToList()
            : [];
        set => Raw["connectedBrowsers"] = new JsonArray(value.Select(v => (JsonNode?)JsonValue.Create(v)).ToArray());
    }

    public bool MiniWindowEnabled { get => GetBool("miniWindowEnabled") ?? true; set => Raw["miniWindowEnabled"] = value; }

    /// <summary>Null means the first connected browser.</summary>
    public string? MiniWindowBrowser { get => GetString("miniWindowBrowser"); set => Raw["miniWindowBrowser"] = value; }

    public double MiniWindowIdleHours { get => GetNumber("miniWindowIdleHours") ?? 6; set => Raw["miniWindowIdleHours"] = value; }

    /// <summary>Default 30. Null means forever.</summary>
    public double? ArchiveRetentionDays
    {
        get => Raw.TryGetPropertyValue("archiveRetentionDays", out var node) ? (node is null ? null : GetNumber("archiveRetentionDays") ?? 30) : 30;
        set => Raw["archiveRetentionDays"] = value;
    }

    /// <summary>Ctrl+T takeover.</summary>
    public bool CommandBarReplacesNewTab { get => GetBool("commandBarReplacesNewTab") ?? false; set => Raw["commandBarReplacesNewTab"] = value; }

    /// <summary>Extension only.</summary>
    public bool SpacePerWindow { get => GetBool("spacePerWindow") ?? false; set => Raw["spacePerWindow"] = value; }

    public bool CheckForUpdates { get => GetBool("checkForUpdates") ?? true; set => Raw["checkForUpdates"] = value; }

    /// <summary>URL template with %s.</summary>
    public string SearchEngine
    {
        get => GetString("searchEngine") is { Length: > 0 } value && value.Contains("%s", StringComparison.Ordinal) ? value : DefaultSearchEngine;
        set => Raw["searchEngine"] = value;
    }

    // ---- Section X settings. The key names are shared by the three products. ----

    public static IReadOnlyList<string> SidebarTextSizes { get; } = ["small", "medium", "large", "larger"];

    /// <summary>The text size of the sidebar (X5 item 2): small, medium (default), large or larger.</summary>
    public string SidebarTextSize
    {
        get => GetString("sidebarTextSize") is { } value && SidebarTextSizes.Contains(value) ? value : "medium";
        set => Raw["sidebarTextSize"] = SidebarTextSizes.Contains(value) ? value : "medium";
    }

    /// <summary>What the sidebar's text and row heights are multiplied by for the chosen text size.</summary>
    public double SidebarTextScale => SidebarTextSize switch { "small" => 0.9, "large" => 1.15, "larger" => 1.3, _ => 1.0 };

    /// <summary>Resting the pointer on a collapsed folder lists what is inside (X5 item 3). Default true.</summary>
    public bool FolderHoverPreview { get => GetBool("folderHoverPreview") ?? true; set => Raw["folderHoverPreview"] = value; }

    /// <summary>Going past the last Space comes round to the first, and the other way (X5 item 6). Default true.</summary>
    public bool SpaceWrapAround { get => GetBool("spaceWrapAround") ?? true; set => Raw["spaceWrapAround"] = value; }

    /// <summary>Showing the sidebar by resting the pointer on the screen edge (X5 item 8). Default false.</summary>
    public bool SidebarEdgeReveal { get => GetBool("sidebarEdgeReveal") ?? false; set => Raw["sidebarEdgeReveal"] = value; }

    /// <summary>The command bar forgives one typing mistake in a word (X6). Default true.</summary>
    public bool CommandBarTypos { get => GetBool("commandBarTypos") ?? true; set => Raw["commandBarTypos"] = value; }

    /// <summary>A paired browser's bookmarks are a source of the command bar (X9 item 2). Default false.</summary>
    public bool BookmarksInCommandBar { get => GetBool("bookmarksInCommandBar") ?? false; set => Raw["bookmarksInCommandBar"] = value; }

    /// <summary>A paired browser's history is a source of the command bar (X9 item 2). Default false.</summary>
    public bool HistoryInCommandBar { get => GetBool("historyInCommandBar") ?? false; set => Raw["historyInCommandBar"] = value; }

    /// <summary>Tabs that only launch another app are archived and closed a minute after they open (X9 item 5). Default false.</summary>
    public bool CloseHandoffTabs { get => GetBool("closeHandoffTabs") ?? false; set => Raw["closeHandoffTabs"] = value; }

    /// <summary>The user's own hand-off patterns beside the built-in ones: host/path, with * for anything.</summary>
    public IReadOnlyList<string> HandoffPatterns
    {
        get => Raw["handoffPatterns"] is JsonArray array
            ? array.Where(n => n is JsonValue v && v.GetValueKind() == JsonValueKind.String).Select(n => n!.GetValue<string>()).ToList()
            : [];
        set => Raw["handoffPatterns"] = new JsonArray(value.Select(v => (JsonNode?)JsonValue.Create(v)).ToArray());
    }

    /// <summary>
    /// When each setting last changed, for merging with a paired extension key by key (pairing
    /// protocol, "Loose ends, decided"). Keys are setting names; an entry of shortcuts or modules is
    /// "shortcuts.&lt;id&gt;" or "modules.&lt;id&gt;". A key missing here counts as oldest.
    /// </summary>
    public IReadOnlyDictionary<string, DateTimeOffset> SettingsUpdatedAt
    {
        get
        {
            var result = new Dictionary<string, DateTimeOffset>(StringComparer.Ordinal);
            if (Raw[UpdatedAtKey] is not JsonObject map) return result;
            foreach (var (key, node) in map)
                if (node is JsonValue v && v.GetValueKind() == JsonValueKind.String && LifeboatJson.TryParseTime(v.GetValue<string>(), out var time))
                    result[key] = time;
            return result;
        }
    }

    public const string UpdatedAtKey = "settingsUpdatedAt";

    /// <summary>Record that a key changed at a time. Used by the store's settings edits and by the key-by-key merge.</summary>
    public void StampUpdated(string key, DateTimeOffset time)
    {
        if (Raw[UpdatedAtKey] is not JsonObject map) Raw[UpdatedAtKey] = map = new JsonObject();
        // Stored as the text the file holds, so the map reads the same before and after a round trip.
        map[key] = LifeboatJson.FormatTime(LifeboatJson.Stamp(time));
    }

    /// <summary>
    /// The keys by which two settings objects differ, in the form the change map uses: a plain key,
    /// or "shortcuts.&lt;id&gt;" and "modules.&lt;id&gt;" for the two maps. The change map itself is never listed.
    /// </summary>
    public static IReadOnlyList<string> ChangedKeys(Settings before, Settings after)
    {
        var changed = new List<string>();
        foreach (var key in before.Raw.Select(p => p.Key).Union(after.Raw.Select(p => p.Key)).Distinct(StringComparer.Ordinal))
        {
            if (key == UpdatedAtKey) continue;
            var a = before.Raw[key];
            var b = after.Raw[key];
            if (key is "shortcuts" or "modules")
            {
                var mapA = a as JsonObject;
                var mapB = b as JsonObject;
                foreach (var entry in (mapA?.Select(p => p.Key) ?? []).Union(mapB?.Select(p => p.Key) ?? []).Distinct(StringComparer.Ordinal))
                    if (!JsonNode.DeepEquals(mapA?[entry], mapB?[entry]) || (mapA?.ContainsKey(entry) ?? false) != (mapB?.ContainsKey(entry) ?? false))
                        changed.Add($"{key}.{entry}");
                continue;
            }
            if (!JsonNode.DeepEquals(a, b) || before.Raw.ContainsKey(key) != after.Raw.ContainsKey(key)) changed.Add(key);
        }
        return changed;
    }

    /// <summary>
    /// Merge another copy's settings into these, key by key: for each key (and each entry of
    /// shortcuts and modules) the copy whose change is later wins; a key missing from a change map
    /// counts as oldest, and on a tie these settings stay. Returns true when anything changed.
    /// </summary>
    public bool MergeFrom(Settings theirs)
    {
        var mine = SettingsUpdatedAt;
        var other = theirs.SettingsUpdatedAt;
        var changed = false;
        foreach (var key in ChangedKeys(this, theirs))
        {
            var theirTime = other.TryGetValue(key, out var t) ? t : (DateTimeOffset?)null;
            var myTime = mine.TryGetValue(key, out var m) ? m : (DateTimeOffset?)null;
            var dot = key.IndexOf('.');
            var map = dot > 0 && key[..dot] is "shortcuts" or "modules" ? key[..dot] : null;
            var entry = map is null ? null : key[(dot + 1)..];
            // A key neither side has ever stamped is taken from them only when this device has never set it.
            var hasMine = map is null ? Raw.ContainsKey(key) : (Raw[map] as JsonObject)?.ContainsKey(entry!) ?? false;
            var take = theirTime is not null ? myTime is null || theirTime > myTime : myTime is null && !hasMine;
            if (!take) continue;
            if (map is not null)
            {
                var theirMap = theirs.Raw[map] as JsonObject;
                if (theirMap is not null && theirMap.ContainsKey(entry!))
                {
                    if (Raw[map] is not JsonObject myMap) Raw[map] = myMap = new JsonObject();
                    myMap[entry!] = theirMap[entry!]?.DeepClone();
                }
                else (Raw[map] as JsonObject)?.Remove(entry!);
            }
            else if (theirs.Raw.ContainsKey(key)) Raw[key] = theirs.Raw[key]?.DeepClone();
            else Raw.Remove(key);
            if (theirTime is { } stamped) StampUpdated(key, stamped);
            changed = true;
        }
        return changed;
    }

    /// <summary>Command id to shortcut, exactly as stored. An empty string means unbound.</summary>
    public IReadOnlyDictionary<string, string> Shortcuts =>
        Raw["shortcuts"] is JsonObject map
            ? map.Where(p => p.Value is JsonValue v && v.GetValueKind() == JsonValueKind.String)
                .ToDictionary(p => p.Key, p => p.Value!.GetValue<string>(), StringComparer.Ordinal)
            : new Dictionary<string, string>(StringComparer.Ordinal);

    /// <summary>Bind a command. Null returns it to its default; an empty string unbinds it.</summary>
    public void SetShortcut(string commandId, string? shortcut)
    {
        var map = Raw["shortcuts"] as JsonObject;
        if (shortcut is null)
        {
            map?.Remove(commandId);
            return;
        }
        if (map is null) Raw["shortcuts"] = map = new JsonObject();
        map[commandId] = shortcut;
    }

    /// <summary>Missing means on.</summary>
    public bool IsModuleEnabled(string featureId) =>
        Raw["modules"] is not JsonObject map || map[featureId] is not JsonValue value ||
        value.GetValueKind() != JsonValueKind.False;

    public void SetModuleEnabled(string featureId, bool enabled)
    {
        if (Raw["modules"] is not JsonObject map) Raw["modules"] = map = new JsonObject();
        map[featureId] = enabled;
    }

    private string? GetString(string key) =>
        Raw[key] is JsonValue value && value.GetValueKind() == JsonValueKind.String ? value.GetValue<string>() : null;

    private bool? GetBool(string key) => Raw[key] is JsonValue value
        ? value.GetValueKind() switch { JsonValueKind.True => true, JsonValueKind.False => false, _ => null }
        : null;

    private double? GetNumber(string key) =>
        Raw[key] is JsonValue value && value.GetValueKind() == JsonValueKind.Number &&
        double.TryParse(value.ToJsonString(), System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var number)
            ? number
            : null;
}

public sealed class SettingsJsonConverter : JsonConverter<Settings>
{
    public override Settings Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) =>
        JsonNode.Parse(ref reader) is JsonObject raw ? new Settings(raw) : throw new JsonException("settings must be an object.");

    public override void Write(Utf8JsonWriter writer, Settings value, JsonSerializerOptions options) =>
        value.Raw.WriteTo(writer, options);
}
