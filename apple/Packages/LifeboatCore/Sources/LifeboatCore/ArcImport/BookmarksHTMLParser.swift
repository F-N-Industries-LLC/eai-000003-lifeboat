import Foundation

// Reads the bookmarks HTML file that every browser exports (the "Netscape bookmark file"),
// exactly as shared/fixtures/bookmarks-html/README.md lays down (build document X2). There is no
// HTML parser here on purpose: the rules are written so that a Swift, a TypeScript and a C# reader
// give the same result, and this file follows them step by step.

/// The part of a bookmarks or `search-spaces` file that could not be read.
public enum ImportFilePart: String, Sendable, CaseIterable {
    /// The file is longer than 64 MB.
    case size
    /// The text is not JSON.
    case json
    /// The file is not of the kind that was asked for.
    case format
    /// The file was written by a newer version of its format.
    case version
    /// The file holds no Space.
    case spaces

    /// How the part is named to the user.
    public var title: String {
        switch self {
        case .size: return "the size of the file"
        case .json: return "the file itself"
        case .format: return "the kind of file"
        case .version: return "the version of the file"
        case .spaces: return "the list of Spaces"
        }
    }
}

/// Which file an import other than Arc's reads.
public enum SidebarImportKind: String, Sendable, CaseIterable {
    /// A bookmarks HTML file, into one Space the user chose.
    case bookmarks
    /// The `search-spaces` JSON export of the Search browser.
    case searchSpaces

    public var title: String {
        switch self {
        case .bookmarks: return "Bookmarks file"
        case .searchSpaces: return "Search spaces file"
        }
    }
}

public enum SidebarImportError: Error, Equatable, Sendable {
    case fileNotFound(String)
    case fileUnreadable(String)
    /// The file is not one this reader recognises. Names the part that failed.
    case unrecognised(kind: SidebarImportKind, part: ImportFilePart, detail: String)
    /// The file was read and holds nothing that can be imported.
    case nothingToImport(SidebarImportKind)
    /// A bookmarks file goes into a Space, and there is none to put it in.
    case noSpace

    public var part: ImportFilePart? {
        if case .unrecognised(_, let part, _) = self { return part }
        return nil
    }

    /// The sentence shown to the user. Nothing has changed when it is shown.
    public var message: String {
        switch self {
        case .fileNotFound: return "The file is not there any more. Choose it again."
        case .fileUnreadable(let detail): return "The file could not be opened. \(detail)"
        case .unrecognised(let kind, let part, _):
            switch (kind, part) {
            case (_, .size):
                return "Nothing was imported. The size of the file is over 64 MB, so it was not read."
            case (.bookmarks, _):
                return "Nothing was imported. The kind of file is wrong: this is not a bookmarks file. In your browser, export your bookmarks as an HTML file and choose that."
            case (.searchSpaces, .json):
                return "Nothing was imported. The file itself is damaged or incomplete, so it could not be read."
            case (.searchSpaces, .version):
                return "Nothing was imported. The version of the file is newer than this Lifeboat can read. Update Lifeboat, then import it again."
            case (.searchSpaces, .spaces):
                return "Nothing was imported. The list of Spaces in this file is empty."
            case (.searchSpaces, .format):
                return "Nothing was imported. The kind of file is wrong: this is not a Spaces export from Search. In Search, choose File, Export Spaces, and choose that file."
            }
        case .nothingToImport(let kind):
            return kind == .bookmarks ? "There is nothing to import. The file holds no folders and no links to web pages."
                : "There is nothing to import. Tick at least one Space."
        case .noSpace: return "Make a Space first. A bookmarks file is imported into one Space."
        }
    }
}

/// What a bookmarks import reports as not imported.
public struct BookmarksSkippedCounts: Equatable, Sendable {
    /// Links whose address was already taken.
    public var duplicates = 0
    /// Links whose address is missing or is not http or https.
    public var nonWeb = 0

    public init(duplicates: Int = 0, nonWeb: Int = 0) {
        self.duplicates = duplicates
        self.nonWeb = nonWeb
    }
}

