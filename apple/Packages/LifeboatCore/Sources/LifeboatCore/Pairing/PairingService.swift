import BrowserDriverKit
import CryptoKit
import Foundation

/// The app's side of pairing (E6), exactly as shared/schema/pairing-protocol.md describes: it
/// listens on the local socket, shakes hands with each extension that connects, merges data, and
/// swaps a paired browser's driver for one fed by the extension.
///
/// Owned by `LifeboatModel`, which shows its state and forwards intents to it.
@MainActor
final class PairingService {
    /// One connection: a native host relaying for one browser profile's extension, or Safari's handler.
    final class Peer {
        enum Stage: Equatable {
            /// Connected, no `hello` yet.
            case connected
            case awaitingConfirmation
            case paired
            case declined
            /// It speaks a newer protocol. It stays unpaired; each side works alone.
            case refused
        }

        let id: UUID
        let connection: PairingConnection
        var hostBrowser: BrowserID?
        var origin: String?
        var hello: ExtensionHello?
        /// True once a `hello` frame has arrived on this connection. Chunks are taken only after
        /// it, so a client that skips the handshake cannot make the app buffer anything.
        var hasGreeted = false
        var stage: Stage = .connected
        /// The key of this pair's record on this Mac.
        var pairKey: String?
        /// True until the first exchange of data with this pair has been merged.
        var isFirstSync = false
        /// The user has just confirmed this pair, so its browser is connected when its tabs arrive.
        var connectsBrowser = false
        /// True once the extension's whole document has been merged in this connection. Until
        /// then the app does not push its own, which would overwrite what the extension holds.
        var hasExchangedData = false
        var hasSnapshot = false
        var assembler = PairingChunkAssembler()
        var pending: [String: CheckedContinuation<JSONObject, any Error>] = [:]
        var lastSentDocument: Data?
        /// True while this peer's `data.changed` is being merged. Its answer carries the merged
        /// document, so the broadcast that the merge itself sets off leaves this peer out.
        var isAwaitingMergedDocument = false
        var inbox: AsyncStream<PairingEnvelope>.Continuation?
        /// The token this connection was just given, kept in memory for a moment in case a
        /// greeting sent before the confirmation arrived is still on its way.
        var issuedToken: String?
        var confirmedAt: Date?

        init(connection: PairingConnection) {
            id = connection.id
            self.connection = connection
        }

        /// The browser this peer speaks for. The host knows which browser started it; when it
        /// could not tell (it then says "chrome") the extension's own word is taken.
        var browser: BrowserID? {
            if let hostBrowser, hostBrowser != .chrome { return hostBrowser }
            return hello?.browser ?? hostBrowser
        }
    }

    /// The model that owns this service. Weak, so that a model that is let go without being shut
    /// down takes the service with it; every use below stops quietly once it has gone.
    private weak var owner: LifeboatModel?
    private var server: PairingSocketServer?
    private var acceptTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var peers: [UUID: Peer] = [:]
    private var peerOrder: [UUID] = []
    private var workers: [UUID: Task<Void, Never>] = [:]
    private var extensionDrivers: [BrowserID: ExtensionBrowserDriver] = [:]
    private var originalDrivers: [BrowserID: (any BrowserDriver)?] = [:]
    private var unsupportedCommands: [BrowserID: Set<String>] = [:]
    private var players: [UUID: [WirePlayer]] = [:]
    private var broadcastIsScheduled = false
    /// A tab move the extension itself reported: it is not sent back to it.
    private var routedByExtension: Set<TabRef> = []
    private(set) var lastError: String?

    static let preferencesKey = "pairing"

    init(model: LifeboatModel) {
        owner = model
    }

    isolated deinit {
        // Let go without `stop()`: stop listening and close every connection all the same, so no
        // socket and no task outlives the model.
        acceptTask?.cancel()
        pingTask?.cancel()
        server?.stop()
        for peer in peers.values { peer.connection.close() }
    }

    var listeningPath: String? { server?.path }

    // MARK: Listening

