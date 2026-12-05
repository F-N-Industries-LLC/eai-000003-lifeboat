// The Windows adapter of the cross-product integration run. Every command goes through the public
// API of Lifeboat.Core and Lifeboat.Pairing; nothing here decides anything a product decides.
//
//   route <in.json> <out.json>             routing parity (Router)
//   fuzzy <in.json> <out.json>             fuzzy-search parity (Fuzzy.Match)
//   backup-build <out.json>                a rich backup made with the session's own editors, exported
//   backup-roundtrip <in.json> <out.json>  Replace import into a fresh device, then export (with archive)
//   pair-server <pipe name> <folder> <extension-id.json>
//                                          the session with its real pairing server, driven by JSON lines
//   host-manifest <host path> <extension-id.json> <out.json>
//                                          the native-messaging manifest the app writes (NativeHostInstaller)

using System.Text.Json;
using System.Text.Json.Nodes;
using Lifeboat.Core.Archive;
using Lifeboat.Core.Model;
using Lifeboat.Core.Routing;
using Lifeboat.Core.Search;
using Lifeboat.Core.Session;
using Lifeboat.Core.Sidebar;
using Lifeboat.Core.Store;
using Lifeboat.Drivers;
using Lifeboat.Integration;
using MatchType = Lifeboat.Core.Model.MatchType;

if (args.Length == 0)
{
    Console.Error.WriteLine("usage: LifeboatIntegrationWin route|fuzzy|backup-build|backup-roundtrip|pair-server …");
    return 64;
}
try
{
    switch (args[0])
    {
        case "route": Adapters.Route(args[1], args[2]); break;
        case "fuzzy": Adapters.Fuzzy(args[1], args[2]); break;
        case "backup-build": await Adapters.BuildAsync(args[1]); break;
        case "backup-roundtrip": await Adapters.RoundTripAsync(args[1], args[2]); break;
        case "pair-server": await new PairServer(args[1], args[2], Adapters.ExtensionIds(args[3])).RunAsync(); break;
        case "host-manifest":
            File.WriteAllText(args[3], Lifeboat.Launch.NativeHostInstaller.ManifestJson(args[1], Adapters.ExtensionIds(args[2])));
            break;
        default:
            Console.Error.WriteLine($"unknown command {args[0]}");
            return 64;
    }
    return 0;
}
catch (Exception e)
{
    Console.Error.WriteLine($"error: {e}");
    return 1;
}