/// A bookmarks file as read: folders and pinned tabs in file order, each folder followed at once
/// by its contents. Rows have no Space (the user chooses it) and no Arc id.
public struct BookmarksFile: Equatable, Sendable {
    public var items: [ArcImportedItem]
    public var skipped: BookmarksSkippedCounts

    /// What an import into an empty Space creates.
    public var counts: ArcImportCounts {
        ArcImportCounts(folders: items.filter { $0.kind == .folder }.count, pinnedTabs: items.filter { $0.kind == .pin }.count)
    }

    public var isEmpty: Bool { items.isEmpty }

    /// The same content in the shape the shared importer takes.
    var result: ArcImportResult {
        ArcImportResult(counts: counts, skipped: ArcSkippedCounts(duplicates: skipped.duplicates, other: skipped.nonWeb),
                        spaces: [], items: items)
    }
}

public enum BookmarksHTMLParser {
    /// Reads a bookmarks file from disk. A file over 64 MB is refused without being read.
    public static func read(_ url: URL) throws(SidebarImportError) -> BookmarksFile {
        try parse(SidebarImportFile.contents(of: url, kind: .bookmarks))
    }

    /// Parses the bytes of a bookmarks file.
    public static func parse(_ data: Data) throws(SidebarImportError) -> BookmarksFile {
        guard data.count <= ImportLimits.maximumFileBytes else {
            throw .unrecognised(kind: .bookmarks, part: .size, detail: "The file is \(data.count) bytes long.")
        }
        var raw = data
        if raw.starts(with: [0xEF, 0xBB, 0xBF]) { raw = raw.dropFirst(3) }
        // UTF-8, or failing that ISO-8859-1: each byte is the character with the same number.
        var text: [UInt8]
        if String(data: raw, encoding: .utf8) != nil {
            text = [UInt8](raw)
        } else {
            var scalars = String.UnicodeScalarView()
            for byte in raw { scalars.append(Unicode.Scalar(byte)) }
            text = Array(String(scalars).utf8)
        }
        let scanner = Scanner(text: text)
        guard scanner.isBookmarksFile else {
            throw .unrecognised(kind: .bookmarks, part: .format, detail: "The file has no bookmarks list in it.")
        }

        // The tree. Node 0 is the top level.
        struct Node {
            var title: String
            var href: String?
            var isFolder: Bool
            var children: [Int] = []
        }
        var nodes = [Node(title: "", href: nil, isFolder: true)]
        var stack: [Int] = []
        var pending: (title: String, lifted: Bool)?
        func here() -> Int { stack.last ?? 0 }
        func add(_ node: Node, to list: Int) -> Int {
            nodes.append(node)
            nodes[list].children.append(nodes.count - 1)
            return nodes.count - 1
        }
        func settle() {
            if let heading = pending, !heading.lifted { _ = add(Node(title: heading.title, href: nil, isFolder: true), to: here()) }
            pending = nil
        }
        scanner.tokens { token in
            switch token {
            case .folder(let title, let attributes):
                settle()
                let marker = trimmed(attributes["personal_toolbar_folder"] ?? "").lowercased()
                pending = (title.isEmpty ? "Untitled Folder" : title, marker == "true")
            case .open:
                if let heading = pending, !heading.lifted {
                    stack.append(add(Node(title: heading.title, href: nil, isFolder: true), to: here()))
                } else {
                    // No heading, or the toolbar folder: the list has nothing of its own.
                    stack.append(here())
                }
                pending = nil
            case .close:
                settle()
                if !stack.isEmpty { stack.removeLast() }
            case .link(let title, let attributes):
                settle()
                _ = add(Node(title: title, href: attributes["href"], isFolder: false), to: here())
            }
        }
        settle()

        // The result: only web addresses, no credentials, three levels, each address once. An
        // explicit stack, so that depth is no limit.
        var items: [ArcImportedItem] = []
        var skipped = BookmarksSkippedCounts()
        var seen: Set<String> = []
        var todo: [(node: Int, path: [String])] = nodes[0].children.reversed().map { ($0, []) }
        while let next = todo.popLast() {
            let node = nodes[next.node]
            if node.isFolder {
                var inner = next.path
                if next.path.count < LifeboatDocument.maximumFolderDepth {
                    items.append(ArcImportedItem(space: nil, kind: .folder, title: node.title, folderPath: next.path))
                    inner.append(node.title)
                }
                for child in node.children.reversed() { todo.append((child, inner)) }
                continue
            }
            let stored = trimmed(node.href ?? "")
            guard !stored.isEmpty, ImportText.isImportable(stored) else {
                skipped.nonWeb += 1
                continue
            }
            let url = ImportText.removingCredentials(stored)
            guard seen.insert(AddressNormalizer.normalize(url)).inserted else {
                skipped.duplicates += 1
                continue
            }
            items.append(ArcImportedItem(space: nil, kind: .pin, title: node.title.isEmpty ? url : node.title, url: url,
                                         folderPath: next.path))
        }
        return BookmarksFile(items: items, skipped: skipped)
    }

