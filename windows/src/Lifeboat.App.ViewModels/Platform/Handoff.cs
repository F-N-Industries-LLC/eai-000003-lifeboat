using System.IO.Pipes;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Lifeboat.Core.Model;
using Lifeboat.Core.Routing;

namespace Lifeboat.App.Platform;

/// <summary>What a command line asks Lifeboat to do.</summary>
/// <param name="Links">The http and https addresses to open, in order.</param>
/// <param name="Background">Started at login: show nothing but the tray icon.</param>
/// <param name="Register">Write the per-user registrations (browser registration, pairing host) and exit. The installer runs this.</param>
/// <param name="Unregister">Remove every per-user registration and exit. The uninstaller runs this.</param>
/// <param name="Ignored">Arguments that were neither a switch nor a web address. Never acted on.</param>
public sealed record LaunchRequest(IReadOnlyList<string> Links, bool Background, bool Register, bool Unregister, IReadOnlyList<string> Ignored)
{
    public const string LinkSwitch = "--link";
    public const string BackgroundSwitch = "--background";
    public const string RegisterSwitch = "--register";
    public const string UnregisterSwitch = "--unregister";

    public static LaunchRequest Empty { get; } = new([], false, false, false, []);

    /// <summary>
    /// Read a command line. After "--" every argument is an address and never a switch, which is how
    /// Windows hands over a clicked link (<see cref="DefaultBrowserRegistration.OpenCommand"/>): a
    /// link that contains quotes and dashes cannot turn itself into an option. Only absolute http and
    /// https addresses are accepted; anything else is ignored.
    /// </summary>
    public static LaunchRequest Parse(IEnumerable<string> arguments)
    {
        var links = new List<string>();
        var ignored = new List<string>();
        bool background = false, register = false, unregister = false, onlyLinks = false;
        foreach (var raw in arguments)
        {
            var argument = raw.Trim();
            if (argument.Length == 0) continue;
            if (!onlyLinks)
            {
                switch (argument.ToLowerInvariant())
                {
                    case "--":
                        onlyLinks = true;
                        continue;
                    case LinkSwitch:
                        continue;
                    case BackgroundSwitch:
                        background = true;
                        continue;
                    case RegisterSwitch:
                        register = true;
                        continue;
                    case UnregisterSwitch:
                        unregister = true;
                        continue;
                }
            }
            if (IsLink(argument)) links.Add(argument);
            else ignored.Add(argument);
        }
        return new LaunchRequest(links, background, register, unregister, ignored);
    }

    public static bool IsLink(string text) =>
        Address.IsWeb(text) && Uri.TryCreate(text, UriKind.Absolute, out var uri) && uri.Host.Length > 0;
}

/// <summary>What a second Lifeboat process passes to the running one before it exits.</summary>
/// <param name="Source">The app that was in front when the link was clicked, when that could be determined.</param>
public sealed record HandoffMessage(IReadOnlyList<string> Links, bool Background, SourceApp? Source)
{
    public const int Version = 1;
    public const int MaxBytes = 256 * 1024;

    public string ToJson()
    {
        var links = new JsonArray();
        foreach (var link in Links) links.Add(link);
        var node = new JsonObject { ["v"] = Version, ["links"] = links, ["background"] = Background };
        if (Source is not null) node["source"] = new JsonObject { ["id"] = Source.Identifier, ["name"] = Source.DisplayName };
        return node.ToJsonString();
    }

    /// <summary>Null for anything that is not a hand-off message. Links are checked again here: the pipe is not trusted more than a command line.</summary>
    public static HandoffMessage? FromJson(string json)
    {
        try
        {
            if (JsonNode.Parse(json) is not JsonObject node) return null;
            if (node["v"] is not JsonValue version || !version.TryGetValue<int>(out var v) || v != Version) return null;
            var links = (node["links"] as JsonArray ?? [])
                .Select(n => n is JsonValue value && value.TryGetValue<string>(out var s) ? s : null)
                .OfType<string>().Where(LaunchRequest.IsLink).ToArray();
            var background = node["background"] is JsonValue b && b.TryGetValue<bool>(out var flag) && flag;
            SourceApp? source = null;
            if (node["source"] is JsonObject s2)
            {
                var id = Text(s2["id"]);
                var name = Text(s2["name"]);
                if (id is not null || name is not null) source = new SourceApp(id, name);
            }
            return new HandoffMessage(links, background, source);
        }
        catch (JsonException)
        {
            return null;
        }

        static string? Text(JsonNode? n) => n is JsonValue value && value.TryGetValue<string>(out var s) && s.Length > 0 ? s : null;
    }
}

