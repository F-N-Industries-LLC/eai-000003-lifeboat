using System.Globalization;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;

namespace Lifeboat.Core.Model;

/// <summary>How Lifeboat reads and writes its JSON: one place, so every file agrees.</summary>
public static class LifeboatJson
{
    /// <summary>Compact output, for messages.</summary>
    public static JsonSerializerOptions Options { get; } = Create(indented: false);

    /// <summary>Indented output, for files a person may open.</summary>
    public static JsonSerializerOptions IndentedOptions { get; } = Create(indented: true);

    private static JsonSerializerOptions Create(bool indented)
    {
        var options = new JsonSerializerOptions
        {
            WriteIndented = indented,
            Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
            PropertyNameCaseInsensitive = false,
            AllowTrailingCommas = false,
            ReadCommentHandling = JsonCommentHandling.Disallow,
            NumberHandling = JsonNumberHandling.Strict,
        };
        options.Converters.Add(new JsonStringEnumConverter(JsonNamingPolicy.CamelCase, allowIntegerValues: false));
        options.Converters.Add(new TimeConverter());
        options.MakeReadOnly(populateMissingResolver: true);
        return options;
    }

    public static string Serialize<T>(T value, bool indented = false) =>
        JsonSerializer.Serialize(value, indented ? IndentedOptions : Options);

    /// <summary>UTF-8 without a byte-order mark, as the backup file rules require.</summary>
    public static byte[] SerializeToUtf8<T>(T value, bool indented = true) =>
        JsonSerializer.SerializeToUtf8Bytes(value, indented ? IndentedOptions : Options);

    public static T Deserialize<T>(string json) =>
        JsonSerializer.Deserialize<T>(json, Options) ?? throw new JsonException("The document is null.");

    public static T Deserialize<T>(JsonNode node) =>
        node.Deserialize<T>(Options) ?? throw new JsonException("The document is null.");

    public static JsonNode ToNode<T>(T value) =>
        JsonSerializer.SerializeToNode(value, Options) ?? throw new JsonException("The value is null.");

    public static T Clone<T>(T value) =>
        JsonSerializer.Deserialize<T>(JsonSerializer.SerializeToUtf8Bytes(value, Options), Options)
        ?? throw new JsonException("The value is null.");

    /// <summary>A new lowercase UUID.</summary>
    public static string NewId() => Guid.NewGuid().ToString("D");

    /// <summary>ISO 8601 in UTC with a trailing Z. Fractional seconds only when there are any.</summary>
    public static string FormatTime(DateTimeOffset time)
    {
        var utc = time.UtcDateTime;
        var text = utc.ToString("yyyy-MM-dd'T'HH:mm:ss", CultureInfo.InvariantCulture);
        var fraction = utc.Ticks % TimeSpan.TicksPerSecond;
        // Milliseconds are written as three digits, the way every other writer of this format does; finer times in full.
        if (fraction != 0)
            text += "." + (fraction % TimeSpan.TicksPerMillisecond == 0
                ? (fraction / TimeSpan.TicksPerMillisecond).ToString("000", CultureInfo.InvariantCulture)
                : fraction.ToString("0000000", CultureInfo.InvariantCulture).TrimEnd('0'));
        return text + "Z";
    }

    public static bool TryParseTime(string? text, out DateTimeOffset time)
    {
        time = default;
        if (string.IsNullOrEmpty(text) || text.Length < 20 || text[10] is not ('T' or 't')) return false;
        if (!DateTimeOffset.TryParse(text, CultureInfo.InvariantCulture,
                DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out time)) return false;
        // A date-time needs an explicit offset or Z; a bare local time is not one.
        var tail = text.AsSpan(19);
        return tail.IndexOfAny('Z', 'z') >= 0 || tail.IndexOfAny('+', '-') >= 0;
    }

    /// <summary>The time a change is stamped with: whole milliseconds, so it survives any reader.</summary>
    public static DateTimeOffset Stamp(DateTimeOffset now)
    {
        var utc = now.ToUniversalTime();
        return new DateTimeOffset(utc.Ticks - utc.Ticks % TimeSpan.TicksPerMillisecond, TimeSpan.Zero);
    }

