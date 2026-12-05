using System.Collections.Concurrent;
using System.Text.Json;
using System.Text.Json.Nodes;
using Lifeboat.Core.Backup;
using Lifeboat.Core.Model;
using Lifeboat.Core.Session;
using Lifeboat.Drivers;

namespace Lifeboat.Pairing;

public sealed class PairingOptions
{
    /// <summary>What <c>welcome.product</c> says.</summary>
    public string Product { get; init; } = AppInfo.Windows;
    public string AppVersion { get; init; } = AppInfo.CurrentVersion;
    public TimeSpan PingInterval { get; init; } = PairingProtocol.PingInterval;
    /// <summary>How long a command waits for its result.</summary>
    public TimeSpan CommandTimeout { get; init; } = TimeSpan.FromSeconds(5);
    public int ChunkThresholdBytes { get; init; } = PairingProtocol.ChunkThresholdBytes;
    public int MaxMessageBytes { get; init; } = PairingProtocol.MaxBytesFromExtension;
    /// <summary>
    /// The extension origins that may pair ("chrome-extension://&lt;id&gt;/"). Null accepts any, which is
    /// right only for tests: the host manifest already restricts who can start the host.
    /// </summary>
    public IReadOnlySet<string>? AllowedOrigins { get; init; }
}

public enum PairingState
{
    /// <summary>Connected; no <c>hello</c> yet.</summary>
    Connecting,
    /// <summary>The user is being asked the pairing question.</summary>
    AwaitingConfirmation,
    Paired,
    Declined,
    /// <summary>The extension speaks a newer protocol, or pairing is switched off. Each side works alone.</summary>
    Refused,
    Closed,
}

/// <summary>A <c>link.routed</c> report: a routing rule in the extension moved a new tab.</summary>
public sealed record LinkRoutedReport(BrowserId Browser, string Url, string? TabId, string? DestinationKind, string? DestinationValue);

/// <summary>
/// The app side of the pairing protocol (E6). It accepts hosts on a listener, carries each through
/// the handshake, merges what the extension sends into the session's document and sends the result
/// back, forwards tab changes to the browser's <see cref="ExtensionBrowserDriver"/>, and carries that
/// driver's commands to the extension. If the extension goes away, nothing is lost: the session keeps
/// all data, and the driver falls back to what launch options can do.
/// </summary>
public sealed class PairingServer : IAsyncDisposable
{
    private readonly LifeboatSession _session;
    private readonly IPairingListener _listener;
    private readonly IPairingConfirmation _confirmation;
    private readonly IPairingTokenStore _tokens;
    private readonly Dictionary<BrowserId, ExtensionBrowserDriver> _drivers;
    private readonly PairingOptions _options;
    private readonly CancellationTokenSource _stopping = new();
    private readonly ConcurrentDictionary<PairingConnection, Task> _connections = new();
    private Task? _acceptLoop;
    private int _disposed;

    /// <param name="session">The session whose document is the source of truth once paired.</param>
    /// <param name="listener">Where hosts connect: <see cref="NamedPipePairingListener"/> on Windows.</param>
    /// <param name="confirmation">Asks the user the pairing question.</param>
    /// <param name="tokens">Remembers paired extensions: <see cref="FilePairingTokenStore"/> in the app.</param>
    /// <param name="drivers">The drivers of the browsers an extension may connect from. A host naming any other browser is turned away.</param>
    public PairingServer(
        LifeboatSession session, IPairingListener listener, IPairingConfirmation confirmation, IPairingTokenStore tokens,
        IEnumerable<ExtensionBrowserDriver> drivers, PairingOptions? options = null)
    {
        _session = session;
        _listener = listener;
        _confirmation = confirmation;
        _tokens = tokens;
        _drivers = drivers.ToDictionary(d => d.Descriptor.Id);
        _options = options ?? new PairingOptions();
        foreach (var driver in _drivers.Values)
        {
            var browser = driver.Descriptor.Id;
            driver.SetPreviouslyPaired(tokens.HasAny(browser));
            driver.PairingRequested = cancellationToken => AskAgainAsync(browser, cancellationToken);
        }
    }

    internal LifeboatSession Session => _session;
    internal PairingOptions Options => _options;
    internal IPairingTokenStore Tokens => _tokens;
    internal IPairingConfirmation Confirmation => _confirmation;

