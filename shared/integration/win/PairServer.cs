using System.Collections.Concurrent;
using System.Text.Json.Nodes;
using Lifeboat.Core.Archive;
using Lifeboat.Core.Model;
using Lifeboat.Core.Session;
using Lifeboat.Core.Sidebar;
using Lifeboat.Core.Store;
using Lifeboat.Drivers;
using Lifeboat.Pairing;

namespace Lifeboat.Integration;

/// <summary>
/// The Windows session with its real pairing server (Lifeboat.Pairing.PairingServer and its
/// NamedPipePairingListener) for the live pairing run. On macOS a .NET named pipe is a Unix domain
/// socket, so the same server code and the real Windows lifeboat-host meet over that stand-in.
/// Edge is a FakeBrowserDriver; Chrome and Chromium are ExtensionBrowserDrivers over a launcher that
/// starts nothing, so nothing reaches the owner's browsers.
///
/// Control is the same as the Mac harness: one JSON object per line in, one reply per line out.
/// </summary>
internal sealed class PairServer(string pipeName, string folder, IReadOnlyList<string> extensionIds)
{
    private readonly Lock _write = new();

    private sealed class NoLaunch(BrowserDescriptor descriptor) : IBrowserLauncher
    {
        public BrowserDescriptor Descriptor { get; } = descriptor;
        public Task<bool> IsInstalledAsync(CancellationToken cancellationToken = default) => Task.FromResult(true);
        public Task<bool> IsRunningAsync(CancellationToken cancellationToken = default) => Task.FromResult(true);
        public Task<IReadOnlyList<BrowserProfile>> GetProfilesAsync(CancellationToken cancellationToken = default) =>
            Task.FromResult<IReadOnlyList<BrowserProfile>>([]);
        public Task LaunchAsync(CancellationToken cancellationToken = default) =>
            throw new DriverException(DriverErrorKind.Unsupported, "The integration run starts no browser.");
        public Task OpenAsync(OpenRequest request, CancellationToken cancellationToken = default) =>
            throw new DriverException(DriverErrorKind.Unsupported, "The integration run starts no browser.");
    }

    private sealed class SayYes : IPairingConfirmation
    {
        public Task<bool> ConfirmAsync(BrowserDescriptor browser, string? profileHint, CancellationToken cancellationToken = default) =>
            Task.FromResult(true);
    }

    private static BrowserDescriptor Chromium(BrowserId id, string name) =>
        new(id, name, BrowserFamily.Chromium, $"{id.Value}.exe", null, new BrowserCapabilities(Profiles: true, ChromelessMiniWindow: true));

    public async Task RunAsync()
    {
        Directory.CreateDirectory(folder);
        var store = new DocumentStore(folder);
        using var archive = new ArchiveStore(Path.Combine(folder, ArchiveStore.FileName));
        var extensionDrivers = new[]
        {
            new ExtensionBrowserDriver(new NoLaunch(Chromium(BrowserId.Chrome, "Google Chrome"))),
            new ExtensionBrowserDriver(new NoLaunch(Chromium(BrowserId.Chromium, "Chromium"))),
        };
        using var session = new LifeboatSession(store, archive, [.. extensionDrivers, FakeBrowserDriver.Edge()]);
        await session.StartAsync();
        await session.CompleteSetupAsync([BrowserId.Edge]);
        if (!session.Document.Spaces.Any(s => s.Name.Equals("Personal", StringComparison.OrdinalIgnoreCase)))
            session.CreateSpace("Personal", BrowserId.Chrome.Value);
        var personal = session.Document.Spaces.First(s => s.Name.Equals("Personal", StringComparison.OrdinalIgnoreCase));
        await session.ActivateSpaceAsync(personal.Id, bringForward: false);

        // Only the extension ids in shared/schema/extension-id.json may pair, as in the app.
        var options = new PairingOptions { AllowedOrigins = Lifeboat.Launch.NativeHostInstaller.AllowedOrigins(extensionIds) };
        var server = new PairingServer(session, new NamedPipePairingListener(pipeName), new SayYes(), new InMemoryPairingTokenStore(), extensionDrivers, options);
        var errors = new ConcurrentQueue<string>();
        server.Error += e => errors.Enqueue(e.Message);
        server.Start();
        Emit(new JsonObject { ["event"] = "ready", ["pipe"] = pipeName });

        var running = new List<Task>();
        while (await Console.In.ReadLineAsync() is { } line)
        {
            JsonNode? request;
            try { request = JsonNode.Parse(line); } catch (System.Text.Json.JsonException) { continue; }
            if (request is null) continue;
            var id = request["id"]?.GetValue<string>() ?? "";
            var command = request["cmd"]?.GetValue<string>() ?? "";
            if (command == "quit")
            {
                await Task.WhenAll(running);
                await server.DisposeAsync();
                session.Flush();
                Reply(id, new JsonObject { ["quit"] = true });
                return;
            }
            running.Add(Task.Run(async () =>
            {
                try { Reply(id, await HandleAsync(command, request, session, server, errors)); }
                catch (Exception e) { Fail(id, e.Message); }
            }));
        }
        await server.DisposeAsync();
    }

