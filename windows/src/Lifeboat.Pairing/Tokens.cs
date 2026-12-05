using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using Lifeboat.Core.Model;
using Lifeboat.Core.Store;
using Lifeboat.Drivers;

namespace Lifeboat.Pairing;

/// <summary>
/// Asks the user the one pairing question (E6 requirement 1): "Pair Lifeboat with its extension in
/// Google Chrome?". The shell shows it; tests answer it directly.
/// </summary>
public interface IPairingConfirmation
{
    /// <param name="browser">The browser the extension runs in.</param>
    /// <param name="profileHint">The profile's name or email as the extension knows it, or null.</param>
    /// <returns>True for yes. False declines; the extension then stops asking until the user asks from its settings.</returns>
    Task<bool> ConfirmAsync(BrowserDescriptor browser, string? profileHint, CancellationToken cancellationToken = default);

    /// <summary>The question, worded the same everywhere.</summary>
    static string Question(BrowserDescriptor browser) => $"Pair Lifeboat with its extension in {browser.DisplayName}?";
}

/// <summary>Remembers which extensions are paired. A token is a secret the extension keeps; the app keeps only what it needs to recognise it.</summary>
public interface IPairingTokenStore
{
    bool IsKnown(BrowserId browser, string token);
    /// <summary>True when any extension in this browser has ever been paired and not forgotten.</summary>
    bool HasAny(BrowserId browser);
    void Add(BrowserId browser, string token);
    /// <summary>Forget one token kept under this browser, for a pairing that moves to another browser id.</summary>
    void Remove(BrowserId browser, string token);
    /// <summary>Forget every pairing with this browser. Its extensions must be confirmed again.</summary>
    void Forget(BrowserId browser);
}

public static class PairingTokens
{
    /// <summary>A new token: 32 random bytes, base64url without padding.</summary>
    public static string NewToken()
    {
        Span<byte> bytes = stackalloc byte[32];
        RandomNumberGenerator.Fill(bytes);
        return Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');
    }

    internal static string Fingerprint(string token) => Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(token)));
}

/// <summary>Tokens kept in memory, for tests and for a session that must not touch the disk.</summary>
public sealed class InMemoryPairingTokenStore : IPairingTokenStore
{
    private readonly Lock _lock = new();
    private readonly Dictionary<BrowserId, HashSet<string>> _tokens = [];

    public bool IsKnown(BrowserId browser, string token)
    {
        lock (_lock) return _tokens.TryGetValue(browser, out var set) && set.Contains(PairingTokens.Fingerprint(token));
    }

    public bool HasAny(BrowserId browser)
    {
        lock (_lock) return _tokens.TryGetValue(browser, out var set) && set.Count > 0;
    }

    public void Add(BrowserId browser, string token)
    {
        lock (_lock)
        {
            if (!_tokens.TryGetValue(browser, out var set)) _tokens[browser] = set = [];
            set.Add(PairingTokens.Fingerprint(token));
        }
    }

    public void Remove(BrowserId browser, string token)
    {
        lock (_lock)
        {
            if (_tokens.TryGetValue(browser, out var set) && set.Remove(PairingTokens.Fingerprint(token)) && set.Count == 0) _tokens.Remove(browser);
        }
    }

    public void Forget(BrowserId browser)
    {
        lock (_lock) _tokens.Remove(browser);
    }
}

/// <summary>
/// Tokens kept in a file beside the document (<c>pairing.json</c>). Only a SHA-256 fingerprint of
/// each token is stored, so reading the file does not let another program pose as the extension.
/// </summary>
public sealed class FilePairingTokenStore : IPairingTokenStore
{
    public const string FileName = "pairing.json";

    private sealed class FileShape
    {
        [JsonPropertyName("paired")] public Dictionary<string, List<string>> Paired { get; set; } = [];
    }

    private readonly Lock _lock = new();
    private readonly string _path;
    private readonly FileShape _state;

    public FilePairingTokenStore(string path)
    {
        _path = path;
        try
        {
            _state = File.Exists(path) ? LifeboatJson.Deserialize<FileShape>(File.ReadAllText(path)) : new FileShape();
        }
        catch (Exception e) when (e is JsonException or IOException or UnauthorizedAccessException)
        {
            // An unreadable file means nobody is paired: each extension is asked about once more.
            _state = new FileShape();
        }
    }

    /// <summary>The store in the document directory.</summary>
    public static FilePairingTokenStore In(string directory) => new(Path.Combine(directory, FileName));

    public bool IsKnown(BrowserId browser, string token)
    {
        lock (_lock) return _state.Paired.TryGetValue(browser.Value, out var list) && list.Contains(PairingTokens.Fingerprint(token));
    }

    public bool HasAny(BrowserId browser)
    {
        lock (_lock) return _state.Paired.TryGetValue(browser.Value, out var list) && list.Count > 0;
    }

    public void Add(BrowserId browser, string token)
    {
        lock (_lock)
        {
            if (!_state.Paired.TryGetValue(browser.Value, out var list)) _state.Paired[browser.Value] = list = [];
            var fingerprint = PairingTokens.Fingerprint(token);
            if (list.Contains(fingerprint)) return;
            list.Add(fingerprint);
            Save();
        }
    }

    public void Remove(BrowserId browser, string token)
    {
        lock (_lock)
        {
            if (!_state.Paired.TryGetValue(browser.Value, out var list) || !list.Remove(PairingTokens.Fingerprint(token))) return;
            if (list.Count == 0) _state.Paired.Remove(browser.Value);
            Save();
        }
    }

    public void Forget(BrowserId browser)
    {
        lock (_lock)
        {
            if (_state.Paired.Remove(browser.Value)) Save();
        }
    }

    private void Save() => AtomicFile.WriteText(_path, LifeboatJson.Serialize(_state, indented: true));
}