    /// <summary>Raised when a connection is made, changes state or closes. May be raised on any thread.</summary>
    public event Action<PairingConnection>? ConnectionChanged;

    /// <summary>Raised for every <c>link.routed</c> an extension reports.</summary>
    public event Action<LinkRoutedReport>? LinkRouted;

    /// <summary>Raised when a connection fails in a way nobody awaits. The connection is closed; the server carries on.</summary>
    public event Action<Exception>? Error;

    /// <summary>The connections open now.</summary>
    public IReadOnlyList<PairingConnection> Connections => _connections.Keys.ToArray();

    /// <summary>True while a paired extension of this browser is connected.</summary>
    public bool IsPaired(BrowserId browser) => _connections.Keys.Any(c => c.Browser == browser && c.State == PairingState.Paired);

    /// <summary>Begin accepting hosts and following the document. Call once.</summary>
    public void Start()
    {
        if (_acceptLoop is not null) return;
        _session.Store.Changed += OnDocumentChanged;
        _acceptLoop = Task.Run(AcceptLoopAsync);
    }

    private async Task AcceptLoopAsync()
    {
        while (!_stopping.IsCancellationRequested)
        {
            Stream stream;
            try
            {
                stream = await _listener.AcceptAsync(_stopping.Token).ConfigureAwait(false);
            }
            catch (Exception e) when (e is OperationCanceledException or ObjectDisposedException)
            {
                return;
            }
            catch (IOException e)
            {
                Error?.Invoke(e);
                try
                {
                    await Task.Delay(TimeSpan.FromSeconds(1), _stopping.Token).ConfigureAwait(false);
                }
                catch (OperationCanceledException)
                {
                    return;
                }
                continue;
            }
            var connection = new PairingConnection(this, stream);
            _connections[connection] = Task.Run(() => RunConnectionAsync(connection));
        }
    }

    private async Task RunConnectionAsync(PairingConnection connection)
    {
        try
        {
            await connection.RunAsync(_stopping.Token).ConfigureAwait(false);
        }
        catch (Exception e) when (e is IOException or InvalidDataException or OperationCanceledException or ObjectDisposedException or JsonException)
        {
            if (e is not OperationCanceledException) Error?.Invoke(e);
        }
        finally
        {
            await connection.CloseAsync().ConfigureAwait(false);
            _connections.TryRemove(connection, out _);
            RaiseConnectionChanged(connection);
        }
    }

    internal ExtensionBrowserDriver? DriverFor(BrowserId browser) => _drivers.GetValueOrDefault(browser);

    internal void RaiseConnectionChanged(PairingConnection connection) => ConnectionChanged?.Invoke(connection);
    internal void RaiseLinkRouted(LinkRoutedReport report) => LinkRouted?.Invoke(report);
    internal void RaiseError(Exception e) => Error?.Invoke(e);

    /// <summary>After every edit made in the app, every paired extension is sent the whole document.</summary>
    private void OnDocumentChanged(LifeboatDocument document)
    {
        foreach (var connection in _connections.Keys)
            if (connection.State == PairingState.Paired) _ = connection.SendDocumentInBackground();
    }

    /// <summary>Send the current document to every paired extension now.</summary>
    public Task SendDocumentAsync(CancellationToken cancellationToken = default) =>
        Task.WhenAll(_connections.Keys.Where(c => c.State == PairingState.Paired).Select(c => c.SendDocumentAsync(cancellationToken)));

    /// <summary>Put the pairing question again on connections of this browser where it was declined.</summary>
    private async Task AskAgainAsync(BrowserId browser, CancellationToken cancellationToken)
    {
        foreach (var connection in _connections.Keys.Where(c => c.Browser == browser && c.State == PairingState.Declined).ToList())
            await connection.ConfirmAsync(cancellationToken).ConfigureAwait(false);
    }

    /// <summary>
    /// Unpair a browser: its extensions are forgotten and their connections closed. Both products
    /// keep all their data and work alone (E6 requirement 5).
    /// </summary>
    public async Task UnpairAsync(BrowserId browser)
    {
        _tokens.Forget(browser);
        DriverFor(browser)?.SetPreviouslyPaired(false);
        foreach (var connection in _connections.Keys.Where(c => c.Browser == browser).ToList())
            await connection.CloseAsync().ConfigureAwait(false);
    }

