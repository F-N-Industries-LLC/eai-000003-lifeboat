import BrowserDriverKit
import Foundation

/// A routing rule as the rules list shows it.
public struct RuleRow: Identifiable, Equatable, Sendable {
    public var rule: RoutingRule
    /// What is wrong with the rule. A rule with problems is kept and shown, flagged.
    public var problems: [RuleProblem]
    /// The destination in words: a Space's name, a browser's name, "Google Chrome, profile Company", "The mini window".
    public var destinationTitle: String
    public var id: RuleID { rule.id }

    /// True when the rule can never fire as it stands: switched off, or with a problem that makes the router skip it.
    public var isSkipped: Bool {
        !rule.enabled || problems.contains {
            switch $0 {
            case .invalidRegularExpression, .nothingToMatch, .spaceMissing, .destinationIncomplete: return true
            case .profileNotSupported, .browserUnknown, .unportableRegularExpression: return false
            }
        }
    }

    /// The match in words: "host is zoom.us", "links from Slack", "address contains github.com/acme from Slack".
    public var matchSummary: String { Self.matchSummary(rule) }

    /// "host is zoom.us, open in Work".
    public var summary: String { "\(matchSummary), open in \(destinationTitle)" }

    static func matchSummary(_ rule: RoutingRule) -> String {
        let source = (rule.sourceApp ?? "").isEmpty ? nil : rule.sourceApp
        if rule.matchValue.isEmpty { return source.map { "links from \($0)" } ?? "nothing" }
        let match: String
        switch rule.matchType {
        case .contains: match = "address contains \(rule.matchValue)"
        case .startsWith: match = "address starts with \(rule.matchValue)"
        case .hostIs: match = "host is \(rule.matchValue)"
        case .hostEndsWith: match = "host ends with \(rule.matchValue)"
        case .regex: match = "address matches \(rule.matchValue)"
        }
        return source.map { "\(match) from \($0)" } ?? match
    }
}

/// The editable part of a rule: a match, an optional source app and a destination (F6 requirement 1).
public struct RuleDraft: Equatable, Sendable {
    public var matchType: RuleMatchType
    public var matchValue: String
    /// Bundle identifier or display name of the app the link comes from. Nil or empty for any app.
    public var sourceApp: String?
    public var destination: RuleDestination?
    public var enabled: Bool

    public init(matchType: RuleMatchType = .contains, matchValue: String = "", sourceApp: String? = nil,
                destination: RuleDestination? = nil, enabled: Bool = true) {
        self.matchType = matchType
        self.matchValue = matchValue
        self.sourceApp = sourceApp
        self.destination = destination
        self.enabled = enabled
    }

    public init(_ rule: RoutingRule) {
        self.init(matchType: rule.matchType, matchValue: rule.matchValue, sourceApp: rule.sourceApp,
                  destination: rule.destination, enabled: rule.enabled)
    }

    func applied(to rule: RoutingRule) -> RoutingRule {
        var result = rule
        result.matchType = matchType
        result.matchValue = matchValue.trimmingCharacters(in: .whitespacesAndNewlines)
        // A host typed into a host rule is stored as the host alone (build document X8).
        if matchType == .hostIs || matchType == .hostEndsWith { result.matchValue = RuleHost.normalize(result.matchValue) }
        let source = sourceApp?.trimmingCharacters(in: .whitespacesAndNewlines)
        result.sourceApp = (source?.isEmpty ?? true) ? nil : source
        if let destination { result.destination = destination }
        result.enabled = enabled
        return result
    }
}