    /// <summary>Remove a UTF-8 byte-order mark if there is one.</summary>
    public static ReadOnlySpan<byte> WithoutBom(ReadOnlySpan<byte> bytes) =>
        bytes.StartsWith(Encoding.UTF8.Preamble) ? bytes[Encoding.UTF8.Preamble.Length..] : bytes;

    private sealed class TimeConverter : JsonConverter<DateTimeOffset>
    {
        public override DateTimeOffset Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) =>
            reader.TokenType == JsonTokenType.String && TryParseTime(reader.GetString(), out var time)
                ? time
                : throw new JsonException("Not an ISO 8601 time.");

        public override void Write(Utf8JsonWriter writer, DateTimeOffset value, JsonSerializerOptions options) =>
            writer.WriteStringValue(FormatTime(value));
    }
}

/// <summary>Address handling shared by matching, routing and import.</summary>
public static class Address
{
    /// <summary>
    /// The form two addresses are compared in (shared/schema/README.md): lowercase scheme and host, no
    /// leading "www.", no fragment, no trailing "/" on the path, query kept. Used for matching only,
    /// never for storage.
    /// </summary>
    public static string Normalize(string? address)
    {
        if (string.IsNullOrEmpty(address)) return "";
        var text = address.Trim();
        var hash = text.IndexOf('#');
        if (hash >= 0) text = text[..hash];

        var schemeEnd = text.IndexOf("://", StringComparison.Ordinal);
        if (schemeEnd <= 0) return text;
        var scheme = text[..schemeEnd].ToLowerInvariant();
        var rest = text[(schemeEnd + 3)..];

        var authorityEnd = rest.IndexOfAny(['/', '?']);
        var authority = authorityEnd < 0 ? rest : rest[..authorityEnd];
        var tail = authorityEnd < 0 ? "" : rest[authorityEnd..];

        var at = authority.LastIndexOf('@');
        var userInfo = at >= 0 ? authority[..(at + 1)] : "";
        var host = (at >= 0 ? authority[(at + 1)..] : authority).ToLowerInvariant();
        if (host.StartsWith("www.", StringComparison.Ordinal)) host = host[4..];

        var queryStart = tail.IndexOf('?');
        var path = queryStart < 0 ? tail : tail[..queryStart];
        var query = queryStart < 0 ? "" : tail[queryStart..];
        if (path.EndsWith('/')) path = path[..^1];

        return $"{scheme}://{userInfo}{host}{path}{query}";
    }

    public static bool Same(string? a, string? b) => string.Equals(Normalize(a), Normalize(b), StringComparison.Ordinal);

    /// <summary>The lowercase host of an address, or null when it has none that can be parsed.</summary>
    public static string? Host(string? address)
    {
        if (string.IsNullOrWhiteSpace(address)) return null;
        var trimmed = address.Trim();
        if (!Uri.TryCreate(trimmed, UriKind.Absolute, out var uri)) return null;
        // Only an address with an authority ("scheme://host…") has a host. .NET also reads one out of
        // "mailto:someone@example.com", where the Mac app and the extension (and the URL standard)
        // find none, so a hostIs or hostEndsWith rule matched a mail link on Windows only (found by
        // shared/integration's routing parity run).
        if (string.CompareOrdinal(trimmed, uri.Scheme.Length, "://", 0, 3) != 0) return null;
        if (string.IsNullOrEmpty(uri.Host)) return null;
        if (uri.HostNameType is not (UriHostNameType.Dns or UriHostNameType.IPv4 or UriHostNameType.IPv6)) return null;
        return uri.IdnHost.ToLowerInvariant();
    }

    /// <summary>The host the way a Boost stores it: lowercase, without "www.".</summary>
    public static string? Site(string? address)
    {
        var host = Host(address);
        return host is null ? null : host.StartsWith("www.", StringComparison.Ordinal) ? host[4..] : host;
    }

    /// <summary>True for an absolute http or https address.</summary>
    public static bool IsWeb(string? address) =>
        address is not null && Uri.TryCreate(address.Trim(), UriKind.Absolute, out var uri) &&
        (uri.Scheme == Uri.UriSchemeHttp || uri.Scheme == Uri.UriSchemeHttps);

    public static Uri? ToUri(string? address) =>
        address is not null && Uri.TryCreate(address.Trim(), UriKind.Absolute, out var uri) ? uri : null;
}
