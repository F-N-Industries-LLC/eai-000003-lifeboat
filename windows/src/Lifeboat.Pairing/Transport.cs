using System.IO.Pipes;
using System.Net.Sockets;
using System.Threading.Channels;

namespace Lifeboat.Pairing;

/// <summary>
/// Where the app waits for a host to connect. Each accepted stream is one host, which is one
/// extension in one browser profile. The server is written against this, so the same code runs over
/// a named pipe on Windows, a Unix socket, or memory in tests.
/// </summary>
public interface IPairingListener : IAsyncDisposable
{
    /// <summary>Wait for the next connection. Throws <see cref="OperationCanceledException"/> when cancelled and <see cref="ObjectDisposedException"/> once disposed.</summary>
    Task<Stream> AcceptAsync(CancellationToken cancellationToken = default);
}

public static class PairingEndpoints
{
    /// <summary>The pipe's name without the <c>\\.\pipe\</c> prefix: <c>lifeboat-pairing-&lt;user name&gt;</c>.</summary>
    public static string PipeName(string? userName = null)
    {
        var name = userName ?? Environment.UserName;
        var safe = new string(name.Select(c => char.IsLetterOrDigit(c) || c is '-' or '_' or '.' ? c : '_').ToArray());
        return $"lifeboat-pairing-{safe}";
    }

    /// <summary>The pipe as Windows shows it.</summary>
    public static string PipePath(string? userName = null) => $@"\\.\pipe\{PipeName(userName)}";

    /// <summary>Connect to the app's pipe as a host does. Null when the app is not listening.</summary>
    public static async Task<Stream?> ConnectToPipeAsync(string pipeName, TimeSpan timeout, CancellationToken cancellationToken = default)
    {
        var client = new NamedPipeClientStream(".", pipeName, PipeDirection.InOut, PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
        try
        {
            await client.ConnectAsync(timeout, cancellationToken).ConfigureAwait(false);
            return client;
        }
        catch (Exception e) when (e is TimeoutException or IOException or UnauthorizedAccessException)
        {
            await client.DisposeAsync().ConfigureAwait(false);
            return null;
        }
        catch
        {
            await client.DisposeAsync().ConfigureAwait(false);
            throw;
        }
    }

    /// <summary>Connect to a Unix domain socket as a host does. Null when nothing listens there.</summary>
    public static async Task<Stream?> ConnectToUnixSocketAsync(string path, CancellationToken cancellationToken = default)
    {
        var socket = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
        try
        {
            await socket.ConnectAsync(new UnixDomainSocketEndPoint(path), cancellationToken).ConfigureAwait(false);
            return new NetworkStream(socket, ownsSocket: true);
        }
        catch (SocketException)
        {
            socket.Dispose();
            return null;
        }
        catch
        {
            socket.Dispose();
            throw;
        }
    }
}

/// <summary>
/// The Windows transport: a named pipe open to the current user only. Every connection gets its own
/// pipe instance, so any number of browsers and profiles can be connected at once.
/// </summary>
public sealed class NamedPipePairingListener : IPairingListener
{
    private readonly CancellationTokenSource _disposed = new();
    private NamedPipeServerStream? _waiting;

    public NamedPipePairingListener(string? pipeName = null) => PipeName = pipeName ?? PairingEndpoints.PipeName();

    public string PipeName { get; }

    /// <summary>What each direction of a connection can hold before a writer waits for the reader.</summary>
    public const int PipeBufferBytes = 64 * 1024;

    public async Task<Stream> AcceptAsync(CancellationToken cancellationToken = default)
    {
        ObjectDisposedException.ThrowIf(_disposed.IsCancellationRequested, this);
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken, _disposed.Token);
        // Real buffers in both directions. With the default of none, a write on Windows does not complete
        // until the other end has read it, so a side that writes and then reads waits forever on a peer
        // that does the same (a Unix socket, which is what a pipe is elsewhere, always has a buffer).
        var server = new NamedPipeServerStream(
            PipeName, PipeDirection.InOut, NamedPipeServerStream.MaxAllowedServerInstances, PipeTransmissionMode.Byte,
            PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly, PipeBufferBytes, PipeBufferBytes);
        _waiting = server;
        try
        {
            await server.WaitForConnectionAsync(linked.Token).ConfigureAwait(false);
            _waiting = null;
            return server;
        }
        catch
        {
            _waiting = null;
            await server.DisposeAsync().ConfigureAwait(false);
            if (_disposed.IsCancellationRequested && !cancellationToken.IsCancellationRequested) throw new ObjectDisposedException(nameof(NamedPipePairingListener));
            throw;
        }
    }

    public async ValueTask DisposeAsync()
    {
        if (_disposed.IsCancellationRequested) return;
        await _disposed.CancelAsync().ConfigureAwait(false);
        if (_waiting is { } waiting) await waiting.DisposeAsync().ConfigureAwait(false);
        _disposed.Dispose();
    }
}

/// <summary>A Unix domain socket with mode 0600: the transport the Mac app uses, and a real socket for tests on this side.</summary>
public sealed class UnixSocketPairingListener : IPairingListener
{
    private readonly Socket _socket;
    private bool _disposed;

    public UnixSocketPairingListener(string path)
    {
        Path = path;
        if (File.Exists(path)) File.Delete(path);
        _socket = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
        _socket.Bind(new UnixDomainSocketEndPoint(path));
        if (!OperatingSystem.IsWindows()) File.SetUnixFileMode(path, UnixFileMode.UserRead | UnixFileMode.UserWrite);
        _socket.Listen(16);
    }

    public string Path { get; }

