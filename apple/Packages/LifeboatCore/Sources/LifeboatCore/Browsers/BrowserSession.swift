import BrowserDriverKit
import Foundation

/// Owns the connected browsers and the live tabs (F1 and the live half of F3 and F4).
///
/// The session is the only thing in this package that talks to a `BrowserDriver`. It consumes each
/// driver's `events()`, reconciles every snapshot against what it knew, and keeps for every open tab
/// which Space it belongs to, which favorite or pinned item it is the one tab of, and when it was
/// last viewed. All of that is written to device state, so it survives quitting Lifeboat.
@MainActor
public final class BrowserSession {
    public let store: DocumentStore
    public let archive: any ArchiveWriter

    /// Every open tab Lifeboat knows, by reference.
    public private(set) var tabs: [TabRef: LiveTab] = [:]
    public private(set) var windows: [WindowRef: TrackedWindow] = [:]
    /// Tabs that were open when their browser quit or was disconnected.
    public private(set) var parked: [ParkedTab] = []
    /// Goes up with every change to tabs, windows or connections.
    public private(set) var revision = 0
    /// The browser whose window is frontmost on screen, as the app layer last reported it.
    public private(set) var frontmostBrowser: BrowserID?
    private var broughtForward: [BrowserID: TabRef] = [:]
    /// The last error from writing a hand-closed tab to the archive, if any.
    public private(set) var lastArchiveError: String?
    /// Entries for tabs the user closed by hand that the archive would not take. They are kept on
    /// this Mac and offered to the archive again at every later write and at every start, so a
    /// closed tab is not lost because the archive was briefly unwritable.
    public private(set) var unarchived: [ArchiveEntry] = []
    static let unarchivedKey = "unarchivedEntries"
    static let unarchivedLimit = 2000

    private var drivers: [BrowserID: any BrowserDriver] = [:]
    private var driverOrder: [BrowserID] = []
    private var status: [BrowserID: DriverStatus] = [:]
    private var eventTasks: [BrowserID: Task<Void, Never>] = [:]
    private var lastSnapshots: [BrowserID: BrowserSnapshot] = [:]
    private var reconciledOnce: Set<BrowserID> = []
    private var claims: [Claim] = []
    private var recentlyClosed: [TabRef: Date] = [:]
    private var provisionalWindows: [WindowRef: Date] = [:]
    /// In the order they were added, so whoever listens first hears first.
    private var observers: [(token: UUID, handler: @MainActor (SessionEvent) -> Void)] = []
    private var storeToken: UUID?
    private var busy = 0
    private var listenGeneration = 0
    private var listening: [BrowserID: Int] = [:]

    /// False while an event or a refresh is still being worked through.
    public var isIdle: Bool { busy == 0 }

    private struct DriverStatus {
        var isInstalled = false
        var isRunning = false
        var access: AccessStatus = .notDetermined
        var profiles: [BrowserProfile] = []
    }

    /// A tab Lifeboat has asked a browser to open and has not yet seen in a snapshot.
    private struct Claim {
        var id = UUID()
        var browser: BrowserID
        var normalizedURL: String
        var role: WindowRole
        var spaceId: SpaceID?
        var itemId: ItemID?
        var profile: String?
        var customTitle: String?
        var lastViewed: Date?
        var createdAt: Date
    }

    /// How long Lifeboat waits for a browser to show a tab it was asked to open, or to stop showing one it was asked to close.
    static let settleTime: TimeInterval = 10
    /// A browser that is quitting can show no windows for a moment before it is gone. Tabs that
    /// vanished with its last windows this long before it quit were closed by the quit, not by hand.
    static let quitGrace: TimeInterval = 5
    static let claimLifetime: TimeInterval = 30

    public init(store: DocumentStore, archive: any ArchiveWriter, drivers: [any BrowserDriver]) {
        self.store = store
        self.archive = archive
        for driver in drivers where self.drivers[driver.id] == nil {
            self.drivers[driver.id] = driver
            driverOrder.append(driver.id)
        }
        for tab in store.device.tabs { tabs[tab.ref] = tab }
        for window in store.device.windows { windows[window.ref] = window }
        parked = store.device.parked
        unarchived = store.device.preferences[Self.unarchivedKey]?.arrayValue?
            .compactMap { $0.objectValue.flatMap(ArchiveEntry.init(json:)) } ?? []
        seenBeforeStart = store.device.preferences[Self.seenAtKey]?.stringValue.flatMap(LifeboatTime.parse)
        storeToken = store.observe { [weak self] change in
            if case .document = change { self?.documentDidChange() }
        }
    }

    // MARK: The idle clock across quits (build document X7)

    static let seenAtKey = "sessionSeenAt"
    /// The wall-clock time at which the Lifeboat that ran before this one last looked at the
    /// browsers. A tab that was showing then and is not showing now was last viewed about then,
    /// not at the moment Lifeboat started again.
    private var seenBeforeStart: Date?
    private var lastHeartbeat: Date?

    /// Notes the time on disk, at most twice a minute, so that the idle clock of the tab that is
    /// showing keeps running while Lifeboat is quit. Every other tab's clock already does: its
    /// last-viewed time is a wall-clock time kept with the tab.
    public func heartbeat(force: Bool = false) {
        let now = self.now
        if !force, let last = lastHeartbeat, now.timeIntervalSince(last) < 30 { return }
        lastHeartbeat = now
        store.updateDevice { $0.preferences[Self.seenAtKey] = .string(LifeboatTime.format(now)) }
    }

    private var now: Date { store.clock() }
    private var document: LifeboatDocument { store.document }

    // MARK: Observing

    @discardableResult
    public func observe(_ handler: @escaping @MainActor (SessionEvent) -> Void) -> UUID {
        let token = UUID()
        observers.append((token, handler))
        return token
    }

    public func removeObserver(_ token: UUID) {
        observers.removeAll { $0.token == token }
    }

    private func emit(_ event: SessionEvent) {
        for observer in observers { observer.handler(event) }
    }

    private func didChange(_ events: [SessionEvent] = []) {
        revision += 1
        persist()
        for event in events { emit(event) }
        emit(.tabsChanged)
    }

    private func persist() {
        let tabList = tabs.values.sorted { a, b in
            a.ref.browser != b.ref.browser ? a.ref.browser.rawValue < b.ref.browser.rawValue
                : a.ref.windowID != b.ref.windowID ? a.ref.windowID < b.ref.windowID : a.index < b.index
        }
        let windowList = windows.values.sorted {
            $0.ref.browser != $1.ref.browser ? $0.ref.browser.rawValue < $1.ref.browser.rawValue : $0.ref.id < $1.ref.id
        }
        store.updateDevice {
            $0.tabs = tabList
            $0.windows = windowList
            $0.parked = parked
        }
    }

    // MARK: Drivers and connections

    public var registeredBrowsers: [BrowserDescriptor] { driverOrder.compactMap { drivers[$0]?.descriptor } }

    public func driver(for browser: BrowserID) -> (any BrowserDriver)? { drivers[browser] }

    public func capabilities(of browser: BrowserID) -> BrowserCapabilities? { drivers[browser]?.capabilities }

    /// What every known browser can do, for rule validation and destination pickers.
    public var capabilitiesByBrowser: [BrowserID: BrowserCapabilities] {
        drivers.mapValues { $0.capabilities }
    }

    public var connectedBrowserIDs: [BrowserID] { document.settings.connectedBrowsers }

    public func isConnected(_ browser: BrowserID) -> Bool { connectedBrowserIDs.contains(browser) }

    /// Every browser Lifeboat has a driver for, then any browser named in settings that it has none for.
    public var connections: [BrowserConnection] {
        let connected = connectedBrowserIDs
        var counts: [BrowserID: Int] = [:]
        for tab in tabs.values { counts[tab.browser, default: 0] += 1 }
        var result: [BrowserConnection] = driverOrder.compactMap { id in
            guard let driver = drivers[id] else { return nil }
            let known = status[id] ?? DriverStatus()
            return BrowserConnection(descriptor: driver.descriptor, hasDriver: true, isInstalled: known.isInstalled,
                                     isRunning: known.isRunning, access: known.access,
                                     isConnected: connected.contains(id), profiles: known.profiles,
                                     openTabCount: counts[id] ?? 0)
        }
        for id in connected where drivers[id] == nil {
            // A browser id from a data file that nothing here can drive is shown as not installed.
            result.append(BrowserConnection(descriptor: BrowserCatalog.placeholderDescriptor(for: id), hasDriver: false,
                                            isInstalled: false, isRunning: false, access: .notInstalled,
                                            isConnected: true, profiles: [], openTabCount: 0))
        }
        return result
    }

