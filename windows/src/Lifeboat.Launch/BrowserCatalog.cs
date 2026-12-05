using Lifeboat.Drivers;

namespace Lifeboat.Launch;

/// <summary>
/// What Lifeboat knows about one Chromium-family browser on Windows: what its program is called,
/// where to look for it, where it keeps its profiles, and how it finds native messaging hosts.
/// </summary>
/// <param name="Descriptor">The browser as the rest of Lifeboat sees it. Its <c>ApplicationId</c> is the executable name.</param>
/// <param name="ExecutableName">For example "chrome.exe".</param>
/// <param name="AppPathsName">The name under "App Paths" in the registry, or null when the browser registers none of its own (the Chrome channels other than stable all are chrome.exe).</param>
/// <param name="InstallPaths">Default install locations to probe, in order, with %ProgramFiles%, %ProgramFiles(x86)% and %LocalAppData% to be filled in.</param>
/// <param name="UserDataDirectory">Where "Local State" and the profile folders are, with %LocalAppData% or %AppData% to be filled in.</param>
/// <param name="NativeMessagingVendorKey">The part of <c>HKCU\Software\&lt;vendor key&gt;\NativeMessagingHosts</c>, or null when the pairing protocol names none for this browser.</param>
public sealed record WindowsBrowser(
    BrowserDescriptor Descriptor,
    string ExecutableName,
    string? AppPathsName,
    IReadOnlyList<string> InstallPaths,
    string UserDataDirectory,
    string? NativeMessagingVendorKey)
{
    public BrowserId Id => Descriptor.Id;
    /// <summary>False for Opera, which has no --profile-directory profiles.</summary>
    public bool SupportsProfiles => Descriptor.Capabilities.Profiles;
}

/// <summary>
/// The Chromium-family browsers Lifeboat can use on Windows. Safari is not in it: Safari does not
/// exist on Windows, so a Space that names it is shown as "browser not installed" with a control to
/// pick another.
/// </summary>
public static class WindowsBrowserCatalog
{
    public const string AppPathsKey = @"SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths";

    private static WindowsBrowser Make(
        BrowserId id, string name, string exe, string? appPaths, string download, string[] installPaths, string userData, string? vendorKey,
        bool profiles = true) =>
        new(new BrowserDescriptor(id, name, BrowserFamily.Chromium, exe, new Uri(download), new BrowserCapabilities(profiles, ChromelessMiniWindow: true)),
            exe, appPaths, installPaths, userData, vendorKey);

    private static string[] Standard(string folder, string exe) =>
    [
        $@"%ProgramFiles%\{folder}\Application\{exe}",
        $@"%ProgramFiles(x86)%\{folder}\Application\{exe}",
        $@"%LocalAppData%\{folder}\Application\{exe}",
    ];

    /// <summary>In the order setup lists them.</summary>
    public static IReadOnlyList<WindowsBrowser> All { get; } =
    [
        Make(BrowserId.Chrome, "Google Chrome", "chrome.exe", "chrome.exe", "https://www.google.com/chrome/",
            Standard(@"Google\Chrome", "chrome.exe"), @"%LocalAppData%\Google\Chrome\User Data", @"Google\Chrome"),
        Make(BrowserId.Edge, "Microsoft Edge", "msedge.exe", "msedge.exe", "https://www.microsoft.com/edge",
            [@"%ProgramFiles(x86)%\Microsoft\Edge\Application\msedge.exe", @"%ProgramFiles%\Microsoft\Edge\Application\msedge.exe"],
            @"%LocalAppData%\Microsoft\Edge\User Data", @"Microsoft\Edge"),
        Make(BrowserId.Brave, "Brave", "brave.exe", "brave.exe", "https://brave.com/download/",
            Standard(@"BraveSoftware\Brave-Browser", "brave.exe"), @"%LocalAppData%\BraveSoftware\Brave-Browser\User Data", @"BraveSoftware\Brave-Browser"),
        Make(BrowserId.Vivaldi, "Vivaldi", "vivaldi.exe", "vivaldi.exe", "https://vivaldi.com/download/",
            [@"%LocalAppData%\Vivaldi\Application\vivaldi.exe", @"%ProgramFiles%\Vivaldi\Application\vivaldi.exe"],
            @"%LocalAppData%\Vivaldi\User Data", "Vivaldi"),
        Make(BrowserId.Opera, "Opera", "opera.exe", "opera.exe", "https://www.opera.com/download",
            [@"%LocalAppData%\Programs\Opera\opera.exe", @"%ProgramFiles%\Opera\opera.exe", @"%ProgramFiles(x86)%\Opera\opera.exe"],
            @"%AppData%\Opera Software\Opera Stable", null, profiles: false),
        Make(BrowserId.ChromeBeta, "Google Chrome Beta", "chrome.exe", null, "https://www.google.com/chrome/beta/",
            Standard(@"Google\Chrome Beta", "chrome.exe"), @"%LocalAppData%\Google\Chrome Beta\User Data", @"Google\Chrome"),
        Make(BrowserId.ChromeDev, "Google Chrome Dev", "chrome.exe", null, "https://www.google.com/chrome/dev/",
            Standard(@"Google\Chrome Dev", "chrome.exe"), @"%LocalAppData%\Google\Chrome Dev\User Data", @"Google\Chrome"),
        Make(BrowserId.ChromeCanary, "Google Chrome Canary", "chrome.exe", null, "https://www.google.com/chrome/canary/",
            [@"%LocalAppData%\Google\Chrome SxS\Application\chrome.exe"], @"%LocalAppData%\Google\Chrome SxS\User Data", @"Google\Chrome"),
        Make(BrowserId.Chromium, "Chromium", "chrome.exe", null, "https://www.chromium.org/getting-involved/download-chromium/",
            [@"%LocalAppData%\Chromium\Application\chrome.exe", @"%ProgramFiles%\Chromium\Application\chrome.exe"],
            @"%LocalAppData%\Chromium\User Data", "Chromium"),
    ];

