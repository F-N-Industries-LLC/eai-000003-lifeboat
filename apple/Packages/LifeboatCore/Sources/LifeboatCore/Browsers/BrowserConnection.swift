import BrowserDriverKit
import Foundation

/// Everything that can go wrong in an action the user asked for, with a sentence to show.
public enum LifeboatError: Error, Equatable, Sendable {
    case spaceNotFound
    case itemNotFound
    case tabNotFound
    case ruleNotFound
    /// There is no driver for this browser on this Mac.
    case browserNotAvailable(BrowserID)
    /// The browser is not connected, so Lifeboat may not contact it.
    case browserNotConnected(BrowserID)
    case browser(BrowserID, DriverError)
    case invalidAddress(String)
    /// The Favorites grid already holds twelve.
    case favoritesFull
    /// Folders nest at most three levels deep.
    case folderTooDeep
    case invalidMove(String)
    case emptyName
    case moduleDisabled(FeatureModule)
    case profilesNotSupported(BrowserID)
    case invalidRule([RuleProblem])
    case invalidShortcut(String)
    /// The shortcut is already used by these commands.
    case shortcutInUse([String])
    /// The archive could not be written, so nothing was closed.
    case archiveFailed(String)
    case storage(StoreError)
    /// The archive could not be read or changed.
    case archiveUnavailable(String)
    case archiveEntryNotFound
    /// There is no command with this id.
    case commandNotFound(String)
    /// The command exists but cannot run now (nothing to act on, or no handler was supplied for it).
    case commandUnavailable(String)
    /// No browser shows a tab to act on.
    case noCurrentTab
    case noPreviousTab
    case clipboardFailed
    case miniWindowNotFound
    /// Nothing in this process can ask macOS to change the default browser.
    case defaultBrowserUnavailable
    /// The confirmation shown to the user is no longer the one in force.
    case confirmationExpired
    /// The browser's extension is not paired, so this cannot be done there.
    case notPaired(BrowserID)
    /// The paired extension cannot do this in its browser.
    case extensionUnsupported(BrowserID, String)
    case pairingRequestNotFound
    /// A `lifeboat://` link was refused. Nothing was done.
    case appLinkRefused(AppLinkRefusal)
    /// The file chosen for an import could not be used. Nothing was changed.
    case importFailed(String)
    /// There is nothing selected to act on.
    case nothingSelected

    public var message: String {
        switch self {
        case .spaceNotFound: return "That Space no longer exists."
        case .itemNotFound: return "That item no longer exists."
        case .tabNotFound: return "That tab is no longer open."
        case .ruleNotFound: return "That rule no longer exists."
        case .browserNotAvailable(let browser):
            return "\(BrowserCatalog.displayName(for: browser)) is not available on this Mac."
        case .browserNotConnected(let browser):
            return "\(BrowserCatalog.displayName(for: browser)) is not connected. Connect it in settings."
        case .browser(let browser, let error):
            let name = BrowserCatalog.displayName(for: browser)
            switch error {
            case .notInstalled: return "\(name) is not installed."
            case .notRunning: return "\(name) is not running."
            case .accessDenied: return "Lifeboat is not allowed to control \(name)."
            case .accessNotDetermined: return "Lifeboat has not been given access to \(name) yet."
            case .timedOut: return "\(name) did not answer in time."
            case .tabNotFound: return "That tab is no longer open in \(name)."
            case .windowNotFound: return "That window is no longer open in \(name)."
            case .unsupported(let capability): return "\(name) cannot do this (\(capability))."
            case .failed(let detail): return "\(name) could not do this. \(detail)"
            }
        case .invalidAddress(let address): return "“\(address)” is not an address Lifeboat can open."
        case .favoritesFull: return "Favorites holds up to \(LifeboatDocument.maximumFavorites) items. Remove one first."
        case .folderTooDeep: return "Folders can be nested \(LifeboatDocument.maximumFolderDepth) levels deep at most."
        case .invalidMove(let detail): return detail
        case .emptyName: return "A name cannot be empty."
        case .moduleDisabled(let module): return "\(module.title) is switched off in settings."
        case .profilesNotSupported(let browser):
            return "\(BrowserCatalog.displayName(for: browser)) profiles cannot be targeted."
        case .invalidRule(let problems): return problems.map(\.message).joined(separator: " ")
        case .invalidShortcut(let text): return "“\(text)” is not a shortcut."
        case .shortcutInUse(let commands): return "That shortcut is already used by \(commands.joined(separator: ", "))."
        case .archiveFailed(let detail): return "The archive could not be written, so no tab was closed. \(detail)"
        case .storage(let error): return error.message
        case .archiveUnavailable(let detail): return "The archive could not be read. \(detail)"
        case .archiveEntryNotFound: return "That page is no longer in the archive."
        case .commandNotFound(let id): return "There is no command “\(id)”."
        case .commandUnavailable(let title): return "“\(title)” cannot be done right now."
        case .noCurrentTab: return "No browser is showing a tab right now."
        case .noPreviousTab: return "There is no previously used tab to switch to."
        case .clipboardFailed: return "The clipboard could not be written."
        case .miniWindowNotFound: return "That mini window is no longer open."
        case .defaultBrowserUnavailable: return "Lifeboat cannot change the default browser from here. Choose it under Desktop & Dock in System Settings."
        case .confirmationExpired: return "The archive changed since you were asked. Nothing was cleared."
        case .notPaired(let browser):
            return "The Lifeboat extension in \(BrowserCatalog.displayName(for: browser)) is not connected."
        case .extensionUnsupported(let browser, let what):
            return "\(BrowserCatalog.displayName(for: browser)) cannot do this (\(what))."
        case .pairingRequestNotFound: return "That pairing request is no longer waiting."
        case .appLinkRefused(let refusal): return refusal.message
        case .importFailed(let detail): return detail
        case .nothingSelected: return "Nothing is selected."
        }
    }
}

