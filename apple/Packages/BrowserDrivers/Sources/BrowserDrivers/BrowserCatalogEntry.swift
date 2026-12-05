import Foundation

/// One supported browser: everything that differs between browsers of the same family.
/// The whole table is `BrowserCatalogEntry.all`; adding a Chromium-family browser is one more row.
public struct BrowserCatalogEntry: Equatable, Sendable, Identifiable {
    /// The id the backup file stores (shared/schema/backup.schema.json, `browserId`).
    public var id: BrowserID
    public var displayName: String
    public var family: BrowserFamily
    public var bundleIdentifier: String
    /// Folder under `~/Library/Application Support` holding the browser's "Local State" file
    /// (and its `NativeMessagingHosts` folder). Nil for Safari, which has neither.
    public var applicationSupportPath: String?
    /// Official download page, for the one fixing action when the browser is missing.
    public var downloadURL: URL?
    public var capabilities: BrowserCapabilities

    public init(id: BrowserID, displayName: String, family: BrowserFamily, bundleIdentifier: String,
                applicationSupportPath: String?, downloadURL: URL?, capabilities: BrowserCapabilities) {
        self.id = id
        self.displayName = displayName
        self.family = family
        self.bundleIdentifier = bundleIdentifier
        self.applicationSupportPath = applicationSupportPath
        self.downloadURL = downloadURL
        self.capabilities = capabilities
    }

    public var descriptor: BrowserDescriptor {
        BrowserDescriptor(id: id, displayName: displayName, family: family, bundleIdentifier: bundleIdentifier,
                          downloadURL: downloadURL, capabilities: capabilities)
    }

    // MARK: The table

    /// Profiles by `--profile-directory`, a chromeless mini window by `--app`. No live events and no
    /// moving of tabs: the scripting dictionary offers neither.
    private static let chromium = BrowserCapabilities(profiles: true, chromelessMiniWindow: true)
    /// Opera's handling of `--profile-directory` and `--app` has not been confirmed, so neither is
    /// claimed (constitution 5): no profile choice, and the mini window is a small ordinary window.
    private static let opera = BrowserCapabilities(profiles: false, chromelessMiniWindow: false)
    private static let safari = BrowserCapabilities(profiles: false, chromelessMiniWindow: false)

    private static func chromiumEntry(_ id: BrowserID, _ name: String, _ bundle: String, _ support: String,
                                      _ download: String, _ capabilities: BrowserCapabilities = chromium) -> BrowserCatalogEntry {
        BrowserCatalogEntry(id: id, displayName: name, family: .chromium, bundleIdentifier: bundle,
                            applicationSupportPath: support, downloadURL: URL(string: download), capabilities: capabilities)
    }

    /// Every supported browser, in the order they are offered.
    public static let all: [BrowserCatalogEntry] = [
        chromiumEntry(.chrome, "Google Chrome", "com.google.Chrome", "Google/Chrome", "https://www.google.com/chrome/"),
        chromiumEntry(.chromeBeta, "Google Chrome Beta", "com.google.Chrome.beta", "Google/Chrome Beta",
                      "https://www.google.com/chrome/beta/"),
        chromiumEntry(.chromeDev, "Google Chrome Dev", "com.google.Chrome.dev", "Google/Chrome Dev",
                      "https://www.google.com/chrome/dev/"),
        chromiumEntry(.chromeCanary, "Google Chrome Canary", "com.google.Chrome.canary", "Google/Chrome Canary",
                      "https://www.google.com/chrome/canary/"),
        chromiumEntry(.chromium, "Chromium", "org.chromium.Chromium", "Chromium",
                      "https://www.chromium.org/getting-involved/download-chromium/"),
        chromiumEntry(.brave, "Brave", "com.brave.Browser", "BraveSoftware/Brave-Browser", "https://brave.com/download/"),
        chromiumEntry(.edge, "Microsoft Edge", "com.microsoft.edgemac", "Microsoft Edge",
                      "https://www.microsoft.com/edge/download"),
        chromiumEntry(.vivaldi, "Vivaldi", "com.vivaldi.Vivaldi", "Vivaldi", "https://vivaldi.com/download/"),
        chromiumEntry(.opera, "Opera", "com.operasoftware.Opera", "com.operasoftware.Opera",
                      "https://www.opera.com/download", opera),
        BrowserCatalogEntry(id: .safari, displayName: "Safari", family: .safari, bundleIdentifier: "com.apple.Safari",
                            applicationSupportPath: nil, downloadURL: nil, capabilities: safari),
        BrowserCatalogEntry(id: .safariTechnologyPreview, displayName: "Safari Technology Preview", family: .safari,
                            bundleIdentifier: "com.apple.SafariTechnologyPreview", applicationSupportPath: nil,
                            downloadURL: URL(string: "https://developer.apple.com/safari/technology-preview/"),
                            capabilities: safari),
    ]

