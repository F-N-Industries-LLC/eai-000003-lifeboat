import BrowserDriverKit
import Foundation

// The mini window (F5): a small temporary window for links from other apps. It belongs to the
// browser the user chose for mini windows, so it is signed in to the same sites.

/// One open mini window.
public struct MiniWindowState: Identifiable, Equatable, Sendable {
    public var window: WindowRef
    /// The page it shows. Nil for the moment between the window opening and its browser reporting the tab.
    public var tab: TabRef?
    public var title: String
    public var url: String
    public var browser: BrowserID
    /// True when the window has no tab strip and no address bar.
    public var isChromeless: Bool
    public var openedAt: Date
    /// When it was last opened, brought forward or sent somewhere new.
    public var lastUsed: Date
    /// When it will be archived and closed if it stays unused. Nil while idle closing is off.
    public var closesAt: Date?
    /// Where the window is on screen, as its browser last reported it. Nil when the browser has
    /// not said. It changes when the user moves or resizes the window, so whatever is drawn
    /// beside the window (the mini window's control bar) follows it.
    public var frame: WindowFrame? = nil

    public var id: WindowRef { window }
}

/// A browser mini windows can open in.
public struct MiniWindowBrowserChoice: Identifiable, Equatable, Sendable {
    public var browser: BrowserID
    public var name: String
    public var isChromeless: Bool
    /// What settings say about this choice (F5 requirement 3).
    public var note: String
    public var id: BrowserID { browser }
}

/// What settings show about mini windows.
public struct MiniWindowSettingsInfo: Equatable, Sendable {
    /// False when the feature or its switch is off: outside links then open in the active Space.
    public var isEnabled = true
    /// The browser mini windows open in now: the chosen one, or the first connected browser.
    public var browser: BrowserID?
    public var browserName: String?
    /// Whether that browser's mini window is chromeless.
    public var isChromeless = false
    /// One sentence saying which kind of window the user gets, and why.
    public var explanation = ""
    /// Hours without use after which a mini window is archived and closed. Zero or less means never.
    public var idleHours: Double = 6
    public var choices: [MiniWindowBrowserChoice] = []

    public init() {}
}

/// Whether Lifeboat is the default browser, as settings show it (F5 requirement 9).
public struct DefaultBrowserState: Equatable, Sendable {
    public var status: DefaultBrowserStatus = .unknown
    /// Shown while Lifeboat is not the default browser. Nil when it is.
    public var explanation: String?
    /// True when settings should show the Make Default button.
    public var offersMakeDefault = false

    public init() {}
}

/// What a mini window was showing when Lifeboat last looked, and when it was last used.
struct MiniWindowUse: Equatable {
    var url: String
    var at: Date
}

public extension LifeboatModel {
    static let miniWindowFrameKey = "miniWindowFrame"
    static let defaultMiniWindowFrame = WindowFrame(x: 200, y: 120, width: 520, height: 720)

    // MARK: State

    /// The browser mini windows open in: the one chosen in settings if it is connected, else the
    /// first connected browser Lifeboat can drive.
    var miniWindowBrowser: BrowserID? {
        let connected = session.connectedBrowserIDs.filter { session.driver(for: $0) != nil }
        if let chosen = document.settings.miniWindowBrowser, connected.contains(chosen) { return chosen }
        return connected.first
    }

    internal static func miniWindowNote(name: String, isChromeless: Bool) -> String {
        isChromeless
            ? "In \(name) the mini window has no tab strip and no address bar."
            : "\(name) cannot open a window without its toolbar, so the mini window there is a small standard \(name) window."
    }