    public func connection(for browser: BrowserID) -> BrowserConnection? { connections.first { $0.id == browser } }

    /// Reads installed, running, access and profiles from every driver, and starts listening to the
    /// connected ones. Never starts a browser and never shows a prompt.
    public func start() async {
        for id in driverOrder { await refreshStatus(id) }
        let connected = Set(connectedBrowserIDs)
        // Tabs remembered for a browser that is no longer connected or known wait until it is back.
        let strayBrowsers = Set(tabs.keys.map(\.browser)).subtracting(connected.filter { drivers[$0] != nil })
        for browser in strayBrowsers { park(browser, reason: .disconnected) }
        for id in driverOrder where connected.contains(id) {
            listen(to: id)
            await refresh(id)
        }
        ensureActiveSpace()
        if !unarchived.isEmpty { await writeToArchive([]) }
        didChange([.connectionsChanged])
    }

    /// Stops listening to every browser. State stays as it is on disk.
    public func stop() {
        heartbeat(force: true)
        for browser in Array(eventTasks.keys) { stopListening(to: browser) }
    }

    public func refreshStatus(_ browser: BrowserID) async {
        guard let driver = drivers[browser] else { return }
        var known = DriverStatus()
        known.isInstalled = await driver.isInstalled()
        known.isRunning = known.isInstalled ? await driver.isRunning() : false
        known.access = known.isInstalled ? await driver.accessStatus() : .notInstalled
        known.profiles = known.isInstalled ? await driver.profiles() : []
        status[browser] = known
    }

    /// Connects a browser: remembers the choice, asks for access if the browser is running and has
    /// not been asked, and lists its tabs. The caller has already shown `permissionExplanation`.
    /// - Parameter launchIfNeeded: true only during setup. After setup Lifeboat never starts a
    ///   browser just to connect; it waits for the user to open it and asks for access then.
    public func connect(_ browser: BrowserID, launchIfNeeded: Bool) async throws {
        guard let driver = drivers[browser] else { throw LifeboatError.browserNotAvailable(browser) }
        if !isConnected(browser) {
            try transactSettings { $0.connectedBrowsers.append(browser) }
        }
        await refreshStatus(browser)
        if status[browser]?.isInstalled == true {
            if launchIfNeeded, status[browser]?.isRunning == false {
                try? await driver.launch()
                await refreshStatus(browser)
            }
            if status[browser]?.isRunning == true, status[browser]?.access == .notDetermined {
                status[browser]?.access = await driver.requestAccess()
            }
            listen(to: browser)
            await refresh(browser)
        }
        ensureActiveSpace()
        didChange([.connectionsChanged])
    }

    /// Disconnects a browser. Lifeboat stops contacting it and its tabs leave the sidebar; everything
    /// saved for it is kept and comes back when it is connected again. The macOS permission is untouched.
    public func disconnect(_ browser: BrowserID) throws {
        stopListening(to: browser)
        loseSight(of: browser)
        if isConnected(browser) {
            try transactSettings { $0.connectedBrowsers.removeAll { $0 == browser } }
        }
        didChange([.connectionsChanged])
    }

    /// Shows macOS's consent prompt for a connected browser that has not been asked yet.
    public func requestAccess(_ browser: BrowserID) async throws {
        guard let driver = drivers[browser] else { throw LifeboatError.browserNotAvailable(browser) }
        status[browser]?.access = await driver.requestAccess()
        await refreshStatus(browser)
        if isConnected(browser) {
            listen(to: browser)
            await refresh(browser)
        }
        didChange([.connectionsChanged])
    }

    /// Brings the list of listened-to browsers in line with `settings.connectedBrowsers`, after an
    /// import replaced the settings. Starts no browser and shows no prompt.
    public func syncConnectionsWithSettings() async {
        let connected = Set(connectedBrowserIDs)
        for id in driverOrder {
            if connected.contains(id) {
                await refreshStatus(id)
                listen(to: id)
                await refresh(id)
            } else if eventTasks[id] != nil || tabs.keys.contains(where: { $0.browser == id }) {
                stopListening(to: id)
                loseSight(of: id)
            }
        }
        ensureActiveSpace()
        didChange([.connectionsChanged])
    }

    // MARK: Swapping drivers

    /// Changes the driver Lifeboat reaches a browser through, while it is running: a paired
    /// extension's live driver takes over from the polling driver, and the polling driver takes
    /// over again when the extension goes (E6 requirements 3 and 5).
    ///
    /// Nothing Lifeboat knows is lost. The two drivers may name the same windows and tabs
    /// differently, so what is known is carried over to the new names first: windows by the tabs
    /// they hold, tabs by their address. A browser Lifeboat had no driver for is added.
    public func replaceDriver(for browser: BrowserID, with driver: any BrowserDriver) async {
        busy += 1
        defer { busy -= 1 }
        stopListening(to: browser)
        if drivers[browser] == nil { driverOrder.append(browser) }
        drivers[browser] = driver
        await refreshStatus(browser)
        guard isConnected(browser) else {
            didChange([.connectionsChanged])
            return
        }
        if status[browser]?.access == .granted, let snapshot = try? await driver.snapshot(), snapshot.isRunning {
            rekey(browser, to: snapshot)
        }
        // What the old driver last said is no measure of what the new one says.
        lastSnapshots[browser] = nil
        recentlyClosed = recentlyClosed.filter { $0.key.browser != browser }
        listen(to: browser)
        await refresh(browser)
        didChange([.connectionsChanged])
    }

    /// Gives the windows and tabs of one browser the references a new driver uses for them.
    private func rekey(_ browser: BrowserID, to snapshot: BrowserSnapshot) {
        let oldTabs = tabs.values.filter { $0.browser == browser }.sorted(by: Self.inWindowOrder)
        let oldWindows = windows.values.filter { $0.ref.browser == browser }
        guard !oldTabs.isEmpty || !oldWindows.isEmpty else { return }
        var oldByWindow: [WindowRef: [LiveTab]] = [:]
        for tab in oldTabs { oldByWindow[tab.window, default: []].append(tab) }

        // Windows: the same reference first, then the window that shares the most addresses.
        var windowMap: [WindowRef: WindowRef] = [:]
        var taken: Set<WindowRef> = []
        var unmatched = Set(oldWindows.map(\.ref)).union(oldByWindow.keys)
        for window in snapshot.windows where unmatched.contains(window.ref) {
            let known = Set((oldByWindow[window.ref] ?? []).map { AddressNormalizer.normalize($0.url) })
            let shares = window.tabs.contains { known.contains(AddressNormalizer.normalize($0.url)) }
            if shares || (known.isEmpty && window.tabs.isEmpty) {
                windowMap[window.ref] = window.ref
                taken.insert(window.ref)
                unmatched.remove(window.ref)
            }
        }
        for window in snapshot.windows where !taken.contains(window.ref) {
            let addresses = window.tabs.map { AddressNormalizer.normalize($0.url) }
            var best: (ref: WindowRef, overlap: Int)?
            for candidate in unmatched.sorted(by: { $0.id < $1.id }) {
                var pool = (oldByWindow[candidate] ?? []).map { AddressNormalizer.normalize($0.url) }
                var overlap = 0
                for address in addresses {
                    if let index = pool.firstIndex(of: address) {
                        pool.remove(at: index)
                        overlap += 1
                    }
                }
                if overlap > 0, overlap > (best?.overlap ?? 0) { best = (candidate, overlap) }
            }
            if let best {
                windowMap[best.ref] = window.ref
                taken.insert(window.ref)
                unmatched.remove(best.ref)
            }
        }

        // Tabs: inside a matched window by reference and address, then by address in order.
        // What is left is matched by address anywhere, in case a tab changed window meanwhile.
        var tabMap: [TabRef: TabRef] = [:]
        var free: [TabSnapshot] = []
        var leftover: [LiveTab] = []
        for (old, new) in windowMap {
            var candidates = snapshot.window(new)?.tabs ?? []
            for tab in oldByWindow[old] ?? [] {
                let index = candidates.firstIndex { $0.ref.id == tab.ref.id && sameAddress(tab.url, $0.url) }
                    ?? candidates.firstIndex { sameAddress(tab.url, $0.url) }
                if let index {
                    tabMap[tab.ref] = candidates.remove(at: index).ref
                } else {
                    leftover.append(tab)
                }
            }
            free.append(contentsOf: candidates)
        }
        for window in snapshot.windows where !taken.contains(window.ref) { free.append(contentsOf: window.tabs) }
        for ref in unmatched { leftover.append(contentsOf: oldByWindow[ref] ?? []) }
        for tab in leftover {
            if let index = free.firstIndex(where: { sameAddress(tab.url, $0.url) }) {
                tabMap[tab.ref] = free.remove(at: index).ref
            }
        }

        // Whoever keeps something by reference carries it over before the new references show.
        let renamedTabs = tabMap.filter { $0.key != $0.value }
        let renamedWindows = windowMap.filter { $0.key != $0.value }
        if !renamedTabs.isEmpty || !renamedWindows.isEmpty { emit(.referencesChanged(tabs: renamedTabs, windows: renamedWindows)) }

        // Rebuild, so that a new reference that happens to equal an unrelated old one cannot clash.
        for tab in oldTabs { tabs[tab.ref] = nil }
        for window in oldWindows { windows[window.ref] = nil }
        for window in oldWindows {
            guard let new = windowMap[window.ref] else { continue }
            var moved = window
            moved.ref = new
            windows[new] = moved
        }
        var stale: [LiveTab] = []
        for tab in oldTabs {
            if let new = tabMap[tab.ref] {
                var moved = tab
                moved.ref = new
                tabs[new] = moved
            } else {
                stale.append(tab)
            }
        }
        // A tab the new driver does not show keeps a reference nothing else uses, so the next
        // snapshot treats it as any tab that went away: it is written to the archive.
        for var tab in stale {
            if tabs[tab.ref] != nil { tab.ref = TabRef(browser: browser, windowID: tab.ref.windowID, id: "gone-\(LifeboatID.make())") }
            tabs[tab.ref] = tab
        }
        provisionalWindows = provisionalWindows.filter { $0.key.browser != browser }
    }

