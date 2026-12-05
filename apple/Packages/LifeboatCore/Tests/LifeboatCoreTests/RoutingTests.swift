import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// shared/fixtures/routing/routing-table.json, read into the router's own types.
struct RoutingTable: Sendable {
    struct Case: Sendable, CustomTestStringConvertible {
        var name: String
        var url: String
        var sourceApp: String?
        var fallback: RoutingFallbackKind?
        var ruleID: String?
        var kind: String
        var value: String?

        var testDescription: String { name }
    }

    var rules: [RoutingRule]
    var spaceIDs: Set<SpaceID>
    var fallback: RoutingFallbackKind
    var cases: [Case]
    var fallbackCases: [Case]

    static let shared: RoutingTable = {
        guard let root = try? Fixtures.json("routing/routing-table.json") else {
            return RoutingTable(rules: [], spaceIDs: [], fallback: .miniWindow, cases: [], fallbackCases: [])
        }
        func readCase(_ value: JSONValue) -> Case {
            Case(name: value.path("name")?.stringValue ?? "", url: value.path("url")?.stringValue ?? "",
                 sourceApp: value.path("sourceApp")?.stringValue,
                 fallback: value.path("fallback", "kind")?.stringValue.flatMap(RoutingFallbackKind.init(rawValue:)),
                 ruleID: value.path("expect", "ruleId")?.stringValue, kind: value.path("expect", "kind")?.stringValue ?? "",
                 value: value.path("expect", "value")?.stringValue)
        }
        return RoutingTable(
            rules: (root.path("rules")?.arrayValue ?? []).compactMap { $0.objectValue.flatMap(RoutingRule.init(json:)) },
            spaceIDs: Set((root.path("spaces")?.arrayValue ?? []).compactMap { $0.path("id")?.stringValue }),
            fallback: root.path("fallback", "kind")?.stringValue.flatMap(RoutingFallbackKind.init(rawValue:)) ?? .miniWindow,
            cases: (root.path("cases")?.arrayValue ?? []).map(readCase),
            fallbackCases: (root.path("fallbackCases")?.arrayValue ?? []).map(readCase))
    }()

    func check(_ entry: Case) {
        let router = LinkRouter(rules: rules, spaceIDs: spaceIDs, fallback: entry.fallback ?? fallback)
        // The table gives one name per app. A link may arrive with it as the bundle identifier or as the display name.
        for source in [entry.sourceApp.map { SourceApp(identifier: $0) }, entry.sourceApp.map { SourceApp(displayName: $0) }] {
            let decision = router.route(entry.url, from: source)
            #expect(decision.ruleID == entry.ruleID, "\(entry.name): rule")
            #expect(decision.destination.kind == entry.kind, "\(entry.name): kind")
            #expect(decision.destination.value == entry.value, "\(entry.name): value")
            #expect(decision.isFallback == (entry.ruleID == nil))
        }
    }
}

@Suite("Link routing: the shared table")
struct RoutingTableTests {
    @Test("The table is read completely")
    func tableIsComplete() throws {
        let root = try Fixtures.json("routing/routing-table.json")
        #expect(RoutingTable.shared.rules.count == root.path("rules")?.arrayValue?.count)
        #expect(RoutingTable.shared.cases.count == 26)
        #expect(RoutingTable.shared.fallbackCases.count == 1)
    }

    @Test("Every case of the routing table", arguments: RoutingTable.shared.cases)
    func routingCase(_ entry: RoutingTable.Case) {
        RoutingTable.shared.check(entry)
    }

    @Test("Every fallback case of the routing table", arguments: RoutingTable.shared.fallbackCases)
    func fallbackCase(_ entry: RoutingTable.Case) {
        RoutingTable.shared.check(entry)
    }
}

@Suite("Link routing: rules")
struct RoutingRuleTests {
    static let work = "11111111-1111-4111-8111-111111111111"
    static let capabilities: [BrowserID: BrowserCapabilities] = [
        .chrome: BrowserCapabilities(profiles: true, chromelessMiniWindow: true),
        .safari: BrowserCapabilities(profiles: false, chromelessMiniWindow: false),
    ]

    func problems(_ rule: RoutingRule) -> [RuleProblem] {
        RuleValidator.problems(in: rule, spaceIDs: [Self.work], capabilities: Self.capabilities)
    }

