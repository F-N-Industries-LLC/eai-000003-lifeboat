import Foundation

// The one interface through which Lifeboat reaches a browser (constitution principle 2).
// Nothing in this file assumes Apple Events: a driver may be backed by Apple Events, by a paired
// extension over native messaging, or by nothing at all (the fake driver).
//
// THIS FILE IS A FROZEN CONTRACT. LifeboatCore, the real drivers and the UI are all written against it.
// Add to it only by extension with a default implementation, never by changing a requirement.

// MARK: - Identity

/// Stable lowercase id of a browser, the same string the backup file stores ("chrome", "safari", "brave", ...).
public struct BrowserID: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }

    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static let chrome: BrowserID = "chrome"
    public static let chromeBeta: BrowserID = "chrome-beta"
    public static let chromeDev: BrowserID = "chrome-dev"
    public static let chromeCanary: BrowserID = "chrome-canary"
    public static let chromium: BrowserID = "chromium"
    public static let brave: BrowserID = "brave"
    public static let edge: BrowserID = "edge"
    public static let vivaldi: BrowserID = "vivaldi"
    public static let opera: BrowserID = "opera"
    public static let safari: BrowserID = "safari"
    public static let safariTechnologyPreview: BrowserID = "safari-technology-preview"
}

public enum BrowserFamily: String, Codable, Sendable {
    case chromium
    case safari
}

/// What a browser can do through this driver. Features are hidden or labelled from these flags
/// (constitution principle 5); no caller tests a browser's name.
public struct BrowserCapabilities: Equatable, Codable, Sendable {
    /// A link can be opened in a named profile.
    public var profiles: Bool
    /// The mini window has no tab strip or address bar.
    public var chromelessMiniWindow: Bool
    /// The driver pushes changes as they happen (a paired extension) instead of being polled.
    public var liveEvents: Bool
    /// A tab can be moved to another position or window.
    public var moveTabs: Bool

    public init(profiles: Bool, chromelessMiniWindow: Bool, liveEvents: Bool = false, moveTabs: Bool = false) {
        self.profiles = profiles
        self.chromelessMiniWindow = chromelessMiniWindow
        self.liveEvents = liveEvents
        self.moveTabs = moveTabs
    }
}

public struct BrowserDescriptor: Equatable, Codable, Sendable, Identifiable {
    public var id: BrowserID
    /// The name the user sees, for example "Google Chrome".
    public var displayName: String
    public var family: BrowserFamily
    /// macOS bundle identifier. Empty for a fake.
    public var bundleIdentifier: String
    /// Where a missing browser can be downloaded, for the one fixing action in setup.
    public var downloadURL: URL?
    public var capabilities: BrowserCapabilities

    public init(id: BrowserID, displayName: String, family: BrowserFamily, bundleIdentifier: String,
                downloadURL: URL? = nil, capabilities: BrowserCapabilities) {
        self.id = id
        self.displayName = displayName
        self.family = family
        self.bundleIdentifier = bundleIdentifier
        self.downloadURL = downloadURL
        self.capabilities = capabilities
    }
}

/// A profile of a Chromium-family browser, as read from the browser's own local profile list (read only).
public struct BrowserProfile: Hashable, Codable, Sendable, Identifiable {
    /// Directory name, for example "Default" or "Profile 2". This is what `--profile-directory` takes.
    public var directory: String
    /// The name the browser shows.
    public var name: String
    public var id: String { directory }
    public init(directory: String, name: String) {
        self.directory = directory
        self.name = name
    }
}

// MARK: - Snapshots

public struct WindowRef: Hashable, Codable, Sendable {
    public var browser: BrowserID
    /// Driver-defined, stable for the life of the window.
    public var id: String
    public init(browser: BrowserID, id: String) {
        self.browser = browser
        self.id = id
    }
}

public struct TabRef: Hashable, Codable, Sendable {
    public var browser: BrowserID
    public var windowID: String
    /// Driver-defined, stable for the life of the tab where the browser allows (Chromium tab ids are;
    /// Safari has none, so its driver derives one and re-keys by address when tabs move).
    public var id: String
    public init(browser: BrowserID, windowID: String, id: String) {
        self.browser = browser
        self.windowID = windowID
        self.id = id
    }
    public var window: WindowRef { WindowRef(browser: browser, id: windowID) }
}

/// Screen rectangle in points, origin at the top left of the main display, y growing downwards.
public struct WindowFrame: Equatable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct TabSnapshot: Equatable, Codable, Sendable, Identifiable {
    public var ref: TabRef
    /// Position in its window, from 0.
    public var index: Int
    public var title: String
    public var url: String
    /// True for the tab showing in its window.
    public var isActive: Bool
    public var isLoading: Bool
    public var id: TabRef { ref }

    public init(ref: TabRef, index: Int, title: String, url: String, isActive: Bool, isLoading: Bool = false) {
        self.ref = ref
        self.index = index
        self.title = title
        self.url = url
        self.isActive = isActive
        self.isLoading = isLoading
    }
}

public enum WindowKind: String, Codable, Sendable {
    /// An ordinary browser window with a tab strip.
    case normal
    /// A chromeless app-mode window (the Chromium mini window) or other popup.
    case app
}

public struct WindowSnapshot: Equatable, Codable, Sendable, Identifiable {
    public var ref: WindowRef
    public var kind: WindowKind
    public var tabs: [TabSnapshot]
    public var frame: WindowFrame?
    /// True for the browser's frontmost window.
    public var isFrontmost: Bool
    public var isMinimized: Bool
    public var id: WindowRef { ref }

