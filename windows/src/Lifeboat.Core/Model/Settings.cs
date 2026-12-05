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

    public static IReadOnlyList<string> All { get; } =
    [
        Spaces, Sidebar, MiniWindow, Routing, CommandBar, QuickKeys, AutoArchive, ArcImport, Backup, Peek,
        SplitView, Boosts, Media, Pairing,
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