/// <summary>Names the app a link came from (F6: a rule may match on the source app).</summary>
public static class SourceAppResolver
{
    /// <summary>
    /// The source of a link, from the app that was in front when Lifeboat was started for it. Null
    /// when nothing was in front, or when it was Lifeboat itself. This is the app in front, not
    /// necessarily the app that sent the link: a link opened by a background app, or after the user
    /// has switched away, is attributed to whatever is in front. Settings says so.
    /// </summary>
    public static SourceApp? FromForeground(ForegroundApp? foreground, string ownExecutablePath)
    {
        if (foreground is null || foreground.ExecutablePath.Length == 0) return null;
        var own = FileName(ownExecutablePath);
        if (string.Equals(foreground.ExecutableName, own, StringComparison.OrdinalIgnoreCase)) return null;
        var name = string.IsNullOrWhiteSpace(foreground.DisplayName) ? WithoutExtension(foreground.ExecutableName) : foreground.DisplayName.Trim();
        return new SourceApp(foreground.ExecutableName, name);
    }

    private static string FileName(string path)
    {
        var slash = path.LastIndexOfAny(['\\', '/']);
        return slash < 0 ? path : path[(slash + 1)..];
    }

    private static string WithoutExtension(string file) =>
        file.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) ? file[..^4] : file;
}

/// <summary>The pipe a second process reaches the running Lifeboat on.</summary>
public static class HandoffEndpoint
{
    /// <summary>One pipe per user: "lifeboat-app-&lt;user name&gt;".</summary>
    public static string PipeName(string? userName = null)
    {
        var user = userName ?? Environment.UserName;
        var safe = new string(user.Select(c => char.IsLetterOrDigit(c) || c is '-' or '_' or '.' ? char.ToLowerInvariant(c) : '_').ToArray());
        return "lifeboat-app-" + (safe.Length > 0 ? safe : "user");
    }

    public static string LockName(string? userName = null) => PipeName(userName) + "-instance";
}

/// <summary>The running instance's end: accepts one message per connection and answers "ok".</summary>
public sealed class HandoffServer : IAsyncDisposable
{
    private readonly string _pipeName;
    private readonly CancellationTokenSource _stopping = new();
    private Task? _loop;

    public HandoffServer(string? pipeName = null) => _pipeName = pipeName ?? HandoffEndpoint.PipeName();

    public string PipeName => _pipeName;

    /// <summary>Raised for each message, on a thread-pool thread.</summary>
    public event Action<HandoffMessage>? Received;

    public void Start() => _loop ??= Task.Run(() => AcceptLoopAsync(_stopping.Token));

    private async Task AcceptLoopAsync(CancellationToken cancellationToken)
    {
        while (!cancellationToken.IsCancellationRequested)
        {
            NamedPipeServerStream pipe;
            try
            {
                pipe = new NamedPipeServerStream(_pipeName, PipeDirection.InOut, NamedPipeServerStream.MaxAllowedServerInstances,
                    PipeTransmissionMode.Byte, PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
            }
            catch (IOException)
            {
                // The name is taken for a moment (another instance is going away). Try again shortly.
                try
                {
                    await Task.Delay(250, cancellationToken).ConfigureAwait(false);
                }
                catch (OperationCanceledException)
                {
                    return;
                }
                continue;
            }
            try
            {
                await pipe.WaitForConnectionAsync(cancellationToken).ConfigureAwait(false);
            }
            catch (Exception e) when (e is OperationCanceledException or IOException)
            {
                await pipe.DisposeAsync().ConfigureAwait(false);
                if (cancellationToken.IsCancellationRequested) return;
                continue;
            }
            _ = Task.Run(() => ServeAsync(pipe, cancellationToken), CancellationToken.None);
        }
    }

    private async Task ServeAsync(NamedPipeServerStream pipe, CancellationToken cancellationToken)
    {
        await using (pipe.ConfigureAwait(false))
        {
            try
            {
                using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
                timeout.CancelAfter(TimeSpan.FromSeconds(5));
                var line = await HandoffWire.ReadLineAsync(pipe, timeout.Token).ConfigureAwait(false);
                var message = line is null ? null : HandoffMessage.FromJson(line);
                await HandoffWire.WriteLineAsync(pipe, message is null ? "{\"ok\":false}" : "{\"ok\":true}", timeout.Token).ConfigureAwait(false);
                if (message is not null) Received?.Invoke(message);
            }
            catch (Exception e) when (e is IOException or OperationCanceledException or ObjectDisposedException)
            {
                // A caller that went away mid-message. Nothing to hand over.
            }
        }
    }

    public async ValueTask DisposeAsync()
    {
        await _stopping.CancelAsync().ConfigureAwait(false);
        if (_loop is not null)
        {
            try
            {
                await _loop.ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                // Stopping.
            }
        }
        _stopping.Dispose();
    }
}

/// <summary>The second process's end.</summary>
public static class HandoffClient
{
    /// <summary>Pass a message to the running instance. False when it could not be reached or did not accept it.</summary>
    public static async Task<bool> SendAsync(HandoffMessage message, string? pipeName = null, TimeSpan? timeout = null, CancellationToken cancellationToken = default)
    {
        var wait = timeout ?? TimeSpan.FromSeconds(3);
        try
        {
            await using var pipe = new NamedPipeClientStream(".", pipeName ?? HandoffEndpoint.PipeName(), PipeDirection.InOut,
                PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
            using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            limit.CancelAfter(wait);
            await pipe.ConnectAsync(limit.Token).ConfigureAwait(false);
            await HandoffWire.WriteLineAsync(pipe, message.ToJson(), limit.Token).ConfigureAwait(false);
            var reply = await HandoffWire.ReadLineAsync(pipe, limit.Token).ConfigureAwait(false);
            return reply is not null && JsonNode.Parse(reply) is JsonObject node && node["ok"] is JsonValue ok && ok.TryGetValue<bool>(out var accepted) && accepted;
        }
        catch (Exception e) when (e is IOException or TimeoutException or OperationCanceledException or UnauthorizedAccessException or JsonException)
        {
            return false;
        }
    }
}

internal static class HandoffWire
{
    public static async Task WriteLineAsync(Stream stream, string json, CancellationToken cancellationToken)
    {
        var bytes = Encoding.UTF8.GetBytes(json + "\n");
        await stream.WriteAsync(bytes, cancellationToken).ConfigureAwait(false);
        await stream.FlushAsync(cancellationToken).ConfigureAwait(false);
    }

