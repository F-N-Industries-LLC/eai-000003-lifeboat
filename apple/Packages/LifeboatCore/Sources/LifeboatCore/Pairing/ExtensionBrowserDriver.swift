import BrowserDriverKit
import Foundation

/// What a paired extension knows about a tab that a plain snapshot cannot carry.
public struct PairedTabDetails: Equatable, Sendable {
    public var isPinnedInBrowser: Bool
    public var isAudible: Bool
    public var isMuted: Bool
    /// The tab group the tab is in, if any.
    public var groupID: Int?
    /// The tab it shares a Split View with, if any.
    public var splitWith: TabRef?
    /// True when a Boost applies to the tab's site.
    public var isBoosted: Bool
}

/// A tab group in a paired browser.
public struct TabGroup: Identifiable, Equatable, Sendable {
    public var browser: BrowserID
    public var groupID: Int
    public var window: WindowRef
    public var title: String
    /// The browser's own colour name ("blue", "grey", ...).
    public var color: String
    public var isCollapsed: Bool
    public var spaceId: SpaceID?
    public var tabs: [TabRef]
    public var id: String { "\(browser.rawValue)/\(groupID)" }
}

/// A browser reached through its paired Lifeboat extension (E6 requirement 3): changes arrive as
/// they happen, so nothing is polled, and commands go to the extension.
///
/// One driver stands for one browser. Each profile of that browser with the extension installed
/// has its own connection ("peer") and reports only its own windows, so the driver joins what its
/// peers report. Windows that no peer covers (a profile without the extension) are still read
/// through the browser's ordinary driver, which is then polled for those windows alone; with full
/// coverage it is not polled at all.
public final class ExtensionBrowserDriver: BrowserDriver, TabFilingDriver, TabHintingDriver, TabRenamingDriver, @unchecked Sendable {
    public let descriptor: BrowserDescriptor
    /// The driver this one took over from. It still opens profile windows and the chromeless mini
    /// window, which an extension cannot.
    public let base: (any BrowserDriver)?

    /// Sends a command to the extension that owns `peer` and returns the `data` of its result.
    typealias CommandSender = @Sendable (_ peer: UUID, _ name: String, _ args: JSONObject) async throws -> JSONObject

    private struct PeerState {
        var windows: [WireWindow] = []
        var groups: [WireGroup] = []
        var capabilities = ExtensionCapabilities()
    }

    private let lock = NSLock()
    private var peers: [UUID: PeerState] = [:]
    private var peerOrder: [UUID] = []
    private var extras: [WindowSnapshot] = []
    /// Windows the last look through the ordinary driver found unreported. One sighting is not
    /// enough: a window the extension is about to report looks the same for a moment.
    private var suspects: Set<String> = []
    /// Windows a peer that has gone reported last, kept until the ordinary driver has been asked
    /// whether they are still there (the profile's extension was removed, not its windows).
    private var orphans: [WireWindow] = []
    /// Windows and tabs that changed hands between an extension and the ordinary driver under
    /// different names: the new reference, and the one it went by before.
    private var formerWindows: [WindowRef: WindowRef] = [:]
    private var formerTabs: [TabRef: TabRef] = [:]
    private var lastFocusedWindow: String?
    private var continuations: [UUID: AsyncStream<BrowserEvent>.Continuation] = [:]
    private var sender: CommandSender?
    private var pollTask: Task<Void, Never>?
    private var lastCoverageCheck = Date.distantPast
    private let coverageInterval: TimeInterval

    init(descriptor base: BrowserDescriptor, driver: (any BrowserDriver)?, capabilities: ExtensionCapabilities,
         coverageInterval: TimeInterval = 5) {
        var descriptor = base
        descriptor.capabilities.liveEvents = true
        descriptor.capabilities.moveTabs = capabilities.tabsMove
        self.descriptor = descriptor
        self.base = driver
        self.coverageInterval = coverageInterval
    }

    deinit {
        pollTask?.cancel()
    }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // MARK: Fed by the pairing service

    func setSender(_ sender: CommandSender?) {
        withLock { self.sender = sender }
    }

    var hasPeers: Bool { withLock { !peers.isEmpty } }

