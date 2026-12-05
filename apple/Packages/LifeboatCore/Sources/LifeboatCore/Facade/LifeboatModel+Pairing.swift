import BrowserDriverKit
import Foundation

// Pairing with the browser extension (E6) as the UI sees it: who is asking to pair, who is paired,
// and what only a paired extension can show or do (tab groups, playing tabs, Peek, Split View,
// Boost switches).

/// An extension asking to pair. The UI asks the user `question` once and answers with
/// `confirmPairing` or `declinePairing`.
public struct PairingRequest: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var browser: BrowserID
    public var browserName: String
    /// The profile's name or e-mail address, when the extension knows it.
    public var profileHint: String?
    public var extensionVersion: String
    /// "Pair Lifeboat with its extension in Google Chrome?"
    public var question: String
}

/// An extension that is connected and paired right now.
public struct PairedExtension: Identifiable, Equatable, Sendable {
    public var id: UUID
    /// The id of the pair's record, for `unpair`.
    public var pairID: String
    public var browser: BrowserID
    public var browserName: String
    public var profileHint: String?
    public var extensionVersion: String
    public var capabilities: ExtensionCapabilities
    /// True once its tabs arrive as they change and its browser is no longer polled.
    public var isLive: Bool
}

/// A pair this Mac remembers, whether or not its extension is connected now.
public struct KnownPair: Identifiable, Equatable, Sendable {
    public var id: String
    public var browser: BrowserID
    public var browserName: String
    public var profileHint: String?
    public var pairedAt: Date?
    public var isConnected: Bool
}

public struct PairingState: Equatable, Sendable {
    /// True while the app is listening for extensions.
    public var isListening = false
    public var socketPath: String?
    public var requests: [PairingRequest] = []
    public var extensions: [PairedExtension] = []
    public var knownPairs: [KnownPair] = []
    /// Why pairing is not working, when it is not.
    public var lastError: String?

    public init() {}
}

/// What the paired extension of one browser adds there. A false value means the control is
/// hidden or labelled as unavailable (constitution principle 5).
public struct ExtensionFeatures: Equatable, Sendable {
    public var tabGroups = false
    public var splitView = false
    public var peek = false
    public var boosts = false
    /// Boosts with JavaScript need the browser's user-scripts permission.
    public var boostScripts = false
    public var media = false
    public var moveTabs = false
    public var sidePanel = false
    /// Commands this browser's extension has answered "unsupported" to.
    public var unsupportedCommands: Set<String> = []
}

/// Something playing in a tab of a paired browser.
public struct MediaPlayer: Identifiable, Equatable, Sendable {
    public var browser: BrowserID
    /// The extension's own number for the tab.
    public var tabID: Int
    /// The tab, when it is one Lifeboat sees.
    public var tab: TabRef?
    public var title: String
    public var artist: String?
    public var isPlaying: Bool
    public var isMuted: Bool
    public var hasNext: Bool
    public var hasPrevious: Bool
    public var canPictureInPicture: Bool
    public var isInPictureInPicture: Bool

    public var id: String { "\(browser.rawValue)/\(tabID)" }
}

public extension LifeboatModel {
    // MARK: Listening

    /// The socket the app listens on, from `environment.pairingSocket`. Nil when listening is off.
    var pairingSocketPath: String? {
        switch environment.pairingSocket {
        case .inDataDirectory: return store.directory.appendingPathComponent(PairingProtocol.socketFileName).path
        case .path(let path): return path
        case .disabled: return nil
        }
    }

    /// Starts listening for extensions. `start()` calls this; it does nothing while the pairing
    /// feature is switched off or the socket is disabled. A problem is reported in `pairing.lastError`.
    func startPairing() {
        guard pairingService == nil, document.settings.isEnabled(.pairing), let path = pairingSocketPath else {
            refresh()
            return
        }
        let service = PairingService(model: self)
        pairingService = service
        service.start(path: path)
        refresh()
    }

    /// Stops listening and lets every extension go. Each browser goes back to being polled, with
    /// everything Lifeboat knows about its tabs kept.
    func stopPairing() async {
        guard let service = pairingService else { return }
        await service.stop()
        pairingService = nil
        refresh()
    }

    /// Called when the document changes: switching the pairing feature off lets every extension go
    /// and stops listening; switching it on again starts listening.
    internal func followPairingSwitch() {
        guard listensForExtensions else { return }
        let wanted = document.settings.isEnabled(.pairing) && pairingSocketPath != nil
        if wanted, pairingService == nil, !pairingIsStopping {
            startPairing()
        } else if !wanted, pairingService != nil, !pairingIsStopping {
            pairingIsStopping = true
            Task { @MainActor [weak self] in
                await self?.stopPairing()
                self?.pairingIsStopping = false
                self?.followPairingSwitch()
            }
        }
    }

