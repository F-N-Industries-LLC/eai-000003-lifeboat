using System.Diagnostics;
using System.Text;
using System.Text.Json.Nodes;
using Lifeboat.Core.Backup;
using Lifeboat.Core.Model;
using Lifeboat.Core.Session;
using Lifeboat.Core.Sidebar;
using Lifeboat.Drivers;
using Lifeboat.Pairing;

namespace Lifeboat.Tests;

public class PairingWireTests
{
    [Fact]
    public async Task A_message_is_framed_as_a_32_bit_little_endian_length_and_then_UTF8_JSON()
    {
        using var stream = new MemoryStream();
        var message = new PairingMessage(MessageTypes.Ping, new JsonObject(), id: "p1");
        await MessageFraming.WriteAsync(stream, message.ToUtf8());

        var bytes = stream.ToArray();
        Assert.Equal(bytes.Length - 4, BitConverter.ToInt32(bytes.AsSpan(0, 4)) );
        Assert.Equal([(byte)(bytes.Length - 4), 0, 0, 0], bytes[..4]);
        var json = JsonNode.Parse(Encoding.UTF8.GetString(bytes.AsSpan(4)))!;
        Assert.Equal((1, "ping", "p1"), (json["v"]!.GetValue<int>(), json["type"]!.GetValue<string>(), json["id"]!.GetValue<string>()));

        stream.Position = 0;
        var read = PairingMessage.TryParse(await MessageFraming.ReadAsync(stream));
        Assert.Equal(("ping", "p1"), (read!.Type, read.Id));
        Assert.Null(await MessageFraming.ReadAsync(stream)); // A clean end of the stream.
    }

    [Fact]
    public async Task A_frame_over_the_limit_is_refused_and_a_stream_that_ends_mid_message_is_an_error()
    {
        using var big = new MemoryStream();
        await MessageFraming.WriteAsync(big, new byte[2000]);
        big.Position = 0;
        await Assert.ThrowsAsync<InvalidDataException>(() => MessageFraming.ReadAsync(big, maxBytes: 1000));

        using var cut = new MemoryStream([10, 0, 0, 0, (byte)'{', (byte)'}']);
        await Assert.ThrowsAsync<EndOfStreamException>(() => MessageFraming.ReadAsync(cut));
        using var cutInLength = new MemoryStream([10, 0]);
        await Assert.ThrowsAsync<EndOfStreamException>(() => MessageFraming.ReadAsync(cutInLength));
    }

    [Fact]
    public void A_message_keeps_fields_this_version_does_not_know_and_bad_JSON_is_no_message()
    {
        var message = PairingMessage.TryParse("""{"v":1,"type":"tabs.snapshot","payload":{"windows":[]},"future":{"a":1}}""");
        Assert.NotNull(message);
        Assert.True(message.Extra!.ContainsKey("future"));
        Assert.Contains("\"future\"", message.ToJson());
        Assert.Null(PairingMessage.TryParse("{nope"));
        Assert.Null(PairingMessage.TryParse("[1,2,3]"));
        Assert.Null(PairingMessage.TryParse("""{"v":1}"""));
    }

    [Fact]
    public void A_message_over_900_kB_travels_as_chunks_that_reassemble_in_any_order()
    {
        var text = string.Concat(Enumerable.Range(0, 60_000).Select(i => $"entry-{i:000000}-é☃ "));
        var message = new PairingMessage(MessageTypes.DataReplace, new JsonObject { ["document"] = new JsonObject { ["blob"] = text } }, id: "big");
        Assert.True(message.ToUtf8().Length > PairingProtocol.ChunkThresholdBytes);

        var chunks = Chunking.Split(message);

        Assert.True(chunks.Count > 1);
        Assert.All(chunks, c => Assert.Equal(MessageTypes.DataChunk, c.Type));
        Assert.All(chunks, c => Assert.True(c.ToUtf8().Length <= PairingProtocol.MaxBytesTowardsExtension, c.ToUtf8().Length.ToString()));
        Assert.Single(chunks.Select(c => c.Payload!["transfer"]!.GetValue<string>()).Distinct());
        Assert.Equal(Enumerable.Range(0, chunks.Count), chunks.Select(c => c.Payload!["index"]!.GetValue<int>()));

        var assembler = new ChunkAssembler();
        PairingMessage? whole = null;
        foreach (var chunk in chunks.Reverse())
        {
            Assert.Null(whole);
            whole = assembler.Add(chunk.Payload);
        }
        Assert.NotNull(whole);
        Assert.Equal((MessageTypes.DataReplace, "big"), (whole.Type, whole.Id));
        Assert.Equal(text, whole.Payload!["document"]!["blob"]!.GetValue<string>());

        // A small message is sent as it is.
        var small = new PairingMessage(MessageTypes.Ping, new JsonObject());
        Assert.Same(small, Assert.Single(Chunking.Split(small)));
    }

    [Fact]
    public void A_chunk_that_makes_no_sense_is_dropped_without_harm()
    {
        var assembler = new ChunkAssembler();
        Assert.Null(assembler.Add(null));
        Assert.Null(assembler.Add(new JsonObject { ["transfer"] = "t", ["index"] = 5, ["count"] = 2, ["data"] = "x" }));
        Assert.Null(assembler.Add(new JsonObject { ["transfer"] = "t", ["index"] = 0, ["count"] = 0, ["data"] = "x" }));
        Assert.Null(assembler.Add(new JsonObject { ["transfer"] = "t", ["index"] = 0, ["count"] = 1, ["data"] = "not a message" }));
    }

    [Fact]
    public void The_protocol_names_fifteen_commands_and_the_pipe_is_per_user()
    {
        Assert.Equal(15, CommandNames.All.Count);
        Assert.Equal(15, CommandNames.All.Distinct().Count());
        Assert.Contains("tabs.open", CommandNames.All);
        Assert.Contains("boosts.setAllEnabled", CommandNames.All);
        Assert.Equal("lifeboat-pairing-sam", PairingEndpoints.PipeName("sam"));
        Assert.Equal(@"\\.\pipe\lifeboat-pairing-sam", PairingEndpoints.PipePath("sam"));
        Assert.Equal("com.lifeboat.host", PairingProtocol.HostName);
        Assert.Equal(1, PairingProtocol.Version);
    }

    [Fact]
    public void A_pairing_token_is_32_random_bytes_in_base64url_and_only_its_fingerprint_is_stored()
    {
        var token = PairingTokens.NewToken();
        Assert.Matches("^[A-Za-z0-9_-]{43}$", token);
        Assert.NotEqual(token, PairingTokens.NewToken());

        using var temp = new TempDirectory();
        var store = FilePairingTokenStore.In(temp.Path);
        Assert.False(store.HasAny(BrowserId.Chrome));
        store.Add(BrowserId.Chrome, token);

        var reopened = FilePairingTokenStore.In(temp.Path);
        Assert.True(reopened.IsKnown(BrowserId.Chrome, token));
        Assert.False(reopened.IsKnown(BrowserId.Edge, token));
        Assert.False(reopened.IsKnown(BrowserId.Chrome, PairingTokens.NewToken()));
        Assert.DoesNotContain(token, File.ReadAllText(temp.File(FilePairingTokenStore.FileName)));
        reopened.Forget(BrowserId.Chrome);
        Assert.False(FilePairingTokenStore.In(temp.Path).HasAny(BrowserId.Chrome));
    }
}

