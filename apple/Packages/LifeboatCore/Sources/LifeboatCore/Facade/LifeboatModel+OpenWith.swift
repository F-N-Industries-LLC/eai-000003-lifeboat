import BrowserDriverKit
import Foundation

// Open in another browser (build document X3): any open tab, favorite, pinned item or archive
// entry can be opened in any other connected browser, and in a named profile of a Chromium
// browser. The same list, with the mini window first, is what Option+Return shows in the command bar.

/// A panel one of the section X features asks the UI to show.
public enum AuxiliaryPanel: Equatable, Sendable {
    /// Choose a bookmarks file and a Space to import it into. `beginBookmarksImport` continues.
    case bookmarksImport
    /// Choose a search-spaces file. `beginSearchSpacesImport` continues.
    case searchSpacesImport
    /// The diagnostics log as text (`diagnosticsLogText()`), with a button for `revealDiagnosticsLog()`.
    case diagnosticsLog
}

/// What "Open With" is asked about.
public enum OpenWithSubject: Hashable, Sendable {
    case tab(TabRef)
    /// A favorite or pinned item.
    case item(ItemID)
    case archiveEntry(String)
    /// An address that is nothing yet: what the user typed into the command bar.
    case address(String)
}

/// Where "Open With" can send a page.
public enum OpenWithTarget: Hashable, Sendable {
    case miniWindow
    /// A connected browser, in whichever of its profiles was used last.
    case browser(BrowserID)
    /// A named profile of a Chromium browser.
    case profile(browser: BrowserID, directory: String)

    public var browser: BrowserID? {
        switch self {
        case .miniWindow: return nil
        case .browser(let browser): return browser
        case .profile(let browser, _): return browser
        }
    }
}

/// One row of the "Open With" list.
public struct OpenWithChoice: Identifiable, Equatable, Sendable {
    public var target: OpenWithTarget
    /// "Mini window", "Safari", "Google Chrome: Work".
    public var title: String
    /// A second line where one helps: the mini window's browser, or the profile's directory.
    public var detail: String?
    public var accessibilityLabel: String

    public var id: String {
        switch target {
        case .miniWindow: return "miniWindow"
        case .browser(let browser): return "browser:\(browser.rawValue)"
        case .profile(let browser, let directory): return "profile:\(browser.rawValue):\(directory)"
        }
    }
}

/// The "Open With" chooser while it shows.
public struct OpenWithMenu: Equatable, Sendable {
    public var subject: OpenWithSubject
    /// What is being opened, as the list's heading names it.
    public var title: String
    public var choices: [OpenWithChoice]
    /// The index in `choices` of the highlighted row.
    public var selection: Int
    /// True when the chooser was opened from the command bar, which closes when a choice is made.
    public var isFromCommandBar: Bool
    /// Whether the mini window is among the choices. It stays so while the list is kept current.
    public var includesMiniWindow = true

    public var selectedChoice: OpenWithChoice? { choices.indices.contains(selection) ? choices[selection] : nil }
}

public extension LifeboatModel {
    // MARK: Auxiliary panels

    /// Asks the UI to show one of the section X panels.
    func showAuxiliaryPanel(_ panel: AuxiliaryPanel) {
        auxiliaryPanel = panel
    }

    /// The UI reports that the panel was closed.
    func dismissAuxiliaryPanel() {
        auxiliaryPanel = nil
    }

    // MARK: The choices

    /// Where `subject` can be opened: the mini window (when mini windows are on), then every
    /// connected browser, each followed by its profiles when it is a Chromium browser with more
    /// than one. The browser a tab or item is already in is left out, since it is there already;
    /// its profiles stay, except the one it is known to be in. A Safari profile is never offered.
    func openWithChoices(for subject: OpenWithSubject, includingMiniWindow: Bool = true) -> [OpenWithChoice] {
        guard document.settings.isEnabled(.openInBrowser) else { return [] }
        var choices: [OpenWithChoice] = []
        let mini = miniWindowSettings
        if includingMiniWindow, mini.isEnabled, mini.browser != nil {
            let detail = mini.browserName.map { "in \($0)" }
            choices.append(OpenWithChoice(target: .miniWindow, title: "Mini window", detail: detail,
                                          accessibilityLabel: "Open in a mini window" + (detail.map { " \($0)" } ?? "")))
        }
        let home = homeOf(subject)
        let connected = session.connections.filter(\.isConnected)
        let order = document.settings.connectedBrowsers
        let sorted = connected.sorted { a, b in
            (order.firstIndex(of: a.id) ?? Int.max) < (order.firstIndex(of: b.id) ?? Int.max)
        }
        for connection in sorted {
            let name = connection.descriptor.displayName
            if connection.id != home?.browser {
                choices.append(OpenWithChoice(target: .browser(connection.id), title: name, detail: nil,
                                              accessibilityLabel: "Open in \(name)"))
            }
            guard session.capabilities(of: connection.id)?.profiles ?? false, connection.profiles.count > 1 else { continue }
            for profile in connection.profiles {
                // The profile the page is in already is left out. When that profile is not known,
                // every profile is offered: opening in one of them is still a real choice.
                if connection.id == home?.browser, let current = home?.profile, profile.directory == current { continue }
                choices.append(OpenWithChoice(target: .profile(browser: connection.id, directory: profile.directory),
                                              title: "\(name): \(profile.name)", detail: profile.directory,
                                              accessibilityLabel: "Open in \(name), profile \(profile.name)"))
            }
        }
        return choices
    }