    internal func refreshPairedState(settings: Settings) {
        guard let service = pairingService else {
            assign(\.pairing, PairingState())
            assign(\.mediaPlayers, [])
            assign(\.tabGroups, [])
            assign(\.tabDetails, [:])
            assign(\.extensionFeatures, [:])
            return
        }
        var state = PairingState()
        state.isListening = service.listeningPath != nil
        state.socketPath = service.listeningPath
        state.requests = service.requests
        state.extensions = service.pairedExtensions
        state.knownPairs = service.knownPairs
        state.lastError = service.lastError
        assign(\.pairing, state)

        var groups: [TabGroup] = []
        var details: [TabRef: PairedTabDetails] = [:]
        var features: [BrowserID: ExtensionFeatures] = [:]
        for (browser, driver) in service.liveDrivers.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            let capabilities = service.capabilities(of: browser) ?? ExtensionCapabilities()
            let refused = service.unsupported(in: browser)
            var feature = ExtensionFeatures()
            feature.tabGroups = capabilities.tabGroups
            feature.splitView = capabilities.splitView && settings.isEnabled(.splitView) && !refused.contains(PairingCommand.splitCreate)
            feature.peek = settings.isEnabled(.peek) && !refused.contains(PairingCommand.peekOpen)
            feature.boosts = settings.isEnabled(.boosts) && !refused.contains(PairingCommand.boostsSetEnabled)
            feature.boostScripts = feature.boosts && capabilities.userScripts
            feature.media = settings.isEnabled(.media) && !refused.contains(PairingCommand.mediaControl)
            feature.moveTabs = capabilities.tabsMove && !refused.contains(PairingCommand.tabsMove)
            feature.sidePanel = capabilities.sidePanel
            feature.unsupportedCommands = refused
            features[browser] = feature
            if feature.tabGroups { groups += driver.tabGroups }
            details.merge(driver.tabDetails) { first, _ in first }
        }
        assign(\.tabGroups, groups)
        assign(\.tabDetails, details)
        assign(\.extensionFeatures, features)
        assign(\.mediaPlayers, settings.isEnabled(.media) ? service.allPlayers : [])
    }

    // MARK: The handshake

    /// The user answered yes to a pairing request. The extension is paired from now on without
    /// being asked again, its browser is connected if it was not, and the two copies of the data
    /// are merged.
    func confirmPairing(_ request: UUID) throws {
        try require(.pairing)
        guard let service = pairingService else { throw LifeboatError.pairingRequestNotFound }
        try service.confirm(request)
    }

    /// The user answered no. The extension stops asking until the user asks again from its settings.
    func declinePairing(_ request: UUID) throws {
        guard let service = pairingService else { throw LifeboatError.pairingRequestNotFound }
        try service.decline(request)
    }

    /// Forgets a pair (`KnownPair.id` or `PairedExtension.pairID`). Both sides keep all their data
    /// and work alone; the browser goes back to being polled.
    func unpair(_ pairID: String) async {
        await pairingService?.unpair(key: pairID)
        refresh()
    }

    /// True while a browser's tabs come from its paired extension.
    func isPaired(_ browser: BrowserID) -> Bool {
        pairingService?.isPaired(browser) ?? false
    }

    /// Applies what merging with a paired extension decided. A Space the merge deletes has its
    /// open tabs written to the archive before it goes, so nothing is deleted without an archive
    /// entry (E6 requirement 6). The change keeps the records' own times and is not an undo step:
    /// it is the other copy's edit, not this user's action here.
    internal func applyPairedMerge(_ plan: ImportPlan) async throws {
        for spaceID in plan.tombstonedSpaceIDs {
            let refs = session.tabs(in: spaceID).map(\.ref)
            if !refs.isEmpty { _ = try await session.close(refs, archiving: .spaceDeleted) }
            let waiting = session.parked.filter { $0.spaceId == spaceID }
            _ = try await session.archiveParkedTabs(waiting.map(\.id), reason: .spaceDeleted)
        }
        if plan.result.serialized() != document.serialized() {
            try edit("Sync with the browser extension", options: TransactionOptions(undoable: false, stampsUpdatedAt: false)) { draft in
                let version = draft.version
                draft = plan.result
                draft.version = version
            }
        }
        await session.syncConnectionsWithSettings()
        session.ensureActiveSpace()
        refresh()
    }

    // MARK: What only the extension can do

    private func service(for browser: BrowserID) throws -> PairingService {
        guard let service = pairingService, service.isPaired(browser) else { throw LifeboatError.notPaired(browser) }
        return service
    }

    private func wireID(_ tab: TabRef) throws -> Int64 {
        guard let number = Int64(tab.id) else { throw LifeboatError.tabNotFound }
        return number
    }

    /// Play, pause, mute, skip or picture-in-picture for something playing (`MediaPlayer.id`).
    func controlMedia(_ playerID: String, _ action: MediaAction) async throws {
        try require(.media)
        guard let player = mediaPlayers.first(where: { $0.id == playerID }) else { throw LifeboatError.tabNotFound }
        let service = try service(for: player.browser)
        _ = try await service.command(PairingCommand.mediaControl,
                                      ["tabId": .int(Int64(player.tabID)), "action": .string(action.rawValue)],
                                      browser: player.browser, tab: player.tab)
    }

    /// Shows an address in a Peek over a tab.
    func openPeek(_ address: String, over tab: TabRef) async throws {
        try require(.peek)
        guard AddressNormalizer.isWebAddress(address) else { throw LifeboatError.invalidAddress(address) }
        let service = try service(for: tab.browser)
        _ = try await service.command(PairingCommand.peekOpen, ["tabId": .int(try wireID(tab)), "url": .string(address)],
                                      browser: tab.browser, tab: tab)
    }

    /// Puts two tabs of the same browser side by side in a Split View.
    func splitTabs(_ tab: TabRef, with other: TabRef) async throws {
        try require(.splitView)
        guard tab.browser == other.browser else { throw LifeboatError.invalidMove("Tabs of two browsers cannot share a Split View.") }
        let service = try service(for: tab.browser)
        _ = try await service.command(PairingCommand.splitCreate,
                                      ["tabId": .int(try wireID(tab)), "withTabId": .int(try wireID(other))],
                                      browser: tab.browser, tab: tab)
    }

    /// The tabs `tab` can share a Split View with ("Split with a chosen tab"): the other tabs its
    /// browser's extension reports that are in no Split View yet, most recently used first. Empty
    /// when the tab's browser has no paired extension, cannot split, or the tab is already split.
    func splitCandidates(for tab: TabRef) -> [LiveTab] {
        guard document.settings.isEnabled(.splitView), extensionFeatures[tab.browser]?.splitView == true,
              let details = tabDetails[tab], details.splitWith == nil else { return [] }
        var rank: [TabRef: Int] = [:]
        for (position, ref) in recentTabs.enumerated() { rank[ref] = position }
        return session.allTabs.filter { other in
            other.ref != tab && other.browser == tab.browser && !other.isInMiniWindow
                && tabDetails[other.ref].map { $0.splitWith == nil } == true
        }.sorted { a, b in
            let left = rank[a.ref] ?? Int.max
            let right = rank[b.ref] ?? Int.max
            return left != right ? left < right : BrowserSession.inWindowOrder(a, b)
        }
    }

    /// Brings the tab that is playing (`MediaPlayer.id`) to the front, and its Space with it.
    func jumpToMedia(_ playerID: String) async throws {
        try require(.media)
        guard let player = mediaPlayers.first(where: { $0.id == playerID }), let tab = player.tab else {
            throw LifeboatError.tabNotFound
        }
        defer { refresh() }
        try await session.focus(tab)
    }

    /// Takes a tab out of its Split View.
    func removeSplit(_ tab: TabRef) async throws {
        try require(.splitView)
        let service = try service(for: tab.browser)
        _ = try await service.command(PairingCommand.splitRemove, ["tabId": .int(try wireID(tab))], browser: tab.browser, tab: tab)
    }

    /// Swaps the two sides of a tab's Split View.
    func swapSplit(_ tab: TabRef) async throws {
        try require(.splitView)
        let service = try service(for: tab.browser)
        _ = try await service.command(PairingCommand.splitSwap, ["tabId": .int(try wireID(tab))], browser: tab.browser, tab: tab)
    }

    /// Switches one Boost on or off. The change is saved in the document, which paired extensions
    /// receive, and they are also told directly so open pages change at once.
    func setBoostEnabled(_ id: BoostID, _ enabled: Bool) async throws {
        try require(.boosts)
        guard let boost = document.boosts.first(where: { $0.id == id }) else { throw LifeboatError.itemNotFound }
        guard boost.enabled != enabled else { return }
        try edit(enabled ? "Switch Boost on for \(boost.site)" : "Switch Boost off for \(boost.site)") { draft in
            guard let index = draft.boosts.firstIndex(where: { $0.id == id }) else { return }
            draft.boosts[index].enabled = enabled
        }
        pairingService?.broadcastCommand(PairingCommand.boostsSetEnabled, ["id": .string(id), "enabled": .bool(enabled)])
    }

    /// Switches every Boost on or off.
    func setAllBoostsEnabled(_ enabled: Bool) async throws {
        try require(.boosts)
        if document.boosts.contains(where: { $0.enabled != enabled }) {
            try edit(enabled ? "Switch all Boosts on" : "Switch all Boosts off") { draft in
                for index in draft.boosts.indices { draft.boosts[index].enabled = enabled }
            }
        }
        pairingService?.broadcastCommand(PairingCommand.boostsSetAllEnabled, ["enabled": .bool(enabled)])
    }
}
