import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// shared/schema/pairing-protocol.md, "Loose ends, decided".
@MainActor
@Suite("Pairing: loose ends, decided")
struct PairingLooseEndsTests {
    @Test("Settings merge key by key by settingsUpdatedAt; shortcuts and modules entry by entry; a missing key is oldest")
    func settingsMerge() {
        let early = Date(timeIntervalSince1970: 1_900_000_000)
        let late = early.addingTimeInterval(60)
        var mine = Settings()
        mine.raw["appearance"] = "dark"
        mine.raw["compactSidebar"] = true
        mine.raw["shortcuts"] = ["space.next": "Ctrl+Cmd+]", "tab.pin": "Ctrl+Cmd+P"]
        mine.raw["modules"] = ["peek": false]
        mine.settingsUpdatedAt = ["appearance": late, "compactSidebar": early, "shortcuts.space.next": early, "shortcuts.tab.pin": late]
        var theirs = Settings()
        theirs.raw["appearance"] = "light"
        theirs.raw["compactSidebar"] = false
        theirs.raw["searchEngine"] = "https://search.example.com/?q=%s"
        theirs.raw["shortcuts"] = ["space.next": "Ctrl+Alt+Right", "tab.pin": "Ctrl+Alt+P"]
        theirs.raw["modules"] = ["peek": true, "boosts": false]
        theirs.settingsUpdatedAt = ["appearance": early, "compactSidebar": late, "shortcuts.space.next": late,
                                    "shortcuts.tab.pin": early, "modules.boosts": late]

        let merged = mine.merging(theirs)
        // Later change wins, key by key.
        #expect(merged.raw["appearance"] == "dark")
        #expect(merged.raw["compactSidebar"] == false)
        #expect(merged.raw["shortcuts"]?.objectValue?["space.next"] == "Ctrl+Alt+Right")
        #expect(merged.raw["shortcuts"]?.objectValue?["tab.pin"] == "Ctrl+Cmd+P")
        // A key the map does not stamp counts as oldest: "modules.peek" has no time on either side, so mine stays.
        #expect(merged.raw["modules"]?.objectValue?["peek"] == false)
        #expect(merged.raw["modules"]?.objectValue?["boosts"] == false)
        // A setting this side has never held is taken.
        #expect(merged.raw["searchEngine"] == "https://search.example.com/?q=%s")
        // The merged map holds the winning time of every key.
        #expect(merged.settingsUpdatedAt["compactSidebar"] == late)
        #expect(merged.settingsUpdatedAt["appearance"] == late)
        #expect(merged.settingsUpdatedAt["shortcuts.space.next"] == late)
        #expect(merged.settingsUpdatedAt["modules.boosts"] == late)
        // Merging is the same from either side for the keys that were stamped differently.
        let other = theirs.merging(mine)
        #expect(other.raw["compactSidebar"] == merged.raw["compactSidebar"])
        #expect(other.raw["appearance"] == merged.raw["appearance"])
    }