    internal func refreshMiniWindows(document: LifeboatDocument, connections: [BrowserConnection]) {
        let settings = document.settings
        let now = self.now
        let idleSeconds = settings.miniWindowIdleHours > 0 ? settings.miniWindowIdleHours * 3600 : nil

        var states: [MiniWindowState] = []
        var seen: Set<WindowRef> = []
        let tabsByWindow = Dictionary(grouping: session.allTabs.filter(\.isInMiniWindow), by: \.window)
        for (ref, tracked) in session.windows where tracked.role == .miniWindow {
            seen.insert(ref)
            let tabs = (tabsByWindow[ref] ?? []).sorted(by: BrowserSession.inWindowOrder)
            let tab = tabs.first(where: \.isActive) ?? tabs.first
            let url = tab?.url ?? ""
            // Going to another page in the mini window is using it.
            if let known = miniWindowUse[ref] {
                if known.url != url, !url.isEmpty { miniWindowUse[ref] = MiniWindowUse(url: url, at: now) }
            } else {
                miniWindowUse[ref] = MiniWindowUse(url: url, at: tab?.firstSeen ?? tracked.lastFrontAt ?? now)
            }
            let opened = tabs.map(\.firstSeen).min() ?? tracked.lastFrontAt ?? now
            let used = [opened, tracked.lastFrontAt, miniWindowUse[ref]?.at].compactMap { $0 }.max() ?? opened
            let chromeless = session.lastSnapshot(of: ref.browser)?.window(ref).map { $0.kind == .app }
                ?? (session.capabilities(of: ref.browser)?.chromelessMiniWindow ?? false)
            states.append(MiniWindowState(window: ref, tab: tab?.ref, title: tab?.displayTitle ?? "", url: url,
                                          browser: ref.browser, isChromeless: chromeless, openedAt: opened, lastUsed: used,
                                          closesAt: idleSeconds.map { used.addingTimeInterval($0) },
                                          frame: session.lastSnapshot(of: ref.browser)?.window(ref)?.frame))
        }
        miniWindowUse = miniWindowUse.filter { seen.contains($0.key) }
        states.sort { $0.lastUsed != $1.lastUsed ? $0.lastUsed > $1.lastUsed : $0.window.id > $1.window.id }
        assign(\.miniWindows, states)

        var info = MiniWindowSettingsInfo()
        info.isEnabled = settings.isEnabled(.miniWindow) && settings.miniWindowEnabled
        info.idleHours = settings.miniWindowIdleHours
        info.choices = connections.filter { $0.isConnected && $0.hasDriver }.map { connection in
            let chromeless = connection.descriptor.capabilities.chromelessMiniWindow
            return MiniWindowBrowserChoice(browser: connection.id, name: connection.descriptor.displayName, isChromeless: chromeless,
                                           note: Self.miniWindowNote(name: connection.descriptor.displayName, isChromeless: chromeless))
        }
        if let browser = miniWindowBrowser, let choice = info.choices.first(where: { $0.browser == browser }) {
            info.browser = browser
            info.browserName = choice.name
            info.isChromeless = choice.isChromeless
            info.explanation = choice.note
        } else {
            info.explanation = "Connect a browser to use mini windows."
        }
        assign(\.miniWindowSettings, info)
    }

    // MARK: Settings

    /// Turns mini windows on or off. While they are off, outside links open in the active Space
    /// (F5 requirement 7).
    func setMiniWindowEnabled(_ enabled: Bool) throws {
        try updateSettings(enabled ? "Turn mini windows on" : "Turn mini windows off") { $0.miniWindowEnabled = enabled }
    }

    /// How long a mini window may stay unused before it is archived and closed. Zero means never.
    func setMiniWindowIdleHours(_ hours: Double) throws {
        try updateSettings("Change when mini windows close") { $0.miniWindowIdleHours = max(0, hours) }
    }

    /// Where the next mini window opens and how large it is. Nil goes back to the standard frame.
    /// The app layer calls this when the user has moved or resized a mini window.
    func setMiniWindowFrame(_ frame: WindowFrame?) {
        store.updateDevice { device in
            device.preferences[Self.miniWindowFrameKey] = frame.map { .object(WireWindow.json($0)) }
        }
    }

