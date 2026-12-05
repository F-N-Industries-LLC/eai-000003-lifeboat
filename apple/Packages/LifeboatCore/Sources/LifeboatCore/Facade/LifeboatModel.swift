import BrowserDriverKit
import Foundation
import Observation

/// What the model needs from outside this package. Everything has a working default; tests and
/// the app layer replace what they must.
public struct LifeboatEnvironment: Sendable {
    /// Where Arc keeps its sidebar file.
    public var arcSidebarURL: URL
    /// True while Arc is running and may be writing its sidebar file.
    public var isArcRunning: @Sendable () async -> Bool
    /// Opens a System Settings address. The app layer may replace it with NSWorkspace.
    public var openSystemURL: @MainActor @Sendable (URL) -> Void
    /// Decides what "today" is for backup file names and the daily backup.
    public var calendar: Calendar
    /// Where the quick keys copy to.
    public var pasteboard: any PasteboardWriter
    /// Tells whether Lifeboat is the default browser and asks macOS to make it so. The real one
    /// needs NSWorkspace and comes from the app layer; without it the status is unknown.
    public var defaultBrowser: any DefaultBrowserProvider
    /// Where the app listens for its browser extensions.
    public var pairingSocket: PairingSocketLocation
    /// How often the background check runs (auto-archive, idle mini windows, retention, daily
    /// backup, expired undo offers). Nil runs it only when `runHousekeeping()` is called.
    public var housekeepingInterval: TimeInterval?
    /// Shows a file in the Finder ("Show the diagnostics log"). The app layer may replace it with NSWorkspace.
    public var revealFile: @MainActor @Sendable (URL) -> Void

    public init(arcSidebarURL: URL = LifeboatEnvironment.defaultArcSidebarURL,
                isArcRunning: @escaping @Sendable () async -> Bool = { ProcessList.isRunning(executableNamed: "Arc") },
                openSystemURL: @escaping @MainActor @Sendable (URL) -> Void = { LifeboatEnvironment.openWithSystem($0) },
                calendar: Calendar = .current,
                pasteboard: any PasteboardWriter = SystemPasteboard(),
                defaultBrowser: any DefaultBrowserProvider = NoDefaultBrowserProvider(),
                pairingSocket: PairingSocketLocation = .inDataDirectory,
                housekeepingInterval: TimeInterval? = 60,
                revealFile: @escaping @MainActor @Sendable (URL) -> Void = { LifeboatEnvironment.revealInFinder($0) }) {
        self.arcSidebarURL = arcSidebarURL
        self.isArcRunning = isArcRunning
        self.openSystemURL = openSystemURL
        self.calendar = calendar
        self.pasteboard = pasteboard
        self.defaultBrowser = defaultBrowser
        self.pairingSocket = pairingSocket
        self.housekeepingInterval = housekeepingInterval
        self.revealFile = revealFile
    }

    public static var defaultArcSidebarURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/Arc/StorableSidebar.json")
    }

    /// Shows a file in the Finder, without AppKit.
    public static func revealInFinder(_ url: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-R", url.path]
        try? process.run()
    }

    /// Hands an address to macOS to open, without AppKit.
    public static func openWithSystem(_ url: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [url.absoluteString]
        try? process.run()
    }
}

/// The list of running processes, read without AppKit.
public enum ProcessList {
    public static func isRunning(executableNamed name: String) -> Bool {
        let capacity = Int(proc_listallpids(nil, 0))
        guard capacity > 0 else { return false }
        var pids = [pid_t](repeating: 0, count: capacity + 32)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        guard count > 0 else { return false }
        var buffer = [CChar](repeating: 0, count: 1024)
        for pid in pids.prefix(count) where pid > 0 {
            let length = proc_name(pid, &buffer, UInt32(buffer.count))
            guard length > 0 else { continue }
            let bytes = buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }
            if String(decoding: bytes, as: UTF8.self) == name { return true }
        }
        return false
    }
}

