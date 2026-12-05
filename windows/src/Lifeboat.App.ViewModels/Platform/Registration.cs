using System.Text.Json;
using System.Text.Json.Nodes;
using Lifeboat.Drivers;
using Lifeboat.Launch;

namespace Lifeboat.App.Platform;

/// <summary>
/// Registers Lifeboat as a browser for http and https for the current user, so that it is listed in
/// Windows Settings > Default apps (F5 requirement 1). Everything is under HKEY_CURRENT_USER: no
/// administrator rights. Windows does not let an app make itself the default: the user chooses
/// Lifeboat in Settings, and <see cref="SettingsPage"/> is the page to open for that.
/// </summary>
public sealed class DefaultBrowserRegistration(IRegistry registry, string executablePath)
{
    public const string AppName = "Lifeboat";
    public const string ProgId = "LifeboatURL";
    public const string ClientKey = @"Software\Clients\StartMenuInternet\Lifeboat";
    public const string CapabilitiesKey = ClientKey + @"\Capabilities";
    public const string ProgIdKey = @"Software\Classes\" + ProgId;
    public const string RegisteredApplicationsKey = @"Software\RegisteredApplications";
    public const string Description = "Lifeboat opens links in the right Space, browser and profile, or in a mini window.";
    /// <summary>The page of Windows Settings where the default browser is chosen.</summary>
    public const string SettingsPage = "ms-settings:defaultapps";
    public static readonly IReadOnlyList<string> Schemes = ["http", "https"];
    /// <summary>Lifeboat's own scheme (X4): <c>lifeboat://open</c>, <c>lifeboat://space/…</c>, <c>lifeboat://command/…</c>.</summary>
    public const string SchemeKey = @"Software\Classes\" + Lifeboat.Core.Links.LifeboatLinks.Scheme;

    private static string UserChoiceKey(string scheme) =>
        $@"Software\Microsoft\Windows\Shell\Associations\UrlAssociations\{scheme}\UserChoice";

    /// <summary>
    /// The command Windows runs for a link. Everything after "--" is an address and never an option,
    /// so nothing in a link can be read as a switch.
    /// </summary>
    public string OpenCommand => $"\"{executablePath}\" {LaunchRequest.LinkSwitch} -- \"%1\"";

    private string Icon => $"\"{executablePath}\",0";

    /// <summary>Write the registration. Safe to repeat: it writes the same values again (and follows the app when it has moved).</summary>
    public void Register()
    {
        const RegistryHive user = RegistryHive.CurrentUser;
        registry.SetString(user, ClientKey, null, AppName);
        registry.SetString(user, ClientKey + @"\DefaultIcon", null, Icon);
        registry.SetString(user, ClientKey + @"\shell\open\command", null, $"\"{executablePath}\"");
        registry.SetString(user, CapabilitiesKey, "ApplicationName", AppName);
        registry.SetString(user, CapabilitiesKey, "ApplicationDescription", Description);
        registry.SetString(user, CapabilitiesKey, "ApplicationIcon", Icon);
        registry.SetString(user, CapabilitiesKey + @"\StartMenu", "StartMenuInternet", AppName);
        foreach (var scheme in Schemes) registry.SetString(user, CapabilitiesKey + @"\URLAssociations", scheme, ProgId);

        registry.SetString(user, ProgIdKey, null, "Lifeboat link");
        registry.SetString(user, ProgIdKey, "URL Protocol", "");
        registry.SetString(user, ProgIdKey, "FriendlyTypeName", "Lifeboat link");
        registry.SetString(user, ProgIdKey + @"\DefaultIcon", null, Icon);
        registry.SetString(user, ProgIdKey + @"\Application", "ApplicationName", AppName);
        registry.SetString(user, ProgIdKey + @"\Application", "ApplicationDescription", Description);
        registry.SetString(user, ProgIdKey + @"\Application", "ApplicationIcon", Icon);
        registry.SetString(user, ProgIdKey + @"\shell\open\command", null, OpenCommand);

        registry.SetString(user, RegisteredApplicationsKey, AppName, CapabilitiesKey);
        RegisterScheme();
    }

    /// <summary>
    /// Register the <c>lifeboat://</c> scheme for the current user (X4), so that other apps and
    /// scripts can ask Lifeboat to open, switch and show. The link arrives the same way a web link
    /// does: after "--", as one argument that can never be read as a switch. What it may do is
    /// decided by the allow-list when it arrives, not here.
    /// </summary>
    public void RegisterScheme()
    {
        const RegistryHive user = RegistryHive.CurrentUser;
        registry.SetString(user, SchemeKey, null, "URL:Lifeboat link");
        registry.SetString(user, SchemeKey, "URL Protocol", "");
        registry.SetString(user, SchemeKey + @"\DefaultIcon", null, Icon);
        registry.SetString(user, SchemeKey + @"\shell\open\command", null, OpenCommand);
    }

