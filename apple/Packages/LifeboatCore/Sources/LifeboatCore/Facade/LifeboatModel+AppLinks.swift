import BrowserDriverKit
import Foundation

// Carrying out `lifeboat://` links (build document X4). The app layer registers the scheme and
// hands every such link to `openAppLink`. A refused link changes nothing at all.

/// What a `lifeboat://` link did.
public struct AppLinkOutcome: Equatable, Sendable {
    public var link: AppLink
    /// For an open link: where the address opened.
    public var opened: LinkOutcome?
}

public extension LifeboatModel {
    /// Reads a `lifeboat://` link against this Mac's Spaces and browsers, without doing anything.
    func appLink(_ text: String) -> Result<AppLink, AppLinkRefusal> {
        var profiles: [BrowserID: [String]] = [:]
        for connection in session.connections where connection.hasDriver {
            profiles[connection.id] = connection.profiles.map(\.directory)
        }
        return AppLinkParser.parse(text, document: document, profiles: profiles)
    }

    /// Carries out a `lifeboat://` link. A link that is refused throws `LifeboatError.appLinkRefused`
    /// and has no side effects. An open link goes straight to the destination it names (the mini
    /// window, else the browser and profile, else the Space, else the active Space) and is not
    /// passed through the routing rules. A command link runs only a command on the allow-list.
    @discardableResult
    func openAppLink(_ text: String) async throws -> AppLinkOutcome {
        let link: AppLink
        switch appLink(text) {
        case .success(let parsed): link = parsed
        case .failure(let refusal):
            diagnostics.record(.appLinkRefused, DiagnosticField(.reason, .code(DiagnosticCode(refusal))))
            throw LifeboatError.appLinkRefused(refusal)
        }
        switch link {
        case .open(let url, _, _, _, _):
            let destination = link.destination ?? .activeSpace
            defer { refresh() }
            let outcome = try await deliver(url, to: destination, decision: RouteDecision(ruleID: nil, destination: destination), note: nil)
            diagnostics.record(.appLinkAccepted, DiagnosticField(.kind, .code("open")), DiagnosticField(.place, .code(Self.code(for: outcome.place))))
            return AppLinkOutcome(link: link, opened: outcome)
        case .space(let id):
            try await activateSpace(id)
            diagnostics.record(.appLinkAccepted, DiagnosticField(.kind, .code("space")))
            return AppLinkOutcome(link: link, opened: nil)
        case .command(let id):
            // Checked again here: nothing but the allow-list ever reaches the registry from a link.
            guard AppLinkParser.allowedCommands.contains(id) else {
                diagnostics.record(.appLinkRefused, DiagnosticField(.reason, .code(DiagnosticCode(AppLinkRefusal.commandNotAllowed))))
                throw LifeboatError.appLinkRefused(.commandNotAllowed)
            }
            try await perform(id)
            diagnostics.record(.appLinkAccepted, DiagnosticField(.kind, .code("command")), DiagnosticField(.command, .command(id)))
            return AppLinkOutcome(link: link, opened: nil)
        }
    }

    /// The one way in for anything macOS hands the app to open: a `lifeboat://` link is carried
    /// out as one, and everything else is a link that arrived from another app. Returns where an
    /// address opened, or nil for a link that switched a Space or ran a command.
    @discardableResult
    func urlArrived(_ text: String, from source: SourceApp? = nil) async throws -> LinkOutcome? {
        if AppLinkParser.isAppLink(text) { return try await openAppLink(text).opened }
        return try await linkArrived(text, from: source)
    }

    // MARK: Shortcuts actions (build document X4)

    /// The "Open in Space" Shortcuts action: opens an http or https address in a Space named by
    /// its name or id, under the same rules as `lifeboat://open?url=…&space=…`. Refused with no
    /// side effects for any other address or an unknown Space.
    @discardableResult
    func openInSpace(_ address: String, space nameOrID: String) async throws -> LinkOutcome {
        var query = URLComponents()
        query.queryItems = [URLQueryItem(name: "url", value: address), URLQueryItem(name: "space", value: nameOrID)]
        let encoded = (query.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        let outcome = try await openAppLink("lifeboat://open?" + encoded)
        guard let opened = outcome.opened else { throw LifeboatError.appLinkRefused(.notALifeboatLink) }
        return opened
    }

    /// The "Switch Space" Shortcuts action: switches to a Space named by its name or id. Refused
    /// with no side effects for an unknown Space.
    func switchToSpace(named nameOrID: String) async throws {
        guard let space = AppLinkParser.space(named: nameOrID, in: document) else {
            diagnostics.record(.appLinkRefused, DiagnosticField(.reason, .code(DiagnosticCode(AppLinkRefusal.unknownSpace))))
            throw LifeboatError.appLinkRefused(.unknownSpace)
        }
        try await activateSpace(space.id)
    }

    /// The Space names a Shortcuts action offers, in sidebar order.
    var spaceNamesForShortcuts: [String] { document.sortedSpaces.map(\.name) }

    internal static func code(for place: LinkOutcome.Place) -> DiagnosticCode {
        switch place {
        case .space: return "space"
        case .browser(_, let profile): return profile == nil ? "browser" : "profile"
        case .miniWindow: return "miniWindow"
        }
    }
}