    @Test("The first match wins and a rule that is switched off is passed over")
    func firstMatchWins() {
        var a = RoutingRule(matchType: .contains, matchValue: "github.com/acme", destination: .space("work"), order: 1)
        let b = RoutingRule(matchType: .hostIs, matchValue: "github.com", destination: .space("home"), order: 2)
        var router = LinkRouter(rules: [b, a], spaceIDs: ["work", "home"], fallback: .miniWindow)
        #expect(router.route("https://github.com/acme/app").destination == .space("work"))
        #expect(router.route("https://github.com/other/app").destination == .space("home"))
        a.enabled = false
        router = LinkRouter(rules: [a, b], spaceIDs: ["work", "home"], fallback: .miniWindow)
        #expect(router.route("https://github.com/acme/app").destination == .space("home"))
        #expect(router.route("https://example.com/").destination == .miniWindow)
    }

    @Test("A regular expression that does not compile is flagged and never matches")
    func badRegularExpression() {
        let rule = RoutingRule(matchType: .regex, matchValue: "([unclosed", destination: .miniWindow, order: 1)
        let found = problems(rule)
        #expect(found.count == 1)
        guard case .invalidRegularExpression(let detail) = found.first else {
            Issue.record("expected an invalid regular expression, got \(found)")
            return
        }
        #expect(!detail.isEmpty)
        #expect(RuleValidator.regularExpressionError("([unclosed") != nil)
        #expect(RuleValidator.regularExpressionError("^https://(www\\.)?example\\.com/") == nil)
        let router = LinkRouter(rules: [rule], spaceIDs: [], fallback: .activeSpace)
        #expect(router.route("https://([unclosed.example/").isFallback)
        #expect(problems(RoutingRule(matchType: .regex, matchValue: "^https://docs\\.", destination: .miniWindow, order: 1)).isEmpty)
    }

    @Test("Validation names every other thing that can be wrong with a rule")
    func validation() {
        #expect(problems(RoutingRule(matchType: .contains, matchValue: "", destination: .miniWindow, order: 1)) == [.nothingToMatch])
        #expect(problems(RoutingRule(matchType: .contains, matchValue: "", sourceApp: "Slack", destination: .miniWindow, order: 1)).isEmpty)
        #expect(problems(RoutingRule(matchType: .hostIs, matchValue: "a.example", destination: .space("gone"), order: 1)) == [.spaceMissing])
        #expect(problems(RoutingRule(matchType: .hostIs, matchValue: "a.example", destination: .space(Self.work), order: 1)).isEmpty)
        #expect(problems(RoutingRule(matchType: .hostIs, matchValue: "a.example", destination: .browser("orion"), order: 1)) == [.browserUnknown("orion")])
        #expect(problems(RoutingRule(matchType: .hostIs, matchValue: "a.example", destination: .profile(browser: .chrome, directory: "Profile 1"), order: 1)).isEmpty)
        // A Safari profile is never a destination.
        let safariProfile = RoutingRule(matchType: .hostIs, matchValue: "a.example", destination: .profile(browser: .safari, directory: "Work"), order: 1)
        #expect(problems(safariProfile) == [.profileNotSupported(.safari)])
        #expect(RuleProblem.profileNotSupported(.safari).blocksSaving)
        let incomplete = RoutingRule(id: "r", matchType: .hostIs, matchValue: "a.example", sourceApp: nil, destinationKind: .space,
                                     destinationValue: nil, enabled: true, order: 1, updatedAt: nil, extra: [:])
        #expect(problems(incomplete) == [.destinationIncomplete])
        for problem in [RuleProblem.nothingToMatch, .spaceMissing, .destinationIncomplete, .browserUnknown("orion"),
                        .profileNotSupported(.safari), .invalidRegularExpression("x")] {
            #expect(!problem.message.isEmpty)
        }
    }

    @Test("A rule whose Space is gone is skipped, not followed")
    func missingSpaceIsSkipped() {
        let rule = RoutingRule(matchType: .hostIs, matchValue: "a.example", destination: .space("gone"), order: 1)
        let router = LinkRouter(rules: [rule], spaceIDs: ["other"], fallback: .miniWindow)
        #expect(router.route("https://a.example/").isFallback)
    }

    @Test("Destinations are stored in the form the data file uses")
    func destinationForms() {
        #expect(RuleDestination(kind: .profile, value: "chrome:Profile 1") == .profile(browser: .chrome, directory: "Profile 1"))
        #expect(RuleDestination.profile(browser: .chrome, directory: "Profile 1").value == "chrome:Profile 1")
        #expect(RuleDestination(kind: .profile, value: "chrome") == nil)
        #expect(RuleDestination(kind: .space, value: nil) == nil)
        #expect(RuleDestination(kind: .miniWindow, value: nil) == .miniWindow)
        #expect(RuleDestination(kind: .browser, value: "safari") == .browser(.safari))
    }
}

