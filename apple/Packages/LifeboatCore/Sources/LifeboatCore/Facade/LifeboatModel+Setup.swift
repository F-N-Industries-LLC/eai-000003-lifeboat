import BrowserDriverKit
import Foundation

/// One browser in the setup flow and in the browsers pane of settings.
public struct SetupBrowserRow: Identifiable, Equatable, Sendable {
    public var browser: BrowserDescriptor
    public var isInstalled: Bool
    public var isRunning: Bool
    /// The user chose to connect it.
    public var isChosen: Bool
    public var status: ConnectionStatus
    /// A short label for the status: "Not installed", "Connected", and so on.
    public var statusText: String
    /// The sentence to show before macOS asks for permission (F1 requirement 2).
    public var permissionExplanation: String
    /// The browser's profiles by the names it shows (F1 requirement 3). Empty for Safari.
    public var profiles: [BrowserProfile]
    /// What is wrong and the one action that fixes it, or nil.
    public var problem: ConnectionProblem?
    public var openTabCount: Int
    public var id: BrowserID { browser.id }
}

/// The state of the setup flow (F1).
public struct SetupState: Equatable, Sendable {
    /// False until the user finishes setup once.
    public var isCompleted = false
    /// Every browser Lifeboat can drive, installed or not.
    public var browsers: [SetupBrowserRow] = []
    /// True when at least one installed browser is chosen, so setup can finish.
    public var canFinish = false
    /// False until starting at login has been offered once (F1 requirement 4).
    public var startAtLoginWasOffered = false
    /// The Dock icon can be hidden (F1 requirement 4).
    public var hidesDockIcon = false

    public init() {}
}

/// macOS access that only some features need. It is asked for when the feature is turned on, never before (F1 requirement 7).
public enum OptionalAccess: String, Sendable, CaseIterable {
    /// Accessibility, for a sidebar docked to the browser window.
    case accessibilityForDockedSidebar
    /// Accessibility, for the command bar taking over Cmd+T.
    case accessibilityForNewTabTakeover
    /// Being the default browser, for links from other apps.
    case defaultBrowser
    /// Accessibility, for showing the sidebar when the pointer rests on the screen edge (build document X5 item 8).
    case accessibilityForEdgeReveal
}

public extension LifeboatModel {
    // MARK: Setup state

    internal func setupState(from connections: [BrowserConnection]) -> SetupState {
        var state = SetupState()
        state.isCompleted = store.device.setupCompleted
        state.browsers = connections.filter(\.hasDriver).map { connection in
            SetupBrowserRow(browser: connection.descriptor, isInstalled: connection.isInstalled, isRunning: connection.isRunning,
                            isChosen: connection.isConnected, status: connection.status,
                            statusText: Self.statusText(connection.status),
                            permissionExplanation: connection.permissionExplanation, profiles: connection.profiles,
                            problem: connection.problem(whenWanted: true), openTabCount: connection.openTabCount)
        }
        state.canFinish = connections.contains { $0.hasDriver && $0.isInstalled && $0.isConnected }
        state.startAtLoginWasOffered = store.device.preferences["startAtLoginOffered"]?.boolValue ?? false
        state.hidesDockIcon = store.device.preferences["hidesDockIcon"]?.boolValue ?? false
        return state
    }

    static func statusText(_ status: ConnectionStatus) -> String {
        switch status {
        case .notInstalled: return "Not installed"
        case .notConnected: return "Not connected"
        case .accessDenied: return "Access denied"
        case .needsAccess: return "Needs access"
        case .waitingForBrowser: return "Waiting for the browser to open"
        case .connected: return "Connected"
        case .connectedNotRunning: return "Connected, not running"
        }
    }

    /// True until setup has been finished once: show the setup flow.
    var needsSetup: Bool { !setup.isCompleted }

