import Foundation

/// A command-bar query, prepared once per keystroke: its words, lowercased, as UTF-8.
public struct FuzzyQuery: Sendable, Equatable {
    /// All the words' bytes, one after another.
    let bytes: [UInt8]
    /// Where each word sits in `bytes`.
    let words: [Range<Int>]
    /// For each word, where each of its characters sits in `bytes`.
    let characters: [[Range<Int>]]

    public init(_ text: String) {
        var bytes: [UInt8] = []
        var words: [Range<Int>] = []
        var characters: [[Range<Int>]] = []
        for word in text.lowercased().split(whereSeparator: \.isWhitespace) {
            let start = bytes.count
            var parts: [Range<Int>] = []
            for scalar in word.unicodeScalars {
                let from = bytes.count
                bytes.append(contentsOf: Array(String(scalar).utf8))
                parts.append(from..<bytes.count)
            }
            words.append(start..<bytes.count)
            characters.append(parts)
        }
        self.bytes = bytes
        self.words = words
        self.characters = characters
    }

    public var isEmpty: Bool { words.isEmpty }
    public var wordCount: Int { words.count }
}

/// Fuzzy matching for the command bar, as shared/schema/README.md requires:
///
/// - every word of the query must appear, ignoring case, as a subsequence of the title or of the address;
/// - a word found as a whole run of letters ranks above one whose letters are scattered;
/// - a run that starts a word ranks above a run in the middle of one.
///
/// Scores are comparable only between candidates of the same query. Matching works on lowercased
/// UTF-8 through `memchr` and `memmem`, so a keystroke over ten thousand archive entries costs a
/// few milliseconds.
public enum FuzzyMatcher {
    /// The form a title or an address is matched in.
    public static func key(_ text: String) -> [UInt8] {
        Array(text.lowercased().utf8)
    }

    /// The score of a candidate, or nil when a word of the query is in neither its title nor its address.
    public static func score(_ query: String, title: String, url: String) -> Int? {
        let prepared = FuzzyQuery(query)
        let titleKey = key(title)
        let urlKey = key(url)
        return (titleKey + urlKey).withUnsafeBufferPointer { buffer -> Int? in
            guard let base = buffer.baseAddress else { return prepared.isEmpty ? 0 : nil }
            return prepared.bytes.withUnsafeBufferPointer { needle in
                score(prepared, needle: needle, base: base, titleStart: 0, titleEnd: titleKey.count,
                      urlEnd: titleKey.count + urlKey.count)
            }
        }
    }

    static let wordStartScore = 1000
    static let midWordScore = 600
    static let scatteredCeiling = 500

    /// Scores one candidate whose title is `base[titleStart..<titleEnd]` and whose address is
    /// `base[titleEnd..<urlEnd]`.
    static func score(_ query: FuzzyQuery, needle: UnsafeBufferPointer<UInt8>, base: UnsafePointer<UInt8>,
                      titleStart: Int, titleEnd: Int, urlEnd: Int) -> Int? {
        guard !query.words.isEmpty else { return 0 }
        guard let needleBase = needle.baseAddress else { return 0 }
        var total = 0
        var lastTitlePosition = -1
        var inTitleInOrder = true
        for index in query.words.indices {
            let word = query.words[index]
            let parts = query.characters[index]
            let inTitle = wordScore(word, parts, needleBase, base, titleStart, titleEnd)
            let inURL = wordScore(word, parts, needleBase, base, titleEnd, urlEnd)
            // A title is what people remember, so the same quality of match counts for more there.
            let titleScore = inTitle?.score ?? -1
            let urlScore = inURL.map { $0.score * 4 / 5 } ?? -1
            guard titleScore >= 0 || urlScore >= 0 else { return nil }
            if titleScore >= urlScore, let inTitle {
                total += titleScore
                if inTitle.position > lastTitlePosition { lastTitlePosition = inTitle.position } else { inTitleInOrder = false }
            } else {
                total += urlScore
                inTitleInOrder = false
            }
        }
        // The words in the order they were typed, all in the title: what the user most likely meant.
        if inTitleInOrder, query.words.count > 1 { total += 150 }
        // Between equal matches the shorter title is the closer one.
        total -= min(40, (titleEnd - titleStart) / 8)
        return total
    }

