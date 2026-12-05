import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// Build document X4 and shared/schema/README.md, "The lifeboat:// scheme".
@MainActor
@Suite("X4 lifeboat:// links")
struct AdditionsX4Tests {
    nonisolated static let encoded = "https%3A%2F%2Fexample.com%2Fpage%3Fa%3D1%26b%3D2"

    func document() -> (LifeboatDocument, Space, Space) {
        var document = LifeboatDocument()
        let work = Space(name: "Work", color: "#3B82F6", homeBrowser: .chrome, order: 1)
        let home = Space(name: "Home Base", color: "#EF4444", homeBrowser: .safari, order: 2)
        document.spaces = [work, home]
        return (document, work, home)
    }

    @Test("The allow-list is exactly the README's, and every id on it is a registered command")
    func allowList() {
        let readme = ["commandBar.open", "sidebar.toggle", "sidebar.toggleCompact", "space.next", "space.previous", "miniWindow.new",
                      "archive.open", "settings.open", "tab.showRecent", "help.guide"] + (1...9).map { "space.switch\($0)" }
        #expect(AppLinkParser.allowedCommands == Set(readme))
        for id in AppLinkParser.allowedCommands { #expect(CommandRegistry.standard.command(id) != nil, "\(id)") }
    }

    @Test("Links that are accepted, and what they mean")
    func accepted() throws {
        let (document, work, home) = document()
        let profiles: [BrowserID: [String]] = [.chrome: ["Default", "Profile 1"], .safari: []]
        func parse(_ text: String) -> AppLink? { try? AppLinkParser.parse(text, document: document, profiles: profiles).get() }
        let url = try unwrap(URL(string: "https://example.com/page?a=1&b=2"))

        #expect(parse("lifeboat://open?url=\(Self.encoded)") == .open(url: url, space: nil, browser: nil, profile: nil, mini: false))
        #expect(parse("lifeboat://open?url=\(Self.encoded)")?.destination == .activeSpace)
        #expect(parse("lifeboat://open?url=\(Self.encoded)&space=work") == .open(url: url, space: work.id, browser: nil, profile: nil, mini: false))
        #expect(parse("lifeboat://open?url=\(Self.encoded)&space=\(home.id)")?.destination == .space(home.id))
        #expect(parse("lifeboat://open?url=\(Self.encoded)&space=Home%20Base")?.destination == .space(home.id))
        #expect(parse("lifeboat://open?url=\(Self.encoded)&browser=chrome&profile=Profile%201")?.destination
            == .profile(browser: .chrome, directory: "Profile 1"))
        #expect(parse("lifeboat://open?url=\(Self.encoded)&browser=safari")?.destination == .browser(.safari))
        #expect(parse("lifeboat://open?url=\(Self.encoded)&mini=1&space=Work")?.destination == .miniWindow)
        #expect(parse("lifeboat://open?url=\(Self.encoded)&mini=0")?.destination == .activeSpace)
        #expect(parse("LIFEBOAT://open?url=http%3A%2F%2Fexample.org%2F") != nil)
        #expect(parse("lifeboat://space/Work") == .space(work.id))
        #expect(parse("lifeboat://space/home%20base") == .space(home.id))
        #expect(parse("lifeboat://space/\(work.id)/") == .space(work.id))
        #expect(parse("lifeboat://command/space.next") == .command("space.next"))
        #expect(parse("lifeboat://command/help.guide") == .command("help.guide"))
    }

    @Test("Links that are refused, each with its reason", arguments: [
        ("https://example.com/", AppLinkRefusal.notALifeboatLink),
        ("lifeboat://", .notALifeboatLink),
        ("lifeboat://delete/everything", .notALifeboatLink),
        ("lifeboat://open?url=javascript%3Aalert(1)", .invalidAddress),
        ("lifeboat://open?url=file%3A%2F%2F%2Fetc%2Fpasswd", .invalidAddress),
        ("lifeboat://open?url=", .invalidAddress),
        ("lifeboat://open?space=Work", .invalidAddress),
        ("lifeboat://open?url=\(encoded)&space=Nowhere", .unknownSpace),
        ("lifeboat://open?url=\(encoded)&browser=firefox", .unknownBrowser),
        ("lifeboat://open?url=\(encoded)&browser=Chrome", .unknownBrowser),
        ("lifeboat://open?url=\(encoded)&browser=chrome&profile=Profile%209", .unknownBrowser),
        ("lifeboat://open?url=\(encoded)&profile=Default", .notALifeboatLink),
        ("lifeboat://open?url=\(encoded)&browser=chrome&profile=..%2F..%2Fx", .notALifeboatLink),
        ("lifeboat://open?url=\(encoded)&space=%00", .notALifeboatLink),
        ("lifeboat://space/Nowhere", .unknownSpace),
        ("lifeboat://space/", .notALifeboatLink),
        ("lifeboat://command/sidebar.clear", .commandNotAllowed),
        ("lifeboat://command/space.delete", .commandNotAllowed),
        ("lifeboat://command/archive.clear", .commandNotAllowed),
        ("lifeboat://command/backup.import", .commandNotAllowed),
        ("lifeboat://command/backup.export", .commandNotAllowed),
        ("lifeboat://command/arcImport.start", .commandNotAllowed),
        ("lifeboat://command/import.bookmarks", .commandNotAllowed),
        ("lifeboat://command/tab.close", .commandNotAllowed),
        ("lifeboat://command/edit.undo", .commandNotAllowed),
        ("lifeboat://command/no.such", .commandNotAllowed),
        ("lifeboat://command/space.next?x=1", .notALifeboatLink),
    ])
    func refused(_ text: String, _ reason: AppLinkRefusal) {
        let (document, _, _) = document()
        let result = AppLinkParser.parse(text, document: document, profiles: [.chrome: ["Default"], .safari: []])
        #expect(result == .failure(reason), "\(text)")
        #expect(!reason.message.isEmpty)
    }