    private func transactSettings(_ body: (inout Settings) -> Void) throws {
        do {
            try store.transact("Change connected browsers", options: .notUndoable) { body(&$0.settings) }
        } catch let error as StoreError {
            throw LifeboatError.storage(error)
        }
    }

    /// Starts listening to a browser's events, unless that is already happening.
    private func listen(to browser: BrowserID) {
        guard eventTasks[browser] == nil, let driver = drivers[browser] else { return }
        listenGeneration += 1
        let generation = listenGeneration
        listening[browser] = generation
        let stream = driver.events()
        eventTasks[browser] = Task { @MainActor [weak self] in
            for await event in stream {
                // A newer listener has taken over: whatever is left in this stream is out of date.
                guard let self, !Task.isCancelled, self.listening[browser] == generation else { return }
                await self.handle(event)
            }
        }
    }

    private func stopListening(to browser: BrowserID) {
        eventTasks[browser]?.cancel()
        eventTasks[browser] = nil
        listening[browser] = nil
    }

    /// Starts a fresh stream of events. Used just before asking a browser for its state directly:
    /// that answer is newer than anything still waiting in the old stream, so the old stream is
    /// dropped rather than allowed to take Lifeboat back to an earlier state. The old listener is
    /// not cancelled, because it may be the very task that is asking.
    private func listenAfresh(to browser: BrowserID) {
        guard eventTasks[browser] != nil else { return }
        eventTasks[browser] = nil
        listen(to: browser)
    }

    /// Lifeboat can no longer see a browser's tabs. They wait until it can.
    private func loseSight(of browser: BrowserID) {
        park(browser, reason: .disconnected)
        lastSnapshots[browser] = nil
        reconciledOnce.remove(browser)
    }

    // MARK: Events and snapshots

    /// Handles one driver event. Public so a paired extension's channel can feed the same path.
    public func handle(_ event: BrowserEvent) async {
        busy += 1
        defer { busy -= 1 }
        switch event {
        case .snapshot(let snapshot):
            guard isConnected(snapshot.browser), status[snapshot.browser]?.access == .granted else { return }
            status[snapshot.browser]?.isRunning = snapshot.isRunning
            await apply(snapshot)
        case .launched(let browser):
            await refreshStatus(browser)
            guard isConnected(browser), let driver = drivers[browser] else { return }
            if status[browser]?.access == .notDetermined {
                // Chosen while it was not running: this is the moment access can be asked for.
                status[browser]?.access = await driver.requestAccess()
            }
            emit(.browserLaunched(browser))
            await refresh(browser)
            didChange([.connectionsChanged])
        case .quit(let browser):
            status[browser]?.isRunning = false
            guard isConnected(browser) else { return }
            emit(.browserQuit(browser))
            await apply(.notRunning(browser))
            didChange([.connectionsChanged])
        case .accessChanged(let browser, _):
            await refreshStatus(browser)
            guard isConnected(browser) else { return }
            if status[browser]?.access == .granted {
                await refresh(browser)
            } else {
                loseSight(of: browser)
            }
            didChange([.connectionsChanged])
        }
    }

    /// Asks one connected browser for its windows and tabs now. Never starts it and never shows a prompt.
    public func refresh(_ browser: BrowserID) async {
        guard isConnected(browser), drivers[browser] != nil else { return }
        listenAfresh(to: browser)
        await lookAgain(browser)
    }

    /// Asks one connected browser for its windows and tabs now, without restarting its event
    /// stream. For a key press that must act on what the browser shows this moment (the copy keys),
    /// not on what a polling driver saw up to a second ago. A browser that cannot answer leaves the
    /// last snapshot standing. Never starts it and never shows a prompt.
    public func lookAgain(_ browser: BrowserID) async {
        guard isConnected(browser), let driver = drivers[browser] else { return }
        busy += 1
        defer { busy -= 1 }
        do {
            let snapshot = try await driver.snapshot()
            status[browser]?.isRunning = snapshot.isRunning
            if snapshot.isRunning {
                // A browser that answered has given access.
                status[browser]?.access = .granted
            } else if status[browser]?.access != .granted {
                // Nothing to learn about access from a browser that is not running, and nothing of its to show.
                return
            }
            await apply(snapshot)
        } catch let error as DriverError {
            switch error {
            case .accessDenied:
                status[browser]?.access = .denied
                loseSight(of: browser)
            case .accessNotDetermined:
                let running = status[browser]?.isRunning ?? false
                status[browser]?.access = running ? .notDetermined : .browserNotRunning
                loseSight(of: browser)
            case .notInstalled:
                status[browser]?.isInstalled = false
                status[browser]?.isRunning = false
                status[browser]?.access = .notInstalled
                loseSight(of: browser)
            case .notRunning:
                status[browser]?.isRunning = false
            default:
                break
            }
        } catch {}
    }

    public func refreshAll() async {
        for id in driverOrder where isConnected(id) { await refresh(id) }
    }

    private func apply(_ snapshot: BrowserSnapshot) async {
        let browser = snapshot.browser
        // The browser has been looked at again: what it shows is the truth from here on.
        broughtForward[browser] = nil
        let hasUnsettled = tabs.values.contains { $0.browser == browser && !$0.isConfirmed }
            || recentlyClosed.keys.contains { $0.browser == browser }
        if lastSnapshots[browser] == snapshot, reconciledOnce.contains(browser), !hasUnsettled { return }
        let outcome = reconcile(snapshot)
        if !outcome.entries.isEmpty {
            await writeToArchive(outcome.entries)
        } else if !unarchived.isEmpty {
            await writeToArchive([])
        }
        if !outcome.withdrawn.isEmpty {
            let withdrawn = Set(outcome.withdrawn)
            setUnarchived(unarchived.filter { !withdrawn.contains($0.id) })
            try? await archive.remove(ids: outcome.withdrawn)
        }
        didChange(outcome.events)
    }

    /// Writes entries for hand-closed tabs, together with any an earlier write could not deliver.
    private func writeToArchive(_ entries: [ArchiveEntry]) async {
        let batch = unarchived + entries
        guard !batch.isEmpty else { return }
        do {
            try await archive.add(batch)
            lastArchiveError = nil
            setUnarchived([])
        } catch {
            lastArchiveError = String(describing: error)
            setUnarchived(Array(batch.suffix(Self.unarchivedLimit)))
        }
    }

    private func setUnarchived(_ entries: [ArchiveEntry]) {
        guard entries != unarchived else { return }
        unarchived = entries
        store.updateDevice {
            $0.preferences[Self.unarchivedKey] = entries.isEmpty ? nil : .array(entries.map { .object($0.json) })
        }
    }

    /// Offers the archive the entries it would not take before. Returns true when none are left.
    @discardableResult
    public func retryArchive() async -> Bool {
        guard !unarchived.isEmpty else { return true }
        await writeToArchive([])
        didChange()
        return unarchived.isEmpty
    }