    /// <summary>
    /// Register the scheme when it is missing or points at another copy of the app. Unlike the
    /// default-browser entries, the scheme is Lifeboat's own name, so the app writes it at every
    /// start without asking: a lifeboat:// link then works whether or not Lifeboat is the default browser.
    /// </summary>
    /// <returns>True when it was written.</returns>
    public bool EnsureScheme()
    {
        if (IsSchemeRegistered) return false;
        RegisterScheme();
        return true;
    }

    /// <summary>True when the <c>lifeboat://</c> scheme is registered and points at this executable.</summary>
    public bool IsSchemeRegistered =>
        registry.GetString(RegistryHive.CurrentUser, SchemeKey, "URL Protocol") is not null &&
        registry.GetString(RegistryHive.CurrentUser, SchemeKey + @"\shell\open\command") == OpenCommand;

    /// <summary>Remove everything <see cref="Register"/> wrote. Windows then falls back to another browser by itself.</summary>
    public void Unregister()
    {
        const RegistryHive user = RegistryHive.CurrentUser;
        registry.DeleteValue(user, RegisteredApplicationsKey, AppName);
        registry.DeleteKey(user, ClientKey);
        registry.DeleteKey(user, ProgIdKey);
        registry.DeleteKey(user, SchemeKey);
    }

    /// <summary>True when a registration is there at all, wherever it points: the user pressed "Make default" at some time.</summary>
    public bool HasRegistration => registry.GetString(RegistryHive.CurrentUser, RegisteredApplicationsKey, AppName) is { Length: > 0 };

    /// <summary>Bring an existing registration up to date with where the app is now. Writes nothing when there is none.</summary>
    public void Repair()
    {
        // An older version registered before the lifeboat:// scheme existed: it gets the scheme here.
        if (HasRegistration && !(IsRegistered && IsSchemeRegistered)) Register();
    }

    /// <summary>True when the registration is there and points at this executable.</summary>
    public bool IsRegistered =>
        registry.GetString(RegistryHive.CurrentUser, RegisteredApplicationsKey, AppName) == CapabilitiesKey &&
        registry.GetString(RegistryHive.CurrentUser, ProgIdKey + @"\shell\open\command") == OpenCommand;

    /// <summary>True when the user has chosen Lifeboat for both http and https.</summary>
    public bool IsDefault => Schemes.All(s => string.Equals(
        registry.GetString(RegistryHive.CurrentUser, UserChoiceKey(s), "ProgId"), ProgId, StringComparison.OrdinalIgnoreCase));
}

/// <summary>Start at login (F1 requirement 4): one value under the current user's Run key.</summary>
public sealed class StartAtLogin(IRegistry registry, string executablePath)
{
    public const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    public const string ValueName = "Lifeboat";

    /// <summary>What the Run key holds: Lifeboat starts in the background, with only its tray icon.</summary>
    public string Command => $"\"{executablePath}\" {LaunchRequest.BackgroundSwitch}";

    public bool IsEnabled => !string.IsNullOrEmpty(registry.GetString(RegistryHive.CurrentUser, RunKey, ValueName));

    public void SetEnabled(bool enabled)
    {
        if (enabled) registry.SetString(RegistryHive.CurrentUser, RunKey, ValueName, Command);
        else registry.DeleteValue(RegistryHive.CurrentUser, RunKey, ValueName);
    }

    /// <summary>When it is on but points at an old location of the app, point it here.</summary>
    public void Repair()
    {
        if (IsEnabled && registry.GetString(RegistryHive.CurrentUser, RunKey, ValueName) != Command) SetEnabled(true);
    }
}

/// <summary>
/// The ids of the Lifeboat extension, which decide who may start the native messaging host. They
/// come from shared/schema/extension-id.json, which is built into this assembly. A development build
/// of the extension has another id: add it at run time with the environment variable
/// LIFEBOAT_EXTENSION_IDS (ids separated by commas) or the "extensionIds" list in shell.json.
/// </summary>
public sealed class ExtensionIds
{
    public const string EnvironmentVariable = "LIFEBOAT_EXTENSION_IDS";
    private const string ResourceName = "Lifeboat.App.extension-id.json";

    private readonly Dictionary<string, string> _byBrowser;

    private ExtensionIds(Dictionary<string, string> byBrowser, IReadOnlyList<string> all)
    {
        _byBrowser = byBrowser;
        All = all;
    }

    /// <summary>Every id, the contract's first, without repeats.</summary>
    public IReadOnlyList<string> All { get; }