/// Names for the browser ids of the data file, for a browser this Mac has no driver for.
public enum BrowserCatalog {
    public static func displayName(for id: BrowserID) -> String {
        switch id {
        case .chrome: return "Google Chrome"
        case .chromeBeta: return "Google Chrome Beta"
        case .chromeDev: return "Google Chrome Dev"
        case .chromeCanary: return "Google Chrome Canary"
        case .chromium: return "Chromium"
        case .brave: return "Brave"
        case .edge: return "Microsoft Edge"
        case .vivaldi: return "Vivaldi"
        case .opera: return "Opera"
        case .safari: return "Safari"
        case .safariTechnologyPreview: return "Safari Technology Preview"
        default: return id.rawValue
        }
    }

    public static func family(of id: BrowserID) -> BrowserFamily? {
        switch id {
        case .safari, .safariTechnologyPreview: return .safari
        case .chrome, .chromeBeta, .chromeDev, .chromeCanary, .chromium, .brave, .edge, .vivaldi, .opera: return .chromium
        default: return nil
        }
    }

    /// A descriptor for a browser id nothing on this Mac can drive. It can do nothing.
    public static func placeholderDescriptor(for id: BrowserID) -> BrowserDescriptor {
        BrowserDescriptor(id: id, displayName: displayName(for: id), family: family(of: id) ?? .chromium,
                          bundleIdentifier: "", downloadURL: nil,
                          capabilities: BrowserCapabilities(profiles: false, chromelessMiniWindow: false))
    }
}

/// Where one browser stands (F1).
public enum ConnectionStatus: String, Sendable {
    case notInstalled
    /// Installed, but the user has not chosen to connect it.
    case notConnected
    /// The user refused access. Only System Settings can change that.
    case accessDenied
    /// Running, and macOS has not been asked yet.
    case needsAccess
    /// Chosen, but not running, so access cannot be asked for yet. Lifeboat waits; it never starts a browser by itself after setup.
    case waitingForBrowser
    /// Access granted and the browser is running: its tabs are listed.
    case connected
    /// Access granted; the browser is not running at the moment.
    case connectedNotRunning
}

/// The one action that fixes a connection problem.
public struct FixAction: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Open the browser's official download page in a browser the user already has.
        case openDownloadPage(URL)
        /// Open the matching pane of System Settings.
        case openSystemSettings(URL)
        /// Show macOS's consent prompt.
        case requestAccess
        /// Go to setup or settings to connect a browser.
        case connectBrowser
    }

    public var kind: Kind
    /// The button's label.
    public var title: String
}

public struct ConnectionProblem: Equatable, Sendable, Identifiable {
    /// Nil for "no browser is connected".
    public var browser: BrowserID?
    public var status: ConnectionStatus?
    /// One sentence naming the problem.
    public var message: String
    public var fix: FixAction?
    public var id: String { browser?.rawValue ?? "none" }
}

public struct BrowserConnection: Identifiable, Equatable, Sendable {
    public var descriptor: BrowserDescriptor
    /// True when a driver for this browser exists on this Mac. False for an id that came in a data file.
    public var hasDriver: Bool
    public var isInstalled: Bool
    public var isRunning: Bool
    public var access: AccessStatus
    /// The user chose to connect this browser (it is in `settings.connectedBrowsers`).
    public var isConnected: Bool
    /// The browser's profiles by the names it shows. Empty where there are none to offer.
    public var profiles: [BrowserProfile]
    public var openTabCount: Int

    public var id: BrowserID { descriptor.id }

    /// System Settings, Privacy & Security, Automation.
    public static let automationSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!

    public var status: ConnectionStatus {
        guard isInstalled else { return .notInstalled }
        guard isConnected else { return .notConnected }
        switch access {
        case .notInstalled: return .notInstalled
        case .denied: return .accessDenied
        case .granted: return isRunning ? .connected : .connectedNotRunning
        case .notDetermined: return isRunning ? .needsAccess : .waitingForBrowser
        case .browserNotRunning: return .waitingForBrowser
        }
    }

    /// The sentence shown before macOS's permission prompt (F1 requirement 2).
    public var permissionExplanation: String {
        "Lifeboat needs your permission to control \(descriptor.displayName) so it can list, open, focus and close your tabs. It never reads what is on a page."
    }