    public static WindowsBrowser? Find(BrowserId id) => All.FirstOrDefault(b => b.Id == id);

    /// <summary>True when this is a browser that can exist on Windows at all. False for the Safaris and for ids Lifeboat does not know.</summary>
    public static bool IsOffered(string browserId) => Find(new BrowserId(browserId)) is not null;

    /// <summary>The vendor keys a native messaging host is registered under, each once.</summary>
    public static IReadOnlyList<string> NativeMessagingVendorKeys { get; } =
        All.Select(b => b.NativeMessagingVendorKey).OfType<string>().Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
}

/// <summary>Finds a browser on this PC.</summary>
public sealed class BrowserLocator(IRegistry registry, IFileSystem files, IEnvironment environment)
{
    /// <summary>Fill in %Name% from the environment. Null when a variable it needs is not set.</summary>
    public string? Expand(string path)
    {
        var result = new System.Text.StringBuilder(path.Length + 32);
        for (var i = 0; i < path.Length;)
        {
            if (path[i] == '%')
            {
                var end = path.IndexOf('%', i + 1);
                if (end > i)
                {
                    var value = environment.GetVariable(path[(i + 1)..end]);
                    if (string.IsNullOrEmpty(value)) return null;
                    result.Append(value.TrimEnd('\\'));
                    i = end + 1;
                    continue;
                }
            }
            result.Append(path[i]);
            i++;
        }
        return result.ToString();
    }

    /// <summary>
    /// The browser's executable, or null when it is not installed. Looked for under "App Paths" for
    /// the current user and then for the machine, and then in the default install locations. A
    /// registry entry that points at a file that is not there is not believed.
    /// </summary>
    public string? FindExecutable(WindowsBrowser browser)
    {
        if (browser.AppPathsName is { } name)
        {
            foreach (var hive in (RegistryHive[])[RegistryHive.CurrentUser, RegistryHive.LocalMachine])
            {
                var registered = registry.GetString(hive, $@"{WindowsBrowserCatalog.AppPathsKey}\{name}")?.Trim().Trim('"');
                if (!string.IsNullOrEmpty(registered) && files.FileExists(registered)) return registered;
            }
        }
        foreach (var candidate in browser.InstallPaths)
            if (Expand(candidate) is { } path && files.FileExists(path)) return path;
        return null;
    }

    /// <summary>Where the browser keeps "Local State" and its profile folders, or null when the environment does not say.</summary>
    public string? UserDataDirectory(WindowsBrowser browser) => Expand(browser.UserDataDirectory);

    /// <summary>The browser's profiles by the names the browser shows. Empty when there are none to offer or the file cannot be read.</summary>
    public IReadOnlyList<BrowserProfile> Profiles(WindowsBrowser browser)
    {
        if (!browser.SupportsProfiles || UserDataDirectory(browser) is not { } directory) return [];
        var text = files.ReadAllText(directory + @"\Local State");
        return text is null ? [] : ChromiumProfiles.Parse(text);
    }
}