    /// <summary>The id listed for a browser id ("chrome"), or null.</summary>
    public string? For(string browserId) => _byBrowser.GetValueOrDefault(browserId);

    public static bool IsValid(string? id) => id is { Length: 32 } && id.All(c => c is >= 'a' and <= 'p');

    /// <summary>The ids built in, plus any given at run time.</summary>
    public static ExtensionIds Load(IEnumerable<string>? extra = null, string? environmentValue = null)
    {
        using var stream = typeof(ExtensionIds).Assembly.GetManifestResourceStream(ResourceName)
                           ?? throw new InvalidOperationException("The extension id list was not built into the app.");
        using var reader = new StreamReader(stream);
        return Parse(reader.ReadToEnd(), extra, environmentValue);
    }

    /// <summary>Read an extension-id.json: an object whose string values are ids, keyed by browser id. Anything else in it is ignored.</summary>
    public static ExtensionIds Parse(string json, IEnumerable<string>? extra = null, string? environmentValue = null)
    {
        var byBrowser = new Dictionary<string, string>(StringComparer.Ordinal);
        var all = new List<string>();
        try
        {
            if (JsonNode.Parse(json) is JsonObject root)
                foreach (var (key, node) in root)
                    if (node is JsonValue value && value.TryGetValue<string>(out var id) && IsValid(id))
                    {
                        byBrowser[key] = id;
                        if (!all.Contains(id)) all.Add(id);
                    }
        }
        catch (JsonException)
        {
            // An unreadable list gives no ids; the caller then reports that pairing cannot be set up.
        }
        var more = (extra ?? []).Concat((environmentValue ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries));
        foreach (var id in more)
            if (IsValid(id) && !all.Contains(id)) all.Add(id);
        return new ExtensionIds(byBrowser, all);
    }

    /// <summary>
    /// Where the extension is installed from in a browser. Every Chromium-family browser installs
    /// from the Chrome Web Store; a browser with an id of its own in the list would get its own store.
    /// Null when no id is known.
    /// </summary>
    public Uri? Listing(BrowserId browser)
    {
        if (browser.IsSafari) return null;
        if (browser == BrowserId.Edge && For("edge") is { } edge) return new Uri($"https://microsoftedge.microsoft.com/addons/detail/{edge}");
        return For("chrome") is { } chrome ? new Uri($"https://chromewebstore.google.com/detail/{chrome}") : null;
    }
}

/// <summary>How one browser stands with the native messaging host.</summary>
/// <param name="CanPair">False for a browser the pairing protocol names no registry key for (Opera).</param>
public sealed record NativeHostStatus(BrowserId Browser, string DisplayName, bool IsInstalled, bool CanPair, bool IsRegistered, string? Note);

/// <summary>
/// Installs the native messaging host for the browsers on this PC (E6): the manifest beside
/// lifeboat-host.exe, and one registry key of the current user per browser vendor.
/// </summary>
public sealed class NativeHostSetup(IRegistry registry, IFileSystem files, BrowserLocator locator, ExtensionIds ids, string hostExecutablePath)
{
    private readonly NativeHostInstaller _installer = new(registry, files);

    public string HostExecutablePath => hostExecutablePath;
    public string ManifestPath => NativeHostInstaller.ManifestPath(hostExecutablePath);

    /// <summary>The origins the pairing server accepts: exactly the ones the manifest allows.</summary>
    public IReadOnlySet<string> AllowedOrigins => NativeHostInstaller.AllowedOrigins(ids.All);

    /// <summary>Null when the host can be installed; otherwise why not, in one sentence.</summary>
    public string? Problem =>
        ids.All.Count == 0 ? "No Lifeboat extension id is known, so pairing cannot be set up."
        : !files.FileExists(hostExecutablePath) ? $"{NativeHostInstaller.HostExecutableName} is missing from Lifeboat's folder, so pairing cannot be set up. Install Lifeboat again."
        : null;

    private IEnumerable<WindowsBrowser> InstalledBrowsers() => WindowsBrowserCatalog.All.Where(b => locator.FindExecutable(b) is not null);

    /// <summary>
    /// Write the manifest and register it for every installed Chromium-family browser. Run at each
    /// start, so that a browser installed since is covered and a moved app is followed. Returns the
    /// registry keys written; empty when there is a <see cref="Problem"/> or no browser is installed.
    /// </summary>
    public IReadOnlyList<string> EnsureInstalled()
    {
        if (Problem is not null) return [];
        var browsers = InstalledBrowsers().Where(b => b.NativeMessagingVendorKey is not null).ToList();
        return browsers.Count == 0 ? [] : _installer.Install(hostExecutablePath, ids.All, browsers);
    }

    /// <summary>Remove every key and the manifest. Extensions then find no host and work alone, with all their data.</summary>
    public void Remove() => _installer.Uninstall(hostExecutablePath);

