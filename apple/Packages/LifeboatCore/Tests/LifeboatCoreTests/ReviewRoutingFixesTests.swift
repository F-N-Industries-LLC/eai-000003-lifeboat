import Foundation
import Testing
@testable import LifeboatCore

/// Host routing rules: a value typed with a port is saved without it, and hosts are compared in
/// ASCII form (shared/fixtures/routing/rule-hosts.json, which every product can run).
@Suite("Review fixes: host rules")
struct ReviewRoutingFixesTests {
    static func fixture() throws -> JSONObject {
        guard case .object(let root) = try Fixtures.json("routing/rule-hosts.json") else { throw TestFailure.missing("fixture") }
        return root
    }

    @Test("A host typed into a host rule is saved without scheme, path, user info or port, in ASCII")
    func normalize() throws {
        guard case .array(let cases) = try Self.fixture()["normalize"] else { throw TestFailure.missing("normalize") }
        #expect(cases.count >= 9)
        for value in cases {
            guard case .object(let row) = value, case .string(let input) = row["input"], case .string(let saved) = row["saved"]
            else { throw TestFailure.missing("row") }
            #expect(RuleHost.normalize(input) == saved, "\(input)")
        }
    }

    @Test("A rule saved from what the user typed matches the addresses it names, port or not, Unicode or Punycode")
    func matches() throws {
        guard case .array(let cases) = try Self.fixture()["matches"] else { throw TestFailure.missing("matches") }
        #expect(cases.count >= 10)
        for value in cases {
            guard case .object(let row) = value, case .string(let type) = row["matchType"], case .string(let typed) = row["typed"],
                  case .string(let url) = row["url"], case .bool(let expected) = row["expect"],
                  let matchType = RuleMatchType(rawValue: type) else { throw TestFailure.missing("row") }
            let rule = RoutingRule(matchType: matchType, matchValue: RuleHost.normalize(typed), destination: .space("work"), order: 1)
            let router = LinkRouter(rules: [rule], spaceIDs: ["work"], fallback: .miniWindow)
            #expect((router.route(url).ruleID == rule.id) == expected, "\(type) \(typed) on \(url)")
        }
    }

    @Test("A value stored as an earlier version saved it is compared in ASCII form without a port (fixture 'stored')")
    func storedValues() throws {
        guard case .array(let cases) = try Self.fixture()["stored"] else { throw TestFailure.missing("stored") }
        #expect(cases.count >= 8)
        for value in cases {
            guard case .object(let row) = value, case .string(let type) = row["matchType"], case .string(let stored) = row["value"],
                  case .string(let url) = row["url"], case .bool(let expected) = row["expect"],
                  let matchType = RuleMatchType(rawValue: type) else { throw TestFailure.missing("row") }
            let rule = RoutingRule(matchType: matchType, matchValue: stored, destination: .space("work"), order: 1)
            let router = LinkRouter(rules: [rule], spaceIDs: ["work"], fallback: .miniWindow)
            #expect((router.route(url).ruleID == rule.id) == expected, "\(type) \(stored) on \(url)")
        }
    }

    @Test("A regex rule using \\w, \\d or \\b gets a warning that neither blocks saving nor skips the rule (shared/fixtures/routing/regex-portability.json)")
    func regexPortability() throws {
        guard case .object(let root) = try Fixtures.json("routing/regex-portability.json"),
              case .array(let cases) = root["patterns"] else { throw TestFailure.missing("patterns") }
        #expect(cases.count >= 12)
        for value in cases {
            guard case .object(let row) = value, case .string(let pattern) = row["pattern"], case .bool(let warn) = row["warn"]
            else { throw TestFailure.missing("row") }
            let rule = RoutingRule(matchType: .regex, matchValue: pattern, destination: .space("work"), order: 1)
            let problems = RuleValidator.problems(in: rule, spaceIDs: ["work"], capabilities: [:])
            #expect(problems.contains(.unportableRegularExpression) == warn, "\(pattern)")
            #expect(!problems.contains { $0.blocksSaving }, "\(pattern)")
            let listed = RuleRow(rule: rule, problems: problems, destinationTitle: "Work")
            #expect(!listed.isSkipped, "\(pattern)")
        }
        #expect(RuleProblem.unportableRegularExpression.message ==
            "\\w, \\d and \\b match only ASCII letters and digits in the browser extension but letters and digits of every language on Mac and Windows. Use [A-Za-z0-9_] or [0-9] for a rule that works the same everywhere.")
        // Only regex rules are read as patterns.
        let contains = RoutingRule(matchType: .contains, matchValue: "\\d", destination: .space("work"), order: 1)
        #expect(!RuleValidator.problems(in: contains, spaceIDs: ["work"], capabilities: [:]).contains(.unportableRegularExpression))
    }

    @Test("A rule saved with a port or in Unicode by an earlier version still matches")
    func legacyValues() {
        for (value, url) in [("localhost:3000", "http://localhost:3000/x"), ("café.example", "https://xn--caf-dma.example/"),
                             ("intranet.example.com:8443", "https://intranet.example.com/")] {
            let rule = RoutingRule(matchType: .hostIs, matchValue: value, destination: .space("work"), order: 1)
            #expect(LinkRouter(rules: [rule], spaceIDs: ["work"], fallback: .miniWindow).route(url).ruleID == rule.id, "\(value)")
        }
    }

    @Test("Punycode encodes labels as RFC 3492 and IDNA do")
    func punycode() {
        #expect(Punycode.encode("café") == "caf-dma")
        #expect(Punycode.encode("bücher") == "bcher-kva")
        #expect(Punycode.encode("münchen") == "mnchen-3ya")
        #expect(Punycode.encode("例え") == "r8jz45g")
        #expect(HostASCII.ascii("例え.テスト") == "xn--r8jz45g.xn--zckzah")
        #expect(HostASCII.ascii("Example.COM") == "example.com")
        #expect(HostASCII.ascii("[::1]") == "[::1]")
        #expect(AddressNormalizer.asciiHost(of: "https://Café.Example:8080/x") == "xn--caf-dma.example")
    }

    @Test("Through the model: a rule typed with a port is saved without it and fires")
    @MainActor
    func throughTheModel() async throws {
        let harness = try Harness()
        let work = try harness.model.createSpace(name: "Work", homeBrowser: .chrome)
        let rule = try harness.model.addRule(RuleDraft(matchType: .hostIs, matchValue: "https://intranet.example.com:8443/",
                                                       destination: .space(work.id)))
        #expect(rule.matchValue == "intranet.example.com")
        #expect(harness.model.router.route("https://intranet.example.com:8443/wiki").ruleID == rule.id)
    }
}