/// The open tabs of one connected browser, for the plain list of F1.
public struct BrowserTabGroup: Identifiable, Equatable, Sendable {
    public var browser: BrowserDescriptor
    public var tabs: [LiveTab]
    public var id: BrowserID { browser.id }
}

/// A feature and whether it is switched on.
public struct ModuleState: Identifiable, Equatable, Sendable {
    public var module: FeatureModule
    public var isEnabled: Bool
    public var id: String { module.rawValue }
}

/// The one type the UI binds to. Everything in this package is exposed here as observable state
/// plus intent methods, so views hold no logic: they read properties and call methods.
///
/// State is recomputed from storage and the browser session after every change; nothing here is a
/// second source of truth (constitution principle 9).
@MainActor
@Observable
public final class LifeboatModel {
    // MARK: Parts

    @ObservationIgnored public let store: DocumentStore
    @ObservationIgnored public let session: BrowserSession
    @ObservationIgnored public let archive: any ArchiveWriter
    /// The same archive with search, retention and clearing. An archive that is only a writer is
    /// wrapped so that all of that still works.
    @ObservationIgnored public let archiveStore: any ArchiveStore
    @ObservationIgnored public var environment: LifeboatEnvironment
    /// Every command of the app, each registered once with its handler. The command bar, the menus
    /// and the shortcut settings all read this list. Features built later register theirs here.
    @ObservationIgnored public var commands: CommandRegistry {
        didSet { refresh() }
    }

    /// The commands as descriptions only: what shortcuts can be bound to. Setting it brings the
    /// registry in line; a command added this way has no handler until `commands.setHandler` gives it one.
    public var catalog: CommandCatalog {
        get { commands.catalog }
        set { commands.adopt(newValue) }
    }

    /// Replaces how a mini window is opened for a link. Nil, the normal case, uses Lifeboat's own
    /// mini window (remembered frame, idle timer, "Open in Space").
    @ObservationIgnored public var miniWindowOpener: (@MainActor (URL) async throws -> OpenResult)?

    // MARK: Observable state

    /// The Spaces in order.
    public private(set) var spaces: [Space] = []
    public private(set) var activeSpaceID: SpaceID?
    /// The three zones for the active Space. Empty while the sidebar feature is switched off.
    public private(set) var sidebar: SidebarTree = .empty
    /// Where the sidebar goes when it is docked: attached to the left or right edge of the window
    /// that shows the active Space, and following it as it moves or resizes. Nil while the
    /// sidebar floats, is switched off, or there is no window to attach to.
    public private(set) var dockedSidebarFrame: WindowFrame?
    /// The width of the sidebar, as the user last set it.
    public private(set) var sidebarWidth = SidebarDocking.defaultWidth
    /// Every browser Lifeboat knows, with where its connection stands.
    public private(set) var connections: [BrowserConnection] = []
    /// What is wrong, one entry per affected browser, or the single "no browser is connected" entry.
    public private(set) var connectionProblems: [ConnectionProblem] = []
    /// Every open tab grouped by browser: the plain list of F1.
    public private(set) var openTabsByBrowser: [BrowserTabGroup] = []
    public internal(set) var setup = SetupState()
    /// The action Undo would undo now. Nil when there is nothing to undo.
    public private(set) var undoOffer: UndoOffer?
    /// The routing rules in order, each with what is wrong with it.
    public private(set) var rules: [RuleRow] = []
    public private(set) var routingFallback: RoutingFallbackKind = .miniWindow
    public private(set) var settings = Settings()
    /// Every command with its shortcut, and the conflicts among them.
    public private(set) var shortcuts = ShortcutTable(catalog: .standard, settings: Settings())
    public private(set) var modules: [ModuleState] = []
    public internal(set) var arcImport: ArcImportState = .idle
    public internal(set) var backupImport: BackupImportState = .idle
    /// The last thing that went wrong in `run`, as a sentence to show. Cleared by `dismissError`.
    public internal(set) var lastError: String?
    /// How many tabs the user closed by hand are still waiting to be written to the archive because
    /// the archive refused them. Zero in normal running. Lifeboat keeps them on this Mac and tries
    /// again by itself; `retryArchive()` tries at once.
    public private(set) var unarchivedTabs: Int = 0
    /// Said once after opening the store when the data file had to be recovered.
    public private(set) var recoveryNotice: String?

