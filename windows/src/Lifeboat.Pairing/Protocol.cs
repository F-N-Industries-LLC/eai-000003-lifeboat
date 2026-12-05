using System.Buffers.Binary;
using Lifeboat.Drivers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using Lifeboat.Core.Model;

namespace Lifeboat.Pairing;

/// <summary>The pairing protocol's constants (shared/schema/pairing-protocol.md, version 1).</summary>
public static class PairingProtocol
{
    public const int Version = 1;
    public const string HostName = "com.lifeboat.host";

    /// <summary>Senders keep every message under this and split larger ones into <c>data.chunk</c> messages.</summary>
    public const int ChunkThresholdBytes = 900_000;
    /// <summary>The most the browser delivers to an extension in one message.</summary>
    public const int MaxBytesTowardsExtension = 1024 * 1024;
    /// <summary>The most an extension may send in one message.</summary>
    public const int MaxBytesFromExtension = 64 * 1024 * 1024;

    public static readonly TimeSpan PingInterval = TimeSpan.FromSeconds(20);
    public static readonly TimeSpan HostRetryInterval = TimeSpan.FromSeconds(2);
}

public static class MessageTypes
{
    // Host
    public const string HostHello = "host.hello";
    public const string HostAppNotRunning = "host.appNotRunning";
    // Extension to app
    public const string Hello = "hello";
    public const string TabsSnapshot = "tabs.snapshot";
    public const string MediaState = "media.state";
    public const string DataChanged = "data.changed";
    public const string ArchiveAdded = "archive.added";
    public const string LinkRouted = "link.routed";
    public const string Result = "result";
    public const string Pong = "pong";
    // App to extension
    public const string Welcome = "welcome";
    public const string PairConfirmed = "pair.confirmed";
    public const string PairDeclined = "pair.declined";
    public const string DataReplace = "data.replace";
    public const string Command = "command";
    public const string SnapshotRequest = "snapshot.request";
    public const string Ping = "ping";
    // Either way
    public const string DataChunk = "data.chunk";
}

/// <summary>The commands the app can send (protocol, "Commands").</summary>
public static class CommandNames
{
    public const string TabsOpen = "tabs.open";
    public const string TabsFocus = "tabs.focus";
    public const string TabsClose = "tabs.close";
    public const string TabsNavigate = "tabs.navigate";
    public const string TabsMove = "tabs.move";
    public const string WindowsFocus = "windows.focus";
    public const string WindowsSetFrame = "windows.setFrame";
    public const string SpacesActivate = "spaces.activate";
    public const string MediaControl = "media.control";
    public const string PeekOpen = "peek.open";
    public const string SplitCreate = "split.create";
    public const string SplitRemove = "split.remove";
    public const string SplitSwap = "split.swap";
    public const string BoostsSetEnabled = "boosts.setEnabled";
    public const string BoostsSetAllEnabled = "boosts.setAllEnabled";
    public const string BookmarksSearch = "bookmarks.search";
    public const string HistorySearch = "history.search";

    public static IReadOnlyList<string> All { get; } =
    [
        TabsOpen, TabsFocus, TabsClose, TabsNavigate, TabsMove, WindowsFocus, WindowsSetFrame, SpacesActivate, MediaControl, PeekOpen,
        SplitCreate, SplitRemove, SplitSwap, BoostsSetEnabled, BoostsSetAllEnabled,
    ];
}

/// <summary>The envelope every message travels in: <c>{"v":1,"type":"…","id":"…","replyTo":"…","payload":{}}</c>.</summary>
public sealed class PairingMessage
{
    [JsonPropertyName("v")] public int V { get; set; } = PairingProtocol.Version;
    [JsonPropertyName("type")] public string Type { get; set; } = "";