    /// The access that the features switched on now need, beyond controlling browsers.
    var optionalAccessInUse: Set<OptionalAccess> {
        var result: Set<OptionalAccess> = []
        let settings = document.settings
        if settings.isEnabled(.sidebar), settings.sidebarMode != .floating { result.insert(.accessibilityForDockedSidebar) }
        if settings.isEnabled(.commandBar), settings.commandBarReplacesNewTab { result.insert(.accessibilityForNewTabTakeover) }
        if settings.isEnabled(.sidebar), settings.sidebarEdgeReveal { result.insert(.accessibilityForEdgeReveal) }
        if settings.isEnabled(.routing) || (settings.isEnabled(.miniWindow) && settings.miniWindowEnabled) {
            result.insert(.defaultBrowser)
        }
        return result
    }

    // MARK: Connecting

    /// The sentence to show before connecting a browser makes macOS ask for permission.
    func permissionExplanation(for browser: BrowserID) -> String? {
        session.connection(for: browser)?.permissionExplanation
    }

    /// Connects a browser. During setup a browser that is not running is started so that macOS
    /// can ask for access; after setup Lifeboat never starts a browser, and one that is not
    /// running is asked when the user next opens it.
    func connectBrowser(_ browser: BrowserID) async throws {
        defer { refresh() }
        try await session.connect(browser, launchIfNeeded: !store.device.setupCompleted)
        try ensureFirstSpace()
    }

    /// Disconnects a browser. Its Spaces, pinned items and rules stay, and so does what Lifeboat
    /// knew about its open tabs; connecting it again brings them back.
    func disconnectBrowser(_ browser: BrowserID) throws {
        defer { refresh() }
        try session.disconnect(browser)
    }

    /// Asks macOS for access to a connected browser that has not been asked yet.
    func requestAccess(to browser: BrowserID) async throws {
        defer { refresh() }
        try await session.requestAccess(browser)
    }

    /// Finishes setup. At least one installed browser must be chosen.
    func finishSetup() throws {
        guard connections.contains(where: { $0.hasDriver && $0.isInstalled && $0.isConnected }) else {
            throw LifeboatError.invalidMove("Choose at least one browser to connect.")
        }
        try ensureFirstSpace()
        store.updateDevice { $0.setupCompleted = true }
        refresh()
    }

    /// There is always a Space once a browser is connected, so every tab has somewhere to be.
    internal func ensureFirstSpace() throws {
        guard document.spaces.isEmpty, let browser = document.settings.connectedBrowsers.first else { return }
        let space = try makeSpace(name: Self.starterSpaceName, color: nil, icon: nil, homeBrowser: browser, profile: nil,
                                  archivePeriod: .hours12, options: .notUndoable)
        store.updateDevice { $0.preferences["starterSpaceId"] = .string(space.id) }
    }

    static let starterSpaceName = "Personal"

    /// The Space Lifeboat made by itself, while the user has done nothing with it: still under
    /// its first name and with nothing pinned in it. An import may take its place.
    internal var untouchedStarterSpaceID: SpaceID? {
        guard let id = store.device.preferences["starterSpaceId"]?.stringValue, let space = document.space(id),
              space.name == Self.starterSpaceName, !document.items.contains(where: { $0.spaceId == id }) else { return nil }
        return id
    }

    /// Reads again whether each browser is installed and running and what access it has, and
    /// lists the tabs of the connected ones. Starts no browser and shows no prompt.
    func refreshBrowsers() async {
        for descriptor in session.registeredBrowsers { await session.refreshStatus(descriptor.id) }
        await session.refreshAll()
        refresh()
    }

    /// Carries out the one action that fixes a connection problem.
    func performFix(for problem: ConnectionProblem) async throws {
        guard let fix = problem.fix else { return }
        switch fix.kind {
        case .openDownloadPage(let url), .openSystemSettings(let url):
            environment.openSystemURL(url)
        case .requestAccess:
            if let browser = problem.browser { try await requestAccess(to: browser) }
        case .connectBrowser:
            // The UI shows setup or the browsers pane of settings; there is nothing to do here.
            break
        }
    }

    // MARK: Menu bar and Dock

    /// Records that starting at login has been offered, so it is offered only once.
    func markStartAtLoginOffered() {
        store.updateDevice { $0.preferences["startAtLoginOffered"] = .bool(true) }
        refresh()
    }

    func setHidesDockIcon(_ hidden: Bool) {
        store.updateDevice { $0.preferences["hidesDockIcon"] = .bool(hidden) }
        refresh()
    }
}