    private struct ReconcileOutcome {
        var entries: [ArchiveEntry] = []
        /// Entries written a moment ago that turned out to be wrong, to take back out of the archive.
        var withdrawn: [String] = []
        var events: [SessionEvent] = []
    }

    /// The tabs that went when a browser's last windows went, in case the browser turns out to be quitting.
    private struct LastWindowsClosed {
        var at: Date
        var tabs: [LiveTab]
        var entryIDs: [String]
    }
    private var lastWindowsClosed: [BrowserID: LastWindowsClosed] = [:]

    /// Brings the live tabs in line with one browser's snapshot. Synchronous, so the state is never
    /// seen half updated.
    private func reconcile(_ snapshot: BrowserSnapshot) -> ReconcileOutcome {
        let browser = snapshot.browser
        let now = self.now
        var outcome = ReconcileOutcome()
        claims.removeAll { now.timeIntervalSince($0.createdAt) > Self.claimLifetime }
        recentlyClosed = recentlyClosed.filter { now.timeIntervalSince($0.value) <= Self.settleTime }
        provisionalWindows = provisionalWindows.filter { now.timeIntervalSince($0.value) <= Self.settleTime }

        guard snapshot.isRunning else {
            // The browser quit. Its Space tabs wait for the user to enter the Space again; a mini
            // window's page goes to the archive, because nothing will reopen it.
            for tab in tabs.values where tab.browser == browser && tab.isInMiniWindow && AddressNormalizer.isWebAddress(tab.url) {
                outcome.entries.append(entry(for: tab, reason: .miniWindow, at: now))
            }
            if let last = lastWindowsClosed.removeValue(forKey: browser), now.timeIntervalSince(last.at) <= Self.quitGrace {
                // Its last windows went a moment before it did: that was the quit, so those tabs
                // wait with the others instead of sitting in the archive as closed by hand.
                outcome.withdrawn = last.entryIDs
                for tab in last.tabs {
                    parked.append(ParkedTab(id: LifeboatID.make(), browser: browser, spaceId: tab.spaceId, itemId: tab.itemId,
                                            title: tab.title, url: tab.url, customTitle: tab.customTitle,
                                            lastViewed: tab.isActive ? last.at : tab.lastViewed, lastRef: nil, reason: .browserQuit))
                }
            }
            park(browser, reason: .browserQuit)
            lastSnapshots[browser] = snapshot
            reconciledOnce.insert(browser)
            return outcome
        }

        let isFirst = !reconciledOnce.contains(browser)
        reconciledOnce.insert(browser)
        let previous = lastSnapshots[browser]
        carryOverRenamed(in: snapshot)

        // Windows: adopt the new ones, forget the ones that are gone.
        var presentWindows: Set<WindowRef> = []
        for window in snapshot.windows {
            presentWindows.insert(window.ref)
            if windows[window.ref] == nil {
                windows[window.ref] = classify(window)
            } else {
                provisionalWindows[window.ref] = nil
            }
            if window.isFrontmost, previous?.window(window.ref)?.isFrontmost != true {
                windows[window.ref]?.lastFrontAt = now
            }
        }
        for ref in windows.keys where ref.browser == browser && !presentWindows.contains(ref) && provisionalWindows[ref] == nil {
            windows[ref] = nil
        }

        // Tabs.
        var present: Set<TabRef> = []
        var unknown: [(tab: TabSnapshot, window: WindowSnapshot)] = []
        for window in snapshot.windows {
            for tab in window.tabs {
                if recentlyClosed[tab.ref] != nil { continue }
                present.insert(tab.ref)
                if var live = tabs[tab.ref] {
                    // The first look after a start: a tab that stopped showing while Lifeboat was
                    // away was last viewed when Lifeboat last saw it, not now.
                    update(&live, from: tab, now: isFirst ? min(now, seenBeforeStart ?? now) : now)
                    tabs[tab.ref] = live
                } else {
                    unknown.append((tab, window))
                }
            }
        }
        var gone = tabs.keys.filter { $0.browser == browser && !present.contains($0) }

        for (tab, window) in unknown {
            let record = windows[window.ref]
            let windowSpace: SpaceID? = { if case .space(let id) = record?.role { return id } else { return nil } }()
            let inMini = record?.role == .miniWindow
            if record?.role == .other { continue }

            var live: LiveTab
            if let index = gone.firstIndex(where: { $0.id == tab.ref.id }), var moved = tabs.removeValue(forKey: gone[index]) {
                // The same tab in another window: the user dragged it there.
                gone.remove(at: index)
                moved.ref = tab.ref
                if let windowSpace { moved.spaceId = windowSpace }
                moved.isInMiniWindow = inMini
                live = moved
            } else if let claim = takeClaim(browser: browser, url: tab.url) {
                live = LiveTab(ref: tab.ref, spaceId: claim.spaceId, itemId: claim.itemId, title: tab.title, url: tab.url,
                               customTitle: claim.customTitle, lastViewed: claim.lastViewed ?? now, firstSeen: now,
                               isInMiniWindow: claim.role == .miniWindow)
            } else if let parkedTab = takeParked(browser: browser, tab: tab, preferring: windowSpace) {
                live = LiveTab(ref: tab.ref, spaceId: parkedTab.spaceId ?? windowSpace, itemId: parkedTab.itemId,
                               title: tab.title, url: tab.url, customTitle: parkedTab.customTitle,
                               lastViewed: parkedTab.lastViewed, firstSeen: now, isInMiniWindow: inMini)
            } else if isFirst, let index = gone.firstIndex(where: { sameAddress(tabs[$0]?.url, tab.url) }),
                      var restored = tabs.removeValue(forKey: gone[index]) {
                // The browser restarted while Lifeboat was not running and brought the tab back itself.
                gone.remove(at: index)
                restored.ref = tab.ref
                live = restored
            } else {
                live = LiveTab(ref: tab.ref, spaceId: inMini ? nil : windowSpace, title: tab.title, url: tab.url,
                               lastViewed: now, firstSeen: now, isInMiniWindow: inMini)
                if !inMini, let hint = (drivers[browser] as? any TabHintingDriver)?.hint(for: tab.ref) {
                    // A paired extension knows which Space and item a tab it opened belongs to.
                    if let space = hint.spaceId, document.space(space)?.homeBrowser == browser { live.spaceId = space }
                    if let item = hint.itemId, document.item(item) != nil, !tabs.values.contains(where: { $0.itemId == item }) {
                        live.itemId = item
                    }
                    if let viewed = hint.lastViewed, viewed < now { live.lastViewed = viewed }
                }
                outcome.events.append(.tabOpened(live))
            }
            live.isConfirmed = true
            if let itemID = live.itemId {
                // An item never has two tabs: the newest link wins.
                if document.item(itemID) == nil {
                    live.itemId = nil
                } else {
                    for (ref, other) in tabs where other.itemId == itemID && ref != live.ref { tabs[ref]?.itemId = nil }
                }
            }
            update(&live, from: tab, now: now, isNew: true)
            tabs[live.ref] = live
        }

        var closedByHand: [LiveTab] = []
        var closedEntryIDs: [String] = []
        for ref in gone {
            guard let live = tabs[ref] else { continue }
            if !live.isConfirmed {
                // Lifeboat opened it a moment ago and the browser has not shown it yet.
                if now.timeIntervalSince(live.firstSeen) <= Self.settleTime { continue }
                tabs[ref] = nil
                continue
            }
            tabs[ref] = nil
            if recentlyClosed[ref] != nil { continue }
            outcome.events.append(.tabClosedByUser(live))
            let isItemTab = live.itemId.map { document.item($0) != nil } ?? false
            if !live.isInMiniWindow, isItemTab || AddressNormalizer.isWebAddress(live.url) { closedByHand.append(live) }
            // Closing a pinned item's tab keeps the item, shown as closed. Anything else the user
            // closes by hand goes to the archive, and so does an item's tab that had moved away
            // from the item's address: that address is reachable nowhere else.
            if isItemTab, restsOnItem(live) { continue }
            if AddressNormalizer.isWebAddress(live.url) {
                let entry = entry(for: live, reason: .manual, at: now)
                outcome.entries.append(entry)
                if !live.isInMiniWindow { closedEntryIDs.append(entry.id) }
            }
        }
        if snapshot.windows.isEmpty, !closedByHand.isEmpty {
            let ordered = closedByHand.sorted { $0.ref.windowID != $1.ref.windowID ? $0.ref.windowID < $1.ref.windowID : $0.index < $1.index }
            lastWindowsClosed[browser] = LastWindowsClosed(at: now, tabs: ordered, entryIDs: closedEntryIDs)
        } else if !snapshot.windows.isEmpty {
            lastWindowsClosed[browser] = nil
        }

        adoptUnassigned()
        followFrontmost(snapshot, previous: previous, isFirst: isFirst)
        refreshItemTitles(browser: browser)
        lastSnapshots[browser] = snapshot
        return outcome
    }