    public async ValueTask DisposeAsync()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
        _session.Store.Changed -= OnDocumentChanged;
        await _stopping.CancelAsync().ConfigureAwait(false);
        await _listener.DisposeAsync().ConfigureAwait(false);
        foreach (var connection in _connections.Keys) await connection.CloseAsync().ConfigureAwait(false);
        var running = _connections.Values.ToList();
        if (_acceptLoop is not null) running.Add(_acceptLoop);
        try
        {
            await Task.WhenAll(running).WaitAsync(TimeSpan.FromSeconds(5)).ConfigureAwait(false);
        }
        catch (Exception e) when (e is TimeoutException or OperationCanceledException or IOException)
        {
            // Shutting down: a connection that will not finish is abandoned.
        }
        foreach (var driver in _drivers.Values) driver.PairingRequested = null;
        _stopping.Dispose();
    }
}

/// <summary>One host connected to the app: one extension in one browser profile.</summary>
public sealed class PairingConnection : IExtensionLink
{
    private readonly PairingServer _server;
    private readonly Stream _stream;
    private readonly SemaphoreSlim _writing = new(1, 1);
    private readonly SemaphoreSlim _documents = new(1, 1);
    private readonly ConcurrentDictionary<string, TaskCompletionSource<JsonObject?>> _pendingCommands = new(StringComparer.Ordinal);
    private readonly ChunkAssembler _chunks = new();
    private ExtensionBrowserDriver? _driver;
    private IReadOnlyList<WindowSnapshot> _windows = [];
    private bool _freshlyPaired;
    private bool _firstDataSeen;
    private volatile bool _merging;
    private int _closed;
    private volatile PairingState _state = PairingState.Connecting;
    /// <summary>The browser host.hello named, or null when there was no host or it named none.</summary>
    private BrowserId? _hostBrowser;

    internal PairingConnection(PairingServer server, Stream stream)
    {
        _server = server;
        _stream = stream;
    }

    /// <summary>
    /// The pair's browser (pairing-protocol.md, Handshake step 1): the one host.hello named, unless
    /// that is the host's fallback "chrome"; then the one the extension's hello names; "chrome" if
    /// neither names one. Settled by the hello; until then, what the host said.
    /// </summary>
    public BrowserId Browser { get; private set; } = BrowserId.Chrome;
    /// <summary>The extension origin the host was started for, or null.</summary>
    public string? Origin { get; private set; }
    public string? ExtensionVersion { get; private set; }
    public string? ProfileHint { get; private set; }
    public ExtensionCapabilities Capabilities { get; private set; } = new();
    public PairingState State => _state;

    private void SetState(PairingState state)
    {
        if (_state == state) return;
        _state = state;
        _server.RaiseConnectionChanged(this);
    }

    private readonly Lock _workLock = new();
    private Task _work = Task.CompletedTask;

    /// <summary>
    /// Run work that may wait a long time (for the user's answer, for a command's result) after the
    /// work queued before it, and never on the reading loop: the loop must stay free to read the very
    /// results and snapshots such work waits for.
    /// </summary>
    private void Enqueue(Func<CancellationToken, Task> work, CancellationToken cancellationToken)
    {
        lock (_workLock)
            _work = _work.ContinueWith(async _ =>
            {
                try
                {
                    await work(cancellationToken).ConfigureAwait(false);
                }
                catch (Exception e) when (e is OperationCanceledException or IOException or ObjectDisposedException)
                {
                    // The connection is closing.
                }
                catch (Exception e)
                {
                    _server.RaiseError(e);
                }
            }, CancellationToken.None, TaskContinuationOptions.None, TaskScheduler.Default).Unwrap();
    }