namespace Lifeboat.Integration
{
    internal static class Adapters
    {
        private static readonly JsonSerializerOptions Indented = new() { WriteIndented = true, Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

        public static JsonNode Read(string path) => JsonNode.Parse(File.ReadAllText(path))!;

        /// <summary>The ids in shared/schema/extension-id.json (browser id to extension id).</summary>
        public static IReadOnlyList<string> ExtensionIds(string path) =>
            Read(path).AsObject().Select(p => p.Value?.GetValue<string>()).OfType<string>().ToList();

        public static void Write(string path, JsonNode node) => File.WriteAllText(path, node.ToJsonString(Indented) + "\n");

        public static string TemporaryFolder(string name)
        {
            var root = Environment.GetEnvironmentVariable("LIFEBOAT_INTEGRATION_TMP") ?? Path.GetTempPath();
            var path = Path.Combine(root, $"{name}-{Guid.NewGuid().ToString("N")[..8]}");
            Directory.CreateDirectory(path);
            return path;
        }

        public static void Route(string input, string output)
        {
            var suites = new JsonArray();
            foreach (var suite in Read(input)["suites"]!.AsArray())
            {
                var rules = suite!["rules"]!.AsArray().Select(r => LifeboatJson.Deserialize<Rule>(r!)).ToList();
                var spaceIds = suite["spaceIds"]!.AsArray().Select(s => s!.GetValue<string>()).ToHashSet(StringComparer.Ordinal);
                var fallback = suite["fallback"]?.GetValue<string>() == "activeSpace" ? FallbackKind.ActiveSpace : FallbackKind.MiniWindow;
                var results = new JsonArray();
                foreach (var c in suite["cases"]!.AsArray())
                {
                    SourceApp? source = null;
                    if (c!["source"] is JsonObject s)
                        source = new SourceApp(s["identifier"]?.GetValue<string>(), s["displayName"]?.GetValue<string>());
                    var decision = Router.Route(c["url"]!.GetValue<string>(), source, rules, spaceIds, fallback);
                    results.Add(new JsonObject
                    {
                        ["ruleId"] = decision.RuleId,
                        ["kind"] = decision.Kind switch
                        {
                            RouteKind.Space => "space",
                            RouteKind.Browser => "browser",
                            RouteKind.Profile => "profile",
                            RouteKind.MiniWindow => "miniWindow",
                            _ => "activeSpace",
                        },
                        ["value"] = decision.Value,
                    });
                }
                suites.Add(new JsonObject { ["results"] = results });
            }
            Write(output, new JsonObject { ["product"] = "windows", ["suites"] = suites });
        }

        public static void Fuzzy(string input, string output)
        {
            var root = Read(input);
            var targets = root["targets"]!.AsArray().Select(t => (Title: t!["title"]?.GetValue<string>() ?? "", Url: t["url"]?.GetValue<string>() ?? "")).ToList();
            var results = new JsonArray();
            foreach (var q in root["queries"]!.AsArray())
            {
                var query = q!.GetValue<string>();
                var words = Core.Search.Fuzzy.Words(query);
                var phrase = string.Join(' ', words);
                var scores = new JsonArray();
                foreach (var (title, url) in targets)
                {
                    var (score, near) = Core.Search.Fuzzy.Match(words, phrase, title.ToLowerInvariant(), url.ToLowerInvariant(), typos: true);
                    scores.Add(score > 0 ? new JsonObject { ["score"] = score, ["near"] = near } : null);
                }
                results.Add(new JsonObject { ["query"] = query, ["scores"] = scores });
            }
            Write(output, new JsonObject { ["product"] = "windows", ["results"] = results });
        }

        /// <summary>A session on a fresh, temporary device: real store and SQLite archive, fake browsers.</summary>
        public static (LifeboatSession Session, string Folder) FreshSession(string name)
        {
            var folder = TemporaryFolder(name);
            var store = new DocumentStore(folder);
            var archive = new ArchiveStore(Path.Combine(folder, ArchiveStore.FileName));
            var drivers = new IBrowserDriver[]
            {
                FakeBrowserDriver.Chrome(), FakeBrowserDriver.Edge(),
                FakeBrowserDriver.Chromium(BrowserId.Brave, "Brave", "brave.exe", "https://brave.com/download/"),
            };
            return (new LifeboatSession(store, archive, drivers), folder);
        }

        private static JsonElement Element(string json) => JsonDocument.Parse(json).RootElement.Clone();

        /// <summary>The rich document, made with the session's own editors, as the app's views make it.</summary>
        public static async Task BuildAsync(string output)
        {
            var (session, folder) = FreshSession("win-build");
            try
            {
                await session.StartAsync();
                await session.CompleteSetupAsync([BrowserId.Chrome, BrowserId.Edge, BrowserId.Brave]);
                var work = session.CreateSpace("Work", BrowserId.Chrome.Value, "#3B82F6", "💼", "Profile 1", "Company");
                var home = session.CreateSpace("Home", BrowserId.Edge.Value, "#22C55E", "symbol:house");
                var side = session.CreateSpace("Side Project · Ünïcode", BrowserId.Brave.Value, "#F97316");
                session.Edit(e =>
                {
                    SpaceEditing.SetArchivePeriod(e, work.Id, ArchivePeriod.Days7);
                    SpaceEditing.SetArchivePeriod(e, home.Id, ArchivePeriod.Never);
                    SpaceEditing.SetArchivePeriod(e, side.Id, ArchivePeriod.Days30);
                });
                string budgetId = "", firstRule = "";
                session.Edit(e =>
                {
                    ItemEditing.AddFavorite(e, "https://mail.example.com/", "Mail");
                    var calendar = ItemEditing.AddFavorite(e, "https://calendar.example.com/week", "Calendar");
                    ItemEditing.Rename(e, calendar.Id, "Cal");
                    var clients = ItemEditing.CreateFolder(e, work.Id, "Clients");
                    var acme = ItemEditing.CreateFolder(e, work.Id, "Acme", clients.Id);
                    var contracts = ItemEditing.CreateFolder(e, work.Id, "Contracts", acme.Id);
                    ItemEditing.AddPin(e, work.Id, "https://acme.example.com/contract?id=7#signed", "Contract", contracts.Id);
                    ItemEditing.AddPin(e, work.Id, "https://acme.example.com/brief", "Brief", acme.Id);
                    var budget = ItemEditing.AddPin(e, work.Id, "https://docs.example.com/spreadsheets/q3", "Q3 budget");
                    budgetId = budget.Id;
                    ItemEditing.SetIcon(e, budget.Id, "📊");
                    var board = ItemEditing.AddPin(e, work.Id, "https://tracker.example.com/board", "Board", index: 0);
                    ItemEditing.Rename(e, board.Id, "Sprint board");
                    ItemEditing.SetCollapsed(e, clients.Id, true);
                    ItemEditing.AddPin(e, home.Id, "https://www.example.net/path/?q=caf%C3%A9&b=%20#frag", "Café ☕ – Ünïcode “quotes”");
                    var split = ItemEditing.AddSplitPair(e, home.Id, "https://a.example.org/", "Left", "https://b.example.org/", "Right");
                    ItemEditing.SetPeekDisabled(e, split.Id, true);
                    ItemEditing.AddPin(e, side.Id, "https://side.example.org/", "Side");
                });
                session.Edit(e =>
                {
                    var doomed = ItemEditing.AddPin(e, home.Id, "https://old.example.org/", "Old page");
                    ItemEditing.Delete(e, doomed.Id);
                });
                session.Edit(e =>
                {
                    firstRule = RuleEditing.Add(e, MatchType.HostIs, "https://www.Zoom.us/j", null, DestinationKind.Space, work.Id).Id;
                    RuleEditing.Add(e, MatchType.Contains, "github.com/acme", null, DestinationKind.Space, work.Id);
                    RuleEditing.Add(e, MatchType.StartsWith, "docs.example.com/spreadsheets", null, DestinationKind.Profile, "chrome:Profile 1");
                    RuleEditing.Add(e, MatchType.HostEndsWith, "*.atlassian.net", null, DestinationKind.Browser, "brave");
                    RuleEditing.Add(e, MatchType.Regex, @"^https://([a-z0-9-]+\.)?example\.(com|org)/tickets/\d+", null, DestinationKind.MiniWindow, null);
                    RuleEditing.Add(e, MatchType.Contains, "", "slack.exe", DestinationKind.Space, home.Id);
                    var off = RuleEditing.Add(e, MatchType.HostIs, "news.example.com", null, DestinationKind.Space, home.Id);
                    RuleEditing.SetEnabled(e, off.Id, false);
                    RuleEditing.SetFallback(e, FallbackKind.ActiveSpace);
                });
                session.UpdateSettings(s =>
                {
                    s.Appearance = "dark";
                    s.SidebarMode = "dockedLeft";
                    s.CompactSidebar = true;
                    s.SearchEngine = "https://duckduckgo.com/?q=%s";
                    s.ArchiveRetentionDays = null;
                    s.MiniWindowIdleHours = 3;
                    s.SetShortcut("commandBar.open", "Ctrl+Alt+K");
                });
                session.SetModuleEnabled(Modules.Boosts, false);

                // What the app has no editor for: Boosts are made in the extension, and properties a
                // later version might add. Written through the store's one atomic edit.
                session.Edit(e =>
                {
                    var d = e.Document;
                    d.Boosts ??= [];
                    d.Boosts.Add(new Boost
                    {
                        Id = e.NewId(), Site = "example.com", Enabled = true, Tint = "#112233", ColorScheme = "dark", Font = "Georgia",
                        TextSize = 110, HiddenElements = [".cookie-banner", "#promo"], Css = "body { margin: 0 }",
                        Javascript = "console.log('boost')", JavascriptEnabled = false, UpdatedAt = e.Now,
                    });
                    d.Boosts.Add(new Boost { Id = e.NewId(), Site = "news.example.org", Enabled = false, UpdatedAt = e.Now });
                    (d.Extra ??= [])["xIntegration"] = Element("""{"nested":[1,"two",null],"flag":true}""");
                    (d.Spaces.First(s => s.Id == work.Id).Extra ??= [])["xColorName"] = Element("\"ocean\"");
                    (d.Items.First(i => i.Id == budgetId).Extra ??= [])["xNote"] = Element("\"item extra\"");
                    (d.Rules.First(r => r.Id == firstRule).Extra ??= [])["xNote"] = Element("\"rule extra\"");
                    (d.RoutingFallback.Extra ??= [])["xNote"] = Element("\"fallback extra\"");
                    d.Settings.Raw["xFutureSetting"] = JsonNode.Parse("""{"on":true}""");
                });
                var now = DateTimeOffset.UtcNow;
                session.Archive.AddRange([
                    new ArchiveEntry { Id = LifeboatJson.NewId(), Title = "Auto archived", Url = "https://a.example.com/1", SpaceId = work.Id, SpaceName = "Work", Browser = "chrome", ClosedAt = now.AddSeconds(-500), Reason = ArchiveReason.Auto },
                    new ArchiveEntry { Id = LifeboatJson.NewId(), Title = "Closed by hand", Url = "https://a.example.com/2", SpaceId = home.Id, SpaceName = "Home", Browser = "edge", ClosedAt = now.AddSeconds(-400), Reason = ArchiveReason.Manual },
                    new ArchiveEntry { Id = LifeboatJson.NewId(), Title = "Cleared", Url = "https://a.example.com/3", SpaceId = work.Id, SpaceName = "Work", Browser = "chrome", ClosedAt = now.AddSeconds(-300), Reason = ArchiveReason.Clear },
                    new ArchiveEntry { Id = LifeboatJson.NewId(), Title = "Space went", Url = "https://a.example.com/4", SpaceId = null, SpaceName = "Gone", Browser = "brave", ClosedAt = now.AddSeconds(-200), Reason = ArchiveReason.SpaceDeleted },
                    new ArchiveEntry { Id = LifeboatJson.NewId(), Title = "Mini window", Url = "https://a.example.com/5", SpaceId = null, SpaceName = null, Browser = null, ClosedAt = now.AddSeconds(-100), Reason = ArchiveReason.MiniWindow },
                ]);
                File.WriteAllBytes(output, session.ExportBackupBytes(includeArchive: true));
            }
            finally
            {
                Dispose(session, folder);
            }
        }

        /// <summary>A fresh device imports the file with Replace and exports everything, archive included.</summary>
        public static async Task RoundTripAsync(string input, string output)
        {
            var (session, folder) = FreshSession("win-roundtrip");
            try
            {
                var preview = session.PreviewImport(File.ReadAllBytes(input), merge: false);
                if (!preview.IsOk || preview.Plan is null) throw new InvalidOperationException($"import refused: {preview.Message}");
                await session.ApplyImportAsync(preview.Plan);
                File.WriteAllBytes(output, session.ExportBackupBytes(includeArchive: true));
            }
            finally
            {
                Dispose(session, folder);
            }
        }

        public static void Dispose(LifeboatSession session, string folder)
        {
            session.Flush();
            session.Dispose();
            session.Archive.Dispose();
            try { Directory.Delete(folder, recursive: true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
        }
    }
}