    /// Gives windows and tabs the driver now names differently their new references, so that the
    /// rest of the reconciliation finds them as the windows and tabs it already knows.
    private func carryOverRenamed(in snapshot: BrowserSnapshot) {
        guard let renaming = drivers[snapshot.browser] as? any TabRenamingDriver else { return }
        let presentWindows = Set(snapshot.windows.map(\.ref))
        let presentTabs = Set(snapshot.allTabs.map(\.ref))
        var renamedTabs: [TabRef: TabRef] = [:]
        var renamedWindows: [WindowRef: WindowRef] = [:]
        for window in snapshot.windows {
            if windows[window.ref] == nil, let former = renaming.formerRef(of: window.ref), former != window.ref,
               !presentWindows.contains(former), var record = windows.removeValue(forKey: former) {
                record.ref = window.ref
                windows[window.ref] = record
                if let since = provisionalWindows.removeValue(forKey: former) { provisionalWindows[window.ref] = since }
                renamedWindows[former] = window.ref
            }
            for tab in window.tabs where tabs[tab.ref] == nil {
                guard let former = renaming.formerRef(of: tab.ref), former != tab.ref, !presentTabs.contains(former),
                      var live = tabs.removeValue(forKey: former) else { continue }
                live.ref = tab.ref
                tabs[tab.ref] = live
                if let closedAt = recentlyClosed.removeValue(forKey: former) { recentlyClosed[tab.ref] = closedAt }
                renamedTabs[former] = tab.ref
            }
        }
        if !renamedTabs.isEmpty || !renamedWindows.isEmpty { emit(.referencesChanged(tabs: renamedTabs, windows: renamedWindows)) }
    }

    private func update(_ live: inout LiveTab, from tab: TabSnapshot, now: Date, isNew: Bool = false) {
        if !isNew, live.isActive != tab.isActive { live.lastViewed = now }
        live.title = tab.title
        live.url = tab.url
        live.index = tab.index
        live.isActive = tab.isActive
        live.isLoading = tab.isLoading
        live.isConfirmed = true
    }

    private func sameAddress(_ a: String?, _ b: String) -> Bool {
        guard let a else { return false }
        return AddressNormalizer.normalize(a) == AddressNormalizer.normalize(b)
    }