    internal async Task RunAsync(CancellationToken cancellationToken)
    {
        _server.RaiseConnectionChanged(this);
        using var pings = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        var pinging = PingLoopAsync(pings.Token);
        try
        {
            while (!cancellationToken.IsCancellationRequested)
            {
                var body = await MessageFraming.ReadAsync(_stream, _server.Options.MaxMessageBytes, cancellationToken).ConfigureAwait(false);
                if (body is null) return;
                var message = PairingMessage.TryParse(body);
                if (message is null) continue; // Not a message: ignored, like an unknown type.
                await HandleAsync(message, cancellationToken).ConfigureAwait(false);
            }
        }
        finally
        {
            await pings.CancelAsync().ConfigureAwait(false);
            try
            {
                await pinging.ConfigureAwait(false);
            }
            catch (Exception e) when (e is OperationCanceledException or IOException or ObjectDisposedException)
            {
                // Stopping.
            }
        }
    }

    private async Task PingLoopAsync(CancellationToken cancellationToken)
    {
        using var timer = new PeriodicTimer(_server.Options.PingInterval, _server.Session.Clock);
        while (await timer.WaitForNextTickAsync(cancellationToken).ConfigureAwait(false))
        {
            if (_state == PairingState.Paired) await SendAsync(new PairingMessage(MessageTypes.Ping, new JsonObject()), cancellationToken).ConfigureAwait(false);
        }
    }

    private async Task HandleAsync(PairingMessage message, CancellationToken cancellationToken)
    {
        if (message.Type == MessageTypes.DataChunk)
        {
            var whole = _chunks.Add(message.Payload);
            if (whole is null) return;
            message = whole;
        }

        // A newer protocol is not guessed at: the pair stays unpaired and each side works alone.
        if (message.V > PairingProtocol.Version)
        {
            await SendAsync(new PairingMessage(MessageTypes.Result, new JsonObject { ["ok"] = false, ["error"] = "version" }, replyTo: message.Id),
                cancellationToken).ConfigureAwait(false);
            if (_state != PairingState.Paired) SetState(PairingState.Refused);
            return;
        }

        switch (message.Type)
        {
            case MessageTypes.HostHello:
                _hostBrowser = ExtensionPayloads.Text(message.Payload?["browser"]) is { Length: > 0 } browser ? new BrowserId(browser) : (BrowserId?)null;
                Browser = _hostBrowser ?? BrowserId.Chrome;
                Origin = ExtensionPayloads.Text(message.Payload?["origin"]);
                return;

            case MessageTypes.Hello:
                await OnHelloAsync(message, cancellationToken).ConfigureAwait(false);
                return;

            case MessageTypes.Result:
                if (message.ReplyTo is { } replyTo && _pendingCommands.TryRemove(replyTo, out var waiting))
                    CompleteCommand(waiting, message.Payload);
                return;

            case MessageTypes.Pong:
                return;
        }

        // Everything else is only listened to once paired. A request still gets an answer, so the sender does not wait for nothing.
        if (_state != PairingState.Paired)
        {
            if (message.Id is not null)
                await SendAsync(PairingMessage.ResultFor(message, false, KnownFromExtension.Contains(message.Type) ? PairingErrors.Denied : PairingErrors.Unknown), cancellationToken)
                    .ConfigureAwait(false);
            return;
        }
        switch (message.Type)
        {
            case MessageTypes.TabsSnapshot:
                _windows = ExtensionPayloads.ParseWindows(Browser, message.Payload);
                _driver?.ReportTabs(this, _windows, ExtensionPayloads.ParseGroups(Browser, message.Payload));
                break;

            case MessageTypes.MediaState:
                _driver?.ReportPlayers(this, ExtensionPayloads.ParsePlayers(Browser, message.Payload, _windows));
                break;

            case MessageTypes.DataChanged:
                // Merging may close tabs through this very connection: it must not hold up the reading loop.
                Enqueue(ct => OnDataChangedAsync(message, ct), cancellationToken);
                break;

            case MessageTypes.ArchiveAdded:
                OnArchiveAdded(message.Payload);
                break;

            case MessageTypes.LinkRouted:
                var destination = message.Payload?["destination"] as JsonObject;
                _server.RaiseLinkRouted(new LinkRoutedReport(
                    Browser, ExtensionPayloads.Text(message.Payload?["url"]) ?? "", ExtensionPayloads.IdText(message.Payload?["tabId"]),
                    ExtensionPayloads.Text(destination?["kind"]), ExtensionPayloads.Text(destination?["value"])));
                break;

            default:
                // An unknown type is ignored. One that carries an id is answered "unknown", so the sender does not wait for nothing.
                if (message.Id is not null)
                    await SendAsync(PairingMessage.ResultFor(message, false, PairingErrors.Unknown), cancellationToken).ConfigureAwait(false);
                break;
        }
    }