    /// Takes one peer's full state and tells whoever listens.
    func update(peer: UUID, snapshot: WireSnapshot, capabilities: ExtensionCapabilities) {
        withLock {
            if peers[peer] == nil { peerOrder.append(peer) }
            peers[peer] = PeerState(windows: snapshot.windows, groups: snapshot.groups, capabilities: capabilities)
            if let focused = snapshot.windows.first(where: \.focused) { lastFocusedWindow = String(focused.id) }
            // A window a peer that went away used to report, reported again (its extension is back).
            let reportedIDs = Set(snapshot.windows.map(\.id))
            orphans.removeAll { reportedIDs.contains($0.id) }
            // A window read through the ordinary driver until now may be one this report covers.
            if !extras.isEmpty {
                let reported = peers.values.flatMap(\.windows)
                var kept: [WindowSnapshot] = []
                for extra in extras {
                    guard let match = Self.reported(extra, in: reported) else {
                        kept.append(extra)
                        continue
                    }
                    noteHandoverLocked(from: (extra.ref, extra.tabs.map(\.ref)), to: refs(of: match))
                }
                extras = kept
            }
            pruneFormerLocked()
        }
        emitSnapshot()
    }

    /// Forgets a peer that has gone. With other peers left, the windows it reported stay listed
    /// until `recheckCoverage()` has asked the ordinary driver about them, so that windows which
    /// are merely no longer reported are not taken for windows the user closed.
    func detach(peer: UUID) {
        let remaining: Int = withLock {
            if base != nil, peers.count > 1, let leaving = peers[peer] {
                let listed = Set(orphans.map(\.id))
                orphans.append(contentsOf: leaving.windows.filter { !listed.contains($0.id) })
            }
            peers[peer] = nil
            peerOrder.removeAll { $0 == peer }
            return peers.count
        }
        if remaining == 0 {
            stopPolling()
        } else {
            emitSnapshot()
        }
    }

    private func refs(of window: WireWindow) -> (window: WindowRef, tabs: [TabRef]) {
        let browser = descriptor.id
        let id = String(window.id)
        return (WindowRef(browser: browser, id: id),
                window.tabs.sorted { $0.index < $1.index }.map { TabRef(browser: browser, windowID: id, id: String($0.id)) })
    }

    /// Remembers that a window went from one channel to the other. Where both use one numbering
    /// (Chromium) nothing changes name; otherwise the window was matched by its pages, in order,
    /// so its tabs correspond one to one.
    private func noteHandoverLocked(from old: (window: WindowRef, tabs: [TabRef]), to new: (window: WindowRef, tabs: [TabRef])) {
        guard old.window != new.window, old.tabs.count == new.tabs.count else { return }
        formerWindows[new.window] = old.window
        for (former, current) in zip(old.tabs, new.tabs) where former != current { formerTabs[current] = former }
    }

    /// Lets go of handovers whose windows are no longer listed.
    private func pruneFormerLocked() {
        guard !formerWindows.isEmpty || !formerTabs.isEmpty else { return }
        var listed = Set(extras.map(\.ref.id))
        for state in peers.values { listed.formUnion(state.windows.map { String($0.id) }) }
        formerWindows = formerWindows.filter { listed.contains($0.key.id) }
        formerTabs = formerTabs.filter { listed.contains($0.key.windowID) }
    }

    public func formerRef(of window: WindowRef) -> WindowRef? {
        withLock { formerWindows[window] }
    }

    public func formerRef(of tab: TabRef) -> TabRef? {
        withLock { formerTabs[tab] }
    }

    /// Ends every stream, when the driver has been swapped out.
    func retire() {
        stopPolling()
        let streams = withLock { () -> [AsyncStream<BrowserEvent>.Continuation] in
            let all = Array(continuations.values)
            continuations.removeAll()
            sender = nil
            return all
        }
        for stream in streams { stream.finish() }
    }

    private func stopPolling() {
        let task = withLock { () -> Task<Void, Never>? in
            let task = pollTask
            pollTask = nil
            extras = []
            suspects = []
            orphans = []
            formerWindows = [:]
            formerTabs = [:]
            return task
        }
        task?.cancel()
    }

