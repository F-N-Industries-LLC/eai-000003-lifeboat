import BrowserDriverKit
import Foundation

/// The app a link came from. Either part may be missing.
public struct SourceApp: Hashable, Sendable {
    /// Bundle identifier, for example `com.tinyspeck.slackmacgap`.
    public var identifier: String?
    /// The name the user sees, for example `Slack`.
    public var displayName: String?

    public init(identifier: String? = nil, displayName: String? = nil) {
        self.identifier = identifier
        self.displayName = displayName
    }

    /// True when `name` equals the identifier or the display name, ignoring case.
    public func matches(_ name: String) -> Bool {
        let wanted = name.lowercased()
        return identifier?.lowercased() == wanted || displayName?.lowercased() == wanted
    }
}

/// Where a link goes.
public enum RouteDestination: Hashable, Sendable {
    case space(SpaceID)
    case browser(BrowserID)
    case profile(browser: BrowserID, directory: String)
    case miniWindow
    case activeSpace

    /// `kind` and `value` as the routing fixtures write them.
    public var kind: String {
        switch self {
        case .space: return "space"
        case .browser: return "browser"
        case .profile: return "profile"
        case .miniWindow: return "miniWindow"
        case .activeSpace: return "activeSpace"
        }
    }

    public var value: String? {
        switch self {
        case .space(let id): return id
        case .browser(let id): return id.rawValue
        case .profile(let browser, let directory): return "\(browser.rawValue):\(directory)"
        case .miniWindow, .activeSpace: return nil
        }
    }
}

public struct RouteDecision: Equatable, Sendable {
    /// The rule that matched. Nil when the fallback decided.
    public var ruleID: RuleID?
    public var destination: RouteDestination
    public var isFallback: Bool { ruleID == nil }
}

/// Link routing exactly as shared/schema/README.md ("Routing rules") describes. A value type built
/// once from the rules, so regular expressions are compiled once and routing a link is cheap.
public struct LinkRouter: Sendable {
    private struct Compiled: @unchecked Sendable {
        var rule: RoutingRule
        var destination: RouteDestination
        /// Lowercased, ready to compare.
        var value: String
        // NSRegularExpression is immutable and safe to share once built.
        var regex: NSRegularExpression?
    }

    private let compiled: [Compiled]
    public let fallback: RouteDestination

    /// - Parameters:
    ///   - rules: in any order; they are sorted by `order` here.
    ///   - spaceIDs: the Spaces that exist. A rule whose destination Space is not among them is skipped.
    public init(rules: [RoutingRule], spaceIDs: Set<SpaceID>, fallback: RoutingFallbackKind) {
        self.fallback = fallback == .miniWindow ? .miniWindow : .activeSpace
        var compiled: [Compiled] = []
        for rule in rules.sorted(by: LifeboatDocument.byOrder) where rule.enabled {
            guard let destination = rule.destination else { continue }
            let target: RouteDestination
            switch destination {
            case .space(let id):
                guard spaceIDs.contains(id) else { continue }
                target = .space(id)
            case .browser(let id): target = .browser(id)
            case .profile(let browser, let directory): target = .profile(browser: browser, directory: directory)
            case .miniWindow: target = .miniWindow
            }
            // A rule with neither an address part nor a source app never matches.
            let hasSource = !(rule.sourceApp ?? "").isEmpty
            if rule.matchValue.isEmpty, !hasSource { continue }
            var regex: NSRegularExpression?
            if rule.matchType == .regex, !rule.matchValue.isEmpty {
                // A pattern that does not compile never matches.
                guard let built = Self.compile(rule.matchValue) else { continue }
                regex = built
            }
            var value = rule.matchValue.lowercased()
            if rule.matchType == .hostIs || rule.matchType == .hostEndsWith {
                // Hosts are compared in their ASCII form and without a port (routing rule 5), the
                // rule's value too, whenever and however it was saved.
                let bare = String(RuleHost.withoutPort(Substring(value)))
                value = HostASCII.ascii(bare) ?? bare
            }
            compiled.append(Compiled(rule: rule, destination: target, value: value, regex: regex))
        }
        self.compiled = compiled
    }

    public init(document: LifeboatDocument) {
        self.init(rules: document.rules, spaceIDs: Set(document.spaces.map(\.id)),
                  fallback: document.routingFallback.kind)
    }