/// How the value of a `hostIs` or `hostEndsWith` rule is stored (shared/schema/README.md, routing
/// rule 9): a scheme, a path (with any query or fragment), user info, a port, a leading `*.` and a
/// leading `www.` are removed and the rest is lowercased and written in its ASCII form (routing
/// rule 5), so `https://www.Example.com:8443/x`, `example.com` and `*.example.com` are all stored as
/// `example.com`, and `café.example` as `xn--caf-dma.example`. Matching compares hosts the same way.
public enum RuleHost {
    public static func normalize(_ value: String) -> String {
        var host = Substring(value.trimmingCharacters(in: .whitespacesAndNewlines))
        if let scheme = host.range(of: "://") { host = host[scheme.upperBound...] }
        if let end = host.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) { host = host[..<end] }
        if let at = host.lastIndex(of: "@") { host = host[host.index(after: at)...] }
        host = withoutPort(host)
        var result = host.lowercased()
        if result.hasPrefix("*.") { result.removeFirst(2) }
        if result.hasPrefix("www.") { result.removeFirst(4) }
        return HostASCII.ascii(result) ?? result
    }

    /// `[::1]:8080` keeps `[::1]`; `localhost:3000` keeps `localhost`. A host is never compared with its port.
    static func withoutPort(_ host: Substring) -> Substring {
        if host.hasPrefix("[") {
            guard let close = host.firstIndex(of: "]") else { return host }
            return host[...close]
        }
        guard let colon = host.lastIndex(of: ":"), host[host.index(after: colon)...].allSatisfy(\.isASCII),
              host[host.index(after: colon)...].allSatisfy(\.isNumber) else { return host }
        return host[..<colon]
    }
}

public extension LifeboatModel {
    // MARK: Reading

    /// The router for the rules as they stand. With link routing switched off, every link takes the fallback.
    var router: LinkRouter {
        let document = self.document
        guard document.settings.isEnabled(.routing) else {
            return LinkRouter(rules: [], spaceIDs: [], fallback: document.routingFallback.kind)
        }
        return LinkRouter(document: document)
    }

    /// Everything a rule's destination can be: every Space, every connected browser, every
    /// profile of a connected browser that can target profiles, and the mini window. A Safari
    /// profile is never offered (F6 requirement 8).
    var ruleDestinationOptions: [RuleDestinationOption] {
        var options = spaces.map { RuleDestinationOption(destination: .space($0.id), title: $0.name) }
        let usable = connections.filter { $0.isConnected && $0.hasDriver }
        for connection in usable {
            options.append(RuleDestinationOption(destination: .browser(connection.id), title: connection.descriptor.displayName))
        }
        for connection in usable where connection.descriptor.capabilities.profiles {
            for profile in connection.profiles {
                options.append(RuleDestinationOption(destination: .profile(browser: connection.id, directory: profile.directory),
                                                     title: "\(connection.descriptor.displayName), profile \(profile.name)"))
            }
        }
        options.append(RuleDestinationOption(destination: .miniWindow, title: "The mini window"))
        return options
    }

    /// What is wrong with a rule being edited, before it is saved.
    func problems(in draft: RuleDraft) -> [RuleProblem] {
        guard let destination = draft.destination else {
            var problems: [RuleProblem] = [.destinationIncomplete]
            if draft.matchValue.isEmpty, (draft.sourceApp ?? "").isEmpty { problems.insert(.nothingToMatch, at: 0) }
            return problems
        }
        let rule = draft.applied(to: RoutingRule(matchType: draft.matchType, matchValue: draft.matchValue, destination: destination, order: 0))
        return RuleValidator.problems(in: rule, spaceIDs: Set(document.spaces.map(\.id)), capabilities: session.capabilitiesByBrowser)
    }

    /// The test field (F6 requirement 6): which rule a pasted address would trigger, or the fallback.
    func testRoute(_ address: String, from source: SourceApp? = nil) -> RouteTestResult {
        let decision = router.route(address.trimmingCharacters(in: .whitespacesAndNewlines), from: source)
        let where_ = routeTitle(decision.destination)
        guard let ruleID = decision.ruleID, let rule = document.rule(ruleID) else {
            return RouteTestResult(decision: decision, rule: nil, summary: "No rule matches. It opens in \(where_).")
        }
        let position = (document.sortedRules.firstIndex { $0.id == ruleID } ?? 0) + 1
        return RouteTestResult(decision: decision, rule: rule,
                               summary: "Rule \(position) (\(RuleRow.matchSummary(rule))) opens this in \(where_).")
    }