    private static async Task<JsonNode?> HandleAsync(string command, JsonNode request, LifeboatSession session, PairingServer server, ConcurrentQueue<string> errors)
    {
        var timeout = TimeSpan.FromMilliseconds(request["timeoutMs"]?.GetValue<double>() ?? 10_000);
        switch (command)
        {
            case "status":
                return Status(session, server, errors);
            case "confirm":
            {
                // The confirmation itself is SayYes, the shell's dialog answering yes; this waits for the question.
                var deadline = DateTime.UtcNow + timeout;
                while (DateTime.UtcNow < deadline)
                {
                    var asked = server.Connections.FirstOrDefault(c => c.State is PairingState.AwaitingConfirmation or PairingState.Paired);
                    if (asked is not null) return new JsonObject { ["browser"] = asked.Browser.Value, ["profileHint"] = asked.ProfileHint };
                    await Task.Delay(10);
                }
                throw new TimeoutException("no pairing request arrived");
            }
            case "waitPaired":
            {
                var deadline = DateTime.UtcNow + timeout;
                while (DateTime.UtcNow < deadline)
                {
                    if (server.Connections.Any(c => c.State == PairingState.Paired)) return Status(session, server, errors);
                    await Task.Delay(10);
                }
                throw new TimeoutException("not paired in time");
            }
            case "waitTab":
            {
                var url = request["url"]!.GetValue<string>();
                var deadline = DateTime.UtcNow + timeout;
                while (DateTime.UtcNow < deadline)
                {
                    var tab = session.Tabs.FirstOrDefault(t => t.Url == url);
                    if (tab is not null)
                    {
                        var seenAt = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
                        var inSidebar = session.BuildSidebar().Open.Any(t => t.Url == url);
                        return new JsonObject { ["seenAt"] = seenAt, ["inSidebar"] = inSidebar, ["tab"] = Describe(tab) };
                    }
                    await Task.Delay(1);
                }
                throw new TimeoutException($"the tab {url} did not reach the session in time");
            }
            case "tabs":
                return new JsonArray([.. session.Tabs.Select(Describe)]);
            case "pin":
            {
                var spaceId = session.ActiveSpaceId ?? session.Document.Spaces[0].Id;
                var item = session.Edit(e => ItemEditing.AddPin(e, spaceId, request["url"]!.GetValue<string>(), request["title"]?.GetValue<string>() ?? ""));
                return new JsonObject { ["itemId"] = item.Id, ["spaceId"] = item.SpaceId };
            }
            case "focus":
            {
                var tab = Find(session, request["url"]?.GetValue<string>());
                await session.FocusTabAsync(tab.Ref);
                return Describe(tab);
            }
            case "close":
            {
                var tab = Find(session, request["url"]?.GetValue<string>());
                var closed = await session.CloseTabAsync(tab.Ref);
                var entries = session.Archive.Search().Where(e => e.Url == tab.Url).Select(DescribeEntry);
                return new JsonObject { ["closed"] = Describe(tab), ["ok"] = closed, ["archive"] = new JsonArray([.. entries]) };
            }
            case "archive":
                return new JsonArray([.. session.Archive.Search(request["text"]?.GetValue<string>()).Select(DescribeEntry)]);
            case "document":
                return LifeboatJson.ToNode(session.Document);
            default:
                throw new ArgumentException($"unknown command {command}");
        }
    }

    private static LiveTab Find(LifeboatSession session, string? url) =>
        session.Tabs.FirstOrDefault(t => t.Url == url) ?? throw new InvalidOperationException($"no tab at {url}");

    private static JsonObject Status(LifeboatSession session, PairingServer server, ConcurrentQueue<string> errors) => new()
    {
        ["connections"] = new JsonArray([.. server.Connections.Select(c => (JsonNode)new JsonObject
        {
            ["browser"] = c.Browser.Value, ["state"] = c.State.ToString(), ["extensionVersion"] = c.ExtensionVersion, ["origin"] = c.Origin,
        })]),
        ["isPaired"] = server.Connections.Any(c => c.State == PairingState.Paired),
        ["spaces"] = new JsonArray([.. session.Document.Spaces.Select(s => (JsonNode)new JsonObject { ["id"] = s.Id, ["name"] = s.Name })]),
        ["activeSpaceId"] = session.ActiveSpaceId,
        ["errors"] = new JsonArray([.. errors.Select(e => (JsonNode)JsonValue.Create(e))]),
    };

    private static JsonObject Describe(LiveTab tab) => new()
    {
        ["browser"] = tab.Browser.Value, ["window"] = tab.Ref.WindowId, ["id"] = tab.Ref.Id, ["title"] = tab.Title, ["url"] = tab.Url,
        ["spaceId"] = tab.SpaceId, ["isActive"] = tab.IsActive,
    };

    private static JsonObject DescribeEntry(ArchiveEntry entry) => new()
    {
        ["id"] = entry.Id, ["title"] = entry.Title, ["url"] = entry.Url, ["reason"] = LifeboatJson.ToNode(entry.Reason), ["browser"] = entry.Browser, ["spaceId"] = entry.SpaceId,
    };

    private void Emit(JsonObject message)
    {
        lock (_write)
        {
            Console.Out.WriteLine(message.ToJsonString());
            Console.Out.Flush();
        }
    }

    private void Reply(string id, JsonNode? data) => Emit(new JsonObject { ["replyTo"] = id, ["ok"] = true, ["data"] = data });

    private void Fail(string id, string error) => Emit(new JsonObject { ["replyTo"] = id, ["ok"] = false, ["error"] = error });
}