    // MARK: Text

    /// White space in a bookmarks file: space, tab, CR, LF, form feed and the no-break space.
    static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x20, 0x09, 0x0D, 0x0A, 0x0C, 0xA0: return true
        default: return false
        }
    }

    static func trimmed(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard let first = scalars.firstIndex(where: { !isSpace($0) }), let last = scalars.lastIndex(where: { !isSpace($0) }) else {
            return ""
        }
        return String(scalars[first...last])
    }

    /// `&amp; &lt; &gt; &quot; &apos; &nbsp;` in any case, and numbered entities, in one pass from
    /// left to right. The semicolon is required. Anything else stays as written.
    static func decodingEntities(_ text: String) -> String {
        guard text.unicodeScalars.contains("&") else { return text }
        let scalars = Array(text.unicodeScalars)
        let named: [(name: String, value: Unicode.Scalar)] = [
            ("amp", "&"), ("lt", "<"), ("gt", ">"), ("quot", "\""), ("apos", "'"), ("nbsp", "\u{A0}"),
        ]
        var out = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            guard scalars[index] == "&" else {
                out.append(scalars[index])
                index += 1
                continue
            }
            var replacement: Unicode.Scalar?
            var end = index
            for entry in named {
                let name = Array((entry.name + ";").unicodeScalars)
                var matches = true
                for offset in name.indices {
                    let position = index + 1 + offset
                    guard position < scalars.count else {
                        matches = false
                        break
                    }
                    var value = scalars[position].value
                    if value >= 0x41, value <= 0x5A { value += 0x20 }
                    if value != name[offset].value {
                        matches = false
                        break
                    }
                }
                if matches {
                    replacement = entry.value
                    end = index + 1 + name.count
                    break
                }
            }
            if replacement == nil, index + 1 < scalars.count, scalars[index + 1] == "#" {
                var position = index + 2
                var base: UInt32 = 10
                if position < scalars.count, scalars[position] == "x" || scalars[position] == "X" {
                    base = 16
                    position += 1
                }
                let start = position
                var code: UInt64 = 0
                while position < scalars.count, let digit = digit(scalars[position], base: base) {
                    // Past the last scalar value the number is no character, however long it gets.
                    code = min(code * UInt64(base) + UInt64(digit), 0x7FFF_FFFF)
                    position += 1
                }
                if position > start, position < scalars.count, scalars[position] == ";", code > 0, code <= 0x10FFFF,
                   let scalar = Unicode.Scalar(UInt32(code)) {
                    replacement = scalar
                    end = position + 1
                }
            }
            if let replacement {
                out.append(replacement)
                index = end
            } else {
                out.append("&")
                index += 1
            }
        }
        return String(out)
    }

    private static func digit(_ scalar: Unicode.Scalar, base: UInt32) -> UInt32? {
        let value = scalar.value
        if value >= 0x30, value <= 0x39 { return value - 0x30 }
        guard base == 16 else { return nil }
        if value >= 0x61, value <= 0x66 { return value - 0x61 + 10 }
        if value >= 0x41, value <= 0x46 { return value - 0x41 + 10 }
        return nil
    }

    /// Markup out, entities decoded, runs of white space made one space, ends trimmed.
    static func cleanText(_ raw: String) -> String {
        // Text outside tags is kept. A `<` with no `>` after it ends the text: what follows is dropped.
        var kept = String.UnicodeScalarView()
        var inTag = false
        for scalar in raw.unicodeScalars {
            if inTag {
                if scalar == ">" { inTag = false }
            } else if scalar == "<" {
                inTag = true
            } else {
                kept.append(scalar)
            }
        }
        var out = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in decodingEntities(String(kept)).unicodeScalars {
            if isSpace(scalar) {
                pendingSpace = !out.isEmpty
            } else {
                if pendingSpace { out.append(" ") }
                pendingSpace = false
                out.append(scalar)
            }
        }
        return String(out)
    }

    /// The `name=value` pairs of a start tag: names lowercased, the first of a name counts, values
    /// with their entities decoded. A name alone has an empty value.
    static func attributes(_ body: String) -> [String: String] {
        let scalars = Array(body.unicodeScalars)
        let count = scalars.count
        var out: [String: String] = [:]
        var index = 0
        func text(_ range: Range<Int>) -> String {
            var view = String.UnicodeScalarView()
            view.append(contentsOf: scalars[range])
            return String(view)
        }
        while index < count {
            let before = index
            while index < count, isSpace(scalars[index]) || scalars[index] == "/" { index += 1 }
            let nameStart = index
            while index < count, !isSpace(scalars[index]), scalars[index] != "=", scalars[index] != "/" { index += 1 }
            let name = text(nameStart..<index).lowercased()
            while index < count, isSpace(scalars[index]) { index += 1 }
            var value: String?
            if index < count, scalars[index] == "=" {
                index += 1
                while index < count, isSpace(scalars[index]) { index += 1 }
                if index < count, scalars[index] == "\"" || scalars[index] == "'" {
                    let quote = scalars[index]
                    var close = index + 1
                    while close < count, scalars[close] != quote { close += 1 }
                    value = text((index + 1)..<close)
                    index = min(count, close + 1)
                } else {
                    let valueStart = index
                    while index < count, !isSpace(scalars[index]) { index += 1 }
                    value = text(valueStart..<index)
                }
            }
            if !name.isEmpty, out[name] == nil { out[name] = value.map(decodingEntities) ?? "" }
            // A stray character: step over it.
            if index == before { index += 1 }
        }
        return out
    }

    // MARK: Tags

    enum Token {
        case open
        case close
        case folder(title: String, attributes: [String: String])
        case link(title: String, attributes: [String: String])
    }

    /// Walks the text from left to right and reports the four things that matter.
    final class Scanner {
        let text: [UInt8]
        /// The same bytes with A to Z lowercased, so that tag names are found whatever their case.
        let low: [UInt8]

        init(text: [UInt8]) {
            self.text = text
            var low = text
            for index in low.indices where low[index] >= 0x41 && low[index] <= 0x5A { low[index] += 0x20 }
            self.low = low
        }

        /// The first place at or after `from`, and before `limit`, where `needle` occurs.
        func find(_ needle: [UInt8], from: Int, limit: Int? = nil) -> Int? {
            let end = min(limit ?? low.count, low.count)
            guard from >= 0, from < end, end - from >= needle.count, !needle.isEmpty else { return nil }
            return low.withUnsafeBufferPointer { buffer -> Int? in
                guard let base = buffer.baseAddress else { return nil }
                return needle.withUnsafeBufferPointer { wanted -> Int? in
                    guard let hit = memmem(base + from, end - from, wanted.baseAddress, needle.count) else { return nil }
                    return base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
                }
            }
        }

        /// True when the byte at `index` begins a white-space character.
        func isSpace(at index: Int) -> Bool {
            guard index < low.count else { return false }
            switch low[index] {
            case 0x20, 0x09, 0x0D, 0x0A, 0x0C: return true
            case 0xC2: return index + 1 < low.count && low[index + 1] == 0xA0
            default: return false
            }
        }

        /// A tag named X is `<X` followed by white space, `>` or `/`, so `<ADDRESS>` is not `<A>`.
        func isTag(at index: Int, _ name: [UInt8]) -> Bool {
            let after = index + name.count
            guard after <= low.count else { return false }
            for offset in name.indices where low[index + offset] != name[offset] { return false }
            return after >= low.count || isSpace(at: after) || low[after] == 0x3E || low[after] == 0x2F
        }

        private func nextTag(_ name: [UInt8], from: Int, limit: Int? = nil) -> Int? {
            var at = find(name, from: from, limit: limit)
            while let found = at, !isTag(at: found, name) { at = find(name, from: found + 1, limit: limit) }
            return at
        }

        var isBookmarksFile: Bool {
            if find(Array("netscape-bookmark-file-1".utf8), from: 0) != nil { return true }
            return nextTag(Array("<dl".utf8), from: 0) != nil
        }

        func tokens(_ handle: (Token) -> Void) {
            let count = low.count
            let structural = ["<dt", "<dl", "</dl", "<h3", "<a"].map { Array($0.utf8) }
            let comment = Array("<!--".utf8)
            let closeList = Array("</dl".utf8)
            let openList = Array("<dl".utf8)
            let heading = Array("<h3".utf8)
            let anchor = Array("<a".utf8)
            var index = 0
            while let found = find([0x3C], from: index) {
                index = found
                if low[index...].starts(with: comment) {
                    // A comment is passed over whole. One that never ends is ordinary text.
                    if let end = find(Array("-->".utf8), from: index + 4) {
                        index = end + 3
                    } else {
                        index += 4
                    }
                    continue
                }
                if isTag(at: index, closeList) {
                    handle(.close)
                } else if isTag(at: index, openList) {
                    handle(.open)
                } else if isTag(at: index, heading) || isTag(at: index, anchor) {
                    let isHeading = isTag(at: index, heading)
                    let name = isHeading ? heading : anchor
                    // The start tag itself is cut off: nothing more to read.
                    guard let tagEnd = find([0x3E], from: index) else { return }
                    let attributes = BookmarksHTMLParser.attributes(
                        String(decoding: text[(index + name.count)..<tagEnd], as: UTF8.self))
                    var stop = count
                    let closing = nextTag(Array("</".utf8) + name.dropFirst(), from: tagEnd + 1)
                    if let closing { stop = closing }
                    // An element left open ends where the next entry begins.
                    for other in structural {
                        if let at = nextTag(other, from: tagEnd + 1, limit: stop), at < stop { stop = at }
                    }
                    let title = BookmarksHTMLParser.cleanText(String(decoding: text[(tagEnd + 1)..<stop], as: UTF8.self))
                    handle(isHeading ? .folder(title: title, attributes: attributes) : .link(title: title, attributes: attributes))
                    index = stop
                    if let closing, stop == closing {
                        index = find([0x3E], from: closing).map { $0 + 1 } ?? count
                    }
                    continue
                }
                index += 1
            }
        }
    }
}

/// Reading a file that is to be imported.
enum SidebarImportFile {
    /// The bytes of the file, refused by its length before it is read.
    static func contents(of url: URL, kind: SidebarImportKind) throws(SidebarImportError) -> Data {
        guard FileManager.default.fileExists(atPath: url.path) else { throw SidebarImportError.fileNotFound(url.path) }
        if let length = ImportText.length(of: url), length > ImportLimits.maximumFileBytes {
            throw SidebarImportError.unrecognised(kind: kind, part: .size, detail: "The file is \(length) bytes long.")
        }
        do {
            return try Data(contentsOf: url, options: [.mappedIfSafe])
        } catch {
            throw SidebarImportError.fileUnreadable(error.localizedDescription)
        }
    }
}