    // MARK: Observable state of the archive, mini window, command bar, quick keys and pairing

    /// The archive list as the archive panel shows it. Loaded by `reloadArchive()` and kept up to
    /// date while the panel is showing.
    public internal(set) var archivePanel = ArchivePanelState()
    /// Set while "Clear the archive" waits for the user's answer.
    public internal(set) var archiveClearRequest: ArchiveClearRequest?
    /// The mini windows that are open, most recently used first.
    public internal(set) var miniWindows: [MiniWindowState] = []
    /// What settings say about mini windows: which browser, and whether its window is chromeless.
    public internal(set) var miniWindowSettings = MiniWindowSettingsInfo()
    /// Whether Lifeboat is the default browser, with the explanation settings show when it is not.
    public internal(set) var defaultBrowser = DefaultBrowserState()
    public internal(set) var commandBar = CommandBarState()
    /// The panel the UI should be showing because a command asked for it. Nil for none.
    public internal(set) var panel: Panel?
    /// False while the user has hidden the sidebar.
    public internal(set) var isSidebarVisible = true
    /// The tab the user is looking at: the showing tab of the frontmost browser's front window.
    public internal(set) var currentTab: CurrentTab?
    /// Where pairing with the browser extensions stands.
    public internal(set) var pairing = PairingState()
    /// What is playing in paired browsers.
    public internal(set) var mediaPlayers: [MediaPlayer] = []
    /// The tab groups of paired browsers.
    public internal(set) var tabGroups: [TabGroup] = []
    /// What a paired extension knows about each of its tabs: sound, group, Split View, Boost.
    public internal(set) var tabDetails: [TabRef: PairedTabDetails] = [:]
    /// What each paired browser's extension can do, so controls can be hidden or labelled.
    public internal(set) var extensionFeatures: [BrowserID: ExtensionFeatures] = [:]
    /// The Boosts, by site.
    public internal(set) var boosts: [Boost] = []

    // MARK: Observable state of the additions of build document section X

    /// A panel the UI should show for one of the section X features. Separate from `panel` so that
    /// code switching over `Panel` keeps compiling; the UI shows whichever of the two is set.
    public internal(set) var auxiliaryPanel: AuxiliaryPanel?
    /// The "Open With" chooser (X3): where a tab, item, archive entry or address may be opened.
    public internal(set) var openWithMenu: OpenWithMenu?
    /// The recent-tab picker while the user holds the modifier (X9 item 1). Nil when it is not showing.
    public internal(set) var recentTabPicker: RecentTabPicker?
    /// The open tabs the user has selected in the sidebar (X9 item 3).
    public internal(set) var selection = TabSelection()
    /// Set while Clear waits for the user to confirm how many tabs it will archive (X9 item 4).
    public internal(set) var clearRequest: ClearRequest?
    /// The getting-started checklist (X9 item 7).
    public internal(set) var guide = GuideState()
    /// Where an import of a bookmarks file or a search-spaces file stands (X2).
    public internal(set) var sidebarImport: SidebarImportState = .idle
    /// The sidebar comforts of X5 as the views need them.
    public internal(set) var sidebarComfort = SidebarComfort()
    /// Whether bookmarks and history can be searched from the command bar, and through which browsers (X9 item 2).
    public internal(set) var externalSources = ExternalSourcesState()
    /// The hand-off tabs Lifeboat is waiting to close (X9 item 5).
    public internal(set) var handOffTabs: [HandOffTab] = []

    /// The local diagnostics log (X9 item 8). Never holds an address or a title; never sent anywhere.
    @ObservationIgnored public let diagnostics: DiagnosticsLog