    // MARK: What the extensions report

    /// Details of every tab the extensions report.
    public var tabDetails: [TabRef: PairedTabDetails] {
        let browser = descriptor.id
        return withLock {
            var result: [TabRef: PairedTabDetails] = [:]
            for state in peers.values {
                for window in state.windows {
                    let windowID = String(window.id)
                    for tab in window.tabs {
                        let ref = TabRef(browser: browser, windowID: windowID, id: String(tab.id))
                        var partner: TabRef?
                        if let other = tab.splitWith {
                            let owner = state.windows.first { $0.tabs.contains { $0.id == other } }
                            partner = TabRef(browser: browser, windowID: String(owner?.id ?? window.id), id: String(other))
                        }
                        result[ref] = PairedTabDetails(isPinnedInBrowser: tab.pinned, isAudible: tab.audible, isMuted: tab.muted,
                                                       groupID: tab.groupId >= 0 ? tab.groupId : nil, splitWith: partner,
                                                       isBoosted: tab.boosted)
                    }
                }
            }
            return result
        }
    }

    public var tabGroups: [TabGroup] {
        let browser = descriptor.id
        return withLock {
            var result: [TabGroup] = []
            for peer in peerOrder {
                guard let state = peers[peer] else { continue }
                for group in state.groups {
                    let window = WindowRef(browser: browser, id: String(group.windowId))
                    let tabs = (state.windows.first { $0.id == group.windowId }?.tabs ?? [])
                        .filter { $0.groupId == group.id }.sorted { $0.index < $1.index }
                        .map { TabRef(browser: browser, windowID: window.id, id: String($0.id)) }
                    result.append(TabGroup(browser: browser, groupID: group.id, window: window, title: group.title,
                                           color: group.color, isCollapsed: group.collapsed, spaceId: group.spaceId, tabs: tabs))
                }
            }
            return result
        }
    }

    public func hint(for tab: TabRef) -> TabHint? {
        withLock {
            for state in peers.values {
                for window in state.windows where String(window.id) == tab.windowID {
                    if let wire = window.tabs.first(where: { String($0.id) == tab.id }) {
                        return TabHint(spaceId: wire.spaceId, itemId: wire.itemId, lastViewed: wire.lastViewed)
                    }
                }
            }
            return nil
        }
    }

    /// The peer that reports a window, or the first peer when no window is named.
    func peer(for window: String?) -> UUID? {
        withLock {
            if let window {
                for peer in peerOrder where peers[peer]?.windows.contains(where: { String($0.id) == window }) == true { return peer }
                return nil
            }
            return peerOrder.first
        }
    }

    /// The peer that reports a tab, whichever window it is in.
    func peer(forTabID tab: Int) -> UUID? {
        withLock {
            peerOrder.first { peers[$0]?.windows.contains { $0.tabs.contains { $0.id == tab } } == true }
        }
    }

    func tabRef(forTabID tab: Int) -> TabRef? {
        let browser = descriptor.id
        return withLock {
            for state in peers.values {
                for window in state.windows where window.tabs.contains(where: { $0.id == tab }) {
                    return TabRef(browser: browser, windowID: String(window.id), id: String(tab))
                }
            }
            return nil
        }
    }

    private func isExtra(_ window: String) -> Bool {
        withLock { extras.contains { $0.ref.id == window } }
    }

    private func composedLocked() -> BrowserSnapshot {
        let browser = descriptor.id
        guard !peers.isEmpty else { return .notRunning(browser) }
        var windows: [WindowSnapshot] = []
        var seen: Set<String> = []
        let anyFocused = peers.values.contains { $0.windows.contains(where: \.focused) }
        for windowList in peerOrder.map({ peers[$0]?.windows ?? [] }) + [orphans] {
            for window in windowList {
                let id = String(window.id)
                guard seen.insert(id).inserted else { continue }
                let tabs = window.tabs.sorted { $0.index < $1.index }.enumerated().map { position, tab in
                    TabSnapshot(ref: TabRef(browser: browser, windowID: id, id: String(tab.id)), index: position,
                                title: tab.title, url: tab.url, isActive: tab.active, isLoading: tab.loading)
                }
                // With the browser in the background no window reports focus; the one that had it
                // last is still the browser's front window.
                let isFront = anyFocused ? window.focused : id == lastFocusedWindow
                windows.append(WindowSnapshot(ref: WindowRef(browser: browser, id: id),
                                              kind: window.type == "normal" ? .normal : .app, tabs: tabs, frame: window.frame,
                                              isFrontmost: isFront, isMinimized: window.state == "minimized"))
            }
        }
        let hasFront = windows.contains(where: \.isFrontmost)
        for var extra in extras where !seen.contains(extra.ref.id) {
            if hasFront { extra.isFrontmost = false }
            windows.append(extra)
        }
        return BrowserSnapshot(browser: browser, isRunning: true, windows: windows)
    }

