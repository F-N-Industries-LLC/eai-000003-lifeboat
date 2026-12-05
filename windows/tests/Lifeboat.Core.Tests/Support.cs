using System.Text.Json;
using System.Text.Json.Nodes;
using Lifeboat.Core.Archive;
using Lifeboat.Core.Commands;
using Lifeboat.Core.Model;
using Lifeboat.Core.Session;
using Lifeboat.Core.Sidebar;
using Lifeboat.Core.Store;
using Lifeboat.Drivers;

namespace Lifeboat.Tests;

/// <summary>Finds the shared fixtures, which live outside this directory and are never copied.</summary>
internal static class Fixtures
{
    public static string Root { get; } = Find();

    private static string Find()
    {
        for (var directory = new DirectoryInfo(AppContext.BaseDirectory); directory is not null; directory = directory.Parent)
        {
            var candidate = Path.Combine(directory.FullName, "shared", "fixtures");
            if (Directory.Exists(candidate)) return candidate;
        }
        throw new DirectoryNotFoundException("shared/fixtures was not found above " + AppContext.BaseDirectory);
    }

    public static string Path_(params string[] parts) => Path.Combine([Root, .. parts]);
    public static byte[] Bytes(params string[] parts) => File.ReadAllBytes(Path_(parts));
    public static JsonNode Json(params string[] parts) => JsonNode.Parse(Bytes(parts))!;

    public static IEnumerable<string> Files(string folder, string pattern) =>
        Directory.EnumerateFiles(Path.Combine(Root, folder), pattern).Select(Path.GetFileName).OfType<string>().Order(StringComparer.Ordinal);
}

/// <summary>A clock the test moves by hand.</summary>
internal sealed class ManualClock(DateTimeOffset start) : TimeProvider
{
    private DateTimeOffset _now = start;
    private readonly Lock _lock = new();

    public ManualClock() : this(new DateTimeOffset(2026, 11, 20, 9, 0, 0, TimeSpan.Zero)) { }

    public override DateTimeOffset GetUtcNow()
    {
        lock (_lock) return _now;
    }

    public override TimeZoneInfo LocalTimeZone => TimeZoneInfo.Utc;

    public void Advance(TimeSpan by)
    {
        lock (_lock) _now += by;
    }

    public void Set(DateTimeOffset now)
    {
        lock (_lock) _now = now;
    }
}

internal sealed class TempDirectory : IDisposable
{
    public TempDirectory()
    {
        Path = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "lifeboat-tests-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(Path);
    }

    public string Path { get; }

    public string File(string name) => System.IO.Path.Combine(Path, name);

    public void Dispose()
    {
        try
        {
            Directory.Delete(Path, recursive: true);
        }
        catch (IOException)
        {
            // A file still open on a slow machine; the system clears its temporary folder.
        }
    }
}

/// <summary>A shell that only writes down what it was asked to do.</summary>
internal sealed class RecordingShell : ILifeboatShell
{
    public List<string> Calls { get; } = [];
    public string? Clipboard { get; private set; }
    public List<(string Message, FixAction? Fix)> Notices { get; } = [];