    @Test("Open, space and command links are carried out; the rules are skipped")
    func carriedOut() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        _ = try model.addRule(RuleDraft(matchType: .hostIs, matchValue: "example.com", destination: .miniWindow))
        setup.harness.safari.resetCalls()
        let opened = try await model.openAppLink("lifeboat://open?url=\(Self.encoded)&space=home")
        #expect(opened.opened?.place == .space(setup.home.id))
        #expect(setup.opens(setup.harness.safari).map(\.url.absoluteString) == ["https://example.com/page?a=1&b=2"])
        #expect(model.miniWindows.isEmpty)

        setup.harness.chrome.resetCalls()
        let profiled = try await model.openAppLink("lifeboat://open?url=https%3A%2F%2Fexample.org%2F&browser=chrome&profile=Profile%201")
        #expect(profiled.opened?.place == .browser(.chrome, profile: "Profile 1"))
        #expect(setup.opens(setup.harness.chrome).first?.profile == "Profile 1")

        await setup.harness.settle()
        try await model.activateSpace(setup.work.id)
        await setup.harness.settle()
        _ = try await model.openAppLink("lifeboat://space/Home")
        #expect(model.activeSpaceID == setup.home.id)
        _ = try await model.openAppLink("lifeboat://command/space.next")
        #expect(model.activeSpaceID != setup.home.id)
        _ = try await model.openAppLink("lifeboat://command/archive.open")
        #expect(model.panel == .archive)
        // urlArrived sends a lifeboat link here and anything else through routing.
        #expect(try await model.urlArrived("lifeboat://space/Work") == nil)
        #expect(model.activeSpaceID == setup.work.id)
    }

    @Test("The Shortcuts actions Open in Space and Switch Space follow the same rules")
    func shortcutsActions() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        #expect(model.spaceNamesForShortcuts == ["Work", "Home"])
        setup.harness.safari.resetCalls()
        let outcome = try await model.openInSpace("https://example.com/a b?x=1&y=+", space: "home")
        #expect(outcome.place == .space(setup.home.id))
        #expect(setup.opens(setup.harness.safari).first?.url.host == "example.com")
        await #expect(throws: LifeboatError.appLinkRefused(.invalidAddress)) { try await model.openInSpace("file:///etc/hosts", space: "Home") }
        await #expect(throws: LifeboatError.appLinkRefused(.unknownSpace)) { try await model.openInSpace("https://example.com/", space: "Nowhere") }
        await setup.harness.settle()
        try await model.switchToSpace(named: "HOME")
        #expect(model.activeSpaceID == setup.home.id)
        await #expect(throws: LifeboatError.appLinkRefused(.unknownSpace)) { try await model.switchToSpace(named: "Nowhere") }
        #expect(model.activeSpaceID == setup.home.id)
    }

    @Test("A refused link changes nothing: no tab, no Space switch, no edit, no command")
    func refusedChangesNothing() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        let pin = try model.addPinnedItem(url: "https://keep.example.com/", title: "Keep", inSpace: setup.work.id)
        let document = model.store.document
        let active = model.activeSpaceID
        let tabs = model.session.allTabs.map(\.ref)
        setup.harness.chrome.resetCalls()
        setup.harness.safari.resetCalls()
        for text in ["lifeboat://command/sidebar.clear", "lifeboat://command/space.delete", "lifeboat://command/archive.clear",
                     "lifeboat://open?url=javascript%3Aalert(1)", "lifeboat://space/Nowhere",
                     "lifeboat://open?url=\(Self.encoded)&space=Nowhere", "lifeboat://command/backup.export"] {
            await #expect(throws: LifeboatError.self) { try await model.openAppLink(text) }
        }
        await setup.harness.settle()
        #expect(model.store.document == document)
        #expect(model.store.document.item(pin.id) != nil)
        #expect(model.activeSpaceID == active)
        #expect(model.session.allTabs.map(\.ref) == tabs)
        #expect(setup.harness.chrome.calls.isEmpty)
        #expect(setup.harness.safari.calls.isEmpty)
        #expect(model.panel == nil)
        let error = try await thrownError { try await model.openAppLink("lifeboat://command/tab.close") }
        #expect(error == .appLinkRefused(.commandNotAllowed))
    }
}

/// Runs `body` and returns the LifeboatError it throws.
@MainActor
func thrownError(_ body: () async throws -> Any) async throws -> LifeboatError {
    do {
        _ = try await body()
    } catch let error as LifeboatError {
        return error
    }
    throw TestFailure.missing("an error")
}