    public init(ref: WindowRef, kind: WindowKind = .normal, tabs: [TabSnapshot], frame: WindowFrame? = nil,
                isFrontmost: Bool = false, isMinimized: Bool = false) {
        self.ref = ref
        self.kind = kind
        self.tabs = tabs
        self.frame = frame
        self.isFrontmost = isFrontmost
        self.isMinimized = isMinimized
    }

    public var activeTab: TabSnapshot? { tabs.first(where: \.isActive) }
}

/// Everything a driver can see of one browser at one moment.
/// Private and Incognito windows are never included: a driver drops them before returning.
public struct BrowserSnapshot: Equatable, Codable, Sendable {
    public var browser: BrowserID
    public var isRunning: Bool
    public var windows: [WindowSnapshot]

    public init(browser: BrowserID, isRunning: Bool, windows: [WindowSnapshot]) {
        self.browser = browser
        self.isRunning = isRunning
        self.windows = windows
    }

    public static func notRunning(_ browser: BrowserID) -> BrowserSnapshot {
        BrowserSnapshot(browser: browser, isRunning: false, windows: [])
    }

    public var allTabs: [TabSnapshot] { windows.flatMap(\.tabs) }
    public func tab(_ ref: TabRef) -> TabSnapshot? { allTabs.first { $0.ref == ref } }
    public func window(_ ref: WindowRef) -> WindowSnapshot? { windows.first { $0.ref == ref } }
}

// MARK: - Access and errors

public enum AccessStatus: String, Codable, Sendable {
    /// Lifeboat may control this browser.
    case granted
    /// The user refused. Only System Settings can change it.
    case denied
    /// Not asked yet. `requestAccess()` will show the system prompt.
    case notDetermined
    /// The answer cannot be known until the browser runs.
    case browserNotRunning
    case notInstalled
}

public enum DriverError: Error, Equatable, Sendable {
    case notInstalled
    case notRunning
    case accessDenied
    case accessNotDetermined
    case timedOut
    case tabNotFound
    case windowNotFound
    /// The browser cannot do this at all through this driver. The string names the capability.
    case unsupported(String)
    case failed(String)
}

// MARK: - Opening

public enum OpenPlacement: Equatable, Codable, Sendable {
    /// A new tab in the given window, or in the browser's frontmost ordinary window when nil.
    /// If the browser has no ordinary window, one is created.
    case tab(in: WindowRef?)
    /// A new ordinary window.
    case newWindow
    /// The mini window: chromeless where the browser allows, otherwise a small ordinary window.
    case miniWindow(frame: WindowFrame?)
}

public struct OpenRequest: Equatable, Codable, Sendable {
    public var url: URL
    /// Profile directory. Ignored, never an error, where `capabilities.profiles` is false.
    public var profile: String?
    public var placement: OpenPlacement
    /// Bring the browser and the new tab to the front.
    public var activate: Bool

    public init(url: URL, profile: String? = nil, placement: OpenPlacement = .tab(in: nil), activate: Bool = true) {
        self.url = url
        self.profile = profile
        self.placement = placement
        self.activate = activate
    }
}

public struct OpenResult: Equatable, Codable, Sendable {
    /// The new tab, when the driver could identify it. Nil when the browser was still starting.
    public var tab: TabRef?
    public var window: WindowRef?
    public init(tab: TabRef?, window: WindowRef?) {
        self.tab = tab
        self.window = window
    }
}

// MARK: - Events

public enum BrowserEvent: Equatable, Sendable {
    /// The browser's windows or tabs changed. Carries the full new state.
    case snapshot(BrowserSnapshot)
    case launched(BrowserID)
    case quit(BrowserID)
    case accessChanged(BrowserID, AccessStatus)
}

// MARK: - The driver

public protocol BrowserDriver: Sendable {
    var descriptor: BrowserDescriptor { get }

    /// Whether the browser is on this device. Cheap; may touch the disk, never the browser.
    func isInstalled() async -> Bool
    func isRunning() async -> Bool

    /// Current access without showing any prompt.
    func accessStatus() async -> AccessStatus
    /// Ask for access. May show the system's consent prompt once. The caller has already shown its
    /// one-sentence explanation (constitution principle 7).
    func requestAccess() async -> AccessStatus

    /// The browser's profiles, by the names the browser shows. Empty where there are none to offer.
    func profiles() async -> [BrowserProfile]

    /// All ordinary windows and their tabs. Returns `.notRunning` rather than starting the browser.
    func snapshot() async throws -> BrowserSnapshot

    /// Start the browser if it is not running. Returns once it can be asked for a snapshot.
    func launch() async throws

    /// Open an address. Starts the browser if needed.
    @discardableResult
    func open(_ request: OpenRequest) async throws -> OpenResult

    func focus(tab: TabRef) async throws
    func focus(window: WindowRef) async throws
    func close(tab: TabRef) async throws
    func close(window: WindowRef) async throws
    /// Load another address in an existing tab (the "return to pinned address" control).
    func navigate(tab: TabRef, to url: URL) async throws
    func setFrame(_ frame: WindowFrame, of window: WindowRef) async throws

    /// Change events. Drivers without live events produce them by polling while at least one
    /// consumer is listening: every second while their browser is frontmost, every 5 seconds otherwise.
    /// Each call returns an independent stream.
    func events() -> AsyncStream<BrowserEvent>
}

public extension BrowserDriver {
    var id: BrowserID { descriptor.id }
    var capabilities: BrowserCapabilities { descriptor.capabilities }
}