    [JsonPropertyName("id"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? Id { get; set; }

    [JsonPropertyName("replyTo"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? ReplyTo { get; set; }

    [JsonPropertyName("payload"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public JsonObject? Payload { get; set; }

    /// <summary>Anything else a newer sender added; kept so that a relay passes it on.</summary>
    [JsonExtensionData] public Dictionary<string, JsonElement>? Extra { get; set; }

    public PairingMessage() { }

    public PairingMessage(string type, JsonObject? payload = null, string? id = null, string? replyTo = null)
    {
        Type = type;
        Payload = payload;
        Id = id;
        ReplyTo = replyTo;
    }

    public byte[] ToUtf8() => JsonSerializer.SerializeToUtf8Bytes(this, LifeboatJson.Options);

    public string ToJson() => JsonSerializer.Serialize(this, LifeboatJson.Options);

    /// <summary>Read one message. Null when the bytes are not a JSON object with a text "type".</summary>
    public static PairingMessage? TryParse(ReadOnlySpan<byte> utf8)
    {
        try
        {
            var message = JsonSerializer.Deserialize<PairingMessage>(utf8, LifeboatJson.Options);
            return message is null || string.IsNullOrEmpty(message.Type) ? null : message;
        }
        catch (JsonException)
        {
            return null;
        }
    }

    public static PairingMessage? TryParse(string json) => TryParse(Encoding.UTF8.GetBytes(json));

    /// <summary>A <c>result</c> that answers <paramref name="request"/>.</summary>
    public static PairingMessage ResultFor(PairingMessage request, bool ok, string? error = null, JsonObject? data = null)
    {
        var payload = new JsonObject { ["ok"] = ok };
        if (error is not null) payload["error"] = error;
        if (data is not null) payload["data"] = data;
        return new PairingMessage(MessageTypes.Result, payload, replyTo: request.Id);
    }
}

/// <summary>The error strings a receiver may rely on (pairing protocol, "Loose ends, decided").</summary>
public static class PairingErrors
{
    /// <summary>The receiver knows the request but cannot do it here, or the source is not turned on.</summary>
    public const string Unsupported = "unsupported";
    /// <summary>A message of a type, or a command of a name, the receiver does not know.</summary>
    public const string Unknown = "unknown";
    /// <summary>The message is of a newer protocol than the receiver reads.</summary>
    public const string Version = "version";
    /// <summary>The tab, window, Space or Boost named does not exist.</summary>
    public const string NotFound = "notFound";
    /// <summary>The browser or the user refused.</summary>
    public const string Denied = "denied";
    /// <summary>Anything else. A human-readable <c>detail</c> may accompany it.</summary>
    public const string Failed = "failed";

    public static IReadOnlyList<string> All { get; } = [Unsupported, Unknown, Version, NotFound, Denied, Failed];

    /// <summary>What a failed command means to the driver that sent it. The detail is kept for the user, never parsed.</summary>
    public static DriverException ToException(string error, string? detail = null) => error switch
    {
        Unsupported or Unknown => new DriverException(DriverErrorKind.Unsupported, detail ?? error),
        Version => new DriverException(DriverErrorKind.Unsupported, "The extension speaks another protocol version."),
        NotFound or "tabNotFound" or "noTab" => new DriverException(DriverErrorKind.TabNotFound, detail ?? error),
        "windowNotFound" or "noWindow" => new DriverException(DriverErrorKind.WindowNotFound, detail ?? error),
        Denied => new DriverException(DriverErrorKind.AccessDenied, detail ?? error),
        _ => new DriverException(DriverErrorKind.Failed, detail ?? error),
    };
}

/// <summary>The framing on both hops: a 32-bit little-endian length, then that many bytes of UTF-8 JSON.</summary>
public static class MessageFraming
{
    public static async Task WriteAsync(Stream stream, ReadOnlyMemory<byte> body, CancellationToken cancellationToken = default)
    {
        // One write per message, so that two writers that take turns can never interleave a header and a body.
        var frame = new byte[4 + body.Length];
        BinaryPrimitives.WriteUInt32LittleEndian(frame, (uint)body.Length);
        body.CopyTo(frame.AsMemory(4));
        await stream.WriteAsync(frame, cancellationToken).ConfigureAwait(false);
        await stream.FlushAsync(cancellationToken).ConfigureAwait(false);
    }

    /// <summary>
    /// Read one message body. Null when the stream ended cleanly before a new message began.
    /// Throws <see cref="InvalidDataException"/> for a length over <paramref name="maxBytes"/> and
    /// <see cref="EndOfStreamException"/> when the stream ends inside a message.
    /// </summary>
    public static async Task<byte[]?> ReadAsync(Stream stream, int maxBytes = PairingProtocol.MaxBytesFromExtension, CancellationToken cancellationToken = default)
    {
        var header = new byte[4];
        var read = 0;
        while (read < 4)
        {
            var n = await stream.ReadAsync(header.AsMemory(read), cancellationToken).ConfigureAwait(false);
            if (n == 0)
            {
                if (read == 0) return null;
                throw new EndOfStreamException("The stream ended inside a message header.");
            }
            read += n;
        }
        var length = BinaryPrimitives.ReadUInt32LittleEndian(header);
        if (length > (uint)maxBytes) throw new InvalidDataException($"A message of {length} bytes is over the limit of {maxBytes}.");
        var body = new byte[length];
        await stream.ReadExactlyAsync(body, cancellationToken).ConfigureAwait(false);
        return body;
    }
}

/// <summary>Splits a message whose JSON is over the limit into <c>data.chunk</c> messages, and puts them together again.</summary>
public static class Chunking
{
    /// <summary>Characters per slice. A character is at most 3 bytes of UTF-8 here, so a slice stays well under the limit.</summary>
    public const int SliceChars = 250_000;

    /// <summary>The message itself when it fits; otherwise the <c>data.chunk</c> messages that carry it, in order.</summary>
    public static IReadOnlyList<PairingMessage> Split(PairingMessage message, int thresholdBytes = PairingProtocol.ChunkThresholdBytes, int sliceChars = SliceChars)
    {
        var json = message.ToJson();
        if (Encoding.UTF8.GetByteCount(json) <= thresholdBytes) return [message];

        var slices = new List<string>();
        for (var start = 0; start < json.Length;)
        {
            var length = Math.Min(sliceChars, json.Length - start);
            // Never cut a surrogate pair in two: each slice must be text on its own.
            if (start + length < json.Length && char.IsHighSurrogate(json[start + length - 1])) length--;
            slices.Add(json.Substring(start, length));
            start += length;
        }
        var transfer = LifeboatJson.NewId();
        return slices.Select((slice, index) => new PairingMessage(MessageTypes.DataChunk, new JsonObject
        {
            ["transfer"] = transfer, ["index"] = index, ["count"] = slices.Count, ["data"] = slice,
        })).ToArray();
    }
}

/// <summary>Collects <c>data.chunk</c> messages. Not thread-safe: one per connection, used from its read loop.</summary>
public sealed class ChunkAssembler(int maxTotalChars = PairingProtocol.MaxBytesFromExtension, int maxTransfers = 4)
{
    private sealed class Transfer
    {
        public required string?[] Slices;
        public int Received;
        public long Chars;
    }

    private readonly Dictionary<string, Transfer> _transfers = new(StringComparer.Ordinal);
    private readonly List<string> _order = [];

    /// <summary>
    /// Take one chunk. Returns the original message once its last slice has arrived, otherwise null.
    /// A chunk that makes no sense (bad index, a count that changes, too much data) drops its transfer.
    /// </summary>
    public PairingMessage? Add(JsonObject? payload)
    {
        if (payload is null) return null;
        if (!TryString(payload["transfer"], out var id) || !TryInt(payload["index"], out var index) || !TryInt(payload["count"], out var count) ||
            !TryString(payload["data"], out var data) || count < 1 || count > 100_000 || index < 0 || index >= count)
            return null;

        if (!_transfers.TryGetValue(id, out var transfer))
        {
            if (_order.Count >= maxTransfers)
            {
                // An unfinished transfer is given up for a newer one; the sender repeats full state anyway.
                _transfers.Remove(_order[0]);
                _order.RemoveAt(0);
            }
            transfer = new Transfer { Slices = new string?[count] };
            _transfers[id] = transfer;
            _order.Add(id);
        }
        if (transfer.Slices.Length != count)
        {
            Drop(id);
            return null;
        }
        if (transfer.Slices[index] is null)
        {
            transfer.Slices[index] = data;
            transfer.Received++;
            transfer.Chars += data.Length;
            if (transfer.Chars > maxTotalChars)
            {
                Drop(id);
                return null;
            }
        }
        if (transfer.Received < count) return null;

        Drop(id);
        return PairingMessage.TryParse(string.Concat(transfer.Slices));
    }

    private void Drop(string id)
    {
        _transfers.Remove(id);
        _order.Remove(id);
    }

    private static bool TryString(JsonNode? node, out string value)
    {
        value = "";
        if (node is not JsonValue v || v.GetValueKind() != JsonValueKind.String) return false;
        value = v.GetValue<string>();
        return true;
    }

    private static bool TryInt(JsonNode? node, out int value)
    {
        value = 0;
        return node is JsonValue v && v.GetValueKind() == JsonValueKind.Number && int.TryParse(v.ToJsonString(), out value);
    }
}