public class PairingHandshakeTests
{
    [Fact]
    public async Task The_app_and_the_extension_pair_after_one_confirmation()
    {
        await using var paired = new PairedWorld();
        await paired.World.Session.CompleteSetupAsync([BrowserId.Chrome]);
        // Before the extension is there: links can be opened, tabs cannot be seen, and one action fixes that.
        var before = paired.Session.Connections.Single(c => c.Browser == BrowserId.Chrome);
        Assert.Equal((ConnectionStatus.AccessNeeded, FixKind.InstallExtension), (before.Status, before.Fix!.Kind));

        await using var extension = paired.Connect();
        await extension.HostHelloAsync();
        await extension.HelloAsync(profileHint: "sam@example.com");

        var welcome = await extension.WaitForAsync(MessageTypes.Welcome);
        Assert.Equal(("windows", false, true), (welcome.Payload!["product"]!.GetValue<string>(), welcome.Payload["paired"]!.GetValue<bool>(), welcome.Payload["needsConfirmation"]!.GetValue<bool>()));
        Assert.False(string.IsNullOrEmpty(welcome.Payload["appVersion"]!.GetValue<string>()));
        var confirmed = await extension.WaitForAsync(MessageTypes.PairConfirmed);
        var token = confirmed.Payload!["token"]!.GetValue<string>();
        Assert.Matches("^[A-Za-z0-9_-]{43}$", token);

        Assert.Equal([(BrowserId.Chrome, "sam@example.com")], paired.Confirmation.Asked);
        Assert.Equal("Pair Lifeboat with its extension in Google Chrome?", IPairingConfirmation.Question(paired.Chrome.Descriptor));
        Assert.True(paired.Tokens.IsKnown(BrowserId.Chrome, token));
        await Wait.UntilAsync(() => paired.Server.IsPaired(BrowserId.Chrome), "paired");
        var connection = paired.Server.Connections.Single();
        Assert.Equal((PairingState.Paired, "1.0.0", "sam@example.com", "chrome-extension://abcdefghijklmnopabcdefghijklmnop/"),
            (connection.State, connection.ExtensionVersion, connection.ProfileHint, connection.Origin));
        Assert.True(connection.Capabilities.SplitView);
        Assert.False(connection.Capabilities.UserScripts);
        await Wait.UntilAsync(() => paired.Session.Connections.Single(c => c.Browser == BrowserId.Chrome).Status == ConnectionStatus.Connected, "the connection to read Connected");
        Assert.True(paired.Chrome.IsExtensionConnected);
    }

    [Fact]
    public async Task Confirming_the_pairing_of_a_browser_that_was_never_chosen_connects_it()
    {
        await using var paired = new PairedWorld();
        Assert.Empty(paired.Session.ConnectedBrowsers);
        await using var extension = await paired.PairedExtensionAsync();
        await Wait.UntilAsync(() => paired.Session.ConnectedBrowsers.Contains(BrowserId.Chrome), "Chrome to be connected");
    }

    [Fact]
    public async Task A_stored_token_pairs_again_without_a_question()
    {
        await using var paired = new PairedWorld();
        string token;
        await using (var first = await paired.PairedExtensionAsync()) token = first.Token!;
        await Wait.UntilAsync(() => paired.Server.Connections.Count == 0, "the first connection to close");

        await using var second = paired.Connect();
        second.Token = token;
        var welcome = await second.PairAsync();

        Assert.Equal((true, false), (welcome.Payload!["paired"]!.GetValue<bool>(), welcome.Payload["needsConfirmation"]!.GetValue<bool>()));
        Assert.Single(paired.Confirmation.Asked);
        Assert.Empty(second.Of(MessageTypes.PairConfirmed));
        await Wait.UntilAsync(() => paired.Server.IsPaired(BrowserId.Chrome), "paired again");
    }

    [Fact]
    public async Task A_token_the_app_does_not_know_is_treated_as_no_token()
    {
        await using var paired = new PairedWorld();
        await using var extension = paired.Connect();
        extension.Token = PairingTokens.NewToken();
        var welcome = await extension.PairAsync();
        Assert.True(welcome.Payload!["needsConfirmation"]!.GetValue<bool>());
        Assert.Single(paired.Confirmation.Asked);
    }

    [Fact]
    public async Task When_the_user_says_no_the_extension_is_told_and_one_message_offers_to_pair_again()
    {
        await using var paired = new PairedWorld();
        await paired.Session.CompleteSetupAsync([BrowserId.Chrome]);
        paired.World.AddSpace("Work", "chrome");
        paired.Confirmation.Answer = false;
        await using var extension = paired.Connect();
        await extension.HostHelloAsync();
        await extension.HelloAsync();

        await extension.WaitForAsync(MessageTypes.PairDeclined);

        Assert.Empty(extension.Of(MessageTypes.PairConfirmed));
        Assert.Empty(extension.Of(MessageTypes.DataReplace)); // Nothing is shared with an extension that is not paired.
        Assert.False(paired.Server.IsPaired(BrowserId.Chrome));
        Assert.False(paired.Tokens.HasAny(BrowserId.Chrome));
        var connection = (await paired.Session.RefreshConnectionsAsync()).Single(c => c.Browser == BrowserId.Chrome);
        Assert.Equal((ConnectionStatus.AccessRefused, FixKind.PairAgain), (connection.Status, connection.Fix!.Kind));
        var tree = paired.Session.BuildSidebar();
        Assert.Contains("declined", tree.Problem);
        Assert.Equal(FixKind.PairAgain, tree.Fix!.Kind);

        // The one fix: ask again. This time the user agrees.
        paired.Confirmation.Answer = true;
        Assert.True(await paired.Session.RunFixAsync(tree.Fix));
        await extension.WaitForAsync(MessageTypes.PairConfirmed);
        await Wait.UntilAsync(() => paired.Server.IsPaired(BrowserId.Chrome), "paired after asking again");
        Assert.Equal(2, paired.Confirmation.Asked.Count);
        Assert.Null(paired.Session.BuildSidebar().Problem);
    }

    [Fact]
    public async Task A_hello_from_a_newer_protocol_version_is_refused_with_the_version_error()
    {
        await using var paired = new PairedWorld();
        await using var extension = paired.Connect();
        await extension.HostHelloAsync();
        await extension.HelloAsync(version: 2);

        var result = await extension.WaitForAsync(MessageTypes.Result);

        Assert.Equal((false, "version", "hello-1"), (result.Payload!["ok"]!.GetValue<bool>(), result.Payload["error"]!.GetValue<string>(), result.ReplyTo));
        Assert.Empty(paired.Confirmation.Asked);
        Assert.False(paired.Server.IsPaired(BrowserId.Chrome));
    }

    [Fact]
    public async Task An_extension_whose_origin_is_not_allowed_or_whose_browser_is_unknown_is_not_paired()
    {
        var options = new PairingOptions { AllowedOrigins = new HashSet<string> { "chrome-extension://abcdefghijklmnopabcdefghijklmnop/" } };
        await using var paired = new PairedWorld(options);

        await using var stranger = paired.Connect();
        await stranger.HostHelloAsync("chrome-extension://ponmlkjihgfedcbaponmlkjihgfedcba/");
        await stranger.HelloAsync();
        var refused = await stranger.WaitForAsync(MessageTypes.Welcome);
        Assert.Equal((false, false), (refused.Payload!["paired"]!.GetValue<bool>(), refused.Payload["needsConfirmation"]!.GetValue<bool>()));

        await using var unknown = paired.Connect("vivaldi"); // No driver for it in this world.
        await unknown.HostHelloAsync();
        await unknown.HelloAsync();
        Assert.False((await unknown.WaitForAsync(MessageTypes.Welcome)).Payload!["needsConfirmation"]!.GetValue<bool>());

        Assert.Empty(paired.Confirmation.Asked);

        await using var allowed = paired.Connect();
        await allowed.PairAsync();
        Assert.Single(paired.Confirmation.Asked);
    }

    [Fact]
    public async Task With_pairing_switched_off_no_extension_is_paired_and_none_is_asked_about()
    {
        await using var paired = new PairedWorld();
        paired.Session.SetModuleEnabled(Modules.Pairing, false);
        await using var extension = paired.Connect();
        await extension.HostHelloAsync();
        await extension.HelloAsync();
        var welcome = await extension.WaitForAsync(MessageTypes.Welcome);
        Assert.Equal((false, false), (welcome.Payload!["paired"]!.GetValue<bool>(), welcome.Payload["needsConfirmation"]!.GetValue<bool>()));
        Assert.Empty(paired.Confirmation.Asked);
    }