    @ObservationIgnored var pendingSidebarImport: PendingSidebarImport?
    /// When each hand-off tab was first seen, by tab.
    @ObservationIgnored var handOffFirstSeen: [TabRef: Date] = [:]
    /// Tabs Lifeboat opened itself or the user kept: never treated as hand-off tabs.
    @ObservationIgnored var handOffExempt: Set<TabRef> = []
    @ObservationIgnored var handOffLastChecked: Date?
    @ObservationIgnored var externalSearchGeneration = 0
    @ObservationIgnored var externalSearchTask: Task<Void, Never>?
    @ObservationIgnored var externalResults: [CommandBarResult] = []
    @ObservationIgnored var externalResultsQuery: String?
    /// Seconds to wait after a keystroke before asking paired browsers for bookmarks and history.
    @ObservationIgnored var externalSearchDelay: TimeInterval = 0.12
    /// When each item was last looked at, for the folder hover preview. Kept on this Mac.
    @ObservationIgnored var itemLastViewed: [ItemID: Date] = [:]
    @ObservationIgnored var lastLoggedProblems: [BrowserID: String] = [:]
    @ObservationIgnored var lastLoggedConnected: Set<BrowserID>?

    // MARK: Internals shared with the extensions

    @ObservationIgnored var pendingArcImport: PendingArcImport?
    @ObservationIgnored var pendingBackupImport: PendingBackupImport?
    @ObservationIgnored private var tokens: [UUID] = []
    /// Tabs in the order they were last looked at, newest first.
    @ObservationIgnored var recentTabs: [TabRef] = []
    @ObservationIgnored var miniWindowUse: [WindowRef: MiniWindowUse] = [:]
    @ObservationIgnored var commandBarIndex = CommandBarIndex()
    @ObservationIgnored var commandBarArchiveRevision: Int?
    @ObservationIgnored var archivePanelRevision: Int?
    @ObservationIgnored var archiveSearchGeneration = 0
    @ObservationIgnored var archiveSyncIsScheduled = false
    @ObservationIgnored var housekeepingTask: Task<Void, Never>?
    /// Wakes when the first waiting hand-off tab's minute is up (build document X9 item 5), so it
    /// closes then and not at the next housekeeping round. Runs only while housekeeping does.
    @ObservationIgnored var handOffTimer: Task<Void, Never>?
    /// The deadline `handOffTimer` waits for.
    @ObservationIgnored var handOffTimerDeadline: Date?
    /// The last deadline the timer acted on. A tab still waiting at or before it could not be
    /// closed, and is tried again a few seconds later rather than at once.
    @ObservationIgnored var handOffTimerFired: Date?
    @ObservationIgnored var lastRetentionPurge: Date?
    @ObservationIgnored var pairingService: PairingService?
    /// True from `start()` to `shutDown()`: the time during which the app listens for extensions.
    @ObservationIgnored var listensForExtensions = false
    @ObservationIgnored var pairingIsStopping = false
    /// Seconds between pings to a paired extension, and how long a command may take.
    @ObservationIgnored var pairingPingInterval: TimeInterval = PairingProtocol.pingInterval
    @ObservationIgnored var pairingCommandTimeout: TimeInterval = 5
    /// How often windows that no extension reports are read through the browser's own driver.
    @ObservationIgnored var pairingCoverageInterval: TimeInterval = 5