    /// The browser, and the profile when it is known, that a tab or an item lives in now.
    private func homeOf(_ subject: OpenWithSubject) -> (browser: BrowserID, profile: String?)? {
        switch subject {
        case .tab(let ref):
            guard session.tab(ref) != nil || currentTab?.ref == ref else { return nil }
            return (ref.browser, session.knownProfile(of: ref))
        case .item(let id):
            if let tab = session.tab(linkedTo: id) { return (tab.browser, session.knownProfile(of: tab.ref)) }
            guard let space = document.item(id)?.spaceId.flatMap({ document.space($0) }) else { return nil }
            return (space.homeBrowser, space.profile)
        case .archiveEntry, .address:
            return nil
        }
    }

    /// The address and the name of what "Open With" is asked about.
    internal func resolve(_ subject: OpenWithSubject) async throws -> (address: String, title: String) {
        switch subject {
        case .tab(let ref):
            if let tab = session.tab(ref) { return (tab.url, tab.displayTitle) }
            if let current = currentTab, current.ref == ref { return (current.url, current.title.isEmpty ? current.url : current.title) }
            throw LifeboatError.tabNotFound
        case .item(let id):
            let item = try item(id)
            guard let address = item.url else { throw LifeboatError.invalidAddress(item.displayTitle) }
            return (address, item.displayTitle)
        case .archiveEntry(let id):
            let entry: ArchiveEntry?
            do {
                entry = try await archiveStore.entry(id: id)
            } catch {
                throw LifeboatError.archiveUnavailable(String(describing: error))
            }
            guard let entry else { throw LifeboatError.archiveEntryNotFound }
            return (entry.url, entry.title.isEmpty ? entry.url : entry.title)
        case .address(let address):
            return (address, address)
        }
    }

    // MARK: Opening

    /// Opens `subject` at `target`. The page it came from stays where it is: this opens a second
    /// copy elsewhere. The routing rules are not consulted, because the user named the place. One
    /// Undo closes what was opened.
    @discardableResult
    func open(_ subject: OpenWithSubject, with target: OpenWithTarget) async throws -> LinkOutcome {
        try require(.openInBrowser)
        let resolved = try await resolve(subject)
        let outcomes = try await openAddresses([resolved.address], with: target, undoTitle: "Open “\(resolved.title)” in \(title(of: target))")
        guard let outcome = outcomes.first else { throw LifeboatError.invalidAddress(resolved.address) }
        return outcome
    }

    /// The name of a target, as an Undo title and a hint word it.
    internal func title(of target: OpenWithTarget) -> String {
        switch target {
        case .miniWindow: return "a mini window"
        case .browser(let browser):
            return session.connection(for: browser)?.descriptor.displayName ?? BrowserCatalog.displayName(for: browser)
        case .profile(let browser, let directory):
            let connection = session.connection(for: browser)
            let name = connection?.profiles.first { $0.directory == directory }?.name ?? directory
            return "\(connection?.descriptor.displayName ?? BrowserCatalog.displayName(for: browser)), profile \(name)"
        }
    }

    /// Opens several addresses at one target as one action with one Undo.
    internal func openAddresses(_ addresses: [String], with target: OpenWithTarget, undoTitle: String) async throws -> [LinkOutcome] {
        defer { refresh() }
        var urls: [URL] = []
        for address in addresses {
            let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
            guard AddressNormalizer.isWebAddress(trimmed), let url = URL(string: trimmed) else {
                throw LifeboatError.invalidAddress(address)
            }
            urls.append(url)
        }
        let destination: RouteDestination
        switch target {
        case .miniWindow:
            try require(.miniWindow)
            guard document.settings.miniWindowEnabled else { throw LifeboatError.moduleDisabled(.miniWindow) }
            destination = .miniWindow
        case .browser(let browser):
            destination = .browser(browser)
        case .profile(let browser, let directory):
            guard session.capabilities(of: browser)?.profiles ?? false else { throw LifeboatError.profilesNotSupported(browser) }
            destination = .profile(browser: browser, directory: directory)
        }
        var outcomes: [LinkOutcome] = []
        var firstError: (any Error)?
        for url in urls {
            do {
                outcomes.append(try await deliver(url, to: destination, decision: RouteDecision(ruleID: nil, destination: destination),
                                                  note: nil))
            } catch {
                firstError = firstError ?? error
            }
        }
        if outcomes.isEmpty, let firstError { throw firstError }
        let place: DiagnosticCode
        switch target {
        case .miniWindow: place = "miniWindow"
        case .browser: place = "browser"
        case .profile: place = "profile"
        }
        var fields = [DiagnosticField(.count, .count(outcomes.count)), DiagnosticField(.place, .code(place))]
        if let browser = target.browser { fields.append(DiagnosticField(.browser, .browser(browser))) }
        diagnostics.record(.openedWith, fields)

        let opened = outcomes.compactMap(\.tab)
        if !opened.isEmpty {
            let session = self.session
            registerBrowserUndo(undoTitle) { [weak self] in
                // These are copies: the pages are still open where they came from, so closing
                // the copies loses nothing and needs no archive entry.
                let tabs = opened.filter { session.tab($0) != nil }
                if !tabs.isEmpty { _ = try? await session.close(tabs, archiving: nil) }
                self?.refresh()
            }
        }
        return outcomes
    }