    [Fact]
    public async Task Messages_before_pairing_are_ignored_and_an_unknown_type_with_an_id_is_answered_unsupported()
    {
        await using var paired = new PairedWorld();
        await paired.Session.CompleteSetupAsync([BrowserId.Chrome]);
        paired.World.AddSpace("Work", "chrome");
        paired.Confirmation.Pending = new TaskCompletionSource<bool>();
        await using var extension = paired.Connect();
        await extension.HostHelloAsync();
        await extension.HelloAsync();
        await extension.WaitForAsync(MessageTypes.Welcome);

        extension.AddWindow(1, (11, "Sneaky", "https://sneaky.example.com/"));
        await extension.SendSnapshotAsync();
        await extension.SendAsync("something.new", new JsonObject(), id: "q1");
        var result = await extension.WaitForAsync(MessageTypes.Result);
        Assert.Equal((false, "unknown", "q1"), (result.Payload!["ok"]!.GetValue<bool>(), result.Payload["error"]!.GetValue<string>(), result.ReplyTo));
        await extension.SendAsync("something.else"); // No id: silently ignored.
        await extension.SendAsync(MessageTypes.DataChanged, new JsonObject { ["document"] = new JsonObject() }, id: "q2");
        var notPaired = await extension.WaitForAsync(MessageTypes.Result, 2);
        Assert.Equal((false, "denied", "q2"), (notPaired.Payload!["ok"]!.GetValue<bool>(), notPaired.Payload["error"]!.GetValue<string>(), notPaired.ReplyTo));
        Assert.Empty(paired.Session.Tabs);
        Assert.Equal(PairingState.AwaitingConfirmation, paired.Server.Connections.Single().State);

        paired.Confirmation.Pending.SetResult(true);
        await extension.WaitForAsync(MessageTypes.PairConfirmed);
        await Wait.UntilAsync(() => paired.Session.Tabs.Count == 1, "the tab to appear once paired");
    }

    [Fact]
    public async Task The_app_pings_and_a_paired_extension_answers()
    {
        await using var paired = new PairedWorld(new PairingOptions { PingInterval = TimeSpan.FromMilliseconds(40) });
        await using var extension = await paired.PairedExtensionAsync();
        await extension.WaitForAsync(MessageTypes.Ping, count: 3);
        Assert.True(paired.Server.IsPaired(BrowserId.Chrome));
        Assert.Equal(TimeSpan.FromSeconds(20), PairingProtocol.PingInterval);
    }
}

/// <summary>E6. Pairing with the app.</summary>
public class E6_Pairing_with_the_app
{
    [Fact]
    public async Task Given_both_are_installed_and_paired_when_the_user_opens_a_tab_in_Chrome_then_it_appears_in_the_apps_sidebar_within_200_ms()
    {
        await using var paired = new PairedWorld();
        await paired.Session.CompleteSetupAsync([BrowserId.Chrome]);
        var work = paired.World.AddSpace("Work", "chrome");
        await using var extension = paired.Connect();
        extension.AddWindow(1, (11, "Docs", "https://docs.example.com/"));
        await extension.PairAsync();
        await Wait.UntilAsync(() => paired.Session.BuildSidebar().Open.Count == 1, "the first snapshot");

        extension.OpenTab(1, "Fresh page", "https://fresh.example.com/");
        var clock = Stopwatch.StartNew();
        await extension.SendSnapshotAsync();
        await Wait.UntilAsync(() => paired.Session.BuildSidebar().Open.Any(t => t.Url == "https://fresh.example.com/"), "the new tab in the sidebar", 200);
        clock.Stop();

        Assert.True(clock.ElapsedMilliseconds < 200, clock.ElapsedMilliseconds + " ms");
        var row = paired.Session.BuildSidebar().Open.Single(t => t.Url == "https://fresh.example.com/");
        Assert.Equal(("Fresh page", BrowserId.Chrome, true), (row.Title, row.Browser, row.IsActive));
        Assert.Equal(work.Id, paired.Session.Tab(row.Ref)!.SpaceId);
    }

    [Fact]
    public async Task Given_the_pair_when_the_app_is_quit_then_the_extensions_side_panel_still_works_with_the_same_data()
    {
        var paired = new PairedWorld();
        await paired.Session.CompleteSetupAsync([BrowserId.Chrome]);
        var work = paired.World.AddSpace("Work", "chrome");
        var pin = paired.World.AddPin(work, "Mail", "https://mail.example.com/");
        await using var extension = await paired.PairedExtensionAsync();
        await extension.SendDocumentAsync(LifeboatDocument.Empty(DateTimeOffset.UnixEpoch));
        await extension.WaitForAsync(MessageTypes.DataReplace);
        paired.World.AddPin(work, "Tracker", "https://tracker.example.com/");
        await Wait.UntilAsync(() => extension.LatestDocument?.Items.Count == 2, "the edit made in the app to reach the extension");
        var appDocument = LifeboatJson.ToNode(paired.Session.Document)!.AsObject();

        await paired.DisposeAsync(); // The app quits.

        await Wait.UntilAsync(() => extension.Closed, "the extension to see the connection end");
        // Everything the extension needs is already its own: the whole document, valid by the shared schema, the same as the app's.
        var held = extension.LatestDocument!;
        Assert.Equal(["Work"], held.Spaces.Select(s => s.Name));
        Assert.Equal(["Mail", "Tracker"], held.Items.OrderBy(i => i.Order).Select(i => i.Title));
        Assert.Equal(pin.Id, held.Items.OrderBy(i => i.Order).First().Id);
        var sent = extension.Of(MessageTypes.DataReplace).Last().Payload!["document"]!.AsObject();
        Assert.False(sent.ContainsKey("archive"));
        using var parsed = System.Text.Json.JsonDocument.Parse(sent.ToJsonString());
        Assert.Null(JsonSchemaLite.Backup.Validate(parsed.RootElement));
        appDocument.Remove("exportedAt");
        sent.Remove("exportedAt");
        sent.Remove("app");
        appDocument.Remove("app");
        JsonAssert.Same(appDocument, sent);
    }

    [Fact]
    public async Task Given_the_extension_is_removed_when_the_app_next_checks_that_browser_then_it_returns_to_working_without_it_and_loses_no_data()
    {
        await using var paired = new PairedWorld();
        await paired.Session.CompleteSetupAsync([BrowserId.Chrome]);
        var work = paired.World.AddSpace("Work", "chrome");
        var pin = paired.World.AddPin(work, "Mail", "https://mail.example.com/");
        var extension = paired.Connect();
        extension.AddWindow(1, (11, "Docs", "https://docs.example.com/"), (12, "News", "https://news.example.com/"));
        await extension.PairAsync();
        await Wait.UntilAsync(() => paired.Session.Tabs.Count == 2, "the tabs");
        var before = LifeboatJson.Serialize(paired.Session.Document);

        await extension.DisposeAsync(); // The extension is removed; Chrome itself keeps running.

        await Wait.UntilAsync(() => paired.Session.Tabs.Count == 0, "the tabs to leave the sidebar");
        var connection = (await paired.Session.RefreshConnectionsAsync()).Single(c => c.Browser == BrowserId.Chrome);
        Assert.Equal((ConnectionStatus.AccessNeeded, FixKind.InstallExtension), (connection.Status, connection.Fix!.Kind));
        Assert.False(paired.Chrome.IsExtensionConnected);
        // No data is lost: the document is untouched, the tabs are remembered rather than archived as closed.
        Assert.Equal(before, LifeboatJson.Serialize(paired.Session.Document));
        Assert.Empty(paired.World.Archive.All());
        Assert.Equal(2, paired.Session.DormantTabs.Count);

        // And the browser still works through launch options: a pinned item opens with a command line.
        paired.Processes.Started.Clear();
        await paired.Session.OpenItemAsync(pin.Id);
        var started = Assert.Single(paired.Processes.Started);
        Assert.Equal((PairedWorld.ChromeExe, "https://mail.example.com/"), (started.FileName, started.Arguments[^1]));

        // Installed again, the same tabs are back in the same Space, with nothing in the archive.
        await using var again = paired.Connect();
        again.Token = extension.Token;
        again.AddWindow(1, (11, "Docs", "https://docs.example.com/"), (12, "News", "https://news.example.com/"));
        await again.PairAsync();
        await Wait.UntilAsync(() => paired.Session.TabsOfSpace(work.Id).Count == 2, "the tabs to come back");
        Assert.Empty(paired.Session.DormantTabs);
        Assert.Empty(paired.World.Archive.All());
    }