@Suite("Shortcuts")
struct ShortcutTests {
    @Test("The stored form is parsed leniently and written canonically")
    func parseAndFormat() throws {
        #expect(Shortcut("Ctrl+Alt+Space")?.description == "Ctrl+Alt+Space")
        #expect(Shortcut("cmd+shift+k")?.description == "Shift+Cmd+K")
        #expect(Shortcut("Command + Option + Control + Shift + f5")?.description == "Ctrl+Alt+Shift+Cmd+F5")
        #expect(Shortcut("Cmd++")?.description == "Cmd++")
        #expect(Shortcut("Ctrl+]")?.key == "]")
        #expect(Shortcut("Meta+Enter")?.description == "Cmd+Return")
        #expect(Shortcut("F12")?.modifiers == [])
        let shortcut = try unwrap(Shortcut("Ctrl+Cmd+K"))
        #expect(shortcut.modifiers == [.control, .command])
        #expect(shortcut.key == "K")
        #expect(shortcut.displayString == "⌃⌘K")
        #expect(shortcut.spokenString == "Control Command K")
        #expect(Shortcut(shortcut.description) == shortcut)
    }

    @Test("What is not a shortcut is refused", arguments: ["", "   ", "Ctrl+", "Ctrl+Ctrl+K", "Hyper+K", "Ctrl+Bogus", "Ctrl+K+J"])
    func refused(_ text: String) {
        #expect(Shortcut(text) == nil)
    }

    @Test("Every command has an id, and the defaults do not collide")
    func defaults() {
        let catalog = CommandCatalog.standard
        #expect(Set(catalog.commands.map(\.id)).count == catalog.commands.count)
        let table = ShortcutTable(catalog: catalog, settings: Settings())
        #expect(table.conflicts.isEmpty)
        #expect(table.bindings.filter { !$0.isDefault }.isEmpty)
        #expect(table.binding(for: CommandCatalog.ID.commandBarOpen)?.shortcut?.description == "Ctrl+Alt+Space")
        #expect(table.binding(for: CommandCatalog.ID.spaceSwitch(9))?.shortcut?.description == "Ctrl+9")
        #expect(table.binding(for: CommandCatalog.ID.spaceNew)?.shortcut == nil)
    }

    @Test("Rebinding, unbinding, conflicts and unreadable stored values")
    func tableFromSettings() throws {
        var settings = Settings()
        settings.setStoredShortcut("Ctrl+Cmd+S", for: CommandCatalog.ID.commandBarOpen)
        settings.setStoredShortcut("", for: CommandCatalog.ID.spaceNext)
        settings.setStoredShortcut("Banana", for: CommandCatalog.ID.spacePrevious)
        let table = ShortcutTable(catalog: .standard, settings: settings)

        let rebound = try unwrap(table.binding(for: CommandCatalog.ID.commandBarOpen))
        #expect(rebound.shortcut?.description == "Ctrl+Cmd+S")
        #expect(!rebound.isDefault)
        #expect(table.binding(for: CommandCatalog.ID.spaceNext)?.shortcut == nil)
        #expect(table.binding(for: CommandCatalog.ID.spaceNext)?.isUnreadable == false)
        #expect(table.binding(for: CommandCatalog.ID.spacePrevious)?.isUnreadable == true)

        // The command bar now shares its shortcut with "show or hide the sidebar".
        #expect(table.conflicts.count == 1)
        #expect(Set(table.conflicts[0].commandIDs) == [CommandCatalog.ID.commandBarOpen, CommandCatalog.ID.sidebarToggle])
        let shared = try unwrap(Shortcut("Ctrl+Cmd+S"))
        #expect(table.command(for: shared) == nil)
        #expect(table.commands(using: shared, except: CommandCatalog.ID.commandBarOpen).map(\.id) == [CommandCatalog.ID.sidebarToggle])

        // A feature that is switched off does not take part.
        settings.setModule(.sidebar, enabled: false)
        let withoutSidebar = ShortcutTable(catalog: .standard, settings: settings)
        #expect(withoutSidebar.conflicts.isEmpty)
        #expect(withoutSidebar.command(for: shared)?.id == CommandCatalog.ID.commandBarOpen)
        #expect(withoutSidebar.binding(for: CommandCatalog.ID.sidebarToggle)?.isActive == false)
    }

    @Test("A later feature can register its own commands")
    func registering() {
        var catalog = CommandCatalog.standard
        let count = catalog.commands.count
        catalog.register(CommandDescriptor(id: "peek.open", title: "Peek", category: "Peek", defaultShortcut: "Ctrl+Cmd+P", module: .peek))
        catalog.register(CommandDescriptor(id: "peek.open", title: "Peek at a link", category: "Peek", defaultShortcut: "Ctrl+Cmd+P", module: .peek))
        #expect(catalog.commands.count == count + 1)
        #expect(catalog.command("peek.open")?.title == "Peek at a link")
    }
}