    public void ShowCommandBar() => Calls.Add("ShowCommandBar");
    public void ToggleSidebar() => Calls.Add("ToggleSidebar");
    public void ShowArchive() => Calls.Add("ShowArchive");
    public void ShowSettings() => Calls.Add("ShowSettings");
    public void ShowSettingsSection(SettingsSection section) => Calls.Add("ShowSettingsSection:" + section);
    public void PromptNewSpace() => Calls.Add("PromptNewSpace");
    public void PromptEditSpace(string spaceId) => Calls.Add("PromptEditSpace:" + spaceId);
    public void PromptSpaceForTab(TabRef tab) => Calls.Add("PromptSpaceForTab:" + tab.Id);
    public void PromptTabForSplit(TabRef tab) => Calls.Add("PromptTabForSplit:" + tab.Id);
    public void PromptClearArchive() => Calls.Add("PromptClearArchive");
    public void MakeDefaultBrowser() => Calls.Add("MakeDefaultBrowser");
    public void PromptNewFolder(string spaceId) => Calls.Add("PromptNewFolder:" + spaceId);
    public void ShowMiniWindowSearch() => Calls.Add("ShowMiniWindowSearch");
    public void PromptSpaceForMiniWindow(string miniWindowId) => Calls.Add("PromptSpaceForMiniWindow:" + miniWindowId);
    public void StartArcImport() => Calls.Add("StartArcImport");
    public void PromptExportBackup() => Calls.Add("PromptExportBackup");
    public void PromptImportBackup() => Calls.Add("PromptImportBackup");
    public void SelectAllOpenTabs() => Calls.Add("SelectAllOpenTabs");
    public void ShowRecentTabs() => Calls.Add("ShowRecentTabs");
    public void PromptOpenWith(string url, string title) => Calls.Add("PromptOpenWith:" + url);
    public void StartBookmarksImport() => Calls.Add("StartBookmarksImport");
    public void ShowGuide() => Calls.Add("ShowGuide");
    public void RevealDiagnosticsLog() => Calls.Add("RevealDiagnosticsLog");
    public void PromptClear(string spaceId, int count) => Calls.Add($"PromptClear:{spaceId}:{count}");

    public void SetClipboardText(string text)
    {
        Clipboard = text;
        Calls.Add("SetClipboardText");
    }

    public void Notify(string message, FixAction? fix = null) => Notices.Add((message, fix));
}

/// <summary>
/// A whole Lifeboat on fake browsers: a document store in a temporary folder, an archive, a clock
/// moved by hand, and a session over the drivers given.
/// </summary>
internal sealed class World : IDisposable
{
    public TempDirectory Directory { get; } = new();
    public ManualClock Clock { get; } = new();
    public DocumentStore Store { get; }
    public ArchiveStore Archive { get; }
    public LifeboatSession Session { get; private set; }
    public RecordingShell Shell { get; } = new();
    public CommandRegistry Commands { get; private set; }
    public CommandBarEngine CommandBar { get; private set; }
    public IReadOnlyList<IBrowserDriver> Drivers { get; }

    public World(params IBrowserDriver[] drivers)
    {
        Drivers = drivers;
        Store = new DocumentStore(Directory.Path, Clock);
        Archive = new ArchiveStore(Directory.File(ArchiveStore.FileName));
        Session = new LifeboatSession(Store, Archive, drivers, Clock);
        Commands = new CommandRegistry(Session, Shell);
        CommandBar = new CommandBarEngine(Session, Commands);
    }

    /// <summary>A world with Chrome and Edge, both installed, running and granting access.</summary>
    public static World WithChromeAndEdge(out FakeBrowserDriver chrome, out FakeBrowserDriver edge)
    {
        chrome = FakeBrowserDriver.Chrome();
        edge = FakeBrowserDriver.Edge();
        return new World(chrome, edge);
    }

    /// <summary>Finish setup with every driver that is installed.</summary>
    public async Task<World> SetUpAsync(params BrowserId[] chosen)
    {
        var ids = chosen.Length > 0 ? chosen : Drivers.Select(d => d.Descriptor.Id).ToArray();
        await Session.CompleteSetupAsync(ids);
        return this;
    }

    public Space AddSpace(string name, string browser, string? profile = null, string? profileName = null, ArchivePeriod? period = null)
    {
        var space = Session.CreateSpace(name, browser, profile: profile, profileName: profileName);
        if (period is { } p) Session.Edit(e => SpaceEditing.SetArchivePeriod(e, space.Id, p));
        return Session.Document.Space(space.Id)!;
    }

    public Item AddPin(Space space, string title, string url, string? parentId = null) =>
        Session.Edit(e => ItemEditing.AddPin(e, space.Id, url, title, parentId));

    public Item AddFavorite(string title, string url) => Session.Edit(e => ItemEditing.AddFavorite(e, url, title));

