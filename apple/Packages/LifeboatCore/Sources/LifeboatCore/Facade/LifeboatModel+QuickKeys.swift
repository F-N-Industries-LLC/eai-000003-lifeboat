import BrowserDriverKit
import Foundation

// The quick keys (F7 requirement 8): copy the current tab's address, copy it as a Markdown link,
// and switch to the previously used tab. Also the small pieces of UI state that commands change:
// which panel is showing and whether the sidebar is visible.

/// The tab the user is looking at.
public struct CurrentTab: Equatable, Sendable {
    public var ref: TabRef
    public var title: String
    public var url: String
    /// The Space the tab belongs to. Nil for a mini window's page and for a tab Lifeboat does not
    /// list (an installed web app's window, for example).
    public var spaceId: SpaceID?
    /// The favorite or pinned item the tab is the one tab of.
    public var itemId: ItemID?
    public var isInMiniWindow: Bool
    /// False for a tab Lifeboat can see but does not list. Its address can still be copied.
    public var isListed: Bool

    public var browser: BrowserID { ref.browser }
}

/// A settings pane a command can ask for.
public enum SettingsPane: String, Sendable, CaseIterable {
    case general, browsers, miniWindow, routing, shortcuts, archive, backup, pairing, features
}

/// Why the UI is asked to let the user pick a Space.
public enum SpacePickerPurpose: Equatable, Sendable {
    /// "Open in Space" for this mini window.
    case openMiniWindow(WindowRef)
    case moveTab(TabRef)
}

/// Why the UI is asked to let the user pick an open tab.
public enum TabPickerPurpose: Equatable, Sendable {
    /// "Split with a chosen tab": the tab that gets a partner. `splitCandidates(for:)` lists the choices.
    case splitWith(TabRef)
}

/// A panel the UI shows because a command asked for it. The model only says which; the views are
/// the app layer's.
public enum Panel: Equatable, Sendable {
    case archive
    /// Settings, at a pane when one is named.
    case settings(SettingsPane?)
    /// The small search field of an empty mini window.
    case miniWindowSearch
    /// The editor of a Space (name, colour, icon, browser, profile, archive period).
    case spaceEditor(SpaceID)
    /// A list of Spaces to choose one from. `chooseSpace` finishes it.
    case spacePicker(SpacePickerPurpose)
    /// A list of open tabs to choose one from. `chooseTab` finishes it.
    case tabPicker(TabPickerPurpose)
    case arcImport
    case backupExport
    case backupImport
}

public extension LifeboatModel {
    internal static let sidebarVisibleKey = "sidebarVisible"

    // MARK: The current tab

    /// Works out which tab the user is looking at and keeps the list of recently used tabs.
    internal func refreshCurrentTab() {
        let current = findCurrentTab()
        assign(\.currentTab, current)
        // Forget tabs that are gone.
        var open: Set<TabRef> = []
        for browser in session.connectedBrowserIDs {
            for tab in session.lastSnapshot(of: browser)?.allTabs ?? [] { open.insert(tab.ref) }
        }
        recentTabs.removeAll { !open.contains($0) }
        if let ref = current?.ref, recentTabs.first != ref {
            recentTabs.removeAll { $0 == ref }
            recentTabs.insert(ref, at: 0)
        }
        if recentTabs.count > 200 { recentTabs.removeLast(recentTabs.count - 200) }
    }

    /// Asks the browser the user is in (or, when no browser is known to be in front, every running
    /// connected browser) what it shows now, then works out the current tab again. A browser that
    /// cannot answer leaves its last snapshot standing.
    internal func lookAtBrowsersNow() async {
        if let front = session.frontmostBrowser, session.isConnected(front) {
            await session.lookAgain(front)
        } else {
            for browser in session.connectedBrowserIDs where session.lastSnapshot(of: browser)?.isRunning == true {
                await session.lookAgain(browser)
            }
        }
        refreshCurrentTab()
    }

    private func findCurrentTab() -> CurrentTab? {
        var candidates: [(tab: TabSnapshot, frontAt: Date)] = []
        for browser in session.connectedBrowserIDs {
            guard let snapshot = session.lastSnapshot(of: browser), snapshot.isRunning else { continue }
            // A tab Lifeboat has just brought forward itself is in front, whatever the last look
            // at the browser showed.
            let broughtForward = session.tabBroughtForward(in: browser).flatMap { ref in snapshot.allTabs.first { $0.ref == ref } }
            let frontWindow = snapshot.windows.first(where: \.isFrontmost) ?? snapshot.windows.first
            guard let tab = broughtForward ?? frontWindow?.activeTab else { continue }
            // The browser the app layer reported as frontmost on screen wins outright.
            if browser == session.frontmostBrowser { return makeCurrentTab(tab) }
            candidates.append((tab, session.windows[tab.ref.window]?.lastFrontAt ?? .distantPast))
        }
        // Otherwise the window that came to the front last.
        return candidates.max { $0.frontAt < $1.frontAt }.map { makeCurrentTab($0.tab) }
    }