    /// The frame the next mini window gets: the remembered one, stepped down and right for each
    /// mini window already open so they do not hide each other.
    var nextMiniWindowFrame: WindowFrame {
        var frame = Self.defaultMiniWindowFrame
        if let stored = store.device.preferences[Self.miniWindowFrameKey]?.objectValue,
           let x = stored["x"]?.numberValue, let y = stored["y"]?.numberValue,
           let width = stored["width"]?.numberValue, let height = stored["height"]?.numberValue, width >= 200, height >= 200 {
            frame = WindowFrame(x: x, y: y, width: width, height: height)
        }
        let step = Double(miniWindows.count % 8) * 28
        frame.x += step
        frame.y += step
        return frame
    }

    // MARK: Opening

    /// Opens an address in a mini window, whatever the routing rules say. With mini windows
    /// switched off it opens in the active Space instead. Starts the browser if it is not running.
    @discardableResult
    func openInMiniWindow(_ address: String) async throws -> LinkOutcome {
        defer { refresh() }
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AddressNormalizer.isWebAddress(trimmed), let url = URL(string: trimmed) else {
            throw LifeboatError.invalidAddress(address)
        }
        return try await deliver(url, to: .miniWindow, decision: RouteDecision(ruleID: nil, destination: .miniWindow), note: nil)
    }

    /// Opens the window itself, in the browser chosen for mini windows.
    internal func openMiniWindowPage(_ url: URL) async throws -> OpenResult {
        guard let browser = miniWindowBrowser else {
            throw LifeboatError.browserNotConnected(document.settings.miniWindowBrowser ?? defaultHomeBrowser)
        }
        let result = try await session.openMiniWindow(url, browser: browser, frame: nextMiniWindowFrame)
        if let window = result.window { miniWindowUse[window] = MiniWindowUse(url: url.absoluteString, at: now) }
        return result
    }

    /// The shortcut for an empty mini window (F5 requirement 5): asks the UI to show the small
    /// search field (`panel == .miniWindowSearch`). Nothing opens in a browser until the user
    /// submits it with `submitMiniWindowSearch`.
    func beginNewMiniWindow() throws {
        try require(.miniWindow)
        guard document.settings.miniWindowEnabled else { throw LifeboatError.moduleDisabled(.miniWindow) }
        panel = .miniWindowSearch
    }

    /// What the text in the mini window's search field would open: an address, or a web search.
    /// Nil for empty text.
    func miniWindowSearchPreview(_ text: String) -> ResolvedInput? {
        AddressInput.resolve(text, settings: document.settings)
    }

    /// Opens what the user typed into the mini window's search field, an address or a web search,
    /// in a new mini window, and puts the search field away.
    @discardableResult
    func submitMiniWindowSearch(_ text: String) async throws -> LinkOutcome {
        guard let input = AddressInput.resolve(text, settings: document.settings) else { throw LifeboatError.invalidAddress(text) }
        let outcome = try await openInMiniWindow(input.url.absoluteString)
        if panel == .miniWindowSearch { panel = nil }
        return outcome
    }

    // MARK: Open in Space

    /// The mini window a command acts on when none is named: the one used last.
    var frontMiniWindow: MiniWindowState? {
        if let current = currentTab, let match = miniWindows.first(where: { $0.window == current.ref.window }) { return match }
        return miniWindows.first
    }