    public static func entry(for id: BrowserID) -> BrowserCatalogEntry? {
        all.first { $0.id == id }
    }

    public static func entry(forBundleIdentifier bundleIdentifier: String) -> BrowserCatalogEntry? {
        let wanted = bundleIdentifier.lowercased()
        return all.first { $0.bundleIdentifier.lowercased() == wanted }
    }
}

/// Every wait and interval the drivers use, in seconds.
public struct DriverTiming: Equatable, Sendable {
    /// Longest one script may take: its `with timeout` clause and the caller's own deadline.
    public var scriptTimeout: TimeInterval
    /// Polling interval while the browser is the frontmost application.
    public var frontmostPollInterval: TimeInterval
    /// Polling interval otherwise.
    public var backgroundPollInterval: TimeInterval
    /// After the browser starts, poll at the frontmost rate for this long, so a browser that
    /// reopens in the background is listed again well within 5 seconds.
    public var settlePeriod: TimeInterval
    /// While the browser is not running nothing is sent to it. Its return is announced by the system;
    /// this slow look at the process list is only a safety net in case that announcement is missed.
    public var absentCheckInterval: TimeInterval
    /// How long `launch()` waits for the browser to finish starting.
    public var launchTimeout: TimeInterval
    /// Pause between looks while waiting for a browser to start or a new tab to show up.
    public var resolveInterval: TimeInterval
    /// How long `open` looks for the tab it asked a running browser for through its command line.
    public var resolveTimeout: TimeInterval
    /// The same, when the browser had to be started first.
    public var coldResolveTimeout: TimeInterval
    /// How long a window opened through the command line may still be recognised by a later snapshot.
    public var pendingOpenLifetime: TimeInterval

    public init(scriptTimeout: TimeInterval = 5, frontmostPollInterval: TimeInterval = 1,
                backgroundPollInterval: TimeInterval = 5, settlePeriod: TimeInterval = 10,
                absentCheckInterval: TimeInterval = 30, launchTimeout: TimeInterval = 15, resolveInterval: TimeInterval = 0.15,
                resolveTimeout: TimeInterval = 3, coldResolveTimeout: TimeInterval = 8,
                pendingOpenLifetime: TimeInterval = 30) {
        self.scriptTimeout = scriptTimeout
        self.frontmostPollInterval = frontmostPollInterval
        self.backgroundPollInterval = backgroundPollInterval
        self.settlePeriod = settlePeriod
        self.absentCheckInterval = absentCheckInterval
        self.launchTimeout = launchTimeout
        self.resolveInterval = resolveInterval
        self.resolveTimeout = resolveTimeout
        self.coldResolveTimeout = coldResolveTimeout
        self.pendingOpenLifetime = pendingOpenLifetime
    }

    public static let standard = DriverTiming()
}

/// The outside world as a driver sees it. The default is the real system; tests replace every part.
public struct DriverEnvironment: Sendable {
    public var workspace: any BrowserWorkspace
    public var automation: any AutomationPermissionChecking
    /// Makes the script runner for one browser. Called once per driver.
    public var makeScriptRunner: @Sendable (BrowserCatalogEntry) -> any ScriptRunner
    public var clock: any PollClock
    public var timing: DriverTiming
    /// `~/Library/Application Support`, where Chromium browsers keep "Local State".
    public var applicationSupportDirectory: URL
    public var now: @Sendable () -> Date

    public init(
        workspace: any BrowserWorkspace = SystemBrowserWorkspace(),
        automation: any AutomationPermissionChecking = SystemAutomationPermission(),
        makeScriptRunner: @escaping @Sendable (BrowserCatalogEntry) -> any ScriptRunner = { entry in
            AppleScriptRunner(threadName: "app.lifeboat.applescript.\(entry.id.rawValue)")
        },
        clock: any PollClock = SystemPollClock(),
        timing: DriverTiming = .standard,
        applicationSupportDirectory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support"),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.workspace = workspace
        self.automation = automation
        self.makeScriptRunner = makeScriptRunner
        self.clock = clock
        self.timing = timing
        self.applicationSupportDirectory = applicationSupportDirectory
        self.now = now
    }

    /// The real system.
    public static var system: DriverEnvironment { DriverEnvironment() }
}
