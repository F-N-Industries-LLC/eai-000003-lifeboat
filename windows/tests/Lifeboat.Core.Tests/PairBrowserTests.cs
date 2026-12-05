using System.Text.Json.Nodes;
using Lifeboat.Drivers;
using Lifeboat.Pairing;

namespace Lifeboat.Tests;

/// <summary>
/// Review finding 24. pairing-protocol.md, Handshake step 1: the pair's browser is
/// host.hello.browser when the host named one other than its fallback "chrome"; otherwise it is
/// hello.browser, and "chrome" if neither names one. The origin, not the browser id, authorises a
/// connection, and a token stored for the same pair under another browser id is still accepted.
/// </summary>
public sealed class PairBrowserTests : IAsyncDisposable
{
    private const string ChromiumExe = @"C:\Users\sam\AppData\Local\Chromium\Application\chrome.exe";
    private const string Origin = "chrome-extension://abcdefghijklmnopabcdefghijklmnop/";

    private readonly World _world = new();
    private readonly InMemoryPairingListener _listener = new();
    private readonly FakeConfirmation _confirmation = new(true);
    private readonly InMemoryPairingTokenStore _tokens = new();
    private readonly PairingServer _server;

    public PairBrowserTests()
    {
        var files = new Lifeboat.Launch.FakeFileSystem().AddFile(PairedWorld.ChromeExe).AddFile(PairedWorld.EdgeExe).AddFile(ChromiumExe);
        var launchers = Lifeboat.Launch.WindowsBrowsers.CreateLaunchers(new Lifeboat.Launch.FakeRegistry(), files,
            Lifeboat.Launch.FakeEnvironment.Typical(), new Lifeboat.Launch.FakeProcessRunner());
        var drivers = new[] { BrowserId.Chrome, BrowserId.Chromium, BrowserId.Edge }
            .Select(id => new ExtensionBrowserDriver(launchers.Single(l => l.Browser.Id == id))).ToList();
        foreach (var driver in drivers) _world.Session.AddDriver(driver);
        _server = new PairingServer(_world.Session, _listener, _confirmation, _tokens, drivers, PairedWorld.Fast);
        _server.Start();
    }

    public async ValueTask DisposeAsync()
    {
        await _server.DisposeAsync();
        _world.Dispose();
    }

    /// <summary>A connection whose host says <paramref name="hostBrowser"/> and whose extension says <paramref name="helloBrowser"/> (null: says none).</summary>
    private async Task<FakeExtension> GreetAsync(string? hostBrowser, string? helloBrowser, string? token = null)
    {
        var extension = new FakeExtension(_listener.Connect(), helloBrowser ?? "chrome") { Token = token };
        await extension.SendAsync(new PairingMessage(MessageTypes.HostHello, new JsonObject { ["browser"] = hostBrowser, ["origin"] = Origin }));
        await extension.SendAsync(new PairingMessage(MessageTypes.Hello, new JsonObject
        {
            ["extensionVersion"] = "1.0.0", ["browser"] = helloBrowser,
            ["capabilities"] = new JsonObject { ["sidePanel"] = true, ["tabGroups"] = true, ["splitView"] = true, ["userScripts"] = false, ["tabsMove"] = true },
            ["token"] = token, ["profileHint"] = null,
        }, id: "hello-1"));
        await extension.WaitForAsync(MessageTypes.Welcome);
        return extension;
    }

    [Theory]
    [InlineData("chrome", "chromium", "chromium")] // The host could not tell (Chrome for Testing): the extension's word is taken.
    [InlineData("edge", "chromium", "edge")] // The host named a browser of its own: it wins.
    [InlineData(null, null, "chrome")] // Neither names one.
    [InlineData("chrome", null, "chrome")]
    [InlineData(null, "chromium", "chromium")]
    public async Task The_pairs_browser_is_the_hosts_unless_it_fell_back_to_chrome(string? hostBrowser, string? helloBrowser, string expected)
    {
        await using var extension = await GreetAsync(hostBrowser, helloBrowser);
        await extension.WaitForAsync(MessageTypes.PairConfirmed);
        var browser = new BrowserId(expected);
        await Wait.UntilAsync(() => _server.IsPaired(browser), $"paired as {expected}");

        var connection = _server.Connections.Single();
        Assert.Equal(browser, connection.Browser);
        Assert.Equal(Origin, connection.Origin);
        Assert.Equal([browser], _confirmation.Asked.Select(a => a.Browser));
        Assert.True(_tokens.IsKnown(browser, extension.Of(MessageTypes.PairConfirmed).Single().Payload!["token"]!.GetValue<string>()));
    }

    [Fact]
    public async Task A_token_stored_under_chrome_for_this_pair_is_accepted_when_the_pair_now_resolves_to_chromium()
    {
        // An earlier version took the host's fallback "chrome" for this pair and stored its token under it.
        var token = PairingTokens.NewToken();
        _tokens.Add(BrowserId.Chrome, token);

        await using var extension = await GreetAsync("chrome", "chromium", token);

        Assert.True(extension.Of(MessageTypes.Welcome).Single().Payload!["paired"]!.GetValue<bool>());
        await Wait.UntilAsync(() => _server.IsPaired(BrowserId.Chromium), "paired as chromium");
        Assert.Empty(_confirmation.Asked);
        Assert.Empty(extension.Of(MessageTypes.PairConfirmed));
        // The pairing now lives under the browser the pair resolves to, so unpairing that browser forgets it.
        Assert.True(_tokens.IsKnown(BrowserId.Chromium, token));
        Assert.False(_tokens.IsKnown(BrowserId.Chrome, token));
    }

    [Fact]
    public async Task A_token_stored_under_a_browser_this_connection_does_not_name_is_not_accepted()
    {
        var token = PairingTokens.NewToken();
        _tokens.Add(BrowserId.Edge, token);

        await using var extension = await GreetAsync("chrome", "chromium", token);

        Assert.False(extension.Of(MessageTypes.Welcome).Single().Payload!["paired"]!.GetValue<bool>());
        await extension.WaitForAsync(MessageTypes.PairConfirmed);
        Assert.Equal([BrowserId.Chromium], _confirmation.Asked.Select(a => a.Browser));
        Assert.True(_tokens.IsKnown(BrowserId.Edge, token));
    }
}