    public init(store: DocumentStore, drivers: [any BrowserDriver], archive: any ArchiveWriter = InMemoryArchive(),
                environment: LifeboatEnvironment = LifeboatEnvironment(), catalog: CommandCatalog = .standard) {
        self.store = store
        self.archive = archive
        self.archiveStore = (archive as? any ArchiveStore) ?? ArchiveWriterAdapter(archive)
        self.environment = environment
        var registry = CommandRegistry.standard
        if catalog != .standard { registry.adopt(catalog) }
        self.commands = registry
        self.session = BrowserSession(store: store, archive: archive, drivers: drivers)
        self.diagnostics = DiagnosticsLog(directory: store.directory.appendingPathComponent("Logs", isDirectory: true),
                                          clock: store.clock)
        // A data file or an archive that had to be recovered is said once, together.
        let notices = [store.recovery.message, (archive as? SQLiteArchive)?.recoveryMessage].compactMap { $0 }
        self.recoveryNotice = notices.isEmpty ? nil : notices.joined(separator: " ")
        // The session listens to the store first, so by the time the model looks, the live tabs
        // already agree with the document.
        tokens.append(store.observe { [weak self] change in
            if case .document = change {
                self?.refresh()
                self?.pairingService?.documentDidChange()
                self?.followPairingSwitch()
            }
        })
        tokens.append(session.observe { [weak self] event in
            switch event {
            case .tabsChanged, .connectionsChanged:
                self?.refresh()
                self?.archiveMayHaveChanged()
            case .activeSpaceChanged(let space):
                self?.refresh()
                self?.pairingService?.activeSpaceDidChange(space)
            case .tabAssigned(let tab, let space):
                self?.pairingService?.tabWasAssigned(tab, to: space)
            case .referencesChanged(let tabs, let windows):
                self?.carryOver(tabs: tabs, windows: windows)
            case .tabOpened, .tabClosedByUser, .browserLaunched, .browserQuit: break
            }
        })
        refresh()
    }

    /// What the model keeps by reference (which tabs were used last, when each mini window was
    /// used) follows windows and tabs to the new references a driver gave them.
    private func carryOver(tabs: [TabRef: TabRef], windows: [WindowRef: WindowRef]) {
        if !tabs.isEmpty { recentTabs = recentTabs.map { tabs[$0] ?? $0 } }
        for (old, new) in windows {
            if let use = miniWindowUse.removeValue(forKey: old) { miniWindowUse[new] = use }
        }
        pairingService?.referencesChanged(tabs: tabs)
    }

    /// Opens the store in `directory` (default `~/Library/Application Support/Lifeboat/`) and builds
    /// the model on it. Without an `archive`, the archive is the SQLite file `archive.sqlite` in the
    /// same directory.
    public convenience init(directory: URL? = nil, drivers: [any BrowserDriver],
                            archive: (any ArchiveWriter)? = nil,
                            environment: LifeboatEnvironment = LifeboatEnvironment(),
                            clock: @escaping @Sendable () -> Date = { Date() }) throws {
        let store = try DocumentStore(directory: directory, clock: clock)
        let chosen: any ArchiveWriter
        if let archive {
            chosen = archive
        } else {
            do {
                chosen = try SQLiteArchive(directory: store.directory)
            } catch {
                throw LifeboatError.archiveUnavailable(String(describing: error))
            }
        }
        self.init(store: store, drivers: drivers, archive: chosen, environment: environment)
    }

    /// Reads where every browser stands, starts listening to the connected ones, writes the daily
    /// backup if one is due, drops archive entries past their keeping time, starts listening for
    /// browser extensions and starts the background check. Starts no browser and shows no prompt.
    public func start() async {
        await session.start()
        diagnostics.record(.appStarted, DiagnosticField(.spaces, .count(document.spaces.count)),
                           DiagnosticField(.browsers, .count(document.settings.connectedBrowsers.count)))
        if recoveryNotice != nil { diagnostics.record(.storeRecovered) }
        _ = try? runDailyBackupIfDue()
        await purgeExpiredArchive()
        await refreshDefaultBrowser()
        listensForExtensions = true
        startPairing()
        if let interval = environment.housekeepingInterval { startHousekeeping(every: interval) }
        refresh()
    }

    /// Stops the background check, stops listening to browsers and extensions, and waits until all
    /// state is on disk. Call before quitting.
    public func shutDown() async {
        stopHousekeeping()
        listensForExtensions = false
        await stopPairing()
        session.stop()
        diagnostics.record(.appStopped)
        diagnostics.flush()
        await store.flush()
    }

