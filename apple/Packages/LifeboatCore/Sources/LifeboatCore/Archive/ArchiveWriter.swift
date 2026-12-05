import Foundation

/// Where closed tabs go so that none is ever lost (constitution principle 8).
///
/// This package writes to the archive and reads it back whole for a backup; searching, retention
/// and restoring belong to the archive feature, which supplies the real store behind this protocol.
/// Callers always follow the same order: `add` the entry, close the tab, and `remove` the entry
/// again only if the close failed.
public protocol ArchiveWriter: Sendable {
    /// Adds entries. An entry whose id is already present is skipped, so adding twice does no harm.
    func add(_ entries: [ArchiveEntry]) async throws
    /// Removes entries by id. Unknown ids are ignored.
    func remove(ids: [String]) async throws
    /// Every entry, newest first, for "include the archive" in a backup file.
    func allEntries() async throws -> [ArchiveEntry]
}

/// An archive held in memory. Used by tests and previews, and as the archive of a session that
/// was given no other.
public actor InMemoryArchive: ArchiveWriter {
    private var entries: [ArchiveEntry] = []
    private var failure: (any Error)?
    private var changes = 0

    public init(entries: [ArchiveEntry] = []) {
        self.entries = entries
    }

    public func add(_ newEntries: [ArchiveEntry]) async throws {
        if let failure { throw failure }
        var known = Set(entries.map(\.id))
        for entry in newEntries where known.insert(entry.id).inserted {
            entries.append(entry)
            changes += 1
        }
    }

    public func remove(ids: [String]) async throws {
        if let failure { throw failure }
        let doomed = Set(ids)
        let before = entries.count
        entries.removeAll { doomed.contains($0.id) }
        if entries.count != before { changes += 1 }
    }

    /// Goes up with every change, so a reader knows when what it holds is stale.
    public func revision() async -> Int { changes }

    public func allEntries() async throws -> [ArchiveEntry] {
        if let failure { throw failure }
        return entries.enumerated().sorted { a, b in
            a.element.closedAt != b.element.closedAt ? a.element.closedAt > b.element.closedAt : a.offset > b.offset
        }.map(\.element)
    }

    /// Makes every call fail until cleared with nil, to test that nothing is closed without an entry.
    public func setFailure(_ error: (any Error)?) {
        failure = error
    }
}