    public async Task<Stream> AcceptAsync(CancellationToken cancellationToken = default)
    {
        ObjectDisposedException.ThrowIf(_disposed, this);
        try
        {
            var client = await _socket.AcceptAsync(cancellationToken).ConfigureAwait(false);
            return new NetworkStream(client, ownsSocket: true);
        }
        catch (SocketException) when (_disposed)
        {
            throw new ObjectDisposedException(nameof(UnixSocketPairingListener));
        }
    }

    public ValueTask DisposeAsync()
    {
        if (_disposed) return ValueTask.CompletedTask;
        _disposed = true;
        _socket.Dispose();
        try
        {
            File.Delete(Path);
        }
        catch (IOException)
        {
            // Left behind; the next listener deletes it before binding.
        }
        return ValueTask.CompletedTask;
    }
}

/// <summary>A listener with no operating system underneath, for tests: <see cref="Connect"/> is the host's end.</summary>
public sealed class InMemoryPairingListener : IPairingListener
{
    private readonly Channel<Stream> _incoming = Channel.CreateUnbounded<Stream>();

    /// <summary>Open a connection and return the far end of it. The near end comes out of <see cref="AcceptAsync"/>.</summary>
    public Stream Connect()
    {
        var (near, far) = DuplexStream.CreatePair();
        if (!_incoming.Writer.TryWrite(near)) throw new ObjectDisposedException(nameof(InMemoryPairingListener));
        return far;
    }

    public async Task<Stream> AcceptAsync(CancellationToken cancellationToken = default)
    {
        try
        {
            return await _incoming.Reader.ReadAsync(cancellationToken).ConfigureAwait(false);
        }
        catch (ChannelClosedException)
        {
            throw new ObjectDisposedException(nameof(InMemoryPairingListener));
        }
    }

    public ValueTask DisposeAsync()
    {
        _incoming.Writer.TryComplete();
        return ValueTask.CompletedTask;
    }
}

/// <summary>Two streams joined back to back: what one writes the other reads. Closing either ends both directions.</summary>
public sealed class DuplexStream : Stream
{
    /// <summary>One direction: bytes written at one end wait here until the other end reads them.</summary>
    private sealed class Half
    {
        private readonly Lock _lock = new();
        private readonly Queue<ReadOnlyMemory<byte>> _segments = new();
        private TaskCompletionSource? _waiter;
        private int _headOffset;
        private bool _closed;

        public void Write(ReadOnlySpan<byte> data)
        {
            if (data.IsEmpty) return;
            TaskCompletionSource? waiter;
            lock (_lock)
            {
                if (_closed) throw new IOException("The connection is closed.");
                _segments.Enqueue(data.ToArray());
                waiter = _waiter;
                _waiter = null;
            }
            waiter?.TrySetResult();
        }

        public async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken)
        {
            if (buffer.IsEmpty) return 0;
            while (true)
            {
                Task wait;
                lock (_lock)
                {
                    if (_segments.Count > 0)
                    {
                        var copied = 0;
                        while (copied < buffer.Length && _segments.Count > 0)
                        {
                            var head = _segments.Peek()[_headOffset..];
                            var take = Math.Min(head.Length, buffer.Length - copied);
                            head[..take].CopyTo(buffer[copied..]);
                            copied += take;
                            if (take == head.Length)
                            {
                                _segments.Dequeue();
                                _headOffset = 0;
                            }
                            else _headOffset += take;
                        }
                        return copied;
                    }
                    if (_closed) return 0;
                    _waiter ??= new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                    wait = _waiter.Task;
                }
                await wait.WaitAsync(cancellationToken).ConfigureAwait(false);
            }
        }

        public void Close()
        {
            TaskCompletionSource? waiter;
            lock (_lock)
            {
                _closed = true;
                waiter = _waiter;
                _waiter = null;
            }
            waiter?.TrySetResult();
        }
    }

    private readonly Half _incoming;
    private readonly Half _outgoing;
    private bool _disposed;

    private DuplexStream(Half incoming, Half outgoing)
    {
        _incoming = incoming;
        _outgoing = outgoing;
    }

    public static (DuplexStream A, DuplexStream B) CreatePair()
    {
        var aToB = new Half();
        var bToA = new Half();
        return (new DuplexStream(bToA, aToB), new DuplexStream(aToB, bToA));
    }

    public override bool CanRead => !_disposed;
    public override bool CanWrite => !_disposed;
    public override bool CanSeek => false;
    public override long Length => throw new NotSupportedException();
    public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }

    public override int Read(byte[] buffer, int offset, int count) =>
        _incoming.ReadAsync(buffer.AsMemory(offset, count), CancellationToken.None).AsTask().GetAwaiter().GetResult();

    public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default) =>
        _incoming.ReadAsync(buffer, cancellationToken);

    public override Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken) =>
        _incoming.ReadAsync(buffer.AsMemory(offset, count), cancellationToken).AsTask();

    public override void Write(byte[] buffer, int offset, int count) => _outgoing.Write(buffer.AsSpan(offset, count));

    public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();
        _outgoing.Write(buffer.Span);
        return ValueTask.CompletedTask;
    }

    public override Task WriteAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken) =>
        WriteAsync(buffer.AsMemory(offset, count), cancellationToken).AsTask();

    public override void Flush() { }
    public override Task FlushAsync(CancellationToken cancellationToken) => Task.CompletedTask;
    public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
    public override void SetLength(long value) => throw new NotSupportedException();

    protected override void Dispose(bool disposing)
    {
        if (disposing && !_disposed)
        {
            _disposed = true;
            // Both directions end: the other side reads end-of-stream, and so does a read pending here.
            _outgoing.Close();
            _incoming.Close();
        }
        base.Dispose(disposing);
    }
}
