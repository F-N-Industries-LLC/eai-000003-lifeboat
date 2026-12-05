import Foundation

// Leftover hand-off tabs (build document X9 item 5): a tab that only exists to launch another app,
// such as a Zoom join link. This file says which addresses those are. It follows the extension's
// rules (extension/src/core/handoff.ts), so that a pattern means the same in every product.
//
// A pattern is `host/path`. The host matches itself and its subdomains; in the path `*` stands for
// anything, and a pattern with no path matches every page of the host. Only http and https pages
// are ever matched.

public enum HandOffPatterns {
    /// How long after it opens a hand-off tab is archived and closed.
    public static let delay: TimeInterval = 60
    /// How settings writes the built-in pattern down for the user.
    public static let builtIn = [(name: "Zoom join links", shown: "zoom.us/j/<digits>")]
    public static let maximumPatterns = 50

    /// True for a Zoom join link: `zoom.us/j/<digits>` on zoom.us or one of its subdomains.
    public static func isZoomJoin(_ address: String) -> Bool {
        guard let target = parts(of: address), hostIs(target.host, "zoom.us") else { return false }
        var path = Substring(target.path)
        guard path.hasPrefix("/j/") else { return false }
        path = path.dropFirst(3)
        if path.hasSuffix("/") { path = path.dropLast() }
        return !path.isEmpty && path.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }

    /// Whether an address is a hand-off page: a built-in kind, or one of the user's patterns.
    public static func isHandOff(_ address: String, userPatterns: [String] = []) -> Bool {
        if isZoomJoin(address) { return true }
        return userPatterns.contains { matches($0, address) }
    }

    /// What a pattern the user typed is saved as: no scheme, no `www.`, the host in lowercase.
    /// Nil when there is no host to match, or the host is so broad (a bare `*`, a single label)
    /// that it would close ordinary tabs.
    public static func clean(_ input: String) -> String? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let scheme = text.range(of: "://"), text[..<scheme.lowerBound].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+.-".contains($0)) }),
           text.first?.isLetter == true {
            text = String(text[scheme.upperBound...])
        }
        // A user name and password in front of the host.
        if let at = text.firstIndex(of: "@"), !text[..<at].contains("/") { text = String(text[text.index(after: at)...]) }
        guard !text.isEmpty else { return nil }
        let slash = text.firstIndex(of: "/")
        var host = (slash.map { String(text[..<$0]) } ?? text).lowercased()
        if host.hasPrefix("*.") { host.removeFirst(2) }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        if let colon = host.lastIndex(of: ":"), host[host.index(after: colon)...].allSatisfy(\.isNumber),
           host.index(after: colon) != host.endIndex {
            host = String(host[..<colon])
        }
        var path = slash.map { String(text[$0...]) } ?? ""
        if let hash = path.firstIndex(of: "#") { path = String(path[..<hash]) }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ label in
            !label.isEmpty && label.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D }
        }) else { return nil }
        let result = path.isEmpty || path == "/" || path == "/*" ? host : host + path
        return result.count <= 200 ? result : nil
    }

    /// The user's patterns as they are saved: cleaned, without repeats, in the order given.
    public static func clean(_ patterns: [String]) -> [String] {
        var out: [String] = []
        for pattern in patterns {
            if let cleaned = clean(pattern), !out.contains(cleaned) { out.append(cleaned) }
        }
        return Array(out.prefix(maximumPatterns))
    }

    /// Whether one saved pattern matches an address.
    public static func matches(_ pattern: String, _ address: String) -> Bool {
        guard let target = parts(of: address), let cleaned = clean(pattern) else { return false }
        guard let slash = cleaned.firstIndex(of: "/") else { return hostIs(target.host, cleaned) }
        guard hostIs(target.host, String(cleaned[..<slash])) else { return false }
        let path = String(cleaned[slash...])
        // A pattern without a query matches the path whatever follows the question mark.
        if glob(path, path.contains("?") ? target.path + target.query : target.path) { return true }
        func withoutSlash(_ text: String) -> String { text.hasSuffix("/") ? String(text.dropLast()) : text }
        return glob(withoutSlash(path), withoutSlash(target.path))
    }

    // MARK: Internals

    private static func hostIs(_ host: String, _ base: String) -> Bool {
        host == base || host.hasSuffix("." + base)
    }

    /// The host (lowercased, without `www.`), the path and the query (with its question mark) of an
    /// http or https address.
    private static func parts(of address: String) -> (host: String, path: String, query: String)? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AddressNormalizer.isWebAddress(trimmed), var host = AddressNormalizer.host(of: trimmed),
              let schemeEnd = trimmed.range(of: "://") else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var rest = trimmed[schemeEnd.upperBound...]
        if let hash = rest.firstIndex(of: "#") { rest = rest[..<hash] }
        var query = ""
        if let mark = rest.firstIndex(of: "?") {
            query = String(rest[mark...])
            rest = rest[..<mark]
        }
        let path = rest.firstIndex(of: "/").map { String(rest[$0...]) } ?? "/"
        return (host, path, query)
    }

    /// `*` stands for anything, everything else for itself, and the whole text must match.
    private static func glob(_ pattern: String, _ text: String) -> Bool {
        let wanted = Array(pattern.unicodeScalars)
        let given = Array(text.unicodeScalars)
        var p = 0
        var t = 0
        var star = -1
        var mark = 0
        while t < given.count {
            if p < wanted.count, wanted[p] == "*" {
                star = p
                mark = t
                p += 1
            } else if p < wanted.count, wanted[p] == given[t] {
                p += 1
                t += 1
            } else if star >= 0 {
                p = star + 1
                mark += 1
                t = mark
            } else {
                return false
            }
        }
        while p < wanted.count, wanted[p] == "*" { p += 1 }
        return p == wanted.count
    }
}
