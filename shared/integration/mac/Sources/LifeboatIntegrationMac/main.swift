import BrowserDriverKit
import Foundation
import LifeboatCore

// The Mac adapter of the cross-product integration run. Every command goes through the public API
// of LifeboatCore; nothing here decides anything a product decides.
//
//   route <in.json> <out.json>             routing parity (LinkRouter)
//   fuzzy <in.json> <out.json>             fuzzy-search parity (FuzzyMatcher)
//   backup-build <out.json>                a rich backup made with the model's own intents, exported
//   backup-roundtrip <in.json> <out.json>  Replace import into a fresh device, then export (with archive)
//   pair-server <folder>                   the model with its real pairing socket, driven by JSON lines
//   host-manifest <host path> <out.json>   the native-messaging manifest the app writes (NativeHostManifest)

@MainActor
func main() async -> Int32 {
    let arguments = Array(CommandLine.arguments.dropFirst())
    guard let command = arguments.first else {
        FileHandle.standardError.write(Data("usage: LifeboatIntegrationMac route|fuzzy|backup-build|backup-roundtrip|pair-server|host-manifest …\n".utf8))
        return 64
    }
    do {
        switch command {
        case "route": try Routing.run(input: arguments[1], output: arguments[2])
        case "fuzzy": try Fuzzy.run(input: arguments[1], output: arguments[2])
        case "backup-build": try await Backups.build(output: arguments[1])
        case "backup-roundtrip": try await Backups.roundTrip(input: arguments[1], output: arguments[2])
        case "pair-server": try await PairServer(folder: arguments[1]).run()
        case "host-manifest":
            try NativeHostManifest.contents(hostPath: arguments[1]).write(to: URL(fileURLWithPath: arguments[2]), options: .atomic)
        default:
            FileHandle.standardError.write(Data("unknown command \(command)\n".utf8))
            return 64
        }
        return 0
    } catch {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
        return 1
    }
}

// MARK: - JSON helpers

enum AdapterError: Error, CustomStringConvertible {
    case badInput(String)
    case failed(String)
    var description: String {
        switch self {
        case .badInput(let text), .failed(let text): return text
        }
    }
}

func readJSON(_ path: String) throws -> Any {
    try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path)), options: [.fragmentsAllowed])
}

func writeJSON(_ value: Any, to path: String) throws {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    try data.write(to: URL(fileURLWithPath: path), options: .atomic)
}

func jsonObject(_ value: Any) throws -> JSONObject {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
    guard let object = try JSONValue.parse(data).objectValue else { throw AdapterError.badInput("expected an object") }
    return object
}