    private func emitSnapshot() {
        let (snapshot, targets) = withLock { (composedLocked(), Array(continuations.values)) }
        for target in targets { target.yield(.snapshot(snapshot)) }
    }

    // MARK: Windows the extensions do not cover

    /// Looks, through the ordinary driver, for windows no extension reports (a profile without the
    /// extension). While there are any, they are read every few seconds; when there are none the
    /// ordinary driver is left alone.
    func recheckCoverage() async {
        guard let base, hasPeers else { return }
        let orphaned: [WireWindow] = withLock {
            lastCoverageCheck = Date()
            return orphans
        }
        var unreported: [WindowSnapshot] = []
        if await base.accessStatus() == .granted, let snapshot = try? await base.snapshot(), snapshot.isRunning {
            let reported = withLock { peers.values.flatMap(\.windows) }
            unreported = snapshot.windows.filter { Self.reported($0, in: reported) == nil }
        }
        let changed: Bool = withLock {
            guard !peers.isEmpty else { return false }
            // A window counts as uncovered once it has been found unreported twice in a row. The
            // first time it may simply be ahead of the extension's next report. A window whose
            // extension has just gone is the exception: nothing else is going to report it.
            var known = suspects.union(extras.map(\.ref.id))
            for window in unreported where !known.contains(window.ref.id) {
                guard let match = Self.reported(window, in: orphaned) else { continue }
                known.insert(window.ref.id)
                noteHandoverLocked(from: refs(of: match), to: (window.ref, window.tabs.map(\.ref)))
            }
            let resolved = Set(orphaned.map(\.id))
            let hadOrphans = orphans.contains { resolved.contains($0.id) }
            orphans.removeAll { resolved.contains($0.id) }
            let uncovered = unreported.filter { known.contains($0.ref.id) }
            suspects = Set(unreported.map(\.ref.id))
            let changed = extras != uncovered || hadOrphans
            extras = uncovered
            pruneFormerLocked()
            if unreported.isEmpty {
                pollTask?.cancel()
                pollTask = nil
            } else if pollTask == nil {
                let interval = coverageInterval
                pollTask = Task { [weak self] in
                    while !Task.isCancelled {
                        // Soon, while a first sighting waits to be confirmed; otherwise at leisure.
                        let waitsToConfirm = self?.hasUnconfirmedSuspects ?? false
                        try? await Task.sleep(for: .seconds(waitsToConfirm ? min(0.5, interval / 4) : interval))
                        guard !Task.isCancelled, let self else { return }
                        await self.recheckCoverage()
                    }
                }
            }
            return changed
        }
        if changed { emitSnapshot() }
    }

    /// The window an extension reports that is the one the ordinary driver sees: the same window
    /// id (Chromium uses one numbering for both), or failing that the same pages in the same order.
    private static func reported(_ window: WindowSnapshot, in reported: [WireWindow]) -> WireWindow? {
        if let same = reported.first(where: { String($0.id) == window.ref.id }) { return same }
        let pages = window.tabs.map { AddressNormalizer.normalize($0.url) }
        guard !pages.isEmpty else { return nil }
        return reported.first { $0.tabs.sorted { $0.index < $1.index }.map { AddressNormalizer.normalize($0.url) } == pages }
    }

    private var hasUnconfirmedSuspects: Bool {
        withLock { !suspects.isSubset(of: Set(extras.map(\.ref.id))) }
    }

