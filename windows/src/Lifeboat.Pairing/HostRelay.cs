using System.Text.Json.Nodes;

namespace Lifeboat.Pairing;

public sealed class HostRelayOptions
{
    /// <summary>The browser the host runs under: from the calling extension's origin or the parent process; "chrome" if unknown.</summary>
    public string Browser { get; init; } = "chrome";
    /// <summary>The extension origin the browser passed as the first argument, or null.</summary>
    public string? Origin { get; init; }
    public TimeSpan RetryInterval { get; init; } = PairingProtocol.HostRetryInterval;
    /// <summary>Messages from the extension held while the app is not running, so that its hello is not lost.</summary>
    public int MaxQueuedMessages { get; init; } = 64;
}

/// <summary>
/// The native messaging host: a dumb relay between the extension (stdin and stdout, the browser's
/// framing) and the app (a local stream, the same framing). On connecting it first sends the app one
/// message of its own, <c>host.hello</c>. While the app is not running it tells the extension
/// <c>host.appNotRunning</c> once and retries every 2 seconds. When either end closes, it stops.
/// </summary>
public sealed class HostRelay(Stream fromExtension, Stream toExtension, Func<CancellationToken, Task<Stream?>> connectToApp, HostRelayOptions? options = null)
{
    private readonly HostRelayOptions _options = options ?? new HostRelayOptions();
    private readonly SemaphoreSlim _writingToExtension = new(1, 1);

    /// <summary>The first message the host sends the app.</summary>
    public static PairingMessage HostHello(string browser, string? origin) =>
        new(MessageTypes.HostHello, new JsonObject { ["browser"] = browser, ["origin"] = origin });

    /// <summary>Run until the extension or the app closes its end, or the token is cancelled.</summary>
    public async Task RunAsync(CancellationToken cancellationToken = default)
    {
        using var stopping = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        var queue = new Queue<byte[]>();
        var queueLock = new Lock();
        Stream? app = null;
        var appReady = new TaskCompletionSource<Stream>(TaskCreationOptions.RunContinuationsAsynchronously);

        // Extension to app. Starts at once: the extension says hello before the app may be there.
        var upstream = Task.Run(async () =>
        {
            while (true)
            {
                var body = await MessageFraming.ReadAsync(fromExtension, PairingProtocol.MaxBytesFromExtension, stopping.Token).ConfigureAwait(false);
                if (body is null) return;
                Stream? target;
                lock (queueLock)
                {
                    target = app;
                    if (target is null)
                    {
                        if (queue.Count >= _options.MaxQueuedMessages) queue.Dequeue();
                        queue.Enqueue(body);
                    }
                }
                if (target is not null) await MessageFraming.WriteAsync(target, body, stopping.Token).ConfigureAwait(false);
            }
        }, CancellationToken.None);

        var connecting = Task.Run(async () =>
        {
            var told = false;
            while (true)
            {
                var stream = await connectToApp(stopping.Token).ConfigureAwait(false);
                if (stream is not null)
                {
                    await MessageFraming.WriteAsync(stream, HostHello(_options.Browser, _options.Origin).ToUtf8(), stopping.Token).ConfigureAwait(false);
                    // Hand over what the extension said meanwhile, in order, before anything new.
                    while (true)
                    {
                        byte[]? held;
                        lock (queueLock)
                        {
                            if (!queue.TryDequeue(out held))
                            {
                                app = stream;
                                break;
                            }
                        }
                        await MessageFraming.WriteAsync(stream, held, stopping.Token).ConfigureAwait(false);
                    }
                    appReady.TrySetResult(stream);
                    return;
                }
                if (!told)
                {
                    told = true;
                    await WriteToExtensionAsync(new PairingMessage(MessageTypes.HostAppNotRunning).ToUtf8(), stopping.Token).ConfigureAwait(false);
                }
                await Task.Delay(_options.RetryInterval, stopping.Token).ConfigureAwait(false);
            }
        }, CancellationToken.None);

        // App to extension, once there is an app.
        var downstream = Task.Run(async () =>
        {
            var stream = await appReady.Task.WaitAsync(stopping.Token).ConfigureAwait(false);
            while (true)
            {
                var body = await MessageFraming.ReadAsync(stream, PairingProtocol.MaxBytesTowardsExtension, stopping.Token).ConfigureAwait(false);
                if (body is null) return;
                await WriteToExtensionAsync(body, stopping.Token).ConfigureAwait(false);
            }
        }, CancellationToken.None);

        try
        {
            // Whichever end closes first ends the relay.
            var finished = await Task.WhenAny(upstream, downstream).ConfigureAwait(false);
            await stopping.CancelAsync().ConfigureAwait(false);
            await Observe(finished).ConfigureAwait(false);
        }
        finally
        {
            await stopping.CancelAsync().ConfigureAwait(false);
            await Observe(upstream).ConfigureAwait(false);
            await Observe(downstream).ConfigureAwait(false);
            await Observe(connecting).ConfigureAwait(false);
            Stream? opened;
            lock (queueLock) opened = app;
            if (opened is null && appReady.Task.IsCompletedSuccessfully) opened = await appReady.Task.ConfigureAwait(false);
            if (opened is not null) await opened.DisposeAsync().ConfigureAwait(false);
        }
    }

    private async Task WriteToExtensionAsync(byte[] body, CancellationToken cancellationToken)
    {
        await _writingToExtension.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            await MessageFraming.WriteAsync(toExtension, body, cancellationToken).ConfigureAwait(false);
        }
        finally
        {
            _writingToExtension.Release();
        }
    }

    /// <summary>A closed pipe or a cancelled wait is how a relay ends, not a failure.</summary>
    private static async Task Observe(Task task)
    {
        try
        {
            await task.ConfigureAwait(false);
        }
        catch (Exception e) when (e is OperationCanceledException or IOException or ObjectDisposedException or InvalidDataException)
        {
            // Ended.
        }
    }

    /// <summary>
    /// The browser a host runs under, from the names of its ancestor processes, nearest first
    /// (on Windows the browser starts the host through cmd.exe, so the parent alone is not enough).
    /// "chrome" when none is a browser Lifeboat knows.
    /// </summary>
    public static string BrowserFromProcessNames(IEnumerable<string> ancestorNames, IEnumerable<string>? ancestorPaths = null)
    {
        var paths = ancestorPaths?.ToList() ?? [];
        var index = 0;
        foreach (var raw in ancestorNames)
        {
            var path = index < paths.Count ? paths[index] : "";
            index++;
            var name = Path.GetFileNameWithoutExtension(raw.Trim()).ToLowerInvariant();
            switch (name)
            {
                case "msedge" or "microsoft edge":
                    return "edge";
                case "brave" or "brave browser":
                    return "brave";
                case "vivaldi":
                    return "vivaldi";
                case "opera":
                    return "opera";
                case "chromium":
                    return "chromium";
                case "chrome" or "google chrome" or "google chrome beta" or "google chrome dev" or "google chrome canary":
                    // The channels share one executable name; the install folder tells them apart.
                    var where = (path + " " + raw).ToLowerInvariant();
                    if (where.Contains("chrome sxs") || where.Contains("canary")) return "chrome-canary";
                    if (where.Contains("chrome beta")) return "chrome-beta";
                    if (where.Contains("chrome dev")) return "chrome-dev";
                    if (where.Contains("chromium")) return "chromium";
                    return "chrome";
            }
        }
        return "chrome";
    }
}