    public IReadOnlyList<NativeHostStatus> Status() =>
        WindowsBrowserCatalog.All.Select(browser =>
        {
            var installed = locator.FindExecutable(browser) is not null;
            var canPair = browser.NativeMessagingVendorKey is not null;
            var registered = canPair && _installer.IsInstalled(browser);
            var name = browser.Descriptor.DisplayName;
            var note = !canPair ? $"{name} cannot pair with the Lifeboat extension: it has no registration Lifeboat knows of. Links, profiles and the mini window still work."
                : installed && !registered ? $"The pairing host is not registered for {name} yet."
                : null;
            return new NativeHostStatus(browser.Id, name, installed, canPair, registered, note);
        }).ToArray();
}

/// <summary>
/// What this PC's Lifeboat remembers about its own windows. It is not part of the shared data file:
/// another device has other screens. Stored beside the document as shell.json.
/// </summary>
public sealed class ShellPreferences
{
    public const string FileName = "shell.json";
    public const double MinSidebarWidth = 200;
    public const double MaxSidebarWidth = 520;

    private readonly string? _path;
    private JsonObject _raw = [];

    /// <param name="path">The file, or null to keep everything in memory.</param>
    public ShellPreferences(string? path = null)
    {
        _path = path;
        if (path is null || !File.Exists(path)) return;
        try
        {
            if (JsonNode.Parse(File.ReadAllText(path)) is JsonObject read) _raw = read;
        }
        catch (Exception e) when (e is JsonException or IOException or UnauthorizedAccessException)
        {
            // A convenience file. Unreadable means defaults.
        }
    }

    public static ShellPreferences In(string directory) => new(Path.Combine(directory, FileName));

    public event Action? Changed;

    /// <summary>Whether Lifeboat's windows show a taskbar button. The tray icon is always there.</summary>
    public bool ShowInTaskbar { get => Bool("showInTaskbar") ?? true; set => Put("showInTaskbar", value); }
    public bool SidebarVisible { get => Bool("sidebarVisible") ?? true; set => Put("sidebarVisible", value); }
    public bool FloatingSidebarOnTop { get => Bool("floatingSidebarOnTop") ?? true; set => Put("floatingSidebarOnTop", value); }

    /// <summary>In device-independent pixels.</summary>
    public double SidebarWidth
    {
        get => Math.Clamp(Number("sidebarWidth") ?? 280, MinSidebarWidth, MaxSidebarWidth);
        set => Put("sidebarWidth", Math.Clamp(value, MinSidebarWidth, MaxSidebarWidth));
    }

    /// <summary>Where the floating sidebar was left, in physical pixels, or null when it never moved.</summary>
    public WindowFrame? FloatingFrame
    {
        get => _raw["floatingFrame"] is JsonObject f && Num(f["x"]) is { } x && Num(f["y"]) is { } y && Num(f["width"]) is { } w && Num(f["height"]) is { } h &&
               w > 0 && h > 0
            ? new WindowFrame(x, y, w, h)
            : null;
        set
        {
            if (value is { } frame) _raw["floatingFrame"] = new JsonObject { ["x"] = frame.X, ["y"] = frame.Y, ["width"] = frame.Width, ["height"] = frame.Height };
            else _raw.Remove("floatingFrame");
            Save();
        }
    }

    /// <summary>Extension ids added at run time (see <see cref="ExtensionIds"/>).</summary>
    public IReadOnlyList<string> ExtensionIds =>
        _raw["extensionIds"] is JsonArray array ? array.Select(n => n is JsonValue v && v.TryGetValue<string>(out var s) ? s : null).OfType<string>().ToArray() : [];

    private bool? Bool(string key) => _raw[key] is JsonValue v && v.TryGetValue<bool>(out var b) ? b : null;
    private double? Number(string key) => Num(_raw[key]);
    private static double? Num(JsonNode? node) => node is JsonValue v && v.TryGetValue<double>(out var d) && double.IsFinite(d) ? d : null;

    private void Put(string key, JsonNode value)
    {
        if (_raw[key] is { } old && JsonNode.DeepEquals(old, value)) return;
        _raw[key] = value;
        Save();
    }

    private void Save()
    {
        if (_path is not null)
        {
            try
            {
                if (Path.GetDirectoryName(_path) is { Length: > 0 } directory) Directory.CreateDirectory(directory);
                var temporary = _path + ".tmp";
                File.WriteAllText(temporary, _raw.ToJsonString(new JsonSerializerOptions { WriteIndented = true }));
                File.Move(temporary, _path, overwrite: true);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                // Not being able to remember a window position must never stop the app.
            }
        }
        Changed?.Invoke();
    }
}