    var now: Date { store.clock() }
    var document: LifeboatDocument { store.document }

    // MARK: Refreshing state

    func assign<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<LifeboatModel, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }

    /// Recomputes every observable property from storage and the session.
    func refresh() {
        let document = store.document
        assign(\.spaces, document.sortedSpaces)
        assign(\.activeSpaceID, session.activeSpaceID)
        assign(\.settings, document.settings)
        assign(\.routingFallback, document.routingFallback.kind)
        assign(\.modules, FeatureModule.allCases.map { ModuleState(module: $0, isEnabled: document.settings.isEnabled($0)) })
        assign(\.shortcuts, ShortcutTable(catalog: catalog, settings: document.settings))
        assign(\.boosts, document.boosts.sorted { $0.site != $1.site ? $0.site < $1.site : $0.id < $1.id })

        let allConnections = session.connections
        assign(\.connections, allConnections)
        var problems = allConnections.compactMap(\.problem)
        if !allConnections.contains(where: \.isConnected) { problems = [BrowserConnection.noBrowserProblem] }
        assign(\.connectionProblems, problems)

        let tabs = session.allTabs
        let groups: [BrowserTabGroup] = allConnections.filter(\.isConnected).map { connection in
            BrowserTabGroup(browser: connection.descriptor,
                            tabs: tabs.filter { $0.browser == connection.id && !$0.isInMiniWindow }
                                .sorted(by: BrowserSession.inWindowOrder))
        }
        assign(\.openTabsByBrowser, groups)

        if document.settings.isEnabled(.sidebar) {
            let active = session.activeSpaceID
            assign(\.sidebar, SidebarBuilder.build(space: active, document: document, tabs: tabs, parked: session.parked,
                                                   activeTab: active.flatMap { session.activeTab(in: $0)?.ref }, now: now))
        } else {
            assign(\.sidebar, .empty)
        }
        let width = SidebarDocking.clampedWidth(store.device.preferences["sidebarWidth"]?.numberValue ?? SidebarDocking.defaultWidth)
        assign(\.sidebarWidth, width)
        var docked: WindowFrame?
        if document.settings.isEnabled(.sidebar), let active = session.activeSpaceID,
           let frame = session.windowSnapshot(showing: active)?.frame {
            docked = SidebarDocking.frame(beside: frame, mode: document.settings.sidebarMode, width: width)
        }
        assign(\.dockedSidebarFrame, docked)

        let spaceIDs = Set(document.spaces.map(\.id))
        let capabilities = session.capabilitiesByBrowser
        assign(\.rules, document.sortedRules.map { rule in
            RuleRow(rule: rule, problems: RuleValidator.problems(in: rule, spaceIDs: spaceIDs, capabilities: capabilities),
                    destinationTitle: destinationTitle(rule.destination))
        })
        assign(\.undoOffer, store.undoStack.offer(now: now))
        assign(\.setup, setupState(from: allConnections))

        let waiting = session.unarchived.count
        if waiting > unarchivedTabs {
            lastError = "\(ArcImportCounts.plural(waiting, "closed tab", "closed tabs")) could not be saved to the archive yet. "
                + "Lifeboat is keeping \(waiting == 1 ? "it" : "them") and will try again."
        }
        assign(\.unarchivedTabs, waiting)

        assign(\.isSidebarVisible, store.device.preferences[Self.sidebarVisibleKey]?.boolValue ?? true)
        refreshCurrentTab()
        refreshMiniWindows(document: document, connections: allConnections)
        refreshPairedState(settings: document.settings)
        refreshItemViewTimes()
        refreshSidebarComfort(settings: document.settings)
        refreshExternalSources(settings: document.settings)
        refreshHandOffTabs()
        refreshSelection()
        refreshRecentTabPicker()
        refreshOpenWithMenu()
        refreshGuide()
        refreshDiagnostics(connections: allConnections)
        refreshCommandBar()
    }

    /// Offers the archive the hand-closed tabs it refused before. Returns true when none are left waiting.
    @discardableResult
    public func retryArchive() async -> Bool {
        let done = await session.retryArchive()
        refresh()
        return done
    }

    // MARK: Errors and undo

    /// Runs an intent and turns a thrown error into `lastError`, so a view can call any intent
    /// from a button without handling errors itself. Returns nil when the intent failed.
    @discardableResult
    public func run<Result>(_ intent: () async throws -> Result) async -> Result? {
        do {
            let result = try await intent()
            return result
        } catch {
            lastError = Self.describe(error)
            logError(error)
            return nil
        }
    }

    public func dismissError() {
        lastError = nil
    }

    public func dismissRecoveryNotice() {
        recoveryNotice = nil
    }

    public static func describe(_ error: any Error) -> String {
        switch error {
        case let error as LifeboatError: return error.message
        case let error as StoreError: return error.message
        case let error as BackupError: return error.message
        case let error as ArcImportError: return error.message
        default: return String(describing: error)
        }
    }

    /// Changes the document through the store's one funnel.
    @discardableResult
    func edit(_ title: String, options: TransactionOptions = .standard,
              _ body: (inout LifeboatDocument) throws -> Void) throws -> TransactionResult {
        do {
            return try store.transact(title, options: options, body)
        } catch let error as StoreError {
            throw LifeboatError.storage(error)
        }
    }

    func require(_ module: FeatureModule) throws {
        guard document.settings.isEnabled(module) else { throw LifeboatError.moduleDisabled(module) }
    }

    public var canUndo: Bool { undoOffer != nil }

    /// Undoes the most recent action that can still be undone: the document goes back, and whatever
    /// the action did in the browsers is put back too. Returns the title of what was undone.
    @discardableResult
    public func undo() async throws -> String? {
        let entry: UndoEntry?
        do {
            entry = try await store.undo()
        } catch let error as StoreError {
            throw LifeboatError.storage(error)
        }
        refresh()
        if entry != nil { diagnostics.record(.undone) }
        return entry?.title
    }

    /// Drops undo entries whose time is up (deleting a Space can be undone for 10 seconds) and
    /// updates `undoOffer`. The UI calls this when the offer's `expiresAt` passes.
    public func expireUndoOffers() {
        store.undoStack.prune(now: now)
        refresh()
    }

    /// Registers an undo entry for something that happened only in the browsers.
    func registerBrowserUndo(_ title: String, expiresAfter: TimeInterval? = nil,
                             _ afterUndo: @escaping @MainActor @Sendable () async -> Void) {
        let created = now
        store.undoStack.push(UndoEntry(title: title, createdAt: created,
                                       expiresAt: expiresAfter.map { created.addingTimeInterval($0) },
                                       inverse: DocumentPatch(), afterUndo: afterUndo))
        refresh()
    }

    // MARK: Small helpers

    func space(_ id: SpaceID) throws -> Space {
        guard let space = document.space(id) else { throw LifeboatError.spaceNotFound }
        return space
    }

    func item(_ id: ItemID) throws -> Item {
        guard let item = document.item(id) else { throw LifeboatError.itemNotFound }
        return item
    }

    func destinationTitle(_ destination: RuleDestination?) -> String {
        switch destination {
        case nil: return "Nowhere yet"
        case .space(let id): return document.space(id)?.name ?? "A Space that no longer exists"
        case .browser(let browser): return session.connection(for: browser)?.descriptor.displayName ?? BrowserCatalog.displayName(for: browser)
        case .profile(let browser, let directory):
            let connection = session.connection(for: browser)
            let name = connection?.profiles.first { $0.directory == directory }?.name ?? directory
            return "\(connection?.descriptor.displayName ?? BrowserCatalog.displayName(for: browser)), profile \(name)"
        case .miniWindow: return "The mini window"
        }
    }
}