    // ---- Requirements of E6 beyond the scenarios ----

    [Fact]
    public async Task When_the_browser_quits_its_tabs_wait_and_the_connection_reads_not_running()
    {
        await using var paired = new PairedWorld();
        await paired.Session.CompleteSetupAsync([BrowserId.Chrome]);
        paired.World.AddSpace("Work", "chrome");
        var extension = paired.Connect();
        extension.AddWindow(1, (11, "Docs", "https://docs.example.com/"));
        await extension.PairAsync();
        await Wait.UntilAsync(() => paired.Session.Tabs.Count == 1, "the tab");

        paired.Processes.SetRunning(PairedWorld.ChromeExe, false);
        await extension.DisposeAsync();

        await Wait.UntilAsync(() => paired.Session.Tabs.Count == 0, "the tabs to leave");
        await Wait.UntilAsync(() => paired.Session.RefreshConnectionsAsync().Result.Single(c => c.Browser == BrowserId.Chrome).Status == ConnectionStatus.NotRunning, "not running");
        Assert.Null(paired.Session.BuildSidebar().Problem);
        Assert.Single(paired.Session.DormantTabs);
        Assert.Empty(paired.World.Archive.All());
    }

    [Fact]
    public async Task At_first_pairing_both_sides_data_are_merged_and_the_extension_gets_one_answer()
    {
        await using var paired = new PairedWorld();
        await paired.Session.CompleteSetupAsync([BrowserId.Chrome]);
        var work = paired.World.AddSpace("Work", "chrome");
        var tracker = paired.World.AddPin(work, "Tracker", "https://tracker.example.com/board");
        await using var extension = await paired.PairedExtensionAsync();
        var replacesBefore = extension.Of(MessageTypes.DataReplace).Count();

        // The extension was used alone before: it has its own Work with the same Tracker pin under other ids, and one more pin.
        using var alone = new World();
        var theirWork = alone.AddSpace("Work", "chrome");
        alone.AddPin(theirWork, "Tracker", "https://tracker.example.com/board/");
        alone.AddPin(theirWork, "Extension only", "https://only.example.com/");
        var theirHome = alone.AddSpace("Home", "edge");
        await extension.SendDocumentAsync(alone.Session.Document);

        await extension.WaitForAsync(MessageTypes.DataReplace, replacesBefore + 1);
        await Task.Delay(150);

        Assert.Equal(replacesBefore + 1, extension.Of(MessageTypes.DataReplace).Count()); // One answer, not an echo as well.
        var document = paired.Session.Document;
        Assert.Equal(["Work", "Home"], document.SpacesInOrder().Select(s => s.Name));
        Assert.Equal(work.Id, document.Spaces.Single(s => s.Name == "Work").Id);
        Assert.Equal(1, document.Items.Count(i => Address.Same(i.Url, "https://tracker.example.com/board")));
        Assert.NotNull(document.Item(tracker.Id));
        Assert.Contains(document.Items, i => i.Title == "Extension only" && i.SpaceId == work.Id);
        Assert.NotNull(document.Space(theirHome.Id));
        JsonAssert.Same(Shape(document), Shape(extension.LatestDocument!));
        Assert.Null(paired.Session.Undo.Latest); // A sync is not something the user did: no Undo entry.
    }

    private static JsonNode Shape(LifeboatDocument d) => new JsonObject
    {
        ["spaces"] = new JsonArray(d.SpacesInOrder().Select(s => (JsonNode)new JsonObject { ["id"] = s.Id, ["name"] = s.Name, ["home"] = s.HomeBrowser }).ToArray()),
        ["items"] = new JsonArray(BackupMerger.InTreeOrder(d).Select(i => (JsonNode)new JsonObject { ["id"] = i.Id, ["title"] = i.Title, ["url"] = i.Url, ["space"] = i.SpaceId }).ToArray()),
        ["tombstones"] = new JsonArray((d.Tombstones ?? []).Select(t => (JsonNode)JsonValue.Create(t.Id)!).Order().ToArray()),
    };

    [Fact]
    public async Task When_both_changed_the_same_item_while_apart_the_later_change_wins()
    {
        await using var paired = new PairedWorld();
        await paired.Session.CompleteSetupAsync([BrowserId.Chrome]);
        var work = paired.World.AddSpace("Work", "chrome");
        var pin = paired.World.AddPin(work, "Mail", "https://mail.example.com/");
        var other = paired.World.AddPin(work, "Docs", "https://docs.example.com/");
        await using var extension = await paired.PairedExtensionAsync();
        await extension.SendDocumentAsync(paired.Session.Document); // First exchange: both now descend from the same document.
        await extension.WaitForAsync(MessageTypes.DataReplace);
        var theirs = extension.LatestDocument!;

        // Apart: the app renames Mail at 09:10; the extension renamed it at 09:20 and renamed Docs at 09:05.
        paired.World.Clock.Advance(TimeSpan.FromMinutes(10));
        var appTime = paired.World.Clock.GetUtcNow();
        paired.Session.Edit(e => ItemEditing.Rename(e, pin.Id, "Mail (app)"));
        paired.Session.Edit(e => ItemEditing.Rename(e, other.Id, "Docs (app)"));
        theirs.Item(pin.Id)!.CustomTitle = "Mail (extension)";
        theirs.Item(pin.Id)!.UpdatedAt = appTime.AddMinutes(10);
        theirs.Item(other.Id)!.CustomTitle = "Docs (extension)";
        theirs.Item(other.Id)!.UpdatedAt = appTime.AddMinutes(-5);
        paired.World.Clock.Advance(TimeSpan.FromMinutes(20));
        await extension.SendDocumentAsync(theirs);
        await Wait.UntilAsync(() => paired.Session.Document.Item(pin.Id)!.CustomTitle == "Mail (extension)", "the later change to win in the app");
        await Wait.UntilAsync(() => extension.LatestDocument!.Item(pin.Id)!.CustomTitle == "Mail (extension)", "the merged document to reach the extension");

        Assert.Equal("Mail (extension)", paired.Session.Document.Item(pin.Id)!.CustomTitle);
        Assert.Equal("Docs (app)", paired.Session.Document.Item(other.Id)!.CustomTitle);
        Assert.Equal("Mail (extension)", extension.LatestDocument!.Item(pin.Id)!.CustomTitle);
        Assert.Equal("Docs (app)", extension.LatestDocument!.Item(other.Id)!.CustomTitle);
    }

