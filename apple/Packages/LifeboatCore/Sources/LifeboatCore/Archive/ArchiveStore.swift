import BrowserDriverKit
import Foundation

/// Which Spaces an archive search looks in.
public enum ArchiveSpaceFilter: Hashable, Sendable {
    case all
    /// Entries closed in this Space. The id may belong to a Space that has since been deleted.
    case space(SpaceID)
    /// Entries that belonged to no Space (mini window pages).
    case noSpace
}

/// One search of the archive (F8 requirement 7).
public struct ArchiveQuery: Equatable, Sendable {
    /// Words to find in the title or the address. Every word must be found; case is ignored.
    public var text: String
    public var space: ArchiveSpaceFilter
    public var limit: Int
    public var offset: Int

    public init(text: String = "", space: ArchiveSpaceFilter = .all, limit: Int = 200, offset: Int = 0) {
        self.text = text
        self.space = space
        self.limit = limit
        self.offset = offset
    }

    /// The words of `text`, lowercased.
    public var terms: [String] {
        text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }
}

/// A Space that has entries in the archive, for the filter control.
public struct ArchiveSpaceFacet: Hashable, Sendable, Identifiable {
    /// Nil for entries that belonged to no Space.
    public var spaceId: SpaceID?
    /// The Space's name as it was when the newest entry was written.
    public var spaceName: String?
    public var count: Int
    public var id: String { spaceId ?? "" }

    public init(spaceId: SpaceID?, spaceName: String?, count: Int) {
        self.spaceId = spaceId
        self.spaceName = spaceName
        self.count = count
    }
}

/// The archive as the archive feature needs it: everything `ArchiveWriter` promises, plus search,
/// retention and clearing. `SQLiteArchive` is the real one; `InMemoryArchive` conforms for tests
/// and previews.
public protocol ArchiveStore: ArchiveWriter {
    /// Entries that match, newest first.
    func search(_ query: ArchiveQuery) async throws -> [ArchiveEntry]
    /// How many entries match, ignoring `limit` and `offset`.
    func count(_ query: ArchiveQuery) async throws -> Int
    func entry(id: String) async throws -> ArchiveEntry?
    /// The Spaces that have entries, largest first.
    func facets() async throws -> [ArchiveSpaceFacet]
    /// Removes entries closed before `date` (retention). Returns how many went.
    @discardableResult
    func purge(closedBefore date: Date) async throws -> Int
    /// Removes every entry and returns them, so that clearing can be undone.
    @discardableResult
    func removeAll() async throws -> [ArchiveEntry]
    /// Goes up with every change to the archive, so a reader knows when what it holds is stale.
    func revision() async -> Int
}

public extension ArchiveStore {
    // Defaults written against `allEntries()`, for a store that keeps everything in memory.

    func search(_ query: ArchiveQuery) async throws -> [ArchiveEntry] {
        let matching = try await allEntries().filter { ArchiveMatching.matches($0, query) }
        return Array(matching.dropFirst(max(0, query.offset)).prefix(max(0, query.limit)))
    }

    func count(_ query: ArchiveQuery) async throws -> Int {
        try await allEntries().filter { ArchiveMatching.matches($0, query) }.count
    }

    func entry(id: String) async throws -> ArchiveEntry? {
        try await allEntries().first { $0.id == id }
    }

    func facets() async throws -> [ArchiveSpaceFacet] {
        ArchiveMatching.facets(of: try await allEntries())
    }

    @discardableResult
    func purge(closedBefore date: Date) async throws -> Int {
        let doomed = try await allEntries().filter { $0.closedAt < date }.map(\.id)
        if !doomed.isEmpty { try await remove(ids: doomed) }
        return doomed.count
    }

    @discardableResult
    func removeAll() async throws -> [ArchiveEntry] {
        let all = try await allEntries()
        if !all.isEmpty { try await remove(ids: all.map(\.id)) }
        return all
    }
}

/// The matching rule of an archive search, shared by every store so they agree.
public enum ArchiveMatching {
    public static func matches(_ entry: ArchiveEntry, _ query: ArchiveQuery) -> Bool {
        switch query.space {
        case .all: break
        case .space(let id): guard entry.spaceId == id else { return false }
        case .noSpace: guard entry.spaceId == nil else { return false }
        }
        let terms = query.terms
        guard !terms.isEmpty else { return true }
        let title = entry.title.lowercased()
        let url = entry.url.lowercased()
        return terms.allSatisfy { title.contains($0) || url.contains($0) }
    }

    /// Entries newest first; two closed at the same instant keep the later-added one first.
    public static func facets(of entries: [ArchiveEntry]) -> [ArchiveSpaceFacet] {
        var counts: [String: ArchiveSpaceFacet] = [:]
        var newest: [String: Date] = [:]
        for entry in entries {
            let key = entry.spaceId ?? ""
            var facet = counts[key] ?? ArchiveSpaceFacet(spaceId: entry.spaceId, spaceName: entry.spaceName, count: 0)
            facet.count += 1
            if entry.closedAt >= (newest[key] ?? .distantPast), entry.spaceName != nil || facet.spaceName == nil {
                facet.spaceName = entry.spaceName
                newest[key] = entry.closedAt
            }
            counts[key] = facet
        }
        return counts.values.sorted { $0.count != $1.count ? $0.count > $1.count : $0.id < $1.id }
    }
}

extension InMemoryArchive: ArchiveStore {}

/// Gives any `ArchiveWriter` the full `ArchiveStore` interface through `allEntries()`. The model
/// wraps an archive that is only a writer in this, so the archive feature works with whatever it
/// was given.
public struct ArchiveWriterAdapter: ArchiveStore {
    public let writer: any ArchiveWriter

    public init(_ writer: any ArchiveWriter) {
        self.writer = writer
    }

    public func add(_ entries: [ArchiveEntry]) async throws { try await writer.add(entries) }
    public func remove(ids: [String]) async throws { try await writer.remove(ids: ids) }
    public func allEntries() async throws -> [ArchiveEntry] { try await writer.allEntries() }
    /// A plain writer cannot say when it changed, so its reader must always look again.
    public func revision() async -> Int { -1 }
}
