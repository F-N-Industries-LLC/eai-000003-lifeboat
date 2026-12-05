import BrowserDriverKit
import Foundation

// Spaces (F3): create, rename, reorder, recolour, icon, delete with undo, home browser and
// profile, switching, and moving tabs between Spaces.

public extension LifeboatModel {
    /// The colours offered for a new Space, in order.
    static let spacePalette = ArcSidebarParser.fallbackPalette
    /// How long deleting a Space can be undone.
    static let spaceDeletionUndoWindow: TimeInterval = 10

    var activeSpace: Space? { spaces.first { $0.id == activeSpaceID } }

    /// The browser a new Space or an imported Space uses when the user has not chosen: the first
    /// connected browser, else the first installed one, else Chrome.
    var defaultHomeBrowser: BrowserID {
        document.settings.connectedBrowsers.first
            ?? connections.first(where: { $0.hasDriver && $0.isInstalled })?.id ?? .chrome
    }

    // MARK: Creating and editing

    @discardableResult
    func createSpace(name: String, color: String? = nil, icon: String? = nil, homeBrowser: BrowserID? = nil,
                     profile: String? = nil, archivePeriod: ArchivePeriod = .hours12) throws -> Space {
        try require(.spaces)
        return try makeSpace(name: name, color: color, icon: icon, homeBrowser: homeBrowser, profile: profile,
                             archivePeriod: archivePeriod, options: .standard)
    }