    /// True while some windows are read through the ordinary driver.
    public var isReadingUncoveredWindows: Bool { withLock { !extras.isEmpty } }

    // MARK: Commands

    private func send(_ name: String, _ args: JSONObject, window: String? = nil, tab: Int? = nil) async throws -> JSONObject {
        let target: UUID? = tab.flatMap { peer(forTabID: $0) } ?? peer(for: window) ?? (window == nil ? nil : peer(for: nil))
        guard let target, let sender = withLock({ self.sender }) else { throw DriverError.notRunning }
        return try await sender(target, name, args)
    }

    private func number(_ id: String) -> Int? { Int(id) }

    // MARK: BrowserDriver

    public func isInstalled() async -> Bool { true }
    public func isRunning() async -> Bool { hasPeers }
    public func accessStatus() async -> AccessStatus { .granted }
    public func requestAccess() async -> AccessStatus { .granted }
    public func profiles() async -> [BrowserProfile] { await base?.profiles() ?? [] }

    public func snapshot() async throws -> BrowserSnapshot {
        if base != nil, Date().timeIntervalSince(withLock { lastCoverageCheck }) > min(2, coverageInterval) {
            await recheckCoverage()
        }
        return withLock { composedLocked() }
    }

    public func launch() async throws {
        if hasPeers { return }
        guard let base else { throw DriverError.notRunning }
        try await base.launch()
    }

    @discardableResult
    public func open(_ request: OpenRequest) async throws -> OpenResult {
        try await open(request, filing: TabFiling())
    }

    @discardableResult
    public func open(_ request: OpenRequest, filing: TabFiling) async throws -> OpenResult {
        var args: JSONObject = [
            "url": .string(request.url.absoluteString), "windowId": .null, "active": .bool(request.activate),
            "spaceId": filing.spaceId.map(JSONValue.string) ?? .null, "itemId": filing.itemId.map(JSONValue.string) ?? .null,
            "newWindow": false,
        ]
        switch request.placement {
        case .miniWindow(let frame):
            if let base, base.capabilities.chromelessMiniWindow {
                // Only the browser itself can make a window without a tab strip. The extension
                // reports the new window a moment later, under its own name for it.
                try await base.open(request)
                await recheckCoverage()
                return OpenResult(tab: nil, window: nil)
            }
            args["newWindow"] = true
            args["spaceId"] = .null
            let result = try await opened(send(PairingCommand.tabsOpen, args))
            if let frame, let window = result.window, let id = number(window.id) {
                _ = try? await send(PairingCommand.windowsSetFrame,
                                    ["windowId": .int(Int64(id)), "frame": .object(WireWindow.json(frame))], window: window.id)
            }
            return result
        case .newWindow:
            if request.profile != nil, let base, base.capabilities.profiles {
                return try await openThroughBase(request)
            }
            args["newWindow"] = true
            return try await opened(send(PairingCommand.tabsOpen, args))
        case .tab(let window):
            if let window {
                if isExtra(window.id), let base { return try await base.open(request) }
                guard let id = number(window.id), peer(for: window.id) != nil else { throw DriverError.windowNotFound }
                args["windowId"] = .int(Int64(id))
                return try await opened(send(PairingCommand.tabsOpen, args, window: window.id))
            }
            if request.profile != nil, let base, base.capabilities.profiles {
                return try await openThroughBase(request)
            }
            return try await opened(send(PairingCommand.tabsOpen, args))
        }
    }

    /// A window in a named profile can only be asked for from outside the browser. Which window
    /// and tab it became is learned from the next snapshot.
    private func openThroughBase(_ request: OpenRequest) async throws -> OpenResult {
        guard let base else { throw DriverError.unsupported("profiles") }
        try await base.open(request)
        await recheckCoverage()
        return OpenResult(tab: nil, window: nil)
    }

    private func opened(_ data: JSONObject) -> OpenResult {
        let browser = descriptor.id
        guard let windowID = data["windowId"]?.integerValue else { return OpenResult(tab: nil, window: nil) }
        let window = WindowRef(browser: browser, id: String(windowID))
        let tab = data["tabId"]?.integerValue.map { TabRef(browser: browser, windowID: window.id, id: String($0)) }
        return OpenResult(tab: tab, window: window)
    }