func temporaryFolder(_ name: String) throws -> URL {
    let base = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LIFEBOAT_INTEGRATION_TMP"] ?? NSTemporaryDirectory())
    let url = base.appendingPathComponent("\(name)-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

// MARK: - Routing

enum Routing {
    static func run(input: String, output: String) throws {
        guard let root = try readJSON(input) as? [String: Any], let suites = root["suites"] as? [[String: Any]] else {
            throw AdapterError.badInput("route: expected {suites:[…]}")
        }
        var out: [[String: Any]] = []
        for suite in suites {
            let rules = try (suite["rules"] as? [[String: Any]] ?? []).map { raw -> RoutingRule in
                guard let rule = RoutingRule(json: try jsonObject(raw)) else { throw AdapterError.badInput("route: a rule did not read: \(raw)") }
                return rule
            }
            let spaceIDs = Set(suite["spaceIds"] as? [String] ?? [])
            let fallback = RoutingFallbackKind(rawValue: suite["fallback"] as? String ?? "miniWindow") ?? .miniWindow
            let router = LinkRouter(rules: rules, spaceIDs: spaceIDs, fallback: fallback)
            var results: [Any] = []
            for item in suite["cases"] as? [[String: Any]] ?? [] {
                let url = item["url"] as? String ?? ""
                var source: SourceApp?
                if let object = item["source"] as? [String: Any] {
                    source = SourceApp(identifier: object["identifier"] as? String, displayName: object["displayName"] as? String)
                }
                let decision = router.route(url, from: source)
                results.append([
                    "ruleId": decision.ruleID ?? NSNull(),
                    "kind": decision.destination.kind,
                    "value": decision.destination.value ?? NSNull(),
                ] as [String: Any])
            }
            out.append(["results": results])
        }
        try writeJSON(["product": "mac", "suites": out], to: output)
    }
}

// MARK: - Fuzzy matching

enum Fuzzy {
    static func run(input: String, output: String) throws {
        guard let root = try readJSON(input) as? [String: Any], let queries = root["queries"] as? [String],
              let targets = root["targets"] as? [[String: Any]] else {
            throw AdapterError.badInput("fuzzy: expected {queries, targets}")
        }
        var out: [[String: Any]] = []
        for query in queries {
            var scores: [Any] = []
            for target in targets {
                let title = target["title"] as? String ?? ""
                let url = target["url"] as? String ?? ""
                if let match = FuzzyMatcher.match(query, title: title, url: url, typos: true) {
                    scores.append(["score": match.score, "near": match.isTypo] as [String: Any])
                } else {
                    scores.append(NSNull())
                }
            }
            out.append(["query": query, "scores": scores])
        }
        try writeJSON(["product": "mac", "results": out], to: output)
    }
}

// MARK: - A model on a fresh, temporary device

@MainActor
struct Device {
    let directory: URL
    let model: LifeboatModel
    let chrome: FakeBrowserDriver
    let safari: FakeBrowserDriver
    let brave: FakeBrowserDriver

    static func fresh(_ name: String, pairingSocket: PairingSocketLocation = .disabled) throws -> Device {
        let directory = try temporaryFolder(name)
        return try Device(directory: directory, pairingSocket: pairingSocket)
    }

    init(directory: URL, pairingSocket: PairingSocketLocation = .disabled,
         extra: [FakeBrowserDriver] = []) throws {
        self.directory = directory
        chrome = .chrome()
        safari = .safari()
        brave = FakeBrowserDriver(descriptor: BrowserDescriptor(
            id: .brave, displayName: "Brave", family: .chromium, bundleIdentifier: "com.brave.Browser",
            capabilities: BrowserCapabilities(profiles: true, chromelessMiniWindow: true)))
        let store = try DocumentStore(directory: directory)
        let archive = try SQLiteArchive(directory: directory)
        model = LifeboatModel(store: store, drivers: [chrome, safari, brave] + extra, archive: archive)
        // Nothing outside the temporary folder: no Arc file, no system URLs, no Finder, no pasteboard.
        model.environment = LifeboatEnvironment(
            arcSidebarURL: directory.appendingPathComponent("no-arc/StorableSidebar.json"),
            isArcRunning: { false },
            openSystemURL: { _ in },
            pasteboard: InMemoryPasteboard(),
            defaultBrowser: FakeDefaultBrowser(.isDefault),
            pairingSocket: pairingSocket,
            housekeepingInterval: nil,
            revealFile: { _ in })
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

// MARK: - Backups

@MainActor
enum Backups {
    /// A rich document made the way a user makes one: Spaces, favorites, pins, folders three deep,
    /// a split pair, custom titles and icons, every kind of rule and destination, Boosts, settings,
    /// a deletion (tombstone), an archive with every reason, and properties a later version might add.
    static func build(output: String) async throws {
        let device = try Device.fresh("mac-build")
        defer { device.remove() }
        let model = device.model
        await model.start()
        try await model.connectBrowser(.chrome)
        try await model.connectBrowser(.safari)
        try await model.connectBrowser(.brave)
        try model.finishSetup()

        // Setup may have made a starting Space; the rich document is built beside it.
        let work = try model.createSpace(name: "Work", color: "#3B82F6", icon: "💼", homeBrowser: .chrome,
                                         profile: "Profile 1", archivePeriod: .days7)
        let home = try model.createSpace(name: "Home", color: "#22C55E", icon: "symbol:house", homeBrowser: .safari,
                                         archivePeriod: .never)
        let side = try model.createSpace(name: "Side Project · Ünïcode", color: "#F97316", homeBrowser: .brave,
                                         archivePeriod: .hours24)
        try model.setSpaceArchivePeriod(side.id, to: .days30)

        let mail = try model.addFavorite(url: "https://mail.example.com/", title: "Mail")
        let calendar = try model.addFavorite(url: "https://calendar.example.com/week", title: "Calendar")
        try model.renameItem(calendar.id, to: "Cal")
        _ = mail

        let clients = try model.createFolder(named: "Clients", space: work.id)
        let acme = try model.createFolder(named: "Acme", in: clients.id, space: work.id)
        let contracts = try model.createFolder(named: "Contracts", in: acme.id, space: work.id)
        _ = try model.addPinnedItem(url: "https://acme.example.com/contract?id=7#signed", title: "Contract", inSpace: work.id, folder: contracts.id)
        _ = try model.addPinnedItem(url: "https://acme.example.com/brief", title: "Brief", inSpace: work.id, folder: acme.id)
        let budget = try model.addPinnedItem(url: "https://docs.example.com/spreadsheets/q3", title: "Q3 budget", inSpace: work.id)
        try model.setItemIcon(budget.id, to: "📊")
        let board = try model.addPinnedItem(url: "https://tracker.example.com/board", title: "Board", inSpace: work.id, before: budget.id)
        try model.renameItem(board.id, to: "Sprint board")
        try model.setFolderCollapsed(clients.id, true)
        _ = try model.addPinnedItem(url: "https://www.example.net/path/?q=caf%C3%A9&b=%20#frag", title: "Café ☕ – Ünïcode “quotes”", inSpace: home.id)
        let doomed = try model.addPinnedItem(url: "https://old.example.org/", title: "Old page", inSpace: home.id)
        try model.deleteItem(doomed.id)
        _ = try model.addPinnedItem(url: "https://side.example.org/", title: "Side", inSpace: side.id)

        _ = try model.addRule(RuleDraft(matchType: .hostIs, matchValue: "https://www.Zoom.us/j", destination: .space(work.id)))
        _ = try model.addRule(RuleDraft(matchType: .contains, matchValue: "github.com/acme", destination: .space(work.id)))
        _ = try model.addRule(RuleDraft(matchType: .startsWith, matchValue: "docs.example.com/spreadsheets", destination: .profile(browser: .chrome, directory: "Profile 1")))
        _ = try model.addRule(RuleDraft(matchType: .hostEndsWith, matchValue: "*.atlassian.net", destination: .browser(.brave)))
        _ = try model.addRule(RuleDraft(matchType: .regex, matchValue: #"^https://([a-z0-9-]+\.)?example\.(com|org)/tickets/\d+"#, destination: .miniWindow))
        _ = try model.addRule(RuleDraft(matchType: .contains, matchValue: "", sourceApp: "com.tinyspeck.slackmacgap", destination: .space(home.id)))
        let off = try model.addRule(RuleDraft(matchType: .hostIs, matchValue: "news.example.com", destination: .space(home.id)))
        try model.setRuleEnabled(off.id, false)
        try model.setRoutingFallback(.activeSpace)

        try model.setAppearance(.dark)
        try model.setSidebarMode(.dockedLeft)
        try model.setCompactSidebar(true)
        try model.setSearchEngine("https://duckduckgo.com/?q=%s")
        try model.setArchiveRetention(.forever)
        try model.setMiniWindowIdleHours(3)
        try model.setShortcut(string: "Ctrl+Alt+K", for: "commandBar.open", replacingConflicts: true)
        try model.setModule(.boosts, enabled: false)

        let now = Date()
        try await model.archive.add([
            ArchiveEntry(title: "Auto archived", url: "https://a.example.com/1", spaceId: work.id, spaceName: "Work", browser: .chrome, closedAt: now.addingTimeInterval(-500), reason: .auto),
            ArchiveEntry(title: "Closed by hand", url: "https://a.example.com/2", spaceId: home.id, spaceName: "Home", browser: .safari, closedAt: now.addingTimeInterval(-400), reason: .manual),
            ArchiveEntry(title: "Cleared", url: "https://a.example.com/3", spaceId: work.id, spaceName: "Work", browser: .chrome, closedAt: now.addingTimeInterval(-300), reason: .clear),
            ArchiveEntry(title: "Space went", url: "https://a.example.com/4", spaceId: nil, spaceName: "Gone", browser: .brave, closedAt: now.addingTimeInterval(-200), reason: .spaceDeleted),
            ArchiveEntry(title: "Mini window", url: "https://a.example.com/5", spaceId: nil, spaceName: nil, browser: nil, closedAt: now.addingTimeInterval(-100), reason: .miniWindow),
        ])

        // What the app has no intent for: Boosts are made in the extension, a split pair with a
        // paired browser, and properties of a later version. Written through the store's one
        // transaction, as every intent does.
        _ = try model.store.transact("Integration extras") { draft in
            draft.boosts.append(Boost(site: "example.com", enabled: true, tint: "#112233", colorScheme: "dark", font: "Georgia",
                                      textSize: 110, hiddenElements: [".cookie-banner", "#promo"], css: "body { margin: 0 }",
                                      javascript: "console.log('boost')", javascriptEnabled: false))
            draft.boosts.append(Boost(site: "news.example.org", enabled: false))
            draft.items.append(Item(spaceId: home.id, kind: .splitPair, title: "Left", url: "https://a.example.org/", secondUrl: "https://b.example.org/",
                                    secondTitle: "Right", peekDisabled: true, order: 5000))
            draft.extra["xIntegration"] = .object(["nested": .array([.int(1), .string("two"), .null]), "flag": .bool(true)])
            if let index = draft.spaces.firstIndex(where: { $0.id == work.id }) { draft.spaces[index].extra["xColorName"] = .string("ocean") }
            if let index = draft.items.firstIndex(where: { $0.id == budget.id }) { draft.items[index].extra["xNote"] = .string("item extra") }
            if !draft.rules.isEmpty { draft.rules[0].extra["xNote"] = .string("rule extra") }
            draft.routingFallback.extra["xNote"] = .string("fallback extra")
            draft.settings.raw["xFutureSetting"] = .object(["on": .bool(true)])
        }
        let data = try await model.exportBackup(includingArchive: true)
        await model.shutDown()
        try data.write(to: URL(fileURLWithPath: output), options: .atomic)
    }

    /// A fresh device imports the file with Replace and exports everything, archive included.
    static func roundTrip(input: String, output: String) async throws {
        let device = try Device.fresh("mac-roundtrip")
        defer { device.remove() }
        let model = device.model
        let data = try Data(contentsOf: URL(fileURLWithPath: input))
        switch model.beginBackupImport(data: data, mode: .replace) {
        case .preview: break
        case .failed(let message, _): throw AdapterError.failed("import refused: \(message)")
        default: throw AdapterError.failed("import did not reach a preview")
        }
        switch await model.confirmBackupImport() {
        case .finished: break
        case .failed(let message, _): throw AdapterError.failed("import failed: \(message)")
        default: throw AdapterError.failed("import did not finish")
        }
        let exported = try await model.exportBackup(includingArchive: true)
        await model.shutDown()
        try exported.write(to: URL(fileURLWithPath: output), options: .atomic)
    }
}

let code = await main()
exit(code)