    internal func makeSpace(name: String, color: String?, icon: String?, homeBrowser: BrowserID?, profile: String?,
                            archivePeriod: ArchivePeriod, options: TransactionOptions) throws -> Space {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LifeboatError.emptyName }
        let browser = homeBrowser ?? defaultHomeBrowser
        var space = Space(name: trimmed, color: try validColor(color) ?? Self.spacePalette[document.spaces.count % Self.spacePalette.count],
                          icon: normalizedIcon(icon), homeBrowser: browser, order: document.nextSpaceOrder)
        space.archivePeriod = archivePeriod
        if let profile {
            guard session.capabilities(of: browser)?.profiles == true else { throw LifeboatError.profilesNotSupported(browser) }
            space.profile = profile
            space.profileName = session.connection(for: browser)?.profiles.first { $0.directory == profile }?.name
        }
        try edit("Create Space “\(trimmed)”", options: options) { $0.spaces.append(space) }
        session.ensureActiveSpace()
        refresh()
        return document.space(space.id) ?? space
    }

    func renameSpace(_ id: SpaceID, to name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LifeboatError.emptyName }
        try updateSpace(id, "Rename Space") { $0.name = trimmed }
    }

    /// `color` is `#RRGGBB`.
    func setSpaceColor(_ id: SpaceID, to color: String) throws {
        guard let valid = try validColor(color) else { return }
        try updateSpace(id, "Change Space colour") { $0.color = valid }
    }

    /// `icon` is one emoji, `symbol:<name>`, or nil for none.
    func setSpaceIcon(_ id: SpaceID, to icon: String?) throws {
        try updateSpace(id, "Change Space icon") { $0.icon = self.normalizedIcon(icon) }
    }

    func setSpaceArchivePeriod(_ id: SpaceID, to period: ArchivePeriod) throws {
        try updateSpace(id, "Change archive period") { $0.archivePeriod = period }
    }

    /// Changes a Space's home browser. A profile is kept only if the new browser can target it;
    /// pass one to set it at the same time.
    func setSpaceHomeBrowser(_ id: SpaceID, to browser: BrowserID, profile: String? = nil) throws {
        let supportsProfiles = session.capabilities(of: browser)?.profiles == true
        if profile != nil, !supportsProfiles { throw LifeboatError.profilesNotSupported(browser) }
        let profileName = profile.flatMap { directory in
            session.connection(for: browser)?.profiles.first { $0.directory == directory }?.name
        }
        try updateSpace(id, "Change home browser") { space in
            if space.homeBrowser != browser || profile != nil || !supportsProfiles {
                space.profile = profile
                space.profileName = profileName
            }
            space.homeBrowser = browser
        }
    }

    /// Ties a Space to a profile of its home browser, or to none. Refused for a browser that cannot
    /// target profiles (a Safari profile is never offered).
    func setSpaceProfile(_ id: SpaceID, to directory: String?) throws {
        let browser = try space(id).homeBrowser
        if directory != nil, session.capabilities(of: browser)?.profiles != true {
            throw LifeboatError.profilesNotSupported(browser)
        }
        let name = directory.flatMap { wanted in session.connection(for: browser)?.profiles.first { $0.directory == wanted }?.name }
        try updateSpace(id, "Change profile") {
            $0.profile = directory
            $0.profileName = name
        }
    }

    /// What to show for the profile setting of a Space: the picker, or a note saying why there is none.
    func profileChoice(forSpace id: SpaceID) -> ProfileChoice {
        guard let space = document.space(id) else { return ProfileChoice(isOffered: false, profiles: [], selected: nil, note: nil) }
        var choice = profileChoice(forBrowser: space.homeBrowser)
        choice.selected = choice.isOffered ? space.profile : nil
        return choice
    }

    func profileChoice(forBrowser browser: BrowserID) -> ProfileChoice {
        guard let connection = session.connection(for: browser), connection.hasDriver else {
            return ProfileChoice(isOffered: false, profiles: [], selected: nil,
                                 note: "\(BrowserCatalog.displayName(for: browser)) is not available on this Mac.")
        }
        guard connection.descriptor.capabilities.profiles else {
            return ProfileChoice(isOffered: false, profiles: [], selected: nil,
                                 note: "\(connection.descriptor.displayName) profiles cannot be targeted.")
        }
        return ProfileChoice(isOffered: true, profiles: connection.profiles, selected: nil, note: nil)
    }

    /// Moves a Space to a position in the list, counting from 0.
    func moveSpace(_ id: SpaceID, toIndex index: Int) throws {
        try require(.spaces)
        _ = try space(id)
        var order = document.sortedSpaces.map(\.id).filter { $0 != id }
        order.insert(id, at: max(0, min(index, order.count)))
        try edit("Reorder Spaces") { draft in
            for spaceIndex in draft.spaces.indices {
                if let position = order.firstIndex(of: draft.spaces[spaceIndex].id) {
                    draft.spaces[spaceIndex].order = Double(position + 1)
                }
            }
        }
    }

    private func updateSpace(_ id: SpaceID, _ title: String, _ change: (inout Space) -> Void) throws {
        try require(.spaces)
        _ = try space(id)
        try edit(title) { draft in
            guard let index = draft.spaces.firstIndex(where: { $0.id == id }) else { throw LifeboatError.spaceNotFound }
            change(&draft.spaces[index])
        }
    }

    internal func validColor(_ color: String?) throws -> String? {
        guard let color else { return nil }
        let value = color.trimmingCharacters(in: .whitespaces).uppercased()
        guard value.utf8.count == 7, value.hasPrefix("#"), value.dropFirst().allSatisfy(\.isHexDigit) else {
            throw LifeboatError.invalidMove("“\(color)” is not a colour of the form #RRGGBB.")
        }
        return value
    }

    internal func normalizedIcon(_ icon: String?) -> String? {
        let trimmed = icon?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty ?? true) ? nil : trimmed
    }

    // MARK: Deleting

    /// Deletes a Space. Its open tabs are written to the archive first and then closed; its pinned
    /// items and folders go with it. Undo is offered for 10 seconds and brings back the Space, its
    /// items and its tabs.
    func deleteSpace(_ id: SpaceID) async throws {
        try require(.spaces)
        let doomed = try space(id)
        let wasActive = session.activeSpaceID == id
        let itemIDs = Set(document.items.filter { $0.spaceId == id }.map(\.id))

        // Never lose a tab: archive, then close. A tab of a favorite that still shows the
        // favorite's address stays reachable through the favorite, so it is closed without an entry.
        let spaceTabs = session.tabs(in: id)
        let kept = spaceTabs.filter { tab in
            (tab.itemId.map { !itemIDs.contains($0) } ?? false) && session.restsOnItem(tab)
        }
        let archived = spaceTabs.filter { tab in !kept.contains(tab) }
        var closed = try await closeIfAny(archived.map(\.ref), archiving: .spaceDeleted)
        closed += try await closeIfAny(kept.map(\.ref), archiving: nil)
        let waiting = session.parked.filter { $0.spaceId == id }
        let waitingEntries = try await session.archiveParkedTabs(waiting.map(\.id), reason: .spaceDeleted)

        let result = try edit("Delete Space “\(doomed.name)”",
                              options: TransactionOptions(undoExpiresAfter: Self.spaceDeletionUndoWindow)) { draft in
            draft.spaces.removeAll { $0.id == id }
            draft.items.removeAll { $0.spaceId == id }
        }
        if let undoID = result.undoID {
            let session = self.session
            let archive = self.archive
            store.undoStack.attach(to: undoID) { [weak self] in
                await session.reopen(closed)
                session.restoreParkedTabs(waiting)
                try? await archive.remove(ids: waitingEntries.map(\.id))
                if wasActive { session.setActiveSpace(id) }
                self?.refresh()
            }
        }
        session.ensureActiveSpace()
        refresh()
    }

    private func closeIfAny(_ refs: [TabRef], archiving reason: ArchiveReason?) async throws -> [ClosedTab] {
        refs.isEmpty ? [] : try await session.close(refs, archiving: reason)
    }

    // MARK: Switching

    /// Switches to a Space: the sidebar shows only its tabs, the tabs that were waiting for it are
    /// reopened, and its browser window comes to the front.
    func activateSpace(_ id: SpaceID) async throws {
        try require(.spaces)
        defer { refresh() }
        try await session.enterSpace(id)
    }

    func activateNextSpace() async throws {
        try await activateNeighbour(offset: 1)
    }

    func activatePreviousSpace() async throws {
        try await activateNeighbour(offset: -1)
    }

    /// Switches to the Space at a position, counting from 1 (the "Space 1 to 9" shortcuts). Does
    /// nothing when there is no Space at that position.
    func activateSpace(number: Int) async throws {
        let ordered = document.sortedSpaces
        guard number >= 1, number <= ordered.count else { return }
        try await activateSpace(ordered[number - 1].id)
    }

    private func activateNeighbour(offset: Int) async throws {
        let ordered = document.sortedSpaces
        guard !ordered.isEmpty else { return }
        let current = ordered.firstIndex { $0.id == session.activeSpaceID } ?? 0
        var next = current + offset
        if document.settings.spaceWrapAround {
            next = (next % ordered.count + ordered.count) % ordered.count
        } else {
            // Without wrap-around the ends are ends: going past the last Space stays on it.
            next = min(max(0, next), ordered.count - 1)
        }
        guard ordered[next].id != session.activeSpaceID else { return }
        try await activateSpace(ordered[next].id)
    }

    /// The app layer reports which browser's window is frontmost on screen (nil for none), so the
    /// active Space can follow the window the user brought forward.
    func noteFrontmostBrowser(_ browser: BrowserID?) {
        session.noteFrontmostBrowser(browser)
        refresh()
    }

    // MARK: Moving tabs between Spaces

    /// Moves an open tab to another Space. If that Space uses the same browser and profile, the tab
    /// simply changes owner. Otherwise the page is reopened in the other Space's browser and the
    /// original tab is closed.
    func moveTab(_ ref: TabRef, toSpace id: SpaceID) async throws {
        try require(.spaces)
        let target = try space(id)
        guard let undo = try await relocate(ref, to: target) else { return }
        registerBrowserUndo("Move tab to “\(target.name)”") { [weak self] in
            await undo()
            self?.refresh()
        }
    }

    /// Moves one tab to a Space and returns what puts it back, or nil when it was there already.
    /// The caller registers the undo, so that moving several tabs is one action.
    internal func relocate(_ ref: TabRef, to target: Space) async throws -> (@MainActor @Sendable () async -> Void)? {
        guard let tab = session.tab(ref) else { throw LifeboatError.tabNotFound }
        let id = target.id
        guard tab.spaceId != id else { return nil }
        let targetProfile = (session.capabilities(of: target.homeBrowser)?.profiles ?? false) ? target.profile : nil
        let sameProfile = targetProfile == nil || session.knownProfile(of: ref) == targetProfile
        let previousSpace = tab.spaceId
        let session = self.session

        if tab.browser == target.homeBrowser, sameProfile {
            // A pinned item belongs to its Space, so a tab that changes Space is no longer its tab.
            if let itemID = tab.itemId, document.item(itemID)?.kind != .favorite { session.link(ref, to: nil) }
            session.assign(ref, to: id)
            return {
                if let previousSpace { session.assign(ref, to: previousSpace) }
                if let itemID = tab.itemId { session.link(ref, to: itemID) }
            }
        }
        guard let url = URL(string: tab.url), AddressNormalizer.isWebAddress(tab.url) else {
            throw LifeboatError.invalidAddress(tab.url)
        }
        // Open first, close after: the page is never without a tab.
        let reopened = try await session.open(url, in: id, activate: false, restoring: (tab.customTitle, tab.lastViewed))
        let closed = try await session.close([ref], archiving: nil)
        return {
            await session.reopen(closed)
            if let reopened { _ = try? await session.close([reopened], archiving: nil) }
        }
    }
}
