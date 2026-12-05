using Lifeboat.Host;
using Lifeboat.Pairing;

// lifeboat-host: the native messaging host (shared/schema/pairing-protocol.md). The browser starts
// it with the calling extension's origin as its first argument and talks to it over stdin and
// stdout. It relays every message to the Lifeboat app over the app's named pipe and back, and exits
// when either end closes. It keeps no state and writes nothing but protocol messages to stdout.

var origin = args.FirstOrDefault(a => a.Contains("-extension://", StringComparison.Ordinal));
var (names, paths) = ProcessAncestry.Read(maxLevels: 4);
var options = new HostRelayOptions { Browser = HostRelay.BrowserFromProcessNames(names, paths), Origin = origin };

// The app listens on \\.\pipe\lifeboat-pairing-<user name>. The variable lets a test point the host at its own pipe.
var pipeName = Environment.GetEnvironmentVariable("LIFEBOAT_PAIRING_PIPE") is { Length: > 0 } overridden
    ? overridden
    : PairingEndpoints.PipeName();

using var stopping = new CancellationTokenSource();
Console.CancelKeyPress += (_, e) =>
{
    e.Cancel = true;
    stopping.Cancel();
};

await using var input = Console.OpenStandardInput();
await using var output = Console.OpenStandardOutput();
var relay = new HostRelay(input, output,
    cancellationToken => PairingEndpoints.ConnectToPipeAsync(pipeName, TimeSpan.FromMilliseconds(500), cancellationToken), options);
await relay.RunAsync(stopping.Token);
return 0;