    [Fact]
    public async Task A_Space_deleted_on_the_other_side_has_its_open_tabs_archived_first_and_nothing_is_deleted_without_an_archive_entry()
    {
        await using var paired = new PairedWorld();
        await paired.Session.CompleteSetupAsync([BrowserId.Chrome]);
        var keep = paired.World.AddSpace("Keep", "chrome");
        var doomed = paired.World.AddSpace("Doomed", "chrome");
        var pin = paired.World.AddPin(doomed, "Board", "https://tracker.example.com/board");
        await using var extension = paired.Connect();
        extension.AddWindow(1, (11, "Kept", "https://kept.example.com/"));
        await extension.PairAsync();
        await extension.SendDocumentAsync(paired.Session.Document);
        await extension.WaitForAsync(MessageTypes.DataReplace);
        await Wait.UntilAsync(() => paired.Session.Tabs.Count == 1, "the first tab");
        await paired.Session.ActivateSpaceAsync(doomed.Id);
        await paired.Session.OpenAddressAsync("https://doomed.example.com/one");
        await paired.Session.OpenAddressAsync("https://doomed.example.com/two");
        await Wait.UntilAsync(() => paired.Session.TabsOfSpace(doomed.Id).Count == 2, "the Space's two tabs");

        // The extension deletes the Space: tombstones for it and its pin, later than their last change.
        var theirs = extension.LatestDocument!;
        paired.World.Clock.Advance(TimeSpan.FromMinutes(5));
        var deletedAt = paired.World.Clock.GetUtcNow();
        theirs.Spaces.RemoveAll(s => s.Id == doomed.Id);
        theirs.Items.RemoveAll(i => i.Id == pin.Id);
        theirs.Tombstones = [.. theirs.Tombstones ?? [], new Tombstone { Id = doomed.Id, DeletedAt = deletedAt }, new Tombstone { Id = pin.Id, DeletedAt = deletedAt }];
        paired.World.Clock.Advance(TimeSpan.FromMinutes(1));
        await extension.SendDocumentAsync(theirs);

        await Wait.UntilAsync(() => paired.Session.Document.Space(doomed.Id) is null, "the Space to go");
        await Wait.UntilAsync(() => paired.World.Archive.Count() == 2, "its tabs to be in the archive");
        Assert.Null(paired.Session.Document.Item(pin.Id));
        Assert.NotNull(paired.Session.Document.Space(keep.Id));
        Assert.Equal(["https://doomed.example.com/one", "https://doomed.example.com/two"], paired.World.Archive.All().Select(e => e.Url).Order());
        Assert.All(paired.World.Archive.All(), e => Assert.Equal((ArchiveReason.SpaceDeleted, "Doomed"), (e.Reason, e.SpaceName)));
        await Wait.UntilAsync(() => paired.Session.Tabs.Count == 1, "the Space's tabs to be closed");
        Assert.Contains(extension.Commands, c => c.Name == CommandNames.TabsClose);
    }

    [Fact]
    public async Task A_document_that_is_damaged_or_from_a_newer_version_is_not_merged()
    {
        await using var paired = new PairedWorld();
        await paired.Session.CompleteSetupAsync([BrowserId.Chrome]);
        paired.World.AddSpace("Work", "chrome");
        await using var extension = await paired.PairedExtensionAsync();
        var before = LifeboatJson.Serialize(paired.Session.Document);
        var errors = new List<Exception>();
        paired.Server.Error += errors.Add;

        await extension.SendAsync(MessageTypes.DataChanged, new JsonObject { ["document"] = JsonNode.Parse(Fixtures.Bytes("backup", "newer-version.lifeboat.json")) });
        await extension.SendAsync(MessageTypes.DataChanged, new JsonObject { ["document"] = JsonNode.Parse(Fixtures.Bytes("backup", "damaged-dangling-space.lifeboat.json")) });
        await extension.SendAsync(MessageTypes.DataChanged, new JsonObject { ["document"] = "not a document" });
        await extension.SendAsync("marker", id: "m");
        await extension.WaitForAsync(MessageTypes.Result);
        await Wait.UntilAsync(() => errors.Count == 2, "the two refused documents to be reported");

        Assert.Equal(before, LifeboatJson.Serialize(paired.Session.Document));
        Assert.True(paired.Server.IsPaired(BrowserId.Chrome)); // The connection survives a bad message.
    }

    [Fact]
    public async Task A_document_over_900_kB_reaches_the_extension_in_chunks_and_comes_back_the_same_way()
    {
        await using var paired = new PairedWorld();
        await paired.Session.CompleteSetupAsync([BrowserId.Chrome]);
        var work = paired.World.AddSpace("Work", "chrome");
        paired.Session.Edit(e =>
        {
            for (var i = 0; i < 4500; i++) ItemEditing.AddPin(e, work.Id, $"https://site{i}.example.com/a/rather/long/path/to/make/the/document/large/{i}", $"Pinned page number {i} with a long descriptive title");
        });
        Assert.True(LifeboatJson.SerializeToUtf8(paired.Session.Document).Length > PairingProtocol.ChunkThresholdBytes);

        await using var extension = await paired.PairedExtensionAsync();
        await extension.SendDocumentAsync(LifeboatDocument.Empty(DateTimeOffset.UnixEpoch));
        await extension.WaitForAsync(MessageTypes.DataReplace);

        Assert.Equal(4500, extension.LatestDocument!.Items.Count);
        Assert.True(extension.FramesReceived > 4, extension.FramesReceived.ToString());

        // And the other way: the extension's copy, with one more pin, is sent in chunks and merged.
        var theirs = extension.LatestDocument!;
        theirs.Items.Add(new Item { Id = LifeboatJson.NewId(), Kind = ItemKind.Pin, SpaceId = work.Id, Title = "One more", Url = "https://one-more.example.com/", Order = 9_999_999, UpdatedAt = paired.World.Clock.GetUtcNow() });
        await extension.SendDocumentAsync(theirs);
        await Wait.UntilAsync(() => paired.Session.Document.Items.Count == 4501, "the chunked document to be merged", 15000);
    }

    [Fact]
    public async Task What_the_extension_archives_is_added_to_the_apps_archive_once()
    {
        await using var paired = new PairedWorld();
        await using var extension = await paired.PairedExtensionAsync();
        var entry = new JsonObject
        {
            ["id"] = "11111111-2222-4333-8444-555555555555", ["title"] = "Archived there", ["url"] = "https://there.example.com/", ["spaceId"] = null,
            ["spaceName"] = "Work", ["browser"] = "chrome", ["closedAt"] = "2026-11-20T08:00:00Z", ["reason"] = "auto",
        };

        await extension.SendAsync(MessageTypes.ArchiveAdded, new JsonObject { ["entries"] = new JsonArray(entry.DeepClone(), new JsonObject { ["id"] = "broken" }) });
        await extension.SendAsync(MessageTypes.ArchiveAdded, new JsonObject { ["entries"] = new JsonArray(entry.DeepClone()) });

        await Wait.UntilAsync(() => paired.World.Archive.Count() == 1, "the entry");
        await Task.Delay(100);
        var stored = Assert.Single(paired.World.Archive.All());
        Assert.Equal(("Archived there", "https://there.example.com/", ArchiveReason.Auto, "Work"), (stored.Title, stored.Url, stored.Reason, stored.SpaceName));
    }

    [Fact]
    public async Task A_link_the_extension_routed_and_the_media_it_plays_are_reported_to_the_shell()
    {
        await using var paired = new PairedWorld();
        await using var extension = paired.Connect();
        extension.AddWindow(1, (34, "Song", "https://music.example.com/"));
        await extension.PairAsync();
        var routed = new List<LinkRoutedReport>();
        paired.Server.LinkRouted += routed.Add;
        var featureChanges = 0;
        paired.Chrome.FeaturesChanged += () => Interlocked.Increment(ref featureChanges);

        await extension.SendAsync(MessageTypes.LinkRouted, new JsonObject
        {
            ["url"] = "https://zoom.us/j/1", ["tabId"] = 34, ["destination"] = new JsonObject { ["kind"] = "space", ["value"] = "space-1" },
        });
        await extension.SendAsync(MessageTypes.MediaState, new JsonObject
        {
            ["players"] = new JsonArray(new JsonObject
            {
                ["tabId"] = 34, ["title"] = "A song", ["artist"] = "A band", ["playing"] = true, ["muted"] = false, ["hasNext"] = true,
                ["hasPrevious"] = false, ["canPictureInPicture"] = false, ["inPictureInPicture"] = false,
            }),
        });

        await Wait.UntilAsync(() => routed.Count == 1 && paired.Chrome.Players.Count == 1, "the reports");
        Assert.Equal(new LinkRoutedReport(BrowserId.Chrome, "https://zoom.us/j/1", "34", "space", "space-1"), routed[0]);
        var player = paired.Chrome.Players.Single();
        Assert.Equal(("A song", "A band", true, true), (player.Title, player.Artist, player.Playing, player.HasNext));
        Assert.Equal(new TabRef(BrowserId.Chrome, "1", "34"), player.Tab);
        Assert.True(featureChanges > 0);
    }
}