    public func focus(tab: TabRef) async throws {
        if isExtra(tab.windowID), let base { return try await base.focus(tab: tab) }
        guard let id = number(tab.id) else { throw DriverError.tabNotFound }
        _ = try await send(PairingCommand.tabsFocus, ["tabId": .int(Int64(id))], window: tab.windowID, tab: id)
    }

    public func focus(window: WindowRef) async throws {
        if isExtra(window.id), let base { return try await base.focus(window: window) }
        guard let id = number(window.id), peer(for: window.id) != nil else { throw DriverError.windowNotFound }
        _ = try await send(PairingCommand.windowsFocus, ["windowId": .int(Int64(id))], window: window.id)
    }

    public func close(tab: TabRef) async throws {
        if isExtra(tab.windowID), let base { return try await base.close(tab: tab) }
        guard let id = number(tab.id), peer(forTabID: id) != nil else { throw DriverError.tabNotFound }
        _ = try await send(PairingCommand.tabsClose, ["tabIds": [.int(Int64(id))]], window: tab.windowID, tab: id)
    }

    public func close(window: WindowRef) async throws {
        if isExtra(window.id), let base { return try await base.close(window: window) }
        let tabs: [Int] = withLock {
            peers.values.flatMap(\.windows).first { String($0.id) == window.id }?.tabs.map(\.id) ?? []
        }
        guard !tabs.isEmpty else { throw DriverError.windowNotFound }
        _ = try await send(PairingCommand.tabsClose, ["tabIds": .array(tabs.map { .int(Int64($0)) })], window: window.id)
    }

    public func navigate(tab: TabRef, to url: URL) async throws {
        if isExtra(tab.windowID), let base { return try await base.navigate(tab: tab, to: url) }
        guard let id = number(tab.id) else { throw DriverError.tabNotFound }
        _ = try await send(PairingCommand.tabsNavigate, ["tabId": .int(Int64(id)), "url": .string(url.absoluteString)],
                           window: tab.windowID, tab: id)
    }

    public func setFrame(_ frame: WindowFrame, of window: WindowRef) async throws {
        if isExtra(window.id), let base { return try await base.setFrame(frame, of: window) }
        guard let id = number(window.id), peer(for: window.id) != nil else { throw DriverError.windowNotFound }
        _ = try await send(PairingCommand.windowsSetFrame,
                           ["windowId": .int(Int64(id)), "frame": .object(WireWindow.json(frame))], window: window.id)
    }

    public func events() -> AsyncStream<BrowserEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            self.withLock { self.continuations[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                self?.withLock { self?.continuations[id] = nil }
            }
        }
    }
}

/// Stands in for a browser Lifeboat only ever reached through its extension, once that extension
/// has gone: the browser cannot be seen or driven until the extension is back.
struct UnreachableBrowserDriver: BrowserDriver {
    let descriptor: BrowserDescriptor

    func isInstalled() async -> Bool { true }
    func isRunning() async -> Bool { false }
    func accessStatus() async -> AccessStatus { .browserNotRunning }
    func requestAccess() async -> AccessStatus { .browserNotRunning }
    func profiles() async -> [BrowserProfile] { [] }
    func snapshot() async throws -> BrowserSnapshot { .notRunning(descriptor.id) }
    func launch() async throws { throw DriverError.unsupported("starting this browser without its extension") }
    func open(_ request: OpenRequest) async throws -> OpenResult { throw DriverError.notRunning }
    func focus(tab: TabRef) async throws { throw DriverError.notRunning }
    func focus(window: WindowRef) async throws { throw DriverError.notRunning }
    func close(tab: TabRef) async throws { throw DriverError.notRunning }
    func close(window: WindowRef) async throws { throw DriverError.notRunning }
    func navigate(tab: TabRef, to url: URL) async throws { throw DriverError.notRunning }
    func setFrame(_ frame: WindowFrame, of window: WindowRef) async throws { throw DriverError.notRunning }
    func events() -> AsyncStream<BrowserEvent> { AsyncStream { $0.finish() } }
}