    internal func routeTitle(_ destination: RouteDestination) -> String {
        switch destination {
        case .space(let id): return destinationTitle(.space(id))
        case .browser(let browser): return destinationTitle(.browser(browser))
        case .profile(let browser, let directory): return destinationTitle(.profile(browser: browser, directory: directory))
        case .miniWindow: return "the mini window"
        case .activeSpace: return "the active Space"
        }
    }

    // MARK: Editing

    /// Adds a rule at the end of the list. A rule with nothing to match, no destination, or a
    /// profile of a browser that cannot target profiles is refused. A regular expression that
    /// does not compile is saved and flagged, and never matches.
    @discardableResult
    func addRule(_ draft: RuleDraft) throws -> RoutingRule {
        try require(.routing)
        let blocking = problems(in: draft).filter(\.blocksSaving)
        guard blocking.isEmpty, let destination = draft.destination else { throw LifeboatError.invalidRule(blocking) }
        let rule = draft.applied(to: RoutingRule(matchType: draft.matchType, matchValue: draft.matchValue,
                                                 destination: destination, order: document.nextRuleOrder))
        try edit("Add rule") { $0.rules.append(rule) }
        refresh()
        return document.rule(rule.id) ?? rule
    }

    func updateRule(_ id: RuleID, _ draft: RuleDraft) throws {
        try require(.routing)
        guard document.rule(id) != nil else { throw LifeboatError.ruleNotFound }
        let blocking = problems(in: draft).filter(\.blocksSaving)
        guard blocking.isEmpty else { throw LifeboatError.invalidRule(blocking) }
        try edit("Change rule") { document in
            guard let index = document.rules.firstIndex(where: { $0.id == id }) else { throw LifeboatError.ruleNotFound }
            document.rules[index] = draft.applied(to: document.rules[index])
        }
        refresh()
    }

    func setRuleEnabled(_ id: RuleID, _ enabled: Bool) throws {
        try require(.routing)
        guard document.rule(id) != nil else { throw LifeboatError.ruleNotFound }
        try edit(enabled ? "Switch rule on" : "Switch rule off") { document in
            if let index = document.rules.firstIndex(where: { $0.id == id }) { document.rules[index].enabled = enabled }
        }
        refresh()
    }

    /// Deletes a rule. Can be undone.
    func deleteRule(_ id: RuleID) throws {
        try require(.routing)
        guard document.rule(id) != nil else { throw LifeboatError.ruleNotFound }
        try edit("Delete rule") { $0.rules.removeAll { $0.id == id } }
        refresh()
    }

    /// Moves a rule to a position in the list, counting from 0. The first match wins, so order matters.
    func moveRule(_ id: RuleID, toIndex index: Int) throws {
        try require(.routing)
        guard document.rule(id) != nil else { throw LifeboatError.ruleNotFound }
        var order = document.sortedRules.map(\.id).filter { $0 != id }
        order.insert(id, at: max(0, min(index, order.count)))
        try edit("Reorder rules") { document in
            for ruleIndex in document.rules.indices {
                if let position = order.firstIndex(of: document.rules[ruleIndex].id) {
                    document.rules[ruleIndex].order = Double(position + 1)
                }
            }
        }
        refresh()
    }

    /// What decides every link no rule matches: the mini window (the default) or the active Space.
    /// It stays editable with link routing switched off, because then it decides every link.
    func setRoutingFallback(_ kind: RoutingFallbackKind) throws {
        try edit("Change fallback") { $0.routingFallback.kind = kind }
        refresh()
    }
}