    private static readonly HashSet<string> KnownFromExtension =
    [
        MessageTypes.TabsSnapshot, MessageTypes.MediaState, MessageTypes.DataChanged, MessageTypes.ArchiveAdded, MessageTypes.LinkRouted,
    ];

    private async Task OnHelloAsync(PairingMessage hello, CancellationToken cancellationToken)
    {
        var payload = hello.Payload;
        // The host knows which browser started it; when it could not tell it says "chrome", and then
        // the extension's own word is taken (and with no host at all, as for the Safari build).
        var helloBrowser = ExtensionPayloads.Text(payload?["browser"]) is { Length: > 0 } named ? new BrowserId(named) : (BrowserId?)null;
        Browser = _hostBrowser is { } host && host != BrowserId.Chrome ? host : helloBrowser ?? _hostBrowser ?? BrowserId.Chrome;
        ExtensionVersion = ExtensionPayloads.Text(payload?["extensionVersion"]);
        ProfileHint = ExtensionPayloads.Text(payload?["profileHint"]);
        Capabilities = ExtensionPayloads.ParseCapabilities(payload?["capabilities"]);
        var token = ExtensionPayloads.Text(payload?["token"]);

        var driver = _server.DriverFor(Browser);
        var allowed = _server.Options.AllowedOrigins;
        var refused = driver is null || !_server.Session.IsModuleEnabled(Modules.Pairing) ||
                      (allowed is not null && (Origin is null || !allowed.Contains(Origin)));
        if (refused)
        {
            await SendWelcomeAsync(paired: false, needsConfirmation: false, cancellationToken).ConfigureAwait(false);
            SetState(PairingState.Refused);
            return;
        }

        if (token is not null && IsKnownToken(token, helloBrowser))
        {
            await SendWelcomeAsync(paired: true, needsConfirmation: false, cancellationToken).ConfigureAwait(false);
            if (_state != PairingState.Paired) await BecomePairedAsync(driver!, fresh: false, cancellationToken).ConfigureAwait(false);
            return;
        }

        // A hello with no token, or one this app does not know, on a connection that is already paired is a fresh
        // pairing request: the pairing it had is over and the user is asked again (pairing protocol, "Loose ends, decided").
        if (_state == PairingState.Paired)
        {
            // The tabs this connection reported are no longer Lifeboat's to see until the user says yes again.
            if (_driver is { } was) _ = was.DetachAsync(this);
            _driver = null;
            _firstDataSeen = false;
            SetState(PairingState.Connecting);
        }

        await SendWelcomeAsync(paired: false, needsConfirmation: true, cancellationToken).ConfigureAwait(false);
        // The user may take a while to answer. Reading goes on meanwhile.
        Enqueue(ConfirmAsync, cancellationToken);
    }

    /// <summary>
    /// True when the token is this pair's. A token an earlier version stored under the other browser
    /// id this connection names (the host's fallback "chrome", where the pair is now "chromium") is
    /// still accepted, and moves to the pair's browser so that unpairing that browser forgets it.
    /// </summary>
    private bool IsKnownToken(string token, BrowserId? helloBrowser)
    {
        var tokens = _server.Tokens;
        if (tokens.IsKnown(Browser, token)) return true;
        foreach (var other in new[] { _hostBrowser, helloBrowser })
        {
            if (other is not { } earlier || earlier == Browser || !tokens.IsKnown(earlier, token)) continue;
            tokens.Add(Browser, token);
            tokens.Remove(earlier, token);
            _server.DriverFor(Browser)?.SetPreviouslyPaired(true);
            if (_server.DriverFor(earlier) is { } was) was.SetPreviouslyPaired(tokens.HasAny(earlier));
            return true;
        }
        return false;
    }

    private Task SendWelcomeAsync(bool paired, bool needsConfirmation, CancellationToken cancellationToken) =>
        SendAsync(new PairingMessage(MessageTypes.Welcome, new JsonObject
        {
            ["appVersion"] = _server.Options.AppVersion, ["product"] = _server.Options.Product, ["paired"] = paired,
            ["needsConfirmation"] = needsConfirmation,
        }), cancellationToken);