    /// <summary>One line of UTF-8, without its line end. Null at end of stream or when the line is longer than a message may be.</summary>
    public static async Task<string?> ReadLineAsync(Stream stream, CancellationToken cancellationToken)
    {
        var buffer = new MemoryStream();
        var chunk = new byte[4096];
        while (true)
        {
            var read = await stream.ReadAsync(chunk, cancellationToken).ConfigureAwait(false);
            if (read == 0) return buffer.Length == 0 ? null : Encoding.UTF8.GetString(buffer.GetBuffer(), 0, (int)buffer.Length);
            var end = Array.IndexOf(chunk, (byte)'\n', 0, read);
            buffer.Write(chunk, 0, end >= 0 ? end : read);
            if (buffer.Length > HandoffMessage.MaxBytes) return null;
            if (end >= 0) return Encoding.UTF8.GetString(buffer.GetBuffer(), 0, (int)buffer.Length);
        }
    }
}

/// <summary>A named mutex of the current session: held by the one Lifeboat that stays running.</summary>
public sealed class MutexInstanceLock(string? name = null) : IInstanceLock
{
    private readonly string _name = name ?? HandoffEndpoint.LockName();
    private Mutex? _mutex;
    private bool _held;

    public bool TryAcquire()
    {
        if (_held) return true;
        _mutex ??= new Mutex(initiallyOwned: false, _name);
        try
        {
            _held = _mutex.WaitOne(TimeSpan.Zero);
        }
        catch (AbandonedMutexException)
        {
            // The previous instance crashed while holding it. It is ours now.
            _held = true;
        }
        return _held;
    }

    public void Dispose()
    {
        if (_held)
        {
            try
            {
                _mutex?.ReleaseMutex();
            }
            catch (ApplicationException)
            {
                // Released from another thread than took it: the handle going away frees it all the same.
            }
        }
        _held = false;
        _mutex?.Dispose();
        _mutex = null;
    }
}

public enum StartupAction
{
    /// <summary>This process is the instance that stays: build the app and handle the request itself.</summary>
    RunAsPrimary,
    /// <summary>Another instance took the request. Exit.</summary>
    HandedOff,
    /// <summary>Another instance holds the lock but did not answer. The links must still be opened: do it directly, then exit.</summary>
    OpenDirectly,
    /// <summary>Write the registrations and exit.</summary>
    Register,
    /// <summary>Remove the registrations and exit.</summary>
    Unregister,
}

/// <summary>Decides what a freshly started process does (single instance with link hand-off).</summary>
public static class Startup
{
    /// <param name="send">Passes a message to the running instance; false when it could not be reached.</param>
    /// <param name="attempts">How often to try the running instance before giving up on it.</param>
    public static async Task<StartupAction> DecideAsync(
        LaunchRequest request, SourceApp? source, IInstanceLock instanceLock, Func<HandoffMessage, Task<bool>> send, int attempts = 3,
        Func<TimeSpan, Task>? delay = null)
    {
        if (request.Unregister) return StartupAction.Unregister;
        if (request.Register) return StartupAction.Register;
        var wait = delay ?? (span => Task.Delay(span));
        var message = new HandoffMessage(request.Links, request.Background, source);
        for (var attempt = 0; attempt < attempts; attempt++)
        {
            if (instanceLock.TryAcquire()) return StartupAction.RunAsPrimary;
            if (await send(message).ConfigureAwait(false)) return StartupAction.HandedOff;
            // The other instance is starting up or shutting down. Give it a moment, then look again.
            await wait(TimeSpan.FromMilliseconds(400)).ConfigureAwait(false);
        }
        return request.Links.Count > 0 ? StartupAction.OpenDirectly : StartupAction.HandedOff;
    }
}