/// <summary>The driver backed by a paired extension: every operation of the driver contract and every command of the protocol.</summary>
public class ExtensionDriverTests
{
    private static async Task<(PairedWorld Paired, FakeExtension Extension)> ReadyAsync()
    {
        var paired = new PairedWorld();
        await paired.Session.CompleteSetupAsync([BrowserId.Chrome]);
        var extension = paired.Connect();
        extension.AddWindow(1, (11, "Docs", "https://docs.example.com/"), (12, "News", "https://news.example.com/"));
        await extension.PairAsync();
        await Wait.UntilAsync(() => paired.Chrome.SnapshotAsync().Result.Windows.Count == 1, "the first snapshot");
        return (paired, extension);
    }

    [Fact]
    public async Task The_snapshot_is_what_the_extension_reported_with_windows_frames_and_hints()
    {
        var (paired, extension) = await ReadyAsync();
        await using var _ = paired;
        await using var __ = extension;
        var popup = extension.AddWindow(2, (21, "Popup", "https://popup.example.com/"));
        popup["type"] = "popup";
        popup["state"] = "minimized";
        popup["tabs"]![0]!["spaceId"] = "space-1";
        popup["tabs"]![0]!["itemId"] = "item-1";
        popup["tabs"]![0]!["audible"] = true;
        popup["tabs"]![0]!["lastViewed"] = "2026-11-20T08:30:00Z";
        await extension.SendSnapshotAsync();
        await Wait.UntilAsync(() => paired.Chrome.SnapshotAsync().Result.Windows.Count == 2, "the second window");

        var snapshot = await paired.Chrome.SnapshotAsync();

        Assert.True(snapshot.IsRunning);
        var normal = snapshot.Windows.Single(w => w.Ref.Id == "1");
        Assert.Equal((WindowKind.Normal, new WindowFrame(0, 0, 1280, 800), false, false), (normal.Kind, normal.Frame, normal.IsFrontmost, normal.IsMinimized));
        Assert.Equal([new TabRef(BrowserId.Chrome, "1", "11"), new TabRef(BrowserId.Chrome, "1", "12")], normal.Tabs.Select(t => t.Ref));
        Assert.Equal([false, true], normal.Tabs.Select(t => t.IsActive));
        var app = snapshot.Windows.Single(w => w.Ref.Id == "2");
        Assert.Equal((WindowKind.App, true, true), (app.Kind, app.IsFrontmost, app.IsMinimized));
        var hints = app.Tabs.Single().Hints!;
        Assert.Equal(("space-1", "item-1", true, new DateTimeOffset(2026, 11, 20, 8, 30, 0, TimeSpan.Zero)), (hints.SpaceId, hints.ItemId, hints.Audible, hints.LastViewed!.Value));
        Assert.Equal(AccessStatus.Granted, await paired.Chrome.GetAccessStatusAsync());
    }

    [Fact]
    public async Task Every_driver_operation_sends_its_command_with_the_arguments_the_protocol_names()
    {
        var (paired, extension) = await ReadyAsync();
        await using var _ = paired;
        await using var __ = extension;
        var chrome = paired.Chrome;
        var tab = new TabRef(BrowserId.Chrome, "1", "11");
        var other = new TabRef(BrowserId.Chrome, "1", "12");
        var window = new WindowRef(BrowserId.Chrome, "1");

        await chrome.FocusAsync(tab);
        await chrome.FocusAsync(window);
        await chrome.NavigateAsync(tab, new Uri("https://elsewhere.example.com/"));
        await chrome.SetFrameAsync(new WindowFrame(5, 6, 700, 500), window);
        await chrome.ActivateSpaceAsync("space-1");
        await chrome.MoveTabAsync(tab, null, 3, "space-2");
        await chrome.ControlMediaAsync(tab, MediaAction.Pause);
        await chrome.OpenPeekAsync(tab, new Uri("https://peek.example.com/"));
        await chrome.CreateSplitAsync(tab, other);
        await chrome.SwapSplitAsync(tab);
        await chrome.RemoveSplitAsync(tab);
        await chrome.SetBoostEnabledAsync("boost-1", false);
        await chrome.SetAllBoostsEnabledAsync(false);
        var opened = await chrome.OpenAsync(new OpenRequest(new Uri("https://new.example.com/"), Placement: new OpenPlacement.Tab(window), Activate: false), "space-1", "item-1");
        await chrome.CloseAsync(other);

        string Args(string name) => extension.Commands.Single(c => c.Name == name).Args.ToJsonString();
        Assert.Equal(CommandNames.All.Order(), extension.Commands.Select(c => c.Name).Distinct().Order()); // All fifteen.
        Assert.Equal("""{"tabId":11}""", Args(CommandNames.TabsFocus));
        Assert.Equal("""{"windowId":1}""", Args(CommandNames.WindowsFocus));
        Assert.Equal("""{"tabId":11,"url":"https://elsewhere.example.com/"}""", Args(CommandNames.TabsNavigate));
        Assert.Equal("""{"windowId":1,"frame":{"x":5,"y":6,"width":700,"height":500}}""", Args(CommandNames.WindowsSetFrame));
        Assert.Equal("""{"spaceId":"space-1"}""", Args(CommandNames.SpacesActivate));
        Assert.Equal("""{"tabId":11,"windowId":1,"index":3,"spaceId":"space-2"}""", Args(CommandNames.TabsMove));
        Assert.Equal("""{"tabId":11,"action":"pause"}""", Args(CommandNames.MediaControl));
        Assert.Equal("""{"tabId":11,"url":"https://peek.example.com/"}""", Args(CommandNames.PeekOpen));
        Assert.Equal("""{"tabId":11,"withTabId":12}""", Args(CommandNames.SplitCreate));
        Assert.Equal("""{"tabId":11}""", Args(CommandNames.SplitSwap));
        Assert.Equal("""{"tabId":11}""", Args(CommandNames.SplitRemove));
        Assert.Equal("""{"id":"boost-1","enabled":false}""", Args(CommandNames.BoostsSetEnabled));
        Assert.Equal("""{"enabled":false}""", Args(CommandNames.BoostsSetAllEnabled));
        Assert.Equal("""{"url":"https://new.example.com/","windowId":1,"active":false,"spaceId":"space-1","itemId":"item-1","newWindow":false}""", Args(CommandNames.TabsOpen));
        Assert.Equal("""{"tabIds":[12]}""", Args(CommandNames.TabsClose));
        Assert.Equal("1", opened.Window!.Value.Id);
        Assert.NotNull(opened.Tab);
        Assert.Empty(paired.Processes.Started); // None of it needed a command line.
    }

    [Fact]
    public async Task Closing_a_window_closes_its_tabs_in_one_command()
    {
        var (paired, extension) = await ReadyAsync();
        await using var _ = paired;
        await using var __ = extension;

        await paired.Chrome.CloseAsync(new WindowRef(BrowserId.Chrome, "1"));

        Assert.Equal("""{"tabIds":[11,12]}""", extension.Commands.Single().Args.ToJsonString());
        await Wait.UntilAsync(() => paired.Chrome.SnapshotAsync().Result.Windows.Count == 0, "the window to go");
        // A window nobody reported is not there to close: no command is sent for it.
        Assert.Equal(DriverErrorKind.WindowNotFound, (await Assert.ThrowsAsync<DriverException>(() => paired.Chrome.CloseAsync(new WindowRef(BrowserId.Chrome, "77")))).Kind);
        Assert.Single(extension.Commands);
    }