    @Test("Every settings change in the app stamps its key, and a shortcut or module stamps its own entry")
    func stamping() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        let model = harness.model
        harness.clock.advance(10)
        try model.setCompactSidebar(true)
        #expect(model.store.document.settings.settingsUpdatedAt["compactSidebar"] == harness.clock.now)
        harness.clock.advance(10)
        try model.setShortcut(string: "Ctrl+Alt+K", for: CommandCatalog.ID.spaceNew)
        #expect(model.store.document.settings.settingsUpdatedAt["shortcuts.space.new"] == harness.clock.now)
        #expect(model.store.document.settings.settingsUpdatedAt["compactSidebar"] == harness.clock.now.addingTimeInterval(-10))
        harness.clock.advance(10)
        try model.setModule(.peek, enabled: false)
        #expect(model.store.document.settings.settingsUpdatedAt["modules.peek"] == harness.clock.now)
        // The map travels in the backup file, so it reaches the extension.
        let text = String(decoding: try await model.exportBackup(), as: UTF8.self)
        #expect(text.contains("settingsUpdatedAt"))
        #expect(text.contains("shortcuts.space.new"))
    }

    @Test("A setting changed later in the extension wins over the app's earlier one, and the app's later one stays")
    func pairedSettingsMerge() async throws {
        let e6 = AcceptanceE6Tests()
        let pair = try await e6.paired()
        let model = pair.model
        let ext = pair.ext
        let clock = pair.harness.clock
        clock.advance(100)
        try model.setCompactSidebar(true)
        #expect(await eventually { (ext.document?.object("settings")["compactSidebar"] as? Bool) == true })
        let appTime = clock.now
        // The extension changes the appearance later, and compact mode earlier than the app did.
        clock.advance(100)
        var copy = try unwrap(ext.document)
        var settings = copy.object("settings")
        settings["appearance"] = "light"
        settings["compactSidebar"] = false
        var stamps = settings["settingsUpdatedAt"] as? [String: Any] ?? [:]
        stamps["appearance"] = LifeboatTime.format(clock.now)
        stamps["compactSidebar"] = LifeboatTime.format(appTime.addingTimeInterval(-50))
        settings["settingsUpdatedAt"] = stamps
        copy["settings"] = settings
        ext.document = copy
        let replies = ext.received("data.replace").count
        ext.sendDataChanged()
        #expect(await ext.waitFor("data.replace", count: replies + 1))
        #expect(await eventually { model.settings.appearance == .light })
        #expect(model.settings.compactSidebar)
        #expect(ext.document?.object("settings")["compactSidebar"] as? Bool == true)
        #expect(ext.document?.object("settings")["appearance"] as? String == "light")
    }

    @Test("A hello with no token on a paired connection, after the confirmation's grace, asks the user again")
    func repairOnTokenlessHello() async throws {
        let e6 = AcceptanceE6Tests()
        let pair = try await e6.paired()
        let model = pair.model
        let ext = pair.ext
        #expect(model.isPaired(.chrome))
        pair.harness.clock.advance(PairingService.greetingGrace + 1)
        let welcomes = ext.received("welcome").count
        ext.token = nil
        ext.sendHello()
        #expect(await ext.waitFor("welcome", count: welcomes + 1))
        let welcome = try unwrap(ext.received("welcome").last?.object("payload"))
        #expect(welcome["paired"] as? Bool == false)
        #expect(welcome["needsConfirmation"] as? Bool == true)
        #expect(await eventually { model.pairing.requests.count == 1 })
        #expect(!model.isPaired(.chrome))
        #expect(model.pairing.knownPairs.isEmpty)
        // Chrome is still seen, through its own driver, with all data intact.
        #expect(model.session.connection(for: .chrome)?.isConnected == true)
        // Saying yes pairs it again with a new token.
        try model.confirmPairing(try unwrap(model.pairing.requests.first).id)
        #expect(await eventually { model.isPaired(.chrome) })
        #expect(ext.token != nil)
    }

    @Test("The extension id the host manifest allows is the one shared/schema/extension-id.json fixes")
    func extensionID() throws {
        let file = Fixtures.root.deletingLastPathComponent().appendingPathComponent("schema/extension-id.json")
        let ids = try unwrap(JSONValue.parse(try Data(contentsOf: file)).objectValue)
        #expect(PairingProtocol.extensionIDs == [try unwrap(ids["chrome"]?.stringValue)])
    }

    @Test("The error strings a receiver may rely on map to what the app reports", arguments: [
        ("notFound", DriverError.tabNotFound), ("denied", .accessDenied), ("unsupported", .unsupported("tabs.focus")),
        ("unknown", .unsupported("tabs.focus")), ("failed", .failed("failed")),
    ])
    func errorStrings(_ wire: String, _ expected: DriverError) async throws {
        let e6 = AcceptanceE6Tests()
        let pair = try await e6.paired()
        let model = pair.model
        model.pairingCommandTimeout = 2
        pair.ext.setFailure("tabs.focus", wire)
        let tab = e6.live(pair.window.tabs[1].ref)
        await #expect(throws: LifeboatError.browser(.chrome, expected)) { try await model.session.focus(tab) }
        #expect(PairingErrorCode.notFound == "notFound" && PairingErrorCode.denied == "denied" && PairingErrorCode.failed == "failed")
        #expect(PairingErrorCode.unknown == "unknown" && PairingErrorCode.unsupported == "unsupported" && PairingErrorCode.version == "version")
    }
}