    /// "Open in Space" (F5 requirement 4): the mini window's page opens as a tab of the chosen
    /// Space, in that Space's browser and profile, and the mini window closes. The Space becomes
    /// the active one. Can be undone.
    /// - Parameter window: nil for the mini window used last.
    @discardableResult
    func openMiniWindowInSpace(_ window: WindowRef? = nil, space: SpaceID) async throws -> TabRef? {
        try require(.miniWindow)
        defer { refresh() }
        guard let mini = window.flatMap({ ref in miniWindows.first { $0.window == ref } }) ?? (window == nil ? frontMiniWindow : nil)
        else { throw LifeboatError.miniWindowNotFound }
        let target = try self.space(space)
        guard AddressNormalizer.isWebAddress(mini.url), let url = URL(string: mini.url) else {
            throw LifeboatError.invalidAddress(mini.url)
        }
        // Open first, close after: the page is never without a tab.
        let opened = try await session.open(url, in: space, activate: true)
        let doomed = session.allTabs.filter { $0.window == mini.window }.map(\.ref)
        let closed = doomed.isEmpty ? [] : ((try? await session.close(doomed, archiving: nil)) ?? [])
        if document.settings.isEnabled(.spaces) { session.setActiveSpace(space) }
        miniWindowUse[mini.window] = nil
        let session = self.session
        registerBrowserUndo("Open in “\(target.name)”") { [weak self] in
            await session.reopen(closed)
            if let opened { _ = try? await session.close([opened], archiving: nil) }
            self?.refresh()
        }
        return opened
    }

    // MARK: Idle mini windows

    /// The mini windows that have gone unused for the idle period.
    var idleMiniWindows: [MiniWindowState] {
        let settings = document.settings
        guard settings.isEnabled(.miniWindow), settings.miniWindowIdleHours > 0 else { return [] }
        let now = self.now
        return miniWindows.filter { ($0.closesAt ?? .distantFuture) <= now }
    }

    /// Archives and closes every mini window that has gone unused for the idle period (F5
    /// requirement 6). The page is written to the archive first; if the window cannot be closed the
    /// entry is removed again. Returns how many windows were closed.
    @discardableResult
    func closeIdleMiniWindows() async -> Int {
        refresh()
        var count = 0
        for mini in idleMiniWindows {
            let refs = session.allTabs.filter { $0.window == mini.window }.map(\.ref)
            guard !refs.isEmpty else { continue }
            if let closed = try? await session.close(refs, archiving: .miniWindow), !closed.isEmpty {
                count += 1
                miniWindowUse[mini.window] = nil
            }
        }
        if count > 0 {
            refresh()
            await syncArchiveViews()
        }
        return count
    }

    /// Closes a mini window at the user's request. Its page goes to the archive first.
    func closeMiniWindow(_ window: WindowRef) async throws {
        defer { refresh() }
        guard miniWindows.contains(where: { $0.window == window }) else { throw LifeboatError.miniWindowNotFound }
        let refs = session.allTabs.filter { $0.window == window }.map(\.ref)
        let closed = try await session.close(refs, archiving: .miniWindow)
        miniWindowUse[window] = nil
        let session = self.session
        registerBrowserUndo("Close mini window") { [weak self] in
            await session.reopen(closed)
            self?.refresh()
        }
    }

    // MARK: Default browser

    /// Asks macOS whether Lifeboat is the default browser and updates `defaultBrowser`. The app
    /// layer calls this when it comes to the front, because the user may have changed it in
    /// System Settings.
    func refreshDefaultBrowser() async {
        let status = await environment.defaultBrowser.status()
        var state = DefaultBrowserState()
        state.status = status
        switch status {
        case .isDefault:
            break
        case .notDefault(let name):
            let other = name.map { "they open in \($0)" } ?? "they open in another browser"
            state.explanation = "Lifeboat is not your default browser, so it cannot catch links you click in other apps: \(other). "
                + "Make Lifeboat the default browser to have them open in a mini window or follow your link rules."
            state.offersMakeDefault = true
        case .unknown:
            state.explanation = "Lifeboat catches links you click in other apps only while it is your default browser."
            state.offersMakeDefault = true
        }
        assign(\.defaultBrowser, state)
    }

    /// The Make Default button: asks macOS to make Lifeboat the default browser. macOS shows its
    /// own confirmation; `defaultBrowser` is read again afterwards.
    func makeDefaultBrowser() async throws {
        do {
            try await environment.defaultBrowser.makeDefault()
        } catch let error as LifeboatError {
            throw error
        } catch {
            await refreshDefaultBrowser()
            throw LifeboatError.defaultBrowserUnavailable
        }
        await refreshDefaultBrowser()
    }
}