    private static func isWordByte(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x41 && byte <= 0x5A) || byte >= 0x80
    }

    private static func find(_ needle: UnsafePointer<UInt8>, _ length: Int, in base: UnsafePointer<UInt8>,
                             from: Int, to end: Int) -> Int? {
        let room = end - from
        guard length > 0, room >= length else { return nil }
        if length == 1 {
            guard let hit = memchr(base + from, Int32(needle.pointee), room) else { return nil }
            return base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
        }
        guard let hit = memmem(base + from, room, needle, length) else { return nil }
        return base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
    }

    /// How well one word is found in `base[start..<end]`, and where.
    private static func wordScore(_ word: Range<Int>, _ parts: [Range<Int>], _ needle: UnsafePointer<UInt8>,
                                  _ base: UnsafePointer<UInt8>, _ start: Int, _ end: Int) -> (score: Int, position: Int)? {
        guard end - start >= word.count else { return nil }

        // The word as a run of letters. Look past a mid-word hit for one that starts a word.
        var best: (score: Int, position: Int)?
        var from = start
        var tries = 0
        while tries < 6, let hit = find(needle + word.lowerBound, word.count, in: base, from: from, to: end) {
            let startsWord = hit == start || !isWordByte(base[hit - 1])
            var score = startsWord ? wordStartScore : midWordScore
            if hit == start { score += 100 }
            let after = hit + word.count
            if startsWord, after == end || !isWordByte(base[after]) { score += 50 }
            if score > (best?.score ?? -1) { best = (score, hit - start) }
            if startsWord { break }
            from = hit + 1
            tries += 1
        }
        if let best { return best }

        // The word's letters in order with gaps between them.
        var position = start
        var first = -1
        var previousEnd = -1
        var adjacent = 0
        var wordStarts = 0
        for part in parts {
            guard let hit = find(needle + part.lowerBound, part.count, in: base, from: position, to: end) else { return nil }
            if first < 0 { first = hit }
            if hit == previousEnd { adjacent += 1 }
            if hit == start || !isWordByte(base[hit - 1]) { wordStarts += 1 }
            previousEnd = hit + part.count
            position = previousEnd
        }
        let spread = (previousEnd - first) - word.count
        let score = 120 + 45 * wordStarts + 20 * adjacent - min(100, spread * 2)
        return (max(20, min(scatteredCeiling, score)), first - start)
    }
}

/// Many titles and addresses in one buffer, so that a search walks memory once.
struct SearchCorpus: Sendable {
    private(set) var bytes: [UInt8] = []
    /// For each row: where its title starts, where its title ends and its address starts, and where its address ends.
    private(set) var spans: [(Int, Int, Int)] = []

    var count: Int { spans.count }

    mutating func reserve(rows: Int, bytesPerRow: Int = 96) {
        spans.reserveCapacity(rows)
        bytes.reserveCapacity(rows * bytesPerRow)
    }

    mutating func append(title: String, url: String) {
        let start = bytes.count
        bytes.append(contentsOf: title.lowercased().utf8)
        let middle = bytes.count
        bytes.append(contentsOf: url.lowercased().utf8)
        spans.append((start, middle, bytes.count))
    }

    /// The rows that match, with their scores, in row order.
    func matches(_ query: FuzzyQuery) -> [(row: Int, score: Int)] {
        guard !query.isEmpty else { return spans.indices.map { ($0, 0) } }
        var result: [(row: Int, score: Int)] = []
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            query.bytes.withUnsafeBufferPointer { needle in
                for row in spans.indices {
                    let span = spans[row]
                    if let score = FuzzyMatcher.score(query, needle: needle, base: base, titleStart: span.0,
                                                      titleEnd: span.1, urlEnd: span.2) {
                        result.append((row, score))
                    }
                }
            }
        }
        return result
    }
}