    /// <summary>Ask the user the one question, and act on the answer.</summary>
    internal async Task ConfirmAsync(CancellationToken cancellationToken)
    {
        var driver = _server.DriverFor(Browser);
        if (driver is null || _state is PairingState.Paired or PairingState.AwaitingConfirmation or PairingState.Closed) return;
        SetState(PairingState.AwaitingConfirmation);
        bool yes;
        try
        {
            yes = await _server.Confirmation.ConfirmAsync(driver.Descriptor, ProfileHint, cancellationToken).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            SetState(PairingState.Connecting);
            throw;
        }
        if (_state == PairingState.Closed) return;
        if (!yes)
        {
            await SendAsync(new PairingMessage(MessageTypes.PairDeclined, new JsonObject()), cancellationToken).ConfigureAwait(false);
            SetState(PairingState.Declined);
            driver.MarkDeclined();
            return;
        }
        var token = PairingTokens.NewToken();
        _server.Tokens.Add(Browser, token);
        await SendAsync(new PairingMessage(MessageTypes.PairConfirmed, new JsonObject { ["token"] = token }), cancellationToken).ConfigureAwait(false);
        await BecomePairedAsync(driver, fresh: true, cancellationToken).ConfigureAwait(false);
        // Saying yes to the pairing is saying yes to seeing this browser's tabs.
        if (!_server.Session.ConnectedBrowsers.Contains(Browser))
            await _server.Session.ConnectAsync(Browser, startIfNotRunning: false, cancellationToken).ConfigureAwait(false);
    }

    private async Task BecomePairedAsync(ExtensionBrowserDriver driver, bool fresh, CancellationToken cancellationToken)
    {
        _freshlyPaired = fresh;
        _driver = driver;
        SetState(PairingState.Paired);
        driver.Attach(this);
        await RequestSnapshotAsync(cancellationToken).ConfigureAwait(false);
    }