    /// Nil when nothing is wrong. Otherwise the problem and the one action that fixes it (F1 requirement 5).
    /// A browser that is not installed is a problem only for someone who wants it: in setup, or when it is connected.
    public func problem(whenWanted wanted: Bool) -> ConnectionProblem? {
        let name = descriptor.displayName
        switch status {
        case .notInstalled:
            guard wanted || isConnected else { return nil }
            let fix = descriptor.downloadURL.map {
                FixAction(kind: .openDownloadPage($0), title: "Get \(name)")
            }
            return ConnectionProblem(browser: id, status: .notInstalled, message: "\(name) is not installed.", fix: fix)
        case .accessDenied:
            return ConnectionProblem(
                browser: id, status: .accessDenied,
                message: "Lifeboat is not allowed to control \(name), so it cannot show its tabs. Allow it under Automation in System Settings.",
                fix: FixAction(kind: .openSystemSettings(Self.automationSettingsURL), title: "Open System Settings"))
        case .needsAccess:
            return ConnectionProblem(
                browser: id, status: .needsAccess, message: "Lifeboat has not been given access to \(name) yet.",
                fix: FixAction(kind: .requestAccess, title: "Allow Access"))
        case .waitingForBrowser:
            return ConnectionProblem(
                browser: id, status: .waitingForBrowser,
                message: "Open \(name) to finish connecting it. Lifeboat will ask for access then.", fix: nil)
        case .notConnected, .connected, .connectedNotRunning:
            return nil
        }
    }

    public var problem: ConnectionProblem? { problem(whenWanted: false) }

    /// Shown when no browser is connected at all.
    public static let noBrowserProblem = ConnectionProblem(
        browser: nil, status: nil, message: "No browser is connected.",
        fix: FixAction(kind: .connectBrowser, title: "Connect a Browser"))
}

/// What the UI needs to know about choosing a profile for a Space (F3 requirement 3).
public struct ProfileChoice: Equatable, Sendable {
    /// False when the Space's home browser cannot target profiles. No picker is shown then.
    public var isOffered: Bool
    public var profiles: [BrowserProfile]
    /// The profile directory the Space uses now.
    public var selected: String?
    /// Shown in place of the picker: "Safari profiles cannot be targeted."
    public var note: String?
}

/// Something that happened in the browsers, for features built on the session.
public enum SessionEvent: Sendable {
    case tabsChanged
    case tabOpened(LiveTab)
    /// The user closed a tab in the browser. It has already been written to the archive if it was not pinned.
    case tabClosedByUser(LiveTab)
    case browserLaunched(BrowserID)
    case browserQuit(BrowserID)
    case connectionsChanged
    case activeSpaceChanged(SpaceID?)
    /// Lifeboat gave an open tab to another Space without touching the browser.
    case tabAssigned(TabRef, SpaceID)
    /// The same windows and tabs are known by other references from now on (old to new): a browser
    /// changed hands between its polling driver and its paired extension, which may name them
    /// differently. Sent before the `tabsChanged` that shows the new references.
    case referencesChanged(tabs: [TabRef: TabRef], windows: [WindowRef: WindowRef])
}

/// Where a new tab belongs, for a driver that can tell its browser (a paired extension keeps its
/// own copy of which tab is in which Space).
public struct TabFiling: Equatable, Sendable {
    public var spaceId: SpaceID?
    public var itemId: ItemID?

    public init(spaceId: SpaceID? = nil, itemId: ItemID? = nil) {
        self.spaceId = spaceId
        self.itemId = itemId
    }
}

/// A driver that wants to know which Space and item a tab is opened for.
public protocol TabFilingDriver: BrowserDriver {
    @discardableResult
    func open(_ request: OpenRequest, filing: TabFiling) async throws -> OpenResult
}

/// What a driver knows about a tab beyond the snapshot: where its browser has filed it.
public struct TabHint: Equatable, Sendable {
    public var spaceId: SpaceID?
    public var itemId: ItemID?
    public var lastViewed: Date?

    public init(spaceId: SpaceID? = nil, itemId: ItemID? = nil, lastViewed: Date? = nil) {
        self.spaceId = spaceId
        self.itemId = itemId
        self.lastViewed = lastViewed
    }
}

/// A driver that can say where its browser has filed a tab Lifeboat has not seen before.
public protocol TabHintingDriver: BrowserDriver {
    func hint(for tab: TabRef) -> TabHint?
}

/// A driver whose references can change while the browser runs, because it reads the same window
/// through more than one channel. When a window or tab in a snapshot went by another reference in
/// an earlier one, the driver says which, so that it is not taken for one that closed and another
/// that opened.
public protocol TabRenamingDriver: BrowserDriver {
    func formerRef(of window: WindowRef) -> WindowRef?
    func formerRef(of tab: TabRef) -> TabRef?
}

/// A tab Lifeboat closed, with what is needed to bring it back.
public struct ClosedTab: Equatable, Sendable {
    public var tab: LiveTab
    /// The archive entry written before the tab was closed, if it got one.
    public var archiveEntryID: String?
}
