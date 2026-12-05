import BrowserDriverKit
import Foundation

// The `lifeboat://` scheme (build document X4), exactly as shared/schema/README.md fixes it:
//
//     lifeboat://open?url=<percent-encoded http or https address>&space=<name or id>&browser=<browserId>&profile=<directory>&mini=1
//     lifeboat://space/<name or id>
//     lifeboat://command/<command id>
//
// Any web page can try to open such a link, so only commands that destroy nothing are accepted.
// Anything else, an address that is not http or https, or an unknown Space is refused without
// side effects. Reading a link is pure: it looks at the document and changes nothing.

/// Why a `lifeboat://` link was refused.
public enum AppLinkRefusal: String, CaseIterable, Error, Equatable, Sendable {
    /// Not a `lifeboat://` link, or not one of the three forms.
    case notALifeboatLink
    /// The address to open is missing, or is not http or https.
    case invalidAddress
    /// The Space named is not one of this Mac's Spaces.
    case unknownSpace
    /// The command is not on the short list of commands that destroy nothing.
    case commandNotAllowed
    /// The browser named is not one Lifeboat has here, or the profile is not one of its profiles.
    case unknownBrowser

    /// The words for the one notice the user sees. It never repeats what the link said.
    public var message: String {
        switch self {
        case .notALifeboatLink: return "A Lifeboat link was refused: it is not one Lifeboat understands."
        case .invalidAddress: return "A Lifeboat link was refused: it can only open http and https addresses."
        case .unknownSpace: return "A Lifeboat link was refused: it names a Space that does not exist here."
        case .commandNotAllowed:
            return "A Lifeboat link was refused: links may only open, switch and show. They cannot clear, delete, import or export."
        case .unknownBrowser: return "A Lifeboat link was refused: it names a browser or profile Lifeboat does not have here."
        }
    }
}

/// A `lifeboat://` link that passed every check, ready to be carried out.
public enum AppLink: Equatable, Sendable {
    /// Open an address: in a mini window, else in the named browser (and profile), else in the
    /// named Space, else in the active Space. The Space is already resolved to its id.
    case open(url: URL, space: SpaceID?, browser: BrowserID?, profile: String?, mini: Bool)
    /// Switch to a Space.
    case space(SpaceID)
    /// Run one of the allowed commands, by its canonical id.
    case command(String)

    /// Where an open link goes. It is never passed through the routing rules.
    public var destination: RouteDestination? {
        guard case .open(_, let space, let browser, let profile, let mini) = self else { return nil }
        if mini { return .miniWindow }
        if let browser { return profile.map { .profile(browser: browser, directory: $0) } ?? .browser(browser) }
        if let space { return .space(space) }
        return .activeSpace
    }
}

public enum AppLinkParser {
    public static let scheme = "lifeboat"

    /// The only commands a link may run: opening, switching, showing.
    public static let allowedCommands: Set<String> = [
        "commandBar.open", "sidebar.toggle", "sidebar.toggleCompact", "space.next", "space.previous",
        "space.switch1", "space.switch2", "space.switch3", "space.switch4", "space.switch5", "space.switch6", "space.switch7",
        "space.switch8", "space.switch9", "miniWindow.new", "archive.open", "settings.open", "tab.showRecent", "help.guide",
    ]

    /// True for text that begins with the scheme, whatever follows. Such text is never handed to a browser.
    public static func isAppLink(_ text: String) -> Bool {
        let trimmed = text.drop { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }
        return trimmed.lowercased().hasPrefix(scheme + ":")
    }