    public static func compile(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    /// The first matching rule's destination, or the fallback.
    public func route(_ address: String, from source: SourceApp? = nil) -> RouteDecision {
        let lowered = address.lowercased()
        let host = AddressNormalizer.asciiHost(of: address)
        for entry in compiled {
            if let wanted = entry.rule.sourceApp, !wanted.isEmpty {
                guard let source, source.matches(wanted) else { continue }
            }
            if entry.value.isEmpty || Self.matches(entry, address: address, lowered: lowered, host: host) {
                return RouteDecision(ruleID: entry.rule.id, destination: entry.destination)
            }
        }
        return RouteDecision(ruleID: nil, destination: fallback)
    }

    private static func matches(_ entry: Compiled, address: String, lowered: String, host: String?) -> Bool {
        switch entry.rule.matchType {
        case .contains:
            return lowered.contains(entry.value)
        case .startsWith:
            if entry.value.contains("://") { return lowered.hasPrefix(entry.value) }
            return withoutSchemeAndWWW(lowered).hasPrefix(withoutWWW(entry.value))
        case .hostIs:
            guard let host else { return false }
            return withoutWWW(host) == withoutWWW(entry.value)
        case .hostEndsWith:
            guard let host else { return false }
            let suffix = entry.value.hasPrefix(".") ? String(entry.value.dropFirst()) : entry.value
            guard !suffix.isEmpty else { return false }
            return host == suffix || host.hasSuffix("." + suffix)
        case .regex:
            guard let regex = entry.regex else { return false }
            let range = NSRange(address.startIndex..., in: address)
            return regex.firstMatch(in: address, options: [], range: range) != nil
        }
    }

    private static func withoutWWW(_ text: String) -> String {
        text.hasPrefix("www.") ? String(text.dropFirst(4)) : text
    }

    private static func withoutSchemeAndWWW(_ lowered: String) -> String {
        guard let range = lowered.range(of: "://") else { return withoutWWW(lowered) }
        return withoutWWW(String(lowered[range.upperBound...]))
    }
}

// MARK: - Editing rules

/// What is wrong with a rule as the user has typed it. Shown beside the rule in settings.
public enum RuleProblem: Hashable, Sendable {
    /// The regular expression does not compile, so the rule never matches.
    case invalidRegularExpression(String)
    /// No address part and no source app: the rule would never match.
    case nothingToMatch
    /// The destination Space no longer exists, so the rule is skipped.
    case spaceMissing
    /// The destination names a browser that cannot target profiles (a Safari profile is never a destination).
    case profileNotSupported(BrowserID)
    /// The destination kind and value do not fit together.
    case destinationIncomplete
    /// The destination browser is not one this Mac has a driver for.
    case browserUnknown(BrowserID)
    /// The pattern uses `\w`, `\W`, `\d`, `\D`, `\b` or `\B`, which match only ASCII in the extension but every
    /// language's letters and digits here and on Windows (shared/schema/README.md, routing rule 5). A warning only.
    case unportableRegularExpression

    public var message: String {
        switch self {
        case .invalidRegularExpression(let detail):
            return "This regular expression cannot be read, so the rule never matches. \(detail)"
        case .nothingToMatch: return "Give the rule an address to match or a source app."
        case .spaceMissing: return "The Space this rule sends links to no longer exists, so the rule is skipped."
        case .profileNotSupported(let browser):
            return "Profiles of \(browser.rawValue) cannot be targeted, so this cannot be a destination."
        case .destinationIncomplete: return "Choose where matching links should open."
        case .browserUnknown(let browser): return "The browser “\(browser.rawValue)” is not available on this Mac."
        case .unportableRegularExpression:
            return "\\w, \\d and \\b match only ASCII letters and digits in the browser extension but letters and digits of every language on Mac and Windows. Use [A-Za-z0-9_] or [0-9] for a rule that works the same everywhere."
        }
    }

    /// True for problems that stop a rule from being saved at all.
    public var blocksSaving: Bool {
        switch self {
        case .nothingToMatch, .profileNotSupported, .destinationIncomplete: return true
        case .invalidRegularExpression, .spaceMissing, .browserUnknown, .unportableRegularExpression: return false
        }
    }
}

public enum RuleValidator {
    /// Why a regular expression does not compile, or nil when it does.
    public static func regularExpressionError(_ pattern: String) -> String? {
        do {
            _ = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
            return nil
        } catch {
            return (error as NSError).localizedDescription
        }
    }

    /// True when the pattern uses `\w`, `\W`, `\d`, `\D`, `\b` or `\B`. Read left to right, a backslash and the
    /// character after it are one escape, so in `\\w` the `w` is a plain letter
    /// (shared/fixtures/routing/regex-portability.json).
    public static func usesUnicodeSensitiveClass(_ pattern: String) -> Bool {
        var escaped = false
        for character in pattern {
            if escaped {
                if "wWdDbB".contains(character) { return true }
                escaped = false
            } else if character == "\\" {
                escaped = true
            }
        }
        return false
    }

    /// Everything wrong with a rule.
    /// - Parameter capabilities: what each known browser can do. A browser that is missing here is unknown.
    public static func problems(in rule: RoutingRule, spaceIDs: Set<SpaceID>,
                                capabilities: [BrowserID: BrowserCapabilities]) -> [RuleProblem] {
        var problems: [RuleProblem] = []
        if rule.matchValue.isEmpty, (rule.sourceApp ?? "").isEmpty { problems.append(.nothingToMatch) }
        if rule.matchType == .regex, !rule.matchValue.isEmpty, let error = regularExpressionError(rule.matchValue) {
            problems.append(.invalidRegularExpression(error))
        }
        if rule.matchType == .regex, usesUnicodeSensitiveClass(rule.matchValue) { problems.append(.unportableRegularExpression) }
        switch rule.destination {
        case nil:
            problems.append(.destinationIncomplete)
        case .space(let id):
            if !spaceIDs.contains(id) { problems.append(.spaceMissing) }
        case .browser(let browser):
            if capabilities[browser] == nil { problems.append(.browserUnknown(browser)) }
        case .profile(let browser, _):
            if let known = capabilities[browser] {
                if !known.profiles { problems.append(.profileNotSupported(browser)) }
            } else {
                problems.append(.browserUnknown(browser))
            }
        case .miniWindow:
            break
        }
        return problems
    }
}

/// One choice in the destination picker of a rule.
public struct RuleDestinationOption: Hashable, Sendable, Identifiable {
    public var destination: RuleDestination
    public var title: String
    public var id: String { "\(destination.kind.rawValue):\(destination.value ?? "")" }
}

/// What the test field in settings shows for a pasted address.
public struct RouteTestResult: Equatable, Sendable {
    public var decision: RouteDecision
    /// The rule that would fire. Nil when the fallback decides.
    public var rule: RoutingRule?
    /// One sentence: "Rule 2 (host is github.com) opens this in Work." or "No rule matches. It opens in the mini window."
    public var summary: String
}
