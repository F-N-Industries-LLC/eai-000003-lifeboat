using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Lifeboat.Launch;

/// <summary>
/// Registers the native messaging host, so that a browser's extension can start it
/// (shared/schema/pairing-protocol.md, "Transport"): one manifest file beside the host binary, and
/// for each browser a registry key of the current user whose default value is the manifest's path.
/// Nothing here needs administrator rights.
/// </summary>
public sealed class NativeHostInstaller(IRegistry registry, IFileSystem files)
{
    public const string HostName = "com.lifeboat.host";
    public const string HostExecutableName = "lifeboat-host.exe";
    public const string ManifestFileName = HostName + ".json";

    /// <summary><c>Software\&lt;vendor key&gt;\NativeMessagingHosts\com.lifeboat.host</c>, under HKEY_CURRENT_USER.</summary>
    public static string RegistryKeyPath(string vendorKey) => $@"Software\{vendorKey}\NativeMessagingHosts\{HostName}";

    /// <summary>Where the manifest goes: beside the host binary.</summary>
    public static string ManifestPath(string hostExecutablePath)
    {
        var slash = hostExecutablePath.LastIndexOfAny(['\\', '/']);
        return (slash < 0 ? "" : hostExecutablePath[..(slash + 1)]) + ManifestFileName;
    }

    /// <summary>The manifest's contents, exactly as the protocol gives them.</summary>
    /// <param name="extensionIds">The ids of the extensions that may start the host. Each becomes "chrome-extension://&lt;id&gt;/".</param>
    public static string ManifestJson(string hostExecutablePath, IEnumerable<string> extensionIds)
    {
        var origins = new JsonArray();
        foreach (var id in extensionIds.Distinct(StringComparer.Ordinal))
        {
            if (id.Length != 32 || id.Any(c => c is < 'a' or > 'p')) throw new ArgumentException($"“{id}” is not an extension id.", nameof(extensionIds));
            origins.Add($"chrome-extension://{id}/");
        }
        if (origins.Count == 0) throw new ArgumentException("At least one extension id is needed.", nameof(extensionIds));
        var manifest = new JsonObject
        {
            ["name"] = HostName,
            ["description"] = "Lifeboat pairing host",
            ["path"] = hostExecutablePath,
            ["type"] = "stdio",
            ["allowed_origins"] = origins,
        };
        return manifest.ToJsonString(new JsonSerializerOptions { WriteIndented = true, Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping });
    }

    /// <summary>The origins a manifest for these ids allows; also what the pairing server should accept.</summary>
    public static IReadOnlySet<string> AllowedOrigins(IEnumerable<string> extensionIds) =>
        extensionIds.Select(id => $"chrome-extension://{id}/").ToHashSet(StringComparer.Ordinal);

    /// <summary>
    /// Write the manifest and point every browser at it. Safe to repeat: it writes the same things
    /// again. Returns the registry keys set.
    /// </summary>
    /// <param name="browsers">The browsers to register for. Null means every browser in the catalogue that the protocol names a key for.</param>
    public IReadOnlyList<string> Install(string hostExecutablePath, IEnumerable<string> extensionIds, IEnumerable<WindowsBrowser>? browsers = null)
    {
        var manifestPath = ManifestPath(hostExecutablePath);
        files.WriteAllText(manifestPath, ManifestJson(hostExecutablePath, extensionIds));
        var keys = new List<string>();
        foreach (var vendorKey in VendorKeys(browsers))
        {
            var key = RegistryKeyPath(vendorKey);
            registry.SetString(RegistryHive.CurrentUser, key, null, manifestPath);
            keys.Add(key);
        }
        return keys;
    }

    /// <summary>Remove the registry keys and the manifest. The extension then finds no host and works alone.</summary>
    public void Uninstall(string hostExecutablePath, IEnumerable<WindowsBrowser>? browsers = null)
    {
        foreach (var vendorKey in VendorKeys(browsers)) registry.DeleteKey(RegistryHive.CurrentUser, RegistryKeyPath(vendorKey));
        if (browsers is null) files.DeleteFile(ManifestPath(hostExecutablePath));
    }

    /// <summary>True when this browser's key points at a manifest that exists.</summary>
    public bool IsInstalled(WindowsBrowser browser) =>
        browser.NativeMessagingVendorKey is { } vendorKey &&
        registry.GetString(RegistryHive.CurrentUser, RegistryKeyPath(vendorKey)) is { Length: > 0 } path && files.FileExists(path);

    private static IEnumerable<string> VendorKeys(IEnumerable<WindowsBrowser>? browsers) =>
        browsers is null
            ? WindowsBrowserCatalog.NativeMessagingVendorKeys
            : browsers.Select(b => b.NativeMessagingVendorKey).OfType<string>().Distinct(StringComparer.OrdinalIgnoreCase);
}
