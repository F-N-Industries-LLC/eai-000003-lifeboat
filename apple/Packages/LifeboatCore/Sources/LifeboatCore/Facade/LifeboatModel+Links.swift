import BrowserDriverKit
import Foundation

/// What happened to a link Lifeboat was asked to open.
public struct LinkOutcome: Equatable, Sendable {
    /// Where the link really opened.
    public enum Place: Equatable, Sendable {
        case space(SpaceID)
        case browser(BrowserID, profile: String?)
        case miniWindow
    }

    /// What the rules decided.
    public var decision: RouteDecision
    public var place: Place
    /// The tab, when the browser reported one.
    public var tab: TabRef?
    /// The window, for a mini window.
    public var window: WindowRef?
    /// Set when the link could not go where the rules said and went somewhere else instead.
    public var note: String?
}

public extension LifeboatModel {
    /// The one way in for a link from outside: "a link arrived from app X". The app layer calls
    /// this from its URL handler (Lifeboat as the default browser) with the app the link came
    /// from, when macOS says. The rules decide where the link goes, the first match wins, and the
    /// fallback takes the rest; the destination is then carried out: a Space, a browser, a Chrome
    /// profile or the mini window. A browser that is not running is started. A link is never
    /// dropped: if its destination cannot take it, it goes to the fallback, and failing that to
    /// the active Space, and `LinkOutcome.note` says so.
    ///
    /// A local file (an `.html` file opened with Lifeboat) has no rule to match and opens in the
    /// active Space. Anything else is refused as not an address.
    @discardableResult
    func linkArrived(_ address: String, from source: SourceApp? = nil) async throws -> LinkOutcome {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), url.isFileURL {
            defer { refresh() }
            return try await deliver(url, to: .activeSpace, decision: RouteDecision(ruleID: nil, destination: .activeSpace), note: nil)
        }
        return try await route(address, from: source, unlessRuled: nil)
    }

    /// Opens a web address through the routing rules. The same path as `linkArrived`, for a caller
    /// that already knows it holds a web address.
    ///
    /// - Parameter source: the app the link came from, when known.
    @discardableResult
    func openLink(_ address: String, from source: SourceApp? = nil) async throws -> LinkOutcome {
        try await route(address, from: source, unlessRuled: nil)
    }

    /// Routes an address and carries the destination out. Links from other apps and pages restored
    /// from the archive (F6 requirement 7) both come through here.
    ///
    /// - Parameter home: where the address goes when no rule matches it, in place of the fallback.
    ///   A restored page names its original Space here.
    @discardableResult
    internal func route(_ address: String, from source: SourceApp?, unlessRuled home: RouteDestination?) async throws -> LinkOutcome {
        defer { refresh() }
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AddressNormalizer.isWebAddress(trimmed), let url = URL(string: trimmed) else {
            throw LifeboatError.invalidAddress(address)
        }
        let router = self.router
        var decision = router.route(trimmed, from: source)
        if decision.isFallback, let home { decision.destination = home }
        do {
            let outcome = try await deliver(url, to: decision.destination, decision: decision, note: nil)
            logRoute(outcome, fellBack: false)
            return outcome
        } catch let error as LifeboatError {
            // The destination could not take it. Try the fallback, then the active Space.
            let note = "\(routeTitle(decision.destination).capitalizedFirst) could not open this link. \(error.message)"
            for alternative in [router.fallback, .activeSpace] where alternative != decision.destination {
                if let outcome = try? await deliver(url, to: alternative, decision: decision, note: note) {
                    logRoute(outcome, fellBack: true)
                    return outcome
                }
            }
            throw error
        }
    }

    /// One line for a routed link: where it went and why, never what it was.
    private func logRoute(_ outcome: LinkOutcome, fellBack: Bool) {
        diagnostics.record(.linkRouted, DiagnosticField(.place, .code(Self.code(for: outcome.place))),
                           DiagnosticField(.kind, .code(outcome.decision.ruleID == nil ? "fallback" : "rule")),
                           DiagnosticField(.ok, .flag(!fellBack)))
    }

    /// Opens an address in the active Space, without consulting the rules.
    @discardableResult
    func openInActiveSpace(_ address: String) async throws -> LinkOutcome {
        defer { refresh() }
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AddressNormalizer.isWebAddress(trimmed), let url = URL(string: trimmed) else {
            throw LifeboatError.invalidAddress(address)
        }
        return try await deliver(url, to: .activeSpace, decision: RouteDecision(ruleID: nil, destination: .activeSpace), note: nil)
    }

    internal func deliver(_ url: URL, to destination: RouteDestination, decision: RouteDecision,
                         note: String?) async throws -> LinkOutcome {
        switch destination {
        case .space(let id):
            let tab = try await session.open(url, in: id, activate: true)
            return LinkOutcome(decision: decision, place: .space(id), tab: tab, window: tab?.window, note: note)
        case .browser(let browser):
            let tab = try await session.open(url, inBrowser: browser, activate: true)
            return LinkOutcome(decision: decision, place: .browser(browser, profile: nil), tab: tab, window: tab?.window, note: note)
        case .profile(let browser, let directory):
            let tab = try await session.open(url, inBrowser: browser, profile: directory, activate: true)
            return LinkOutcome(decision: decision, place: .browser(browser, profile: directory), tab: tab, window: tab?.window, note: note)
        case .miniWindow:
            let settings = document.settings
            guard settings.isEnabled(.miniWindow), settings.miniWindowEnabled else {
                // With the mini window switched off, its links go to the active Space.
                return try await deliver(url, to: .activeSpace, decision: decision, note: note)
            }
            let result: OpenResult
            if let opener = miniWindowOpener {
                result = try await opener(url)
            } else {
                result = try await openMiniWindowPage(url)
            }
            return LinkOutcome(decision: decision, place: .miniWindow, tab: result.tab, window: result.window, note: note)
        case .activeSpace:
            if let id = session.activeSpaceID {
                let tab = try await session.open(url, in: id, activate: true)
                return LinkOutcome(decision: decision, place: .space(id), tab: tab, window: tab?.window, note: note)
            }
            guard let browser = document.settings.connectedBrowsers.first else {
                throw LifeboatError.browserNotConnected(defaultHomeBrowser)
            }
            let tab = try await session.open(url, inBrowser: browser, activate: true)
            return LinkOutcome(decision: decision, place: .browser(browser, profile: nil), tab: tab, window: tab?.window, note: note)
        }
    }
}

private extension String {
    var capitalizedFirst: String {
        guard let first else { return self }
        return first.uppercased() + dropFirst()
    }
}