    // MARK: The chooser

    /// Shows the chooser for a tab, an item, an archive entry or an address. Throws when there is
    /// nowhere else to open it.
    func beginOpenWith(_ subject: OpenWithSubject, includingMiniWindow: Bool = true) throws {
        try require(.openInBrowser)
        let choices = openWithChoices(for: subject, includingMiniWindow: includingMiniWindow)
        guard !choices.isEmpty else { throw LifeboatError.commandUnavailable("Open With") }
        openWithMenu = OpenWithMenu(subject: subject, title: displayName(of: subject), choices: choices, selection: 0,
                                    isFromCommandBar: false, includesMiniWindow: includingMiniWindow)
    }

    private func displayName(of subject: OpenWithSubject) -> String {
        switch subject {
        case .tab(let ref):
            if let tab = session.tab(ref) { return tab.displayTitle }
            return currentTab.flatMap { $0.ref == ref ? ($0.title.isEmpty ? $0.url : $0.title) : nil } ?? "this tab"
        case .item(let id): return document.item(id)?.displayTitle ?? "this item"
        case .archiveEntry: return "this archived page"
        case .address(let address): return address
        }
    }

    /// Option+Return in the command bar (X3): shows the chooser for the highlighted row, the mini
    /// window first. Returns false, and shows nothing, for a row that has no address (an action, a
    /// Space) or when the command bar is closed.
    @discardableResult
    func beginCommandBarOpenWith() throws -> Bool {
        guard commandBar.isOpen, let result = commandBar.selectedResult else { return false }
        let subject: OpenWithSubject
        var title = result.title
        switch result.target {
        case .tab(let ref): subject = .tab(ref)
        case .parkedTab(let id):
            guard let parked = session.parked.first(where: { $0.id == id }) else { return false }
            subject = .address(parked.url)
        case .item(let id): subject = .item(id)
        case .archiveEntry(let id): subject = .archiveEntry(id)
        case .openAddress(let url):
            subject = .address(url.absoluteString)
            // A bookmark or history row keeps its own title; a typed address is its own name.
            if result.section == .web { title = url.absoluteString }
        case .searchWeb(let words, let url):
            subject = .address(url.absoluteString)
            title = "Search for “\(words)”"
        case .command, .space: return false
        }
        try require(.openInBrowser)
        let choices = openWithChoices(for: subject)
        guard !choices.isEmpty else { return false }
        openWithMenu = OpenWithMenu(subject: subject, title: title, choices: choices, selection: 0, isFromCommandBar: true)
        return true
    }

    /// Arrow keys in the chooser: moves the highlight, stopping at either end.
    func moveOpenWithSelection(by offset: Int) {
        guard var menu = openWithMenu, !menu.choices.isEmpty else { return }
        menu.selection = min(max(0, menu.selection + offset), menu.choices.count - 1)
        openWithMenu = menu
    }

    /// Highlights a row of the chooser, for the pointer.
    func selectOpenWithChoice(id: String) {
        guard var menu = openWithMenu, let index = menu.choices.firstIndex(where: { $0.id == id }) else { return }
        menu.selection = index
        openWithMenu = menu
    }

    /// Return in the chooser: opens at the highlighted row. The chooser closes, and so does the
    /// command bar when the chooser came from it.
    @discardableResult
    func commitOpenWith() async throws -> LinkOutcome? {
        guard let menu = openWithMenu, let choice = menu.selectedChoice else { return nil }
        openWithMenu = nil
        if menu.isFromCommandBar { closeCommandBar() }
        return try await open(menu.subject, with: choice.target)
    }

    /// Escape in the chooser: it closes and nothing else happens. The command bar stays as it was.
    func cancelOpenWith() {
        openWithMenu = nil
    }

    /// Keeps the chooser true while it shows: a browser that was disconnected leaves the list.
    internal func refreshOpenWithMenu() {
        guard var menu = openWithMenu else { return }
        let selected = menu.selectedChoice?.id
        let choices = openWithChoices(for: menu.subject, includingMiniWindow: menu.includesMiniWindow)
        guard choices != menu.choices else { return }
        if choices.isEmpty {
            openWithMenu = nil
            return
        }
        menu.choices = choices
        menu.selection = selected.flatMap { id in choices.firstIndex { $0.id == id } } ?? min(menu.selection, choices.count - 1)
        openWithMenu = menu
    }
}