    [Fact]
    public async Task A_command_the_extension_refuses_or_never_answers_is_a_driver_error()
    {
        var (paired, extension) = await ReadyAsync();
        await using var _ = paired;
        await using var __ = extension;
        var tab = new TabRef(BrowserId.Chrome, "1", "11");

        extension.Failing[CommandNames.SplitCreate] = "unsupported";
        Assert.Equal(DriverErrorKind.Unsupported, (await Assert.ThrowsAsync<DriverException>(() => paired.Chrome.CreateSplitAsync(tab, tab))).Kind);
        extension.Failing[CommandNames.TabsFocus] = "tabNotFound";
        Assert.Equal(DriverErrorKind.TabNotFound, (await Assert.ThrowsAsync<DriverException>(() => paired.Chrome.FocusAsync(tab))).Kind);
        extension.Failing[CommandNames.TabsNavigate] = "something odd";
        Assert.Equal(DriverErrorKind.Failed, (await Assert.ThrowsAsync<DriverException>(() => paired.Chrome.NavigateAsync(tab, new Uri("https://x.example.com/")))).Kind);

        extension.AnswersCommands = false;
        var clock = Stopwatch.StartNew();
        Assert.Equal(DriverErrorKind.TimedOut, (await Assert.ThrowsAsync<DriverException>(() => paired.Chrome.ControlMediaAsync(tab, MediaAction.Play))).Kind);
        Assert.True(clock.Elapsed < TimeSpan.FromSeconds(4));
    }

    [Fact]
    public async Task A_mini_window_and_a_named_profile_are_opened_with_launch_options_even_when_paired()
    {
        var (paired, extension) = await ReadyAsync();
        await using var _ = paired;
        await using var __ = extension;

        var mini = await paired.Chrome.OpenAsync(new OpenRequest(new Uri("https://article.example.com/"), Placement: new OpenPlacement.MiniWindow(new WindowFrame(100, 80, 520, 720))));
        var profile = await paired.Chrome.OpenAsync(new OpenRequest(new Uri("https://intranet.example.com/"), Profile: "Profile 1"));

        Assert.Equal((null, null), (mini.Tab, mini.Window));
        Assert.Equal((null, null), (profile.Tab, profile.Window));
        Assert.Empty(extension.Commands);
        Assert.Equal(
            [
                (PairedWorld.ChromeExe, "--app=https://article.example.com/ --window-size=520,720 --window-position=100,80"),
                (PairedWorld.ChromeExe, "--profile-directory=Profile 1 https://intranet.example.com/"),
            ],
            paired.Processes.Started.Select(s => (s.FileName, string.Join(' ', s.Arguments))));
    }

    [Fact]
    public async Task Without_an_extension_everything_that_opens_still_works_and_everything_that_needs_tabs_says_why_not()
    {
        await using var paired = new PairedWorld();
        var chrome = paired.Chrome;

        Assert.Equal(AccessStatus.NotDetermined, await chrome.GetAccessStatusAsync());
        Assert.True(await chrome.IsInstalledAsync());
        Assert.True(await chrome.IsRunningAsync());
        // Running, but nothing reports its tabs: the driver says so rather than claiming there are none.
        Assert.Equal(DriverErrorKind.AccessNotDetermined, (await Assert.ThrowsAsync<DriverException>(() => chrome.SnapshotAsync())).Kind);
        await chrome.OpenAsync(new OpenRequest(new Uri("https://example.com/a")));
        await chrome.OpenAsync(new OpenRequest(new Uri("https://example.com/b"), Placement: new OpenPlacement.NewWindow()));
        Assert.Equal(["https://example.com/a", "--new-window https://example.com/b"], paired.Processes.Started.Select(s => string.Join(' ', s.Arguments)));

        var error = await Assert.ThrowsAsync<DriverException>(() => chrome.FocusAsync(new TabRef(BrowserId.Chrome, "1", "11")));
        Assert.Equal(DriverErrorKind.AccessNotDetermined, error.Kind);
        Assert.False(chrome.IsExtensionConnected);

        // Edge is installed but not running, and has never been paired.
        Assert.False(await paired.Edge.IsRunningAsync());
        Assert.Equal(new BrowserSnapshot(BrowserId.Edge, false, []), await paired.Edge.SnapshotAsync());
        await paired.Edge.LaunchAsync();
        Assert.True(await paired.Edge.IsRunningAsync());
    }

    [Fact]
    public async Task The_session_over_a_paired_extension_opens_a_pinned_item_once_and_links_it_to_its_tab()
    {
        var (paired, extension) = await ReadyAsync();
        await using var _ = paired;
        await using var __ = extension;
        var work = paired.World.AddSpace("Work", "chrome");
        var pin = paired.World.AddPin(work, "Mail", "https://mail.example.com/");
        await Wait.UntilAsync(() => paired.Session.TabsOfSpace(work.Id).Count == 2, "the tabs to join the Space");

        var tab = await paired.Session.OpenItemAsync(pin.Id);
        var again = await paired.Session.OpenItemAsync(pin.Id);

        Assert.NotNull(tab);
        Assert.Equal(tab, again);
        var open = Assert.Single(extension.Commands, c => c.Name == CommandNames.TabsOpen);
        Assert.Equal((work.Id, pin.Id, 1), (open.Args["spaceId"]!.GetValue<string>(), open.Args["itemId"]!.GetValue<string>(), open.Args["windowId"]!.GetValue<int>()));
        await Wait.UntilAsync(() => paired.Session.TabOfItem(pin.Id)?.Ref == tab, "the item to be linked to its tab");
        Assert.True(paired.Session.BuildSidebar().Pinned.Single().IsOpen);
        Assert.Empty(paired.Processes.Started);
    }

    [Fact]
    public async Task Two_profiles_of_one_browser_each_with_the_extension_share_one_driver()
    {
        await using var paired = new PairedWorld();
        await paired.Session.CompleteSetupAsync([BrowserId.Chrome]);
        await using var personal = paired.Connect();
        personal.AddWindow(1, (11, "Personal", "https://personal.example.com/"));
        await personal.PairAsync("personal");
        var company = paired.Connect();
        company.Token = personal.Token;
        company.AddWindow(2, (21, "Company", "https://company.example.com/"));
        await company.PairAsync("company");

        await Wait.UntilAsync(() => paired.Chrome.SnapshotAsync().Result.Windows.Count == 2, "both profiles' windows");
        await paired.Chrome.FocusAsync(new TabRef(BrowserId.Chrome, "2", "21"));
        Assert.Single(company.Commands);
        Assert.Empty(personal.Commands);
        Assert.Equal(2, paired.Server.Connections.Count);

        await company.DisposeAsync();
        await Wait.UntilAsync(() => paired.Chrome.SnapshotAsync().Result.Windows.Count == 1, "the company profile's windows to go");
        Assert.True(paired.Chrome.IsExtensionConnected);
        Assert.Equal(AccessStatus.Granted, await paired.Chrome.GetAccessStatusAsync());
    }

    [Fact]
    public async Task Unpairing_forgets_the_token_and_closes_the_connection()
    {
        await using var paired = new PairedWorld();
        await using var extension = await paired.PairedExtensionAsync();

        await paired.Server.UnpairAsync(BrowserId.Chrome);

        await Wait.UntilAsync(() => extension.Closed, "the connection to close");
        Assert.False(paired.Tokens.HasAny(BrowserId.Chrome));
        Assert.False(paired.Server.IsPaired(BrowserId.Chrome));
    }
}

public class HostRelayTests
{
    /// <summary>Read one frame, or fail the test after five seconds instead of waiting for ever.</summary>
    private static async Task<byte[]?> Read(Stream stream) => await MessageFraming.ReadAsync(stream).WaitAsync(TimeSpan.FromSeconds(5));

    private static (HostRelay Relay, Stream Extension, Task Running, CancellationTokenSource Stop) Start(Func<CancellationToken, Task<Stream?>> connect, HostRelayOptions? options = null)
    {
        var (browserSide, hostSide) = DuplexStream.CreatePair();
        var relay = new HostRelay(hostSide, hostSide, connect, options ?? new HostRelayOptions { RetryInterval = TimeSpan.FromMilliseconds(30), Origin = "chrome-extension://abcdefghijklmnopabcdefghijklmnop/" });
        var stop = new CancellationTokenSource();
        return (relay, browserSide, Task.Run(() => relay.RunAsync(stop.Token)), stop);
    }