    /// Reads a link against the document.
    ///
    /// - Parameter profiles: for each browser Lifeboat has here, the directories of its profiles.
    ///   Nil skips the browser check (for a caller with no browsers to ask). A browser that is not
    ///   a key is refused; so is a profile that is not listed for its browser, because a browser
    ///   asked for a profile it does not have would make one.
    public static func parse(_ text: String, document: LifeboatDocument,
                             profiles: [BrowserID: [String]]? = nil) -> Result<AppLink, AppLinkRefusal> {
        let link = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = scheme + "://"
        guard link.count <= 8192, link.lowercased().hasPrefix(prefix) else { return .failure(.notALifeboatLink) }
        var rest = Substring(link.dropFirst(prefix.count))
        if let hash = rest.firstIndex(of: "#") { rest = rest[..<hash] }
        var query: Substring = ""
        var hasQuery = false
        if let mark = rest.firstIndex(of: "?") {
            query = rest[rest.index(after: mark)...]
            rest = rest[..<mark]
            hasQuery = true
        }
        let slash = rest.firstIndex(of: "/")
        let head = (slash.map { rest[..<$0] } ?? rest).lowercased()
        var tail = slash.map { rest[rest.index(after: $0)...] } ?? ""
        while tail.hasSuffix("/") { tail = tail.dropLast() }

        switch head {
        case "open":
            guard tail.isEmpty, let values = parameters(of: query) else { return .failure(.notALifeboatLink) }
            guard let address = values["url"], AddressNormalizer.isWebAddress(address), let url = URL(string: address),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", !(url.host ?? "").isEmpty else {
                return .failure(.invalidAddress)
            }
            var spaceID: SpaceID?
            if let name = values["space"] {
                guard let space = space(named: name, in: document) else { return .failure(.unknownSpace) }
                spaceID = space.id
            }
            var browser: BrowserID?
            if let named = values["browser"] {
                guard isBrowserID(named) else { return .failure(.unknownBrowser) }
                let id = BrowserID(rawValue: named)
                if let profiles, profiles[id] == nil { return .failure(.unknownBrowser) }
                browser = id
            }
            var profile: String?
            if let directory = values["profile"] {
                // A profile is a directory name of the browser's own. It is passed on as one
                // argument and never as a path.
                guard let browser, isProfileDirectory(directory) else { return .failure(.notALifeboatLink) }
                if let profiles, profiles[browser]?.contains(directory) != true { return .failure(.unknownBrowser) }
                profile = directory
            }
            return .success(.open(url: url, space: spaceID, browser: browser, profile: profile, mini: values["mini"] == "1"))
        case "space":
            guard !hasQuery, let name = decoded(tail), !name.isEmpty else { return .failure(.notALifeboatLink) }
            guard let space = space(named: name, in: document) else { return .failure(.unknownSpace) }
            return .success(.space(space.id))
        case "command":
            guard !hasQuery, let id = decoded(tail), !id.isEmpty else { return .failure(.notALifeboatLink) }
            return allowedCommands.contains(id) ? .success(.command(id)) : .failure(.commandNotAllowed)
        default:
            return .failure(.notALifeboatLink)
        }
    }

    /// By id first, then by name: trimmed, case ignored, the first in sidebar order.
    static func space(named nameOrID: String, in document: LifeboatDocument) -> Space? {
        let wanted = nameOrID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return nil }
        if let space = document.space(wanted) { return space }
        let key = wanted.lowercased()
        return document.sortedSpaces.first { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key }
    }

    /// A browser id of the shared schema: a lowercase letter, then lowercase letters, digits and dashes.
    static func isBrowserID(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard let first = bytes.first, bytes.count <= 32, first >= 0x61, first <= 0x7A else { return false }
        return bytes.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D }
    }

    static func isProfileDirectory(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 64, !value.hasPrefix("-"), !value.contains("..") else { return false }
        return !value.contains { $0 == "/" || $0 == "\\" || $0 == "\"" || $0 == "\0" }
    }

    /// The query's parameters, percent-decoded, the first of each name winning. Nil when a value
    /// does not decode. Names the scheme does not have are ignored.
    private static func parameters(of query: Substring) -> [String: String]? {
        var values: [String: String] = [:]
        for part in query.split(separator: "&", omittingEmptySubsequences: true) {
            let equals = part.firstIndex(of: "=")
            let name = String(equals.map { part[..<$0] } ?? part)
            guard ["url", "space", "browser", "profile", "mini"].contains(name) else { continue }
            guard let value = decoded(equals.map { part[part.index(after: $0)...] } ?? "") else { return nil }
            if values[name] == nil { values[name] = value }
        }
        return values
    }

    /// Percent-decoded text. Nil when it is not valid, or decodes to a control character: that is
    /// not a name, an id or an address.
    private static func decoded(_ encoded: Substring) -> String? {
        guard let text = String(encoded).removingPercentEncoding else { return nil }
        return text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F } ? nil : text
    }
}