    private async Task OnDataChangedAsync(PairingMessage message, CancellationToken cancellationToken)
    {
        if (message.Payload?["document"] is not JsonObject documentNode)
        {
            await SendDocumentAsync(cancellationToken).ConfigureAwait(false);
            return;
        }
        // The same checks as a file: shape, version, and the rules the schema states in prose.
        var read = BackupReader.Default.Read(JsonSerializer.SerializeToUtf8Bytes(documentNode, LifeboatJson.Options));
        if (!read.IsOk)
        {
            _server.RaiseError(new InvalidDataException($"The extension in {Browser} sent a document that was refused: {read.Detail ?? read.Message}"));
            // The extension is sent the truth, so that the two do not drift apart.
            await SendDocumentAsync(cancellationToken).ConfigureAwait(false);
            return;
        }

        await _documents.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            // The first exchange after a new pairing joins two documents that never met: the full Merge rules apply.
            var mode = _freshlyPaired && !_firstDataSeen ? MergeMode.FirstPairing : MergeMode.PairedSync;
            _firstDataSeen = true;
            var session = _server.Session;
            var plan = BackupMerger.PlanMerge(session.Document, read.Document!, mode, session.Archive.Count());
            // Applying it raises the document's change event, which sends data.replace to the other paired
            // extensions. This one gets its answer below, once, after the merge is complete.
            _merging = true;
            await session.ApplyPairedSyncAsync(plan, cancellationToken).ConfigureAwait(false);
        }
        finally
        {
            _merging = false;
            _documents.Release();
        }
        await SendDocumentAsync(cancellationToken).ConfigureAwait(false);
    }

    private void OnArchiveAdded(JsonObject? payload)
    {
        if (payload?["entries"] is not JsonArray array) return;
        var entries = new List<ArchiveEntry>();
        foreach (var node in array)
        {
            if (node is null) continue;
            try
            {
                var entry = LifeboatJson.Deserialize<ArchiveEntry>(node);
                if (entry.Id.Length == 0 || entry.Url.Length == 0) continue;
                entry.Browser ??= Browser.Value;
                entries.Add(entry);
            }
            catch (JsonException)
            {
                // One bad entry does not cost the others.
            }
        }
        if (entries.Count > 0) _server.Session.Archive.AddRange(entries);
    }

    // ---- Sending ----

    internal async Task SendAsync(PairingMessage message, CancellationToken cancellationToken)
    {
        var parts = Chunking.Split(message, _server.Options.ChunkThresholdBytes);
        await _writing.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            if (_closed != 0) throw new IOException("The connection is closed.");
            foreach (var part in parts) await MessageFraming.WriteAsync(_stream, part.ToUtf8(), cancellationToken).ConfigureAwait(false);
        }
        catch (ObjectDisposedException e)
        {
            throw new IOException("The connection is closed.", e);
        }
        finally
        {
            _writing.Release();
        }
    }

    /// <summary>Send the whole document as <c>data.replace</c>: no archive, tombstones included.</summary>
    public async Task SendDocumentAsync(CancellationToken cancellationToken = default)
    {
        if (_state != PairingState.Paired) return;
        var session = _server.Session;
        var document = BackupExporter.Build(session.Document, session.Clock.GetUtcNow());
        var payload = new JsonObject { ["document"] = LifeboatJson.ToNode(document) };
        await SendAsync(new PairingMessage(MessageTypes.DataReplace, payload), cancellationToken).ConfigureAwait(false);
    }

    internal async Task SendDocumentInBackground()
    {
        if (_merging) return;
        try
        {
            await SendDocumentAsync(CancellationToken.None).ConfigureAwait(false);
        }
        catch (Exception e) when (e is IOException or ObjectDisposedException or OperationCanceledException)
        {
            // The connection is going; its read loop reports that.
        }
    }

    public Task RequestSnapshotAsync(CancellationToken cancellationToken = default) =>
        SendAsync(new PairingMessage(MessageTypes.SnapshotRequest, new JsonObject()), cancellationToken);

    public async Task<JsonObject?> SendCommandAsync(string name, JsonObject args, CancellationToken cancellationToken = default)
    {
        if (_state != PairingState.Paired) throw new DriverException(DriverErrorKind.AccessNotDetermined, "The extension is not paired.");
        var id = LifeboatJson.NewId();
        var completion = new TaskCompletionSource<JsonObject?>(TaskCreationOptions.RunContinuationsAsynchronously);
        _pendingCommands[id] = completion;
        try
        {
            await SendAsync(new PairingMessage(MessageTypes.Command, new JsonObject { ["name"] = name, ["args"] = args }, id), cancellationToken)
                .ConfigureAwait(false);
            return await completion.Task.WaitAsync(_server.Options.CommandTimeout, cancellationToken).ConfigureAwait(false);
        }
        catch (TimeoutException)
        {
            throw new DriverException(DriverErrorKind.TimedOut, name);
        }
        catch (IOException e)
        {
            throw new DriverException(DriverErrorKind.Failed, e.Message);
        }
        finally
        {
            _pendingCommands.TryRemove(id, out _);
        }
    }

    private static void CompleteCommand(TaskCompletionSource<JsonObject?> waiting, JsonObject? payload)
    {
        if (ExtensionPayloads.Bool(payload?["ok"]))
        {
            waiting.TrySetResult(payload?["data"] as JsonObject);
            return;
        }
        var error = ExtensionPayloads.Text(payload?["error"]) ?? PairingErrors.Failed;
        var detail = ExtensionPayloads.Text(payload?["detail"]);
        waiting.TrySetException(PairingErrors.ToException(error, detail));
    }

    /// <summary>Close the connection. The host exits and the extension carries on alone with its full copy.</summary>
    public async Task CloseAsync()
    {
        if (Interlocked.Exchange(ref _closed, 1) != 0) return;
        var wasPaired = _state == PairingState.Paired;
        _state = PairingState.Closed;
        foreach (var pending in _pendingCommands.Values)
            pending.TrySetException(new DriverException(DriverErrorKind.Failed, "The extension disconnected."));
        _pendingCommands.Clear();
        try
        {
            await _stream.DisposeAsync().ConfigureAwait(false);
        }
        catch (IOException)
        {
            // Already gone.
        }
        if (wasPaired && _driver is { } driver) await driver.DetachAsync(this).ConfigureAwait(false);
    }
}