    /// Decides what a window Lifeboat has not seen before is.
    private func classify(_ window: WindowSnapshot) -> TrackedWindow {
        let browser = window.ref.browser
        // A window Lifeboat asked for: one of its tabs is a claimed address.
        for tab in window.tabs {
            let address = AddressNormalizer.normalize(tab.url)
            if let claim = claims.first(where: { $0.browser == browser && $0.normalizedURL == address }) {
                return TrackedWindow(ref: window.ref, role: claim.role, profile: claim.profile, openedByLifeboat: true)
            }
        }
        if window.kind == .app { return TrackedWindow(ref: window.ref, role: .other) }
        // A window the browser restored: most of its tabs are ones a Space was waiting for.
        var votes: [SpaceID: Int] = [:]
        for tab in window.tabs {
            let address = AddressNormalizer.normalize(tab.url)
            if let match = parked.first(where: {
                $0.browser == browser && ($0.lastRef == tab.ref || AddressNormalizer.normalize($0.url) == address)
            }), let space = match.spaceId, document.space(space) != nil {
                votes[space, default: 0] += 1
            }
        }
        if let winner = votes.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }) {
            return TrackedWindow(ref: window.ref, role: .space(winner.key))
        }
        // Any other window is adopted into the active Space of that browser.
        if let space = activeSpace(for: browser) { return TrackedWindow(ref: window.ref, role: .space(space.id)) }
        return TrackedWindow(ref: window.ref, role: .unassigned)
    }

    private func takeClaim(browser: BrowserID, url: String) -> Claim? {
        let address = AddressNormalizer.normalize(url)
        guard let index = claims.firstIndex(where: { $0.browser == browser && $0.normalizedURL == address }) else { return nil }
        return claims.remove(at: index)
    }

    private func takeParked(browser: BrowserID, tab: TabSnapshot, preferring space: SpaceID?) -> ParkedTab? {
        let address = AddressNormalizer.normalize(tab.url)
        let candidates = parked.indices.filter { parked[$0].browser == browser }
        let index = candidates.first { parked[$0].lastRef == tab.ref && AddressNormalizer.normalize(parked[$0].url) == address }
            ?? candidates.first { parked[$0].spaceId == space && AddressNormalizer.normalize(parked[$0].url) == address }
            ?? candidates.first { AddressNormalizer.normalize(parked[$0].url) == address }
        return index.map { parked.remove(at: $0) }
    }

    /// Moves a browser's live tabs to the parked list and forgets its windows.
    private func park(_ browser: BrowserID, reason: ParkedTab.Reason) {
        let now = self.now
        let leaving = tabs.values.filter { $0.browser == browser }
            .sorted { $0.ref.windowID != $1.ref.windowID ? $0.ref.windowID < $1.ref.windowID : $0.index < $1.index }
        for tab in leaving {
            tabs[tab.ref] = nil
            guard !tab.isInMiniWindow, tab.isConfirmed, tab.itemId != nil || AddressNormalizer.isWebAddress(tab.url) else { continue }
            parked.append(ParkedTab(id: LifeboatID.make(), browser: browser, spaceId: tab.spaceId, itemId: tab.itemId,
                                    title: tab.title, url: tab.url, customTitle: tab.customTitle,
                                    lastViewed: tab.isActive ? now : tab.lastViewed,
                                    lastRef: reason == .disconnected ? tab.ref : nil, reason: reason))
        }
        if reason == .browserQuit {
            // Tabs parked by an earlier disconnect are gone with the browser too.
            for index in parked.indices where parked[index].browser == browser { parked[index].lastRef = nil }
        }
        for ref in windows.keys where ref.browser == browser { windows[ref] = nil }
        claims.removeAll { $0.browser == browser }
    }

    /// True when a tab is the tab of a favorite or pinned item that still exists and still shows
    /// that item's saved address (for a split pair, either of its two). Such a tab can be closed
    /// without an archive entry: the item brings the page back. A linked tab that has moved away
    /// from the saved address is not resting on its item, and closing it needs an entry like any
    /// other tab. The same comparison as the sidebar's "moved away from its pinned address" badge.
    public func restsOnItem(_ tab: LiveTab) -> Bool {
        guard let id = tab.itemId, let item = document.item(id) else { return false }
        let here = AddressNormalizer.normalize(tab.url)
        if let url = item.url, AddressNormalizer.normalize(url) == here { return true }
        if item.kind == .splitPair, let second = item.secondUrl, AddressNormalizer.normalize(second) == here { return true }
        return false
    }

    private func entry(for tab: LiveTab, reason: ArchiveReason, at date: Date) -> ArchiveEntry {
        ArchiveEntry(title: tab.displayTitle, url: tab.url, spaceId: tab.spaceId,
                     spaceName: document.space(tab.spaceId)?.name, browser: tab.browser, closedAt: date, reason: reason)
    }

    /// Windows and tabs seen before any Space could take them join one as soon as there is one.
    private func adoptUnassigned() {
        for (ref, window) in windows where window.role == .unassigned {
            if let space = activeSpace(for: ref.browser) { windows[ref]?.role = .space(space.id) }
        }
        for (ref, tab) in tabs where tab.spaceId == nil && !tab.isInMiniWindow {
            if case .space(let id) = windows[ref.window]?.role {
                tabs[ref]?.spaceId = id
            } else if let space = activeSpace(for: ref.browser) {
                tabs[ref]?.spaceId = space.id
            }
        }
    }

    /// When the user brings another window or tab forward in the browser they are using, the active
    /// Space follows it.
    private func followFrontmost(_ snapshot: BrowserSnapshot, previous: BrowserSnapshot?, isFirst: Bool) {
        guard !isFirst, let previous, document.settings.isEnabled(.spaces) else { return }
        guard (frontmostBrowser ?? activeSpace?.homeBrowser) == snapshot.browser else { return }
        guard let front = snapshot.windows.first(where: \.isFrontmost), let activeTab = front.activeTab else { return }
        let before = previous.windows.first(where: \.isFrontmost)
        guard before?.ref != front.ref || before?.activeTab?.ref != activeTab.ref else { return }
        guard let space = tabs[activeTab.ref]?.spaceId, space != activeSpaceID, document.space(space) != nil else { return }
        setActiveSpace(space)
    }

    /// A pinned item's title is the page title last seen at its pinned address. A custom name is never touched.
    private func refreshItemTitles(browser: BrowserID) {
        var updates: [ItemID: String] = [:]
        for tab in tabs.values where tab.browser == browser && !tab.isLoading && !tab.title.isEmpty {
            guard let itemID = tab.itemId, let item = document.item(itemID), item.title != tab.title,
                  let url = item.url, sameAddress(url, tab.url) else { continue }
            updates[itemID] = tab.title
        }
        guard !updates.isEmpty else { return }
        _ = try? store.transact("Update titles", options: .observed) { draft in
            for index in draft.items.indices {
                if let title = updates[draft.items[index].id] { draft.items[index].title = title }
            }
        }
    }

    /// After the document changed: nothing may point at a Space or item that is gone.
    private func documentDidChange() {
        var changed = false
        for (ref, window) in windows {
            if case .space(let id) = window.role, document.space(id) == nil {
                windows[ref]?.role = .unassigned
                changed = true
            }
        }
        for (ref, tab) in tabs {
            if let space = tab.spaceId, document.space(space) == nil {
                tabs[ref]?.spaceId = nil
                changed = true
            }
            if let item = tab.itemId, document.item(item) == nil {
                tabs[ref]?.itemId = nil
                changed = true
            }
        }
        for index in parked.indices {
            if let space = parked[index].spaceId, document.space(space) == nil {
                parked[index].spaceId = nil
                changed = true
            }
            if let item = parked[index].itemId, document.item(item) == nil {
                parked[index].itemId = nil
                changed = true
            }
        }
        // A closed pin's parked link has nothing left to bring back once its item is gone.
        let before = parked.count
        parked.removeAll { $0.itemId == nil && !AddressNormalizer.isWebAddress($0.url) }
        changed = changed || parked.count != before
        let activeBefore = store.device.activeSpaceId
        ensureActiveSpace()
        adoptUnassigned()
        for index in parked.indices where parked[index].spaceId == nil {
            parked[index].spaceId = activeSpace(for: parked[index].browser)?.id
        }
        if changed || activeBefore != store.device.activeSpaceId { didChange() }
    }

    // MARK: Spaces

    public var activeSpaceID: SpaceID? {
        guard let id = store.device.activeSpaceId, document.space(id) != nil else { return nil }
        return id
    }

    public var activeSpace: Space? { document.space(activeSpaceID) }

    /// Makes sure a Space is active whenever one exists.
    public func ensureActiveSpace() {
        if activeSpaceID == nil, let first = document.sortedSpaces.first { setActiveSpace(first.id) }
        if document.spaces.isEmpty, store.device.activeSpaceId != nil {
            store.updateDevice { $0.activeSpaceId = nil }
        }
    }

    /// Records which Space is active. Does not touch any browser; see `enterSpace`.
    public func setActiveSpace(_ id: SpaceID) {
        guard let space = document.space(id), store.device.activeSpaceId != id else { return }
        store.updateDevice {
            $0.activeSpaceId = id
            $0.lastActiveSpaceByBrowser[space.homeBrowser.rawValue] = id
        }
        adoptUnassigned()
        emit(.activeSpaceChanged(id))
    }

    /// The Space a window Lifeboat did not open is adopted into: the active Space if this is its
    /// home browser, else the Space last active with this home browser, else the first Space with
    /// this home browser, else the active Space.
    public func activeSpace(for browser: BrowserID, profile: String? = nil) -> Space? {
        func fits(_ space: Space) -> Bool { space.homeBrowser == browser && (profile == nil || space.profile == profile) }
        if let active = activeSpace, fits(active) { return active }
        if let last = document.space(store.device.lastActiveSpaceByBrowser[browser.rawValue]), fits(last) { return last }
        if let first = document.sortedSpaces.first(where: fits) { return first }
        return profile == nil ? activeSpace : nil
    }

    /// The app layer reports which browser's window is frontmost on screen, or nil when none is.
    /// The active Space follows the front window of that browser.
    public func noteFrontmostBrowser(_ browser: BrowserID?) {
        let isNews = frontmostBrowser != browser
        frontmostBrowser = browser
        guard let browser, document.settings.isEnabled(.spaces), let snapshot = lastSnapshots[browser],
              let activeTab = snapshot.windows.first(where: \.isFrontmost)?.activeTab,
              let space = tabs[activeTab.ref]?.spaceId, space != activeSpaceID, document.space(space) != nil else {
            // Which tab is the current one depends on the frontmost browser even when the Space stays.
            if isNews { didChange() }
            return
        }
        setActiveSpace(space)
        didChange()
    }

    /// The window new tabs of a Space open in: one Lifeboat knows belongs to the Space, in the
    /// Space's home browser and, where the Space names a profile, known to be in that profile.
    public func window(for space: Space) -> WindowRef? {
        let wantsProfile = (capabilities(of: space.homeBrowser)?.profiles ?? false) ? space.profile : nil
        let live = Set(lastSnapshots[space.homeBrowser]?.windows.filter { $0.kind == .normal }.map(\.ref) ?? [])
        let candidates = windows.values.filter { window in
            window.ref.browser == space.homeBrowser && window.role == .space(space.id)
                && (live.contains(window.ref) || provisionalWindows[window.ref] != nil)
                && (wantsProfile == nil || window.profile == wantsProfile)
        }
        return candidates.max { isBehind($0.ref, $1.ref) }?.ref
    }

    /// Whether window `a` was in front less recently than window `b`. Two windows that came to the
    /// front within the same instant are told apart by which one their browser shows in front now.
    private func isBehind(_ a: WindowRef, _ b: WindowRef) -> Bool {
        let left = windows[a]?.lastFrontAt ?? .distantPast
        let right = windows[b]?.lastFrontAt ?? .distantPast
        if left != right { return left < right }
        let leftIsFront = lastSnapshots[a.browser]?.window(a)?.isFrontmost ?? false
        let rightIsFront = lastSnapshots[b.browser]?.window(b)?.isFrontmost ?? false
        if leftIsFront != rightIsFront { return rightIsFront }
        return a.id > b.id
    }

    /// Any window that holds tabs of the Space, for bringing the Space forward.
    private func anyWindow(holding space: Space) -> WindowRef? {
        if let own = window(for: space) { return own }
        var counts: [WindowRef: Int] = [:]
        for tab in tabs.values where tab.spaceId == space.id && !tab.isInMiniWindow { counts[tab.window, default: 0] += 1 }
        return counts.max { $0.value != $1.value ? $0.value < $1.value : $0.key.id > $1.key.id }?.key
    }

    /// The window that shows a Space, as the browser last reported it: the one a docked sidebar follows.
    public func windowSnapshot(showing space: SpaceID) -> WindowSnapshot? {
        guard let space = document.space(space), let ref = anyWindow(holding: space) else { return nil }
        return lastSnapshots[ref.browser]?.window(ref)
    }

    /// Enters a Space: it becomes active, the tabs that were waiting for it are reopened, and its
    /// browser window comes to the front. Tabs of a Space are reopened only here (F3 requirement 7).
    public func enterSpace(_ id: SpaceID) async throws {
        guard let space = document.space(id) else { throw LifeboatError.spaceNotFound }
        setActiveSpace(id)
        didChange()
        var firstError: (any Error)?
        do {
            try await reopenParkedTabs(in: id)
        } catch {
            firstError = error
        }
        if let window = anyWindow(holding: space), let driver = drivers[window.browser], isConnected(window.browser) {
            do {
                try await driver.focus(window: window)
                windows[window]?.lastFrontAt = now
            } catch let error as DriverError {
                if error == .windowNotFound { windows[window] = nil }
                firstError = firstError ?? LifeboatError.browser(window.browser, error)
            }
        }
        didChange()
        if let firstError { throw firstError }
    }

    // MARK: Queries

    public var allTabs: [LiveTab] { Array(tabs.values) }

    public func tab(_ ref: TabRef) -> LiveTab? { tabs[ref] }

    /// The one tab of a favorite or pinned item, if it is open.
    public func tab(linkedTo item: ItemID) -> LiveTab? { tabs.values.first { $0.itemId == item } }

    /// Every tab of a Space, pinned or not, in window and tab order.
    public func tabs(in space: SpaceID) -> [LiveTab] {
        tabs.values.filter { $0.spaceId == space && !$0.isInMiniWindow }.sorted(by: Self.inWindowOrder)
    }

    /// The Space's tabs that are not the tab of any item: the Open zone.
    public func openTabs(in space: SpaceID) -> [LiveTab] {
        tabs(in: space).filter { $0.itemId == nil }
    }

    public func parkedTabs(in space: SpaceID) -> [ParkedTab] {
        parked.filter { $0.spaceId == space && $0.reason == .browserQuit && $0.itemId == nil }
    }

    nonisolated static func inWindowOrder(_ a: LiveTab, _ b: LiveTab) -> Bool {
        if a.ref.browser != b.ref.browser { return a.ref.browser.rawValue < b.ref.browser.rawValue }
        if a.ref.windowID != b.ref.windowID { return a.ref.windowID.localizedStandardCompare(b.ref.windowID) == .orderedAscending }
        return a.index != b.index ? a.index < b.index : a.ref.id < b.ref.id
    }

    /// The tab the user is looking at in a Space: the showing tab of the Space's window that was frontmost last.
    public func activeTab(in space: SpaceID) -> LiveTab? {
        let candidates = tabs.values.filter { $0.spaceId == space && $0.isActive && !$0.isInMiniWindow }
        return candidates.max { isBehind($0.window, $1.window) }
    }

    /// When a tab was last viewed. A tab that is showing in its window is being viewed now.
    public func lastViewed(of tab: LiveTab) -> Date { tab.isActive ? now : tab.lastViewed }

    public func lastSnapshot(of browser: BrowserID) -> BrowserSnapshot? { lastSnapshots[browser] }

    // MARK: Opening

    private func connectedDriver(_ browser: BrowserID) throws -> any BrowserDriver {
        guard let driver = drivers[browser] else { throw LifeboatError.browserNotAvailable(browser) }
        guard isConnected(browser) else { throw LifeboatError.browserNotConnected(browser) }
        return driver
    }

    /// Opens an address as a tab of a Space, in the Space's home browser and profile.
    /// - Parameters:
    ///   - item: the favorite or pinned item the new tab is the one tab of.
    ///   - restoring: a tab that was open before, whose custom name and last-viewed time carry over.
    @discardableResult
    public func open(_ url: URL, in spaceID: SpaceID, linkedTo item: ItemID? = nil, activate: Bool = true,
                     restoring: (customTitle: String?, lastViewed: Date?)? = nil) async throws -> TabRef? {
        guard let space = document.space(spaceID) else { throw LifeboatError.spaceNotFound }
        let driver = try connectedDriver(space.homeBrowser)
        let profile = driver.capabilities.profiles ? space.profile : nil
        let target = window(for: space)
        let claim = Claim(browser: space.homeBrowser, normalizedURL: AddressNormalizer.normalize(url.absoluteString),
                          role: .space(spaceID), spaceId: spaceID, itemId: item, profile: profile,
                          customTitle: restoring?.customTitle, lastViewed: restoring?.lastViewed, createdAt: now)
        let request = OpenRequest(url: url, profile: profile, placement: target.map { .tab(in: $0) } ?? .newWindow,
                                  activate: activate)
        let result = try await perform(request, with: driver, claim: claim, forcesWindowRole: target == nil)
        return result.tab
    }

    /// Opens an address in a browser, optionally in a named profile, for a routing rule. The tab
    /// joins the Space that fits that browser and profile, if there is one.
    @discardableResult
    public func open(_ url: URL, inBrowser browser: BrowserID, profile: String? = nil, activate: Bool = true) async throws -> TabRef? {
        let driver = try connectedDriver(browser)
        guard profile == nil || driver.capabilities.profiles else { throw LifeboatError.profilesNotSupported(browser) }
        if let space = activeSpace(for: browser, profile: profile), space.homeBrowser == browser,
           profile == nil || space.profile == profile {
            return try await open(url, in: space.id, activate: activate)
        }
        let space = activeSpace(for: browser)
        let known = windows.values.first { $0.ref.browser == browser && profile != nil && $0.profile == profile }?.ref
        let role: WindowRole = space.map { .space($0.id) } ?? .unassigned
        let claim = Claim(browser: browser, normalizedURL: AddressNormalizer.normalize(url.absoluteString), role: role,
                          spaceId: space?.id, itemId: nil, profile: profile, customTitle: nil, lastViewed: nil, createdAt: now)
        let request = OpenRequest(url: url, profile: profile, placement: .tab(in: known), activate: activate)
        return try await perform(request, with: driver, claim: claim, forcesWindowRole: false).tab
    }

    /// Opens an address in a mini window of the browser chosen for mini windows. The window and its
    /// tab belong to no Space. Richer mini-window behaviour is built on this.
    @discardableResult
    public func openMiniWindow(_ url: URL, browser: BrowserID? = nil, frame: WindowFrame? = nil) async throws -> OpenResult {
        guard let target = browser ?? document.settings.miniWindowBrowser ?? connectedBrowserIDs.first(where: { drivers[$0] != nil })
        else { throw LifeboatError.browserNotConnected(browser ?? .chrome) }
        let driver = try connectedDriver(target)
        let claim = Claim(browser: target, normalizedURL: AddressNormalizer.normalize(url.absoluteString), role: .miniWindow,
                          spaceId: nil, itemId: nil, profile: nil, customTitle: nil, lastViewed: nil, createdAt: now)
        let request = OpenRequest(url: url, placement: .miniWindow(frame: frame), activate: true)
        return try await perform(request, with: driver, claim: claim, forcesWindowRole: true)
    }

    /// Marks a window as a mini window Lifeboat owns, so its tab is never listed in a Space.
    public func markAsMiniWindow(_ window: WindowRef) {
        windows[window] = TrackedWindow(ref: window, role: .miniWindow, openedByLifeboat: true)
        for (ref, _) in tabs where ref.window == window {
            tabs[ref]?.isInMiniWindow = true
            tabs[ref]?.spaceId = nil
        }
        didChange()
    }

    private func perform(_ request: OpenRequest, with driver: any BrowserDriver, claim: Claim,
                         forcesWindowRole: Bool) async throws -> OpenResult {
        let browser = driver.id
        claims.append(claim)
        let result: OpenResult
        do {
            if let filer = driver as? any TabFilingDriver {
                result = try await filer.open(request, filing: TabFiling(spaceId: claim.spaceId, itemId: claim.itemId))
            } else {
                result = try await driver.open(request)
            }
        } catch let error as DriverError {
            claims.removeAll { $0.id == claim.id }
            throw LifeboatError.browser(browser, error)
        }
        let now = self.now
        status[browser]?.isRunning = true
        if let window = result.window {
            if forcesWindowRole || windows[window] == nil {
                let seen = lastSnapshots[browser]?.window(window) != nil
                windows[window] = TrackedWindow(ref: window, role: claim.role, profile: claim.profile, openedByLifeboat: true,
                                                lastFrontAt: request.activate ? now : windows[window]?.lastFrontAt)
                if !seen { provisionalWindows[window] = now }
            } else if request.activate {
                windows[window]?.lastFrontAt = now
            }
        }
        if let ref = result.tab {
            claims.removeAll { $0.id == claim.id }
            if let item = claim.itemId {
                for (other, tab) in tabs where tab.itemId == item && other != ref { tabs[other]?.itemId = nil }
            }
            if tabs[ref] != nil {
                // The snapshot got here first; make sure it was filed as asked.
                tabs[ref]?.spaceId = claim.spaceId
                tabs[ref]?.itemId = claim.itemId
                tabs[ref]?.isInMiniWindow = claim.role == .miniWindow
                if let title = claim.customTitle { tabs[ref]?.customTitle = title }
                if let viewed = claim.lastViewed { tabs[ref]?.lastViewed = viewed }
            } else {
                tabs[ref] = LiveTab(ref: ref, spaceId: claim.spaceId, itemId: claim.itemId,
                                    title: request.url.host ?? request.url.absoluteString, url: request.url.absoluteString,
                                    customTitle: claim.customTitle, isActive: request.activate,
                                    lastViewed: claim.lastViewed ?? now, firstSeen: now,
                                    isInMiniWindow: claim.role == .miniWindow, isConfirmed: false)
            }
        }
        // If the browser was still starting, the claim stays and the tab is filed when it shows up.
        didChange()
        return result
    }

    /// Reopens the tabs that were waiting for a Space since its browser quit.
    public func reopenParkedTabs(in space: SpaceID) async throws {
        let waiting = parkedTabs(in: space)
        var firstError: (any Error)?
        for tab in waiting {
            guard let url = URL(string: tab.url) else {
                parked.removeAll { $0.id == tab.id }
                continue
            }
            do {
                try await open(url, in: space, activate: false, restoring: (tab.customTitle, tab.lastViewed))
                parked.removeAll { $0.id == tab.id }
            } catch {
                firstError = firstError ?? error
            }
        }
        // Pinned items whose tab was open when the browser quit simply show as closed from here on.
        if firstError == nil, let home = document.space(space)?.homeBrowser, status[home]?.isRunning == true {
            parked.removeAll { $0.spaceId == space && $0.reason == .browserQuit && $0.itemId != nil }
        }
        didChange()
        if let firstError { throw firstError }
    }

    /// Reopens one waiting tab in its Space.
    public func reopenParkedTab(_ id: String) async throws {
        guard let tab = parked.first(where: { $0.id == id }), let space = tab.spaceId, let url = URL(string: tab.url)
        else { throw LifeboatError.tabNotFound }
        try await open(url, in: space, activate: true, restoring: (tab.customTitle, tab.lastViewed))
        parked.removeAll { $0.id == id }
        didChange()
    }

    /// Moves waiting tabs to the archive without reopening them. Returns the entries written.
    @discardableResult
    public func archiveParkedTabs(_ ids: [String], reason: ArchiveReason) async throws -> [ArchiveEntry] {
        let wanted = Set(ids)
        let now = self.now
        let leaving = parked.filter { wanted.contains($0.id) }
        let entries = leaving.filter { AddressNormalizer.isWebAddress($0.url) }.map { tab in
            ArchiveEntry(title: tab.displayTitle, url: tab.url, spaceId: tab.spaceId,
                         spaceName: document.space(tab.spaceId)?.name, browser: tab.browser, closedAt: now, reason: reason)
        }
        do {
            try await archive.add(entries)
        } catch {
            throw LifeboatError.archiveFailed(String(describing: error))
        }
        parked.removeAll { wanted.contains($0.id) }
        didChange()
        return entries
    }

    /// Puts waiting tabs back, for undo.
    public func restoreParkedTabs(_ tabs: [ParkedTab]) {
        let known = Set(parked.map(\.id))
        parked.append(contentsOf: tabs.filter { !known.contains($0.id) })
        didChange()
    }

    // MARK: Focusing, navigating, closing

    public func focus(_ ref: TabRef) async throws {
        let driver = try connectedDriver(ref.browser)
        do {
            try await driver.focus(tab: ref)
        } catch let error as DriverError {
            if error == .tabNotFound {
                tabs[ref] = nil
                didChange()
            }
            throw LifeboatError.browser(ref.browser, error)
        }
        windows[ref.window]?.lastFrontAt = now
        broughtForward[ref.browser] = ref
        if let space = tabs[ref]?.spaceId, space != activeSpaceID, document.settings.isEnabled(.spaces) {
            setActiveSpace(space)
        }
        didChange()
    }

    /// The tab Lifeboat itself brought forward in a browser, until that browser is next looked at.
    /// A driver that only looks at its browser now and then still shows the tab that was in front
    /// before; whoever asks which tab is current trusts this first.
    public func tabBroughtForward(in browser: BrowserID) -> TabRef? {
        broughtForward[browser]
    }

    /// Loads another address in an existing tab.
    public func navigate(_ ref: TabRef, to url: URL) async throws {
        let driver = try connectedDriver(ref.browser)
        do {
            try await driver.navigate(tab: ref, to: url)
        } catch let error as DriverError {
            throw LifeboatError.browser(ref.browser, error)
        }
        tabs[ref]?.url = url.absoluteString
        didChange()
    }

    public func setFrame(_ frame: WindowFrame, of window: WindowRef) async throws {
        let driver = try connectedDriver(window.browser)
        do {
            try await driver.setFrame(frame, of: window)
        } catch let error as DriverError {
            throw LifeboatError.browser(window.browser, error)
        }
    }

    /// Closes tabs. With a reason, each tab is written to the archive before it is closed, and the
    /// entry is removed again if the close fails (constitution principle 8). If the archive cannot
    /// be written, nothing is closed.
    /// - Parameter archiving: nil closes without an entry. Use that only for a tab that stays
    ///   reachable some other way: the tab of an item that is kept, or a tab that was just reopened elsewhere.
    @discardableResult
    public func close(_ refs: [TabRef], archiving reason: ArchiveReason?) async throws -> [ClosedTab] {
        let now = self.now
        var plan: [(tab: LiveTab, entry: ArchiveEntry?)] = []
        for ref in refs {
            guard let tab = tabs[ref] else { continue }
            let archivable = reason != nil && AddressNormalizer.isArchivable(tab.url)
            plan.append((tab, archivable ? entry(for: tab, reason: reason ?? .manual, at: now) : nil))
        }
        let entries = plan.compactMap(\.entry)
        if !entries.isEmpty {
            do {
                try await archive.add(entries)
            } catch {
                throw LifeboatError.archiveFailed(String(describing: error))
            }
        }
        var closed: [ClosedTab] = []
        var orphanedEntries: [String] = []
        var firstError: LifeboatError?
        for (tab, entry) in plan {
            guard let driver = drivers[tab.browser], isConnected(tab.browser) else {
                if let entry { orphanedEntries.append(entry.id) }
                firstError = firstError ?? .browserNotConnected(tab.browser)
                continue
            }
            recentlyClosed[tab.ref] = now
            do {
                try await driver.close(tab: tab.ref)
                tabs[tab.ref] = nil
                closed.append(ClosedTab(tab: tab, archiveEntryID: entry?.id))
            } catch let error as DriverError where error == .tabNotFound {
                // Already gone: the entry stands, so the page is not lost.
                tabs[tab.ref] = nil
                closed.append(ClosedTab(tab: tab, archiveEntryID: entry?.id))
            } catch {
                recentlyClosed[tab.ref] = nil
                if let entry { orphanedEntries.append(entry.id) }
                if let driverError = error as? DriverError { firstError = firstError ?? .browser(tab.browser, driverError) }
            }
        }
        if !orphanedEntries.isEmpty { try? await archive.remove(ids: orphanedEntries) }
        didChange()
        if closed.isEmpty, let firstError { throw firstError }
        return closed
    }

    /// Reopens tabs Lifeboat closed, each in its Space and linked to its item again, and removes
    /// their archive entries. Used by undo.
    public func reopen(_ closed: [ClosedTab]) async {
        var entryIDs: [String] = []
        for record in closed {
            let tab = record.tab
            guard let url = URL(string: tab.url) else { continue }
            let item = tab.itemId.flatMap { document.item($0) != nil ? $0 : nil }
            do {
                if let space = tab.spaceId, document.space(space) != nil {
                    try await open(url, in: space, linkedTo: item, activate: false, restoring: (tab.customTitle, tab.lastViewed))
                } else if tab.isInMiniWindow {
                    try await openMiniWindow(url, browser: tab.browser)
                } else {
                    try await open(url, inBrowser: tab.browser, activate: false)
                }
                if let id = record.archiveEntryID { entryIDs.append(id) }
            } catch {
                // The page stays in the archive, so it is still not lost.
                continue
            }
        }
        if !entryIDs.isEmpty { try? await archive.remove(ids: entryIDs) }
    }

    // MARK: Editing live tabs

    /// Links an open tab to a favorite or pinned item, or unlinks it with nil. An item never has two tabs.
    public func link(_ ref: TabRef, to item: ItemID?) {
        guard tabs[ref] != nil else { return }
        if let item {
            for (other, tab) in tabs where tab.itemId == item && other != ref { tabs[other]?.itemId = nil }
        }
        tabs[ref]?.itemId = item
        didChange()
    }

    /// Gives a tab to another Space without touching the browser.
    public func assign(_ ref: TabRef, to space: SpaceID) {
        guard tabs[ref] != nil, document.space(space) != nil else { return }
        tabs[ref]?.spaceId = space
        didChange([.tabAssigned(ref, space)])
    }

    /// A name the user typed for an open tab. Nil or empty removes it.
    public func rename(_ ref: TabRef, to name: String?) {
        guard tabs[ref] != nil else { return }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        tabs[ref]?.customTitle = (trimmed?.isEmpty ?? true) ? nil : trimmed
        didChange()
    }

    /// The profile a tab's window is known to be in, if Lifeboat opened that window.
    public func knownProfile(of ref: TabRef) -> String? { windows[ref.window]?.profile }
}