    [Fact]
    public async Task The_host_relays_both_ways_and_says_first_which_browser_and_extension_it_speaks_for()
    {
        var listener = new InMemoryPairingListener();
        var (_, extension, running, stop) = Start(_ => Task.FromResult<Stream?>(listener.Connect()));
        await using var app = await listener.AcceptAsync();

        var hello = PairingMessage.TryParse(await Read(app))!;
        Assert.Equal((MessageTypes.HostHello, "chrome", "chrome-extension://abcdefghijklmnopabcdefghijklmnop/"),
            (hello.Type, hello.Payload!["browser"]!.GetValue<string>(), hello.Payload["origin"]!.GetValue<string>()));

        await MessageFraming.WriteAsync(extension, new PairingMessage(MessageTypes.Hello, new JsonObject { ["browser"] = "chrome" }, id: "h").ToUtf8());
        Assert.Equal((MessageTypes.Hello, "h"), PairingMessage.TryParse(await Read(app)) is { } m ? (m.Type, m.Id) : default);
        await MessageFraming.WriteAsync(app, new PairingMessage(MessageTypes.Welcome, new JsonObject { ["paired"] = true }).ToUtf8());
        Assert.Equal(MessageTypes.Welcome, PairingMessage.TryParse(await Read(extension))!.Type);

        // The browser closes the host's input: the host ends, and the app sees the connection close.
        await extension.DisposeAsync();
        await running.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Null(await Read(app));
        stop.Dispose();
    }

    [Fact]
    public async Task While_the_app_is_not_running_the_host_says_so_keeps_what_the_extension_sent_and_delivers_it_when_the_app_starts()
    {
        var listener = new InMemoryPairingListener();
        var appRunning = false;
        var (_, extension, running, stop) = Start(_ => Task.FromResult<Stream?>(appRunning ? listener.Connect() : null));

        var notRunning = PairingMessage.TryParse(await Read(extension))!;
        Assert.Equal(MessageTypes.HostAppNotRunning, notRunning.Type);
        await MessageFraming.WriteAsync(extension, new PairingMessage(MessageTypes.Hello, new JsonObject { ["browser"] = "chrome" }, id: "h").ToUtf8());

        appRunning = true;
        await using var app = await listener.AcceptAsync().WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal(MessageTypes.HostHello, PairingMessage.TryParse(await Read(app))!.Type);
        Assert.Equal(MessageTypes.Hello, PairingMessage.TryParse(await Read(app))!.Type);

        await stop.CancelAsync();
        await running.WaitAsync(TimeSpan.FromSeconds(5));
        stop.Dispose();
    }

    [Fact]
    public async Task When_the_app_quits_the_host_exits_so_that_the_extensions_port_disconnects()
    {
        var listener = new InMemoryPairingListener();
        var connects = 0;
        var (_, extension, running, stop) = Start(_ =>
        {
            Interlocked.Increment(ref connects);
            return Task.FromResult<Stream?>(listener.Connect());
        });
        var app = await listener.AcceptAsync();
        Assert.Equal(MessageTypes.HostHello, PairingMessage.TryParse(await Read(app))!.Type);

        await app.DisposeAsync(); // The app quits.

        // "When either end closes, the host exits": the browser then tells the extension its port is gone,
        // and the extension starts a new host when it tries again.
        await running.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal(1, connects);
        await extension.DisposeAsync();
        stop.Dispose();
    }

    [Theory]
    [InlineData("chrome.exe", null, "chrome")]
    [InlineData("msedge.exe", null, "edge")]
    [InlineData("brave.exe", null, "brave")]
    [InlineData("vivaldi.exe", null, "vivaldi")]
    [InlineData("opera.exe", null, "opera")]
    [InlineData("chrome.exe", @"C:\Program Files\Google\Chrome Beta\Application\chrome.exe", "chrome-beta")]
    [InlineData("chrome.exe", @"C:\Program Files\Google\Chrome Dev\Application\chrome.exe", "chrome-dev")]
    [InlineData("chrome.exe", @"C:\Users\sam\AppData\Local\Google\Chrome SxS\Application\chrome.exe", "chrome-canary")]
    [InlineData("chrome.exe", @"C:\Users\sam\AppData\Local\Chromium\Application\chrome.exe", "chromium")]
    [InlineData("explorer.exe", null, "chrome")]
    public void The_host_names_the_browser_that_started_it_from_its_parent_processes(string name, string? path, string expected) =>
        Assert.Equal(expected, HostRelay.BrowserFromProcessNames(["cmd.exe", name, "explorer.exe"], path is null ? null : ["", path, ""]));

    [Fact]
    public async Task The_whole_chain_extension_host_socket_app_pairs_over_a_Unix_socket()
    {
        using var temp = new TempDirectory();
        // A short path: a Unix socket path has a small length limit.
        var socketPath = Path.Combine(Path.GetTempPath(), "lb-" + Guid.NewGuid().ToString("N")[..8] + ".sock");
        try
        {
            using var world = new World();
            var launchers = Lifeboat.Launch.WindowsBrowsers.CreateLaunchers(new Lifeboat.Launch.FakeRegistry(),
                new Lifeboat.Launch.FakeFileSystem().AddFile(PairedWorld.ChromeExe), Lifeboat.Launch.FakeEnvironment.Typical(), new Lifeboat.Launch.FakeProcessRunner());
            var chrome = new ExtensionBrowserDriver(launchers.Single(l => l.Browser.Id == BrowserId.Chrome));
            world.Session.AddDriver(chrome);
            await using var listener = new UnixSocketPairingListener(socketPath);
            await using var server = new PairingServer(world.Session, listener, new FakeConfirmation(true), new InMemoryPairingTokenStore(), [chrome]);
            server.Start();

            var (_, browserSide, running, stop) = Start(ct => PairingEndpoints.ConnectToUnixSocketAsync(socketPath, ct));
            await using var extension = new FakeExtension(browserSide);
            extension.AddWindow(1, (11, "Docs", "https://docs.example.com/"));
            await extension.HelloAsync();
            await extension.WaitForAsync(MessageTypes.PairConfirmed);
            await Wait.UntilAsync(() => server.IsPaired(BrowserId.Chrome), "paired through the host");
            Assert.Equal("chrome-extension://abcdefghijklmnopabcdefghijklmnop/", server.Connections.Single().Origin);
            await Wait.UntilAsync(() => world.Session.Tabs.Count == 1, "the tab reported through the host");

            await stop.CancelAsync();
            await running.WaitAsync(TimeSpan.FromSeconds(5));
            stop.Dispose();
        }
        finally
        {
            File.Delete(socketPath);
        }
    }

    [Fact]
    public async Task The_named_pipe_listener_accepts_a_client_and_carries_frames_both_ways()
    {
        var name = "lb-" + Guid.NewGuid().ToString("N")[..8]; // Short: on Unix a pipe is a socket file, and its path has a small limit.
        await using var listener = new NamedPipePairingListener(name);
        var accepting = listener.AcceptAsync();
        await using var client = await PairingEndpoints.ConnectToPipeAsync(name, TimeSpan.FromSeconds(5));
        Assert.NotNull(client);
        await using var server = await accepting.WaitAsync(TimeSpan.FromSeconds(5));

        // Each side writes before the other reads: the pipe must hold a message (on Windows it holds
        // nothing unless the server asks for buffers, and then this write would wait forever).
        await MessageFraming.WriteAsync(client, new PairingMessage(MessageTypes.Hello, new JsonObject(), id: "a").ToUtf8()).WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal("a", PairingMessage.TryParse(await Read(server))!.Id);
        await MessageFraming.WriteAsync(server, new PairingMessage(MessageTypes.Welcome, new JsonObject(), id: "b").ToUtf8()).WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal("b", PairingMessage.TryParse(await Read(client))!.Id);

        Assert.Null(await PairingEndpoints.ConnectToPipeAsync("lb-none-" + Guid.NewGuid().ToString("N")[..8], TimeSpan.FromMilliseconds(200)));
    }
}