    func start(path: String) {
        guard server == nil else { return }
        do {
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                    withIntermediateDirectories: true)
            let server = try PairingSocketServer(path: path)
            self.server = server
            lastError = nil
            acceptTask = Task { @MainActor [weak self] in
                for await connection in server.connections {
                    guard let self else { return }
                    self.accept(connection)
                }
            }
        } catch {
            lastError = (error as? PairingSocketError)?.description ?? String(describing: error)
        }
    }

    /// Stops listening and lets every extension go. Each browser goes back to its own driver.
    func stop() async {
        acceptTask?.cancel()
        acceptTask = nil
        pingTask?.cancel()
        pingTask = nil
        server?.stop()
        server = nil
        let running = workers
        for peer in peers.values { peer.connection.close() }
        for task in running.values { await task.value }
    }

    private func accept(_ connection: PairingConnection) {
        let peer = Peer(connection: connection)
        peers[peer.id] = peer
        peerOrder.append(peer.id)
        let (inbox, continuation) = AsyncStream<PairingEnvelope>.makeStream()
        peer.inbox = continuation
        // Reading never waits for handling: a `result` must get through while an earlier message
        // is still being handled, because that handling may be waiting for it.
        Task { @MainActor [weak self, weak peer] in
            for await frame in connection.frames {
                guard let self, let peer else { break }
                self.receive(frame, from: peer)
            }
            // The connection is gone: nothing still waiting for an answer will get one.
            if let peer {
                for (_, waiting) in peer.pending { waiting.resume(throwing: DriverError.notRunning) }
                peer.pending.removeAll()
            }
            continuation.finish()
        }
        workers[peer.id] = Task { @MainActor [weak self, weak peer] in
            for await envelope in inbox {
                guard let self, let peer else { return }
                await self.process(envelope, from: peer)
            }
            guard let self, let peer else { return }
            await self.disconnected(peer)
        }
    }

    // MARK: Receiving

    private func receive(_ frame: Data, from peer: Peer) {
        var envelope = PairingEnvelope(data: frame)
        if envelope == nil || envelope?.type == PairingMessageType.dataChunk {
            // A slice of a larger message, possibly cut in the middle of a character pair. Only
            // a connection that has said hello may send one.
            guard peer.hasGreeted, LenientChunkReader.looksLikeChunk(frame), let whole = peer.assembler.add(frame: frame) else { return }
            envelope = PairingEnvelope(data: whole)
        }
        guard let envelope else { return }
        if envelope.type == PairingMessageType.hello { peer.hasGreeted = true }
        if envelope.version > PairingProtocol.version {
            peer.connection.send(PairingEnvelope(type: PairingMessageType.result, replyTo: envelope.id,
                                                 payload: ["ok": false, "error": "version"]))
            if peer.stage != .refused {
                peer.stage = .refused
                lastError = "The Lifeboat extension is newer than this app. Update Lifeboat to pair with it."
                owner?.refresh()
            }
            return
        }
        switch envelope.type {
        case PairingMessageType.result:
            guard let reply = envelope.replyTo, let waiting = peer.pending.removeValue(forKey: reply) else { return }
            if envelope.payload["ok"]?.boolValue == true {
                waiting.resume(returning: envelope.payload["data"]?.objectValue ?? [:])
            } else {
                waiting.resume(throwing: CommandFailure(message: envelope.payload["error"]?.stringValue ?? PairingErrorCode.failed,
                                                        detail: envelope.payload["detail"]?.stringValue))
            }
        case PairingMessageType.pong:
            break
        default:
            peer.inbox?.yield(envelope)
        }
    }

    /// Tabs the extension filed itself keep that mark under a new reference.
    func referencesChanged(tabs: [TabRef: TabRef]) {
        for (old, new) in tabs where routedByExtension.remove(old) != nil { routedByExtension.insert(new) }
    }

    private struct CommandFailure: Error {
        var message: String
        var detail: String?
    }

    /// How long after a confirmation a greeting without the token is taken to have crossed it.
    static let greetingGrace: TimeInterval = 3

    /// What became of a message, for the `result` a message with an `id` expects.
    private enum Outcome {
        case handled
        /// A state message from an extension that is not paired (yet, or any more).
        case unpaired
        /// A type this version does not know. With an id it is answered `unknown`; without one it is ignored.
        case unknown
    }

    private func process(_ envelope: PairingEnvelope, from peer: Peer) async {
        let outcome = await handle(envelope, from: peer)
        // "A message with an id expects a result with replyTo set to it."
        guard let id = envelope.id, !id.isEmpty, !peer.connection.isClosed else { return }
        let payload: JSONObject
        switch outcome {
        case .handled: payload = ["ok": true, "data": .object([:])]
        case .unpaired: payload = ["ok": false, "error": "unpaired"]
        case .unknown: payload = ["ok": false, "error": .string(PairingErrorCode.unknown)]
        }
        peer.connection.send(PairingEnvelope(type: PairingMessageType.result, replyTo: id, payload: payload))
    }

    private func handle(_ envelope: PairingEnvelope, from peer: Peer) async -> Outcome {
        switch envelope.type {
        case PairingMessageType.hostHello:
            peer.hostBrowser = envelope.payload["browser"]?.stringValue.flatMap { $0.isEmpty ? nil : BrowserID($0) }
            peer.origin = envelope.payload["origin"]?.stringValue
            return .handled
        case PairingMessageType.hello:
            await handleHello(envelope.payload, from: peer)
            return .handled
        case PairingMessageType.tabsSnapshot, PairingMessageType.mediaState, PairingMessageType.dataChanged,
             PairingMessageType.archiveAdded, PairingMessageType.linkRouted:
            // Anything but the handshake from an unpaired peer is ignored.
            guard peer.stage == .paired else { return .unpaired }
        default:
            return .unknown
        }
        switch envelope.type {
        case PairingMessageType.tabsSnapshot:
            // A snapshot that cannot be read is not a browser with no windows: it is dropped.
            guard let snapshot = WireSnapshot(json: envelope.payload) else { break }
            await handleSnapshot(snapshot, from: peer)
        case PairingMessageType.mediaState:
            players[peer.id] = (envelope.payload["players"]?.arrayValue ?? []).compactMap { $0.objectValue.flatMap(WirePlayer.init(json:)) }
            owner?.refresh()
        case PairingMessageType.dataChanged:
            await handleDataChanged(envelope.payload, from: peer)
        case PairingMessageType.archiveAdded:
            let entries = (envelope.payload["entries"]?.arrayValue ?? []).compactMap { $0.objectValue.flatMap(ArchiveEntry.init(json:)) }
            if !entries.isEmpty {
                try? await owner?.archiveStore.add(entries)
                await owner?.syncArchiveViews()
            }
        case PairingMessageType.linkRouted:
            handleLinkRouted(envelope.payload, from: peer)
        default:
            break
        }
        return .handled
    }

    // MARK: Handshake

    private func handleHello(_ payload: JSONObject, from peer: Peer) async {
        guard let hello = ExtensionHello(json: payload) else { return }
        peer.hello = hello
        guard let model = owner else { return }
        guard model.document.settings.isEnabled(.pairing), let browser = peer.browser else {
            peer.stage = .connected
            sendWelcome(to: peer, paired: false, needsConfirmation: false)
            owner?.refresh()
            return
        }
        if BrowserCatalog.family(of: browser) == .safari {
            // The Safari build ships inside the app, so it is paired without a question.
            let key = "safari:\(browser.rawValue)"
            if record(key) == nil {
                saveRecord(key, browser: browser, profileHint: hello.profileHint)
                // The first time, as after a confirmation: pairing connects the browser. Later it
                // is the user's to connect or disconnect in settings.
                peer.connectsBrowser = true
            }
            peer.pairKey = key
            peer.isFirstSync = !(record(key)?["synced"]?.boolValue ?? false)
            sendWelcome(to: peer, paired: true, needsConfirmation: false)
            didPair(peer)
        } else if let token = hello.token, !token.isEmpty, let known = record(Self.key(forToken: token)) {
            peer.pairKey = Self.key(forToken: token)
            peer.isFirstSync = !(known["synced"]?.boolValue ?? false)
            sendWelcome(to: peer, paired: true, needsConfirmation: false)
            didPair(peer)
        } else if peer.stage == .paired, let key = peer.pairKey {
            let now = owner?.now ?? Date()
            if let token = peer.issuedToken, let confirmedAt = peer.confirmedAt,
               now.timeIntervalSince(confirmedAt) <= Self.greetingGrace {
                // The extension greets again while it waits (its retry alarm), and this greeting
                // was sent before the confirmation reached it. It gets the same token once more,
                // and the user is not asked a second time for the answer just given.
                sendWelcome(to: peer, paired: true, needsConfirmation: false)
                peer.connection.send(PairingEnvelope(type: PairingMessageType.pairConfirmed, payload: ["token": .string(token)]))
                peer.connection.send(PairingEnvelope(type: PairingMessageType.snapshotRequest))
            } else {
                // A greeting without a token this app knows, on a connection that is paired: the
                // extension no longer holds its token, so this is a fresh pairing request and the
                // user is asked again. The pair it had is forgotten, and until the user answers
                // its browser is seen without the extension.
                peer.issuedToken = nil
                peer.confirmedAt = nil
                removeRecord(key)
                peer.pairKey = nil
                peer.stage = .awaitingConfirmation
                peer.hasExchangedData = false
                peer.lastSentDocument = nil
                await release(peer)
                if !peers.values.contains(where: { $0.stage == .paired }) {
                    pingTask?.cancel()
                    pingTask = nil
                }
                sendWelcome(to: peer, paired: false, needsConfirmation: true)
                owner?.diagnostics.record(.pairingChanged, DiagnosticField(.paired, .flag(false)), DiagnosticField(.reason, .code("askedAgain")))
                owner?.refresh()
            }
        } else {
            peer.stage = .awaitingConfirmation
            sendWelcome(to: peer, paired: false, needsConfirmation: true)
            owner?.refresh()
        }
    }

    private func sendWelcome(to peer: Peer, paired: Bool, needsConfirmation: Bool) {
        peer.connection.send(PairingEnvelope(type: PairingMessageType.welcome, payload: [
            "appVersion": .string(owner?.store.appVersion ?? ""), "product": "mac", "paired": .bool(paired),
            "needsConfirmation": .bool(needsConfirmation),
        ]))
    }

    private func didPair(_ peer: Peer) {
        peer.stage = .paired
        peer.connection.send(PairingEnvelope(type: PairingMessageType.snapshotRequest))
        startPinging()
        owner?.refresh()
    }

    /// The user said yes: the extension gets its token and is paired from now on.
    func confirm(_ id: UUID) throws {
        guard let peer = peers[id], peer.stage == .awaitingConfirmation, let browser = peer.browser else {
            throw LifeboatError.pairingRequestNotFound
        }
        let token = Self.makeToken()
        let key = Self.key(forToken: token)
        saveRecord(key, browser: browser, profileHint: peer.hello?.profileHint)
        peer.pairKey = key
        peer.isFirstSync = true
        peer.connectsBrowser = true
        peer.issuedToken = token
        peer.confirmedAt = owner?.now ?? Date()
        peer.connection.send(PairingEnvelope(type: PairingMessageType.pairConfirmed, payload: ["token": .string(token)]))
        owner?.diagnostics.record(.pairingChanged, DiagnosticField(.paired, .flag(true)), DiagnosticField(.browser, .browser(browser)))
        didPair(peer)
    }

    /// The user said no: the extension stops trying until the user asks again from its settings.
    func decline(_ id: UUID) throws {
        guard let peer = peers[id], peer.stage == .awaitingConfirmation else { throw LifeboatError.pairingRequestNotFound }
        peer.stage = .declined
        peer.connection.send(PairingEnvelope(type: PairingMessageType.pairDeclined))
        owner?.diagnostics.record(.pairingChanged, DiagnosticField(.paired, .flag(false)), DiagnosticField(.reason, .code("declined")))
        owner?.refresh()
    }

    /// Forgets a pair. An extension that is connected with it is told, and its browser goes back to
    /// its own driver. The extension keeps its copy of the data and works alone.
    func unpair(key: String) async {
        removeRecord(key)
        owner?.diagnostics.record(.pairingChanged, DiagnosticField(.paired, .flag(false)), DiagnosticField(.reason, .code("unpaired")))
        for peer in peers.values where peer.pairKey == key && peer.stage == .paired {
            peer.stage = .declined
            peer.pairKey = nil
            peer.connection.send(PairingEnvelope(type: PairingMessageType.pairDeclined))
            await release(peer)
        }
        owner?.refresh()
    }

    /// 32 random bytes, base64url without padding.
    static func makeToken() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// Tokens are not kept on disk, only their SHA-256.
    static func key(forToken token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Pair records (this Mac only)

    private var records: JSONObject {
        owner?.store.device.preferences[Self.preferencesKey]?.objectValue?["pairs"]?.objectValue ?? [:]
    }

    private func record(_ key: String) -> JSONObject? { records[key]?.objectValue }

    private func setRecords(_ records: JSONObject) {
        owner?.store.updateDevice { device in
            device.preferences[Self.preferencesKey] = records.isEmpty ? nil : .object(["pairs": .object(records)])
        }
    }

    private func saveRecord(_ key: String, browser: BrowserID, profileHint: String?) {
        var all = records
        all[key] = .object([
            "browser": .string(browser.rawValue), "profileHint": profileHint.map(JSONValue.string) ?? .null,
            "pairedAt": .string(LifeboatTime.format(owner?.now ?? Date())), "synced": false,
        ])
        setRecords(all)
    }

    private func removeRecord(_ key: String) {
        var all = records
        all[key] = nil
        setRecords(all)
    }

    private func markSynced(_ key: String) {
        var all = records
        guard var entry = all[key]?.objectValue else { return }
        entry["synced"] = true
        all[key] = .object(entry)
        setRecords(all)
    }

    /// Every pair this Mac remembers, connected or not.
    var knownPairs: [KnownPair] {
        records.compactMap { key, value -> KnownPair? in
            guard let object = value.objectValue, let browser = object["browser"]?.stringValue else { return nil }
            let id = BrowserID(browser)
            return KnownPair(id: key, browser: id, browserName: name(of: id), profileHint: object["profileHint"]?.stringValue,
                             pairedAt: object["pairedAt"]?.stringValue.flatMap(LifeboatTime.parse),
                             isConnected: peers.values.contains { $0.pairKey == key && $0.stage == .paired })
        }.sorted { ($0.pairedAt ?? .distantPast, $0.id) < ($1.pairedAt ?? .distantPast, $1.id) }
    }

    private func name(of browser: BrowserID) -> String {
        owner?.session.connection(for: browser)?.descriptor.displayName ?? BrowserCatalog.displayName(for: browser)
    }

    // MARK: Tabs

    private func handleSnapshot(_ snapshot: WireSnapshot, from peer: Peer) async {
        guard let model = owner, let browser = peer.browser else { return }
        let capabilities = peer.hello?.capabilities ?? ExtensionCapabilities()
        peer.hasSnapshot = true
        if let driver = extensionDrivers[browser] {
            driver.update(peer: peer.id, snapshot: snapshot, capabilities: capabilities)
        } else {
            // The first word from this browser's extension: its live driver takes over from the
            // polling one (E6 requirement 3).
            let original = model.session.driver(for: browser)
            let descriptor = original?.descriptor ?? BrowserCatalog.placeholderDescriptor(for: browser)
            let driver = ExtensionBrowserDriver(descriptor: descriptor, driver: original, capabilities: capabilities,
                                                coverageInterval: model.pairingCoverageInterval)
            driver.setSender { [weak self] peerID, name, args in
                guard let self else { throw DriverError.notRunning }
                return try await self.sendCommand(to: peerID, name: name, args: args)
            }
            driver.update(peer: peer.id, snapshot: snapshot, capabilities: capabilities)
            originalDrivers[browser] = .some(original)
            extensionDrivers[browser] = driver
            await model.session.replaceDriver(for: browser, with: driver)
            await driver.recheckCoverage()
        }
        if peer.connectsBrowser {
            peer.connectsBrowser = false
            if !model.session.isConnected(browser) { try? await model.session.connect(browser, launchIfNeeded: false) }
        }
        owner?.refresh()
    }

    private func handleLinkRouted(_ payload: JSONObject, from peer: Peer) {
        guard let browser = peer.browser, let tabID = payload["tabId"]?.integerValue,
              let destination = payload["destination"]?.objectValue, destination["kind"]?.stringValue == "space",
              let space = destination["value"]?.stringValue,
              let ref = extensionDrivers[browser]?.tabRef(forTabID: Int(tabID)) else { return }
        routedByExtension.insert(ref)
        owner?.session.assign(ref, to: space)
        routedByExtension.remove(ref)
        owner?.refresh()
    }

    /// A peer has gone, or is no longer paired: its browser is seen without it from now on.
    private func release(_ peer: Peer) async {
        players[peer.id] = nil
        guard peer.hasSnapshot, let browser = peer.browser, let driver = extensionDrivers[browser] else { return }
        peer.hasSnapshot = false
        let others = peers.values.contains { $0.id != peer.id && $0.browser == browser && $0.stage == .paired && $0.hasSnapshot }
        if others {
            driver.detach(peer: peer.id)
            // Its windows may still be open, in a profile that now has no extension to report them.
            await driver.recheckCoverage()
            return
        }
        // The last extension of this browser has gone: back to the polling driver, with everything
        // Lifeboat knows carried over (E6 requirement 5).
        extensionDrivers[browser] = nil
        unsupportedCommands[browser] = nil
        let original = originalDrivers.removeValue(forKey: browser) ?? nil
        var plain = driver.descriptor
        plain.capabilities.liveEvents = false
        plain.capabilities.moveTabs = false
        await owner?.session.replaceDriver(for: browser, with: original ?? UnreachableBrowserDriver(descriptor: plain))
        driver.detach(peer: peer.id)
        driver.retire()
        if original == nil {
            // Lifeboat only ever reached this browser through its extension. To Lifeboat it has
            // gone as a browser that quit goes: its tabs wait, and are recognised when it is back.
            await owner?.session.handle(.quit(browser))
        }
    }

    private func disconnected(_ peer: Peer) async {
        peers[peer.id] = nil
        peerOrder.removeAll { $0 == peer.id }
        workers[peer.id] = nil
        for (_, waiting) in peer.pending { waiting.resume(throwing: DriverError.notRunning) }
        peer.pending.removeAll()
        await release(peer)
        if !peers.values.contains(where: { $0.stage == .paired }) {
            pingTask?.cancel()
            pingTask = nil
        }
        owner?.refresh()
    }

    // MARK: Commands

    /// Sends a command to one extension and waits for its `result`.
    func sendCommand(to peerID: UUID, name: String, args: JSONObject) async throws -> JSONObject {
        guard let peer = peers[peerID], peer.stage == .paired, !peer.connection.isClosed else { throw DriverError.notRunning }
        let commandID = UUID().uuidString.lowercased()
        let timeout = owner?.pairingCommandTimeout ?? 5
        do {
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONObject, any Error>) in
                peer.pending[commandID] = continuation
                peer.connection.send(PairingEnvelope(type: PairingMessageType.command, id: commandID,
                                                     payload: ["name": .string(name), "args": .object(args)]))
                Task { @MainActor [weak peer] in
                    try? await Task.sleep(for: .seconds(timeout))
                    peer?.pending.removeValue(forKey: commandID)?.resume(throwing: DriverError.timedOut)
                }
            }
        } catch let failure as CommandFailure {
            throw translate(failure, command: name, from: peer)
        }
    }

    /// What a failed `result` means, by the error strings the protocol fixes.
    private func translate(_ failure: CommandFailure, command name: String, from peer: Peer) -> DriverError {
        let detail = failure.detail.flatMap { $0.isEmpty ? nil : $0 }
        switch failure.message {
        case PairingErrorCode.unsupported, PairingErrorCode.unknown:
            // The browser cannot do this, or its extension does not know the command: the control
            // is hidden or labelled from now on. A source the user may yet turn on is asked again.
            if !PairingCommand.askedAgain.contains(name), let browser = peer.browser,
               unsupportedCommands[browser, default: []].insert(name).inserted {
                owner?.refresh()
            }
            return .unsupported(name)
        case PairingErrorCode.notFound:
            return name.hasPrefix("windows.") ? .windowNotFound : .tabNotFound
        case PairingErrorCode.denied:
            return .accessDenied
        case PairingErrorCode.version:
            return .failed(detail ?? "The extension speaks another version of the pairing protocol.")
        case PairingErrorCode.failed:
            return .failed(detail ?? "failed")
        default:
            // Older extensions put the browser's own words in `error`.
            let lowered = failure.message.lowercased()
            if lowered.contains("no tab with id") { return .tabNotFound }
            if lowered.contains("no window with id") { return .windowNotFound }
            return .failed(detail ?? failure.message)
        }
    }

    /// Sends a command about a tab or a browser as a whole to the extension that owns it.
    func command(_ name: String, _ args: JSONObject, browser: BrowserID, tab: TabRef? = nil) async throws -> JSONObject {
        guard let driver = extensionDrivers[browser] else { throw LifeboatError.notPaired(browser) }
        let target = tab.flatMap { Int($0.id) }.flatMap { driver.peer(forTabID: $0) } ?? (tab == nil ? driver.peer(for: nil) : nil)
        guard let target else { throw tab == nil ? LifeboatError.notPaired(browser) : LifeboatError.tabNotFound }
        do {
            return try await sendCommand(to: target, name: name, args: args)
        } catch DriverError.unsupported(let what) {
            throw LifeboatError.extensionUnsupported(browser, what)
        } catch let error as DriverError {
            throw LifeboatError.browser(browser, error)
        }
    }

    /// Sends a command to every paired extension without waiting for the answers.
    func broadcastCommand(_ name: String, _ args: JSONObject, to browser: BrowserID? = nil) {
        for id in peerOrder {
            guard let peer = peers[id], peer.stage == .paired, browser == nil || peer.browser == browser else { continue }
            Task { @MainActor [weak self] in _ = try? await self?.sendCommand(to: id, name: name, args: args) }
        }
    }

    func isPaired(_ browser: BrowserID) -> Bool { extensionDrivers[browser] != nil }

    func unsupported(in browser: BrowserID) -> Set<String> { unsupportedCommands[browser] ?? [] }

    private func startPinging() {
        guard pingTask == nil else { return }
        let interval = max(0.01, owner?.pairingPingInterval ?? PairingProtocol.pingInterval)
        pingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self else { return }
                for peer in self.peers.values where peer.stage == .paired {
                    peer.connection.send(PairingEnvelope(type: PairingMessageType.ping))
                }
            }
        }
    }

    // MARK: What the session reports

    func activeSpaceDidChange(_ space: SpaceID?) {
        guard let space, peers.values.contains(where: { $0.stage == .paired }) else { return }
        broadcastCommand(PairingCommand.spacesActivate, ["spaceId": .string(space)])
    }

    func tabWasAssigned(_ tab: TabRef, to space: SpaceID) {
        guard !routedByExtension.contains(tab), let driver = extensionDrivers[tab.browser], let tabID = Int(tab.id),
              let windowID = Int(tab.windowID), let peer = driver.peer(forTabID: tabID) else { return }
        let args: JSONObject = ["tabId": .int(Int64(tabID)), "windowId": .int(Int64(windowID)), "index": -1, "spaceId": .string(space)]
        Task { @MainActor [weak self] in _ = try? await self?.sendCommand(to: peer, name: PairingCommand.tabsMove, args: args) }
    }

    // MARK: Data

    private func documentPayload(_ model: LifeboatModel) -> JSONObject {
        let document = BackupExporter.document(from: model.document, archive: nil, now: model.now, appVersion: model.store.appVersion)
        return ["document": .object(document.json)]
    }

    /// The document changed in the app: every paired extension gets the new one. Several changes
    /// in a row are sent once.
    func documentDidChange() {
        guard !broadcastIsScheduled, peers.values.contains(where: { $0.stage == .paired && $0.hasExchangedData }) else { return }
        broadcastIsScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.broadcastIsScheduled = false
            self.sendDocument(to: nil)
        }
    }

    /// Sends `data.replace` to one peer whatever it was sent before, or with nil to every paired
    /// peer that does not already hold this document.
    private func sendDocument(to only: Peer?) {
        guard let model = owner else { return }
        let stamp = model.document.serialized()
        let envelope = PairingEnvelope(type: PairingMessageType.dataReplace, payload: documentPayload(model))
        for id in peerOrder {
            guard let peer = peers[id], peer.stage == .paired, peer.hasExchangedData else { continue }
            if let only {
                guard peer.id == only.id else { continue }
            } else if peer.lastSentDocument == stamp || peer.isAwaitingMergedDocument {
                continue
            }
            peer.lastSentDocument = stamp
            peer.connection.send(envelope)
        }
    }

    private func handleDataChanged(_ payload: JSONObject, from peer: Peer) async {
        guard let model = owner, let value = payload["document"] else { return }
        var incoming: LifeboatDocument
        do {
            incoming = try model.store.codec.decode(value)
        } catch {
            lastError = "The extension sent data this app cannot read. \(error.message)"
            owner?.refresh()
            return
        }
        // The archive is not mirrored through the document; entries arrive with `archive.added`.
        incoming.archive = nil
        // Between copies that descend from the same document, ids are the only match. At first
        // pairing the two were made apart, so the full Merge rules apply.
        let plan = BackupImporter.plan(file: incoming, mode: .merge, device: model.document,
                                       options: MergeOptions(matchByIDOnly: !peer.isFirstSync, keepJavaScriptEnabled: true,
                                                             mergesSettingsByTime: true))
        peer.isAwaitingMergedDocument = true
        defer { peer.isAwaitingMergedDocument = false }
        do {
            try await model.applyPairedMerge(plan)
        } catch {
            lastError = "The extension's changes could not be merged. \(LifeboatModel.describe(error))"
            owner?.refresh()
            return
        }
        if peer.isFirstSync {
            peer.isFirstSync = false
            if let key = peer.pairKey { markSynced(key) }
        }
        peer.hasExchangedData = true
        peer.isAwaitingMergedDocument = false
        // The answer goes to the sender whatever happened, once, and to the others if anything changed.
        sendDocument(to: peer)
        sendDocument(to: nil)
        owner?.refresh()
    }

    // MARK: State for the facade

    var requests: [PairingRequest] {
        peerOrder.compactMap { id -> PairingRequest? in
            guard let peer = peers[id], peer.stage == .awaitingConfirmation, let browser = peer.browser else { return nil }
            let name = self.name(of: browser)
            return PairingRequest(id: id, browser: browser, browserName: name, profileHint: peer.hello?.profileHint,
                                  extensionVersion: peer.hello?.extensionVersion ?? "",
                                  question: "Pair Lifeboat with its extension in \(name)?")
        }
    }

    var pairedExtensions: [PairedExtension] {
        peerOrder.compactMap { id -> PairedExtension? in
            guard let peer = peers[id], peer.stage == .paired, let browser = peer.browser, let hello = peer.hello else { return nil }
            return PairedExtension(id: id, pairID: peer.pairKey ?? "", browser: browser, browserName: name(of: browser),
                                   profileHint: hello.profileHint, extensionVersion: hello.extensionVersion,
                                   capabilities: hello.capabilities, isLive: peer.hasSnapshot && extensionDrivers[browser] != nil)
        }
    }

    var allPlayers: [MediaPlayer] {
        var result: [MediaPlayer] = []
        for id in peerOrder {
            guard let peer = peers[id], peer.stage == .paired, let browser = peer.browser else { continue }
            for player in players[id] ?? [] {
                result.append(MediaPlayer(browser: browser, tabID: player.tabId,
                                          tab: extensionDrivers[browser]?.tabRef(forTabID: player.tabId), title: player.title,
                                          artist: player.artist, isPlaying: player.playing, isMuted: player.muted,
                                          hasNext: player.hasNext, hasPrevious: player.hasPrevious,
                                          canPictureInPicture: player.canPictureInPicture,
                                          isInPictureInPicture: player.inPictureInPicture))
            }
        }
        return result
    }

    var liveDrivers: [BrowserID: ExtensionBrowserDriver] { extensionDrivers }

    func capabilities(of browser: BrowserID) -> ExtensionCapabilities? {
        var merged: ExtensionCapabilities?
        for peer in peers.values where peer.stage == .paired && peer.browser == browser {
            guard let caps = peer.hello?.capabilities else { continue }
            var next = merged ?? caps
            next.sidePanel = next.sidePanel || caps.sidePanel
            next.tabGroups = next.tabGroups || caps.tabGroups
            next.splitView = next.splitView || caps.splitView
            next.userScripts = next.userScripts || caps.userScripts
            next.tabsMove = next.tabsMove || caps.tabsMove
            merged = next
        }
        return merged
    }
}