    public Item AddFolder(Space space, string title, string? parentId = null) =>
        Session.Edit(e => ItemEditing.CreateFolder(e, space.Id, title, parentId));

    /// <summary>Stop this session and start a new one over the same folder, as quitting and reopening Lifeboat does.</summary>
    public async Task RestartAsync()
    {
        Session.Dispose();
        Session = new LifeboatSession(Store, Archive, Drivers, Clock);
        Commands = new CommandRegistry(Session, Shell);
        CommandBar = new CommandBarEngine(Session, Commands);
        await Session.StartAsync();
    }

    public void Dispose()
    {
        Session.Dispose();
        Archive.Dispose();
        Directory.Dispose();
    }
}

internal static class JsonAssert
{
    /// <summary>
    /// Two JSON trees say the same thing. A key whose value is null and a key that is absent are the
    /// same, because the schema makes every such key optional; numbers compare by value.
    /// </summary>
    public static void Same(JsonNode? expected, JsonNode? actual, string path = "$")
    {
        if (IsNull(expected) && IsNull(actual)) return;
        Assert.True(!IsNull(expected) && !IsNull(actual), $"{path}: expected {Show(expected)} but found {Show(actual)}");
        switch (expected)
        {
            case JsonObject expectedObject:
                var actualObject = Assert.IsType<JsonObject>(actual);
                foreach (var key in expectedObject.Select(p => p.Key).Union(actualObject.Select(p => p.Key)))
                    Same(expectedObject[key], actualObject[key], $"{path}.{key}");
                break;
            case JsonArray expectedArray:
                var actualArray = Assert.IsType<JsonArray>(actual);
                Assert.True(expectedArray.Count == actualArray.Count, $"{path}: expected {expectedArray.Count} elements but found {actualArray.Count}");
                for (var i = 0; i < expectedArray.Count; i++) Same(expectedArray[i], actualArray[i], $"{path}[{i}]");
                break;
            default:
                var a = expected!.GetValueKind();
                var b = actual!.GetValueKind();
                Assert.True(a == b, $"{path}: expected {Show(expected)} but found {Show(actual)}");
                if (a == JsonValueKind.Number)
                    Assert.True(double.Parse(expected.ToJsonString(), System.Globalization.CultureInfo.InvariantCulture) ==
                                double.Parse(actual.ToJsonString(), System.Globalization.CultureInfo.InvariantCulture),
                        $"{path}: expected {Show(expected)} but found {Show(actual)}");
                else if (a == JsonValueKind.String)
                    Assert.True(expected.GetValue<string>() == actual.GetValue<string>(), $"{path}: expected {Show(expected)} but found {Show(actual)}");
                break;
        }
    }

    private static bool IsNull(JsonNode? node) => node is null || node.GetValueKind() == JsonValueKind.Null;
    private static string Show(JsonNode? node) => node is null ? "nothing" : node.ToJsonString();
}

/// <summary>Import results in the shape of the shared expected files.</summary>
internal static class ImportJson
{
    public static JsonArray Rows(IEnumerable<Lifeboat.Core.Import.ImportRow> rows, bool withSpace, bool withId) => new(rows.Select(r =>
    {
        var row = new JsonObject();
        if (withSpace) row["space"] = r.Space is null ? null : JsonValue.Create(r.Space);
        row["kind"] = JsonSerializer.SerializeToNode(r.Kind, LifeboatJson.Options);
        row["title"] = r.Title;
        row["customTitle"] = r.CustomTitle is null ? null : JsonValue.Create(r.CustomTitle);
        row["url"] = r.Url is null ? null : JsonValue.Create(r.Url);
        row["folderPath"] = new JsonArray(r.FolderPath.Select(p => (JsonNode)JsonValue.Create(p)!).ToArray());
        if (withId) row["arcId"] = r.SourceId is null ? null : JsonValue.Create(r.SourceId);
        return (JsonNode)row;
    }).ToArray());
}