    private func makeCurrentTab(_ tab: TabSnapshot) -> CurrentTab {
        let live = session.tab(tab.ref)
        return CurrentTab(ref: tab.ref, title: tab.title, url: tab.url, spaceId: live?.spaceId, itemId: live?.itemId,
                          isInMiniWindow: live?.isInMiniWindow ?? false, isListed: live != nil)
    }

    /// The tabs the user looked at, newest first. The first is the current tab.
    var recentlyUsedTabs: [TabRef] { recentTabs }

    // MARK: Copying

    /// Copies the address of the tab the user is looking at, in whichever connected browser is in
    /// front, on any page. Returns what was copied.
    /// The browser is asked what it shows first, so a tab switched or a link followed a moment ago
    /// is the one copied, not what a polling driver last saw.
    @discardableResult
    func copyCurrentTabAddress() async throws -> String {
        try require(.quickKeys)
        await lookAtBrowsersNow()
        guard let tab = currentTab, !tab.url.isEmpty else { throw LifeboatError.noCurrentTab }
        guard environment.pasteboard.write(tab.url) else { throw LifeboatError.clipboardFailed }
        return tab.url
    }

    /// Copies the current tab as a Markdown link: `[title](address)`. Returns what was copied.
    @discardableResult
    func copyCurrentTabAsMarkdownLink() async throws -> String {
        try require(.quickKeys)
        await lookAtBrowsersNow()
        guard let tab = currentTab, !tab.url.isEmpty else { throw LifeboatError.noCurrentTab }
        let link = Self.markdownLink(title: tab.title, url: tab.url)
        guard environment.pasteboard.write(link) else { throw LifeboatError.clipboardFailed }
        return link
    }

    /// `[title](address)`, with whatever would break the link escaped. A page without a title uses
    /// its address as the text.
    static func markdownLink(title: String, url: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var text = ""
        for character in trimmed.isEmpty ? url : trimmed {
            switch character {
            case "\\", "[", "]": text += "\\\(character)"
            case "\n", "\r": text += " "
            default: text.append(character)
            }
        }
        let address = url.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: "(", with: "%28")
            .replacingOccurrences(of: ")", with: "%29").replacingOccurrences(of: "<", with: "%3C")
            .replacingOccurrences(of: ">", with: "%3E")
        return "[\(text)](\(address))"
    }

    // MARK: Previous tab

    /// Switches to the tab that was used before the current one, in whichever browser it is. Its
    /// window and browser come to the front, and its Space becomes the active one. Pressing the key
    /// again goes back.
    @discardableResult
    func switchToPreviousTab() async throws -> TabRef {
        try require(.quickKeys)
        refreshCurrentTab()
        let current = currentTab?.ref
        guard let target = recentTabs.first(where: { $0 != current }) else { throw LifeboatError.noPreviousTab }
        defer { refresh() }
        do {
            try await session.focus(target)
        } catch {
            recentTabs.removeAll { $0 == target }
            throw error
        }
        if let front = session.frontmostBrowser, front != target.browser {
            // The browser of that tab is in front now; the app layer will say so too when macOS
            // reports it. Its state is read first, so the active Space follows the tab just focused.
            await session.refresh(target.browser)
            session.noteFrontmostBrowser(target.browser)
        }
        if let current { recentTabs.removeAll { $0 == current || $0 == target } } else { recentTabs.removeAll { $0 == target } }
        recentTabs.insert(target, at: 0)
        if let current { recentTabs.insert(current, at: 1) }
        return target
    }

    // MARK: Panels and the sidebar

    /// Asks the UI to show a panel.
    func showPanel(_ panel: Panel) {
        self.panel = panel
        if panel == .archive { Task { @MainActor [weak self] in await self?.reloadArchive() } }
    }

    /// The UI reports that the panel was closed.
    func dismissPanel() {
        panel = nil
    }

    /// Finishes a Space picker: carries out what it was shown for with the Space the user chose.
    func chooseSpace(_ space: SpaceID) async throws {
        guard case .spacePicker(let purpose) = panel else { return }
        panel = nil
        switch purpose {
        case .openMiniWindow(let window): try await openMiniWindowInSpace(window, space: space)
        case .moveTab(let tab): try await moveTab(tab, toSpace: space)
        }
    }

    /// Finishes a tab picker: carries out what it was shown for with the tab the user chose.
    func chooseTab(_ tab: TabRef) async throws {
        guard case .tabPicker(let purpose) = panel else { return }
        panel = nil
        switch purpose {
        case .splitWith(let first): try await splitTabs(first, with: tab)
        }
    }

    /// Shows or hides the sidebar. Remembered on this Mac.
    func setSidebarVisible(_ visible: Bool) {
        store.updateDevice { $0.preferences[Self.sidebarVisibleKey] = .bool(visible) }
        refresh()
    }

    func toggleSidebar() {
        setSidebarVisible(!isSidebarVisible)
    }
}
