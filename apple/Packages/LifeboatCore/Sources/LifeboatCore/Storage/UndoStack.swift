import Foundation

/// Something that can be undone: the inverse of a change to the document, plus what has to happen
/// in the browsers afterwards (reopening tabs, for example).
public struct UndoEntry: Identifiable, Sendable {
    public var id: UUID
    /// What the action was, for the Undo control: "Delete Space “Work”".
    public var title: String
    public var createdAt: Date
    /// After this moment the action can no longer be undone. Nil means no time limit.
    public var expiresAt: Date?
    /// Sets the document back.
    public var inverse: DocumentPatch
    /// True for a change that kept the times its records came with (an import). Its undo cannot
    /// simply put the old times back: a paired copy already holds the import's tombstones and
    /// records, which would beat them. So undoing it is a new change, stamped now, that tombstones
    /// what it removes (see `TransactionOptions.undoing`). Undoing any other change stamps too.
    public var restoresTimes: Bool
    /// Runs after the document is back: side effects outside the document.
    public var afterUndo: (@MainActor @Sendable () async -> Void)?

    public init(id: UUID = UUID(), title: String, createdAt: Date, expiresAt: Date? = nil, inverse: DocumentPatch,
                restoresTimes: Bool = false, afterUndo: (@MainActor @Sendable () async -> Void)? = nil) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.inverse = inverse
        self.restoresTimes = restoresTimes
        self.afterUndo = afterUndo
    }

    public func isExpired(at now: Date) -> Bool {
        guard let expiresAt else { return false }
        return now >= expiresAt
    }
}

/// What the Undo control shows.
public struct UndoOffer: Equatable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    /// Set for an action that can only be undone for a while (deleting a Space: 10 seconds).
    public var expiresAt: Date?
}

/// The most recent undoable actions, newest last. Entries are kept in memory only: undo does not
/// reach across launches.
@MainActor
public final class UndoStack {
    public private(set) var entries: [UndoEntry] = []
    public var limit: Int

    public init(limit: Int = 100) {
        self.limit = limit
    }

    public func push(_ entry: UndoEntry) {
        entries.append(entry)
        if entries.count > limit { entries.removeFirst(entries.count - limit) }
    }

    /// Adds a side effect to an entry that is already on the stack.
    public func attach(to id: UUID, afterUndo: @escaping @MainActor @Sendable () async -> Void) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        let existing = entries[index].afterUndo
        entries[index].afterUndo = {
            await existing?()
            await afterUndo()
        }
    }

    public func setExpiry(_ date: Date?, for id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].expiresAt = date
    }

    /// Drops entries whose time is up.
    public func prune(now: Date) {
        entries.removeAll { $0.isExpired(at: now) }
    }

    /// The entry Undo would act on now.
    public func top(now: Date) -> UndoEntry? {
        prune(now: now)
        return entries.last
    }

    public func pop(now: Date) -> UndoEntry? {
        prune(now: now)
        return entries.popLast()
    }

    /// Removes one entry wherever it is.
    public func remove(_ id: UUID) -> UndoEntry? {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        return entries.remove(at: index)
    }

    public func removeAll() {
        entries.removeAll()
    }

    public func offer(now: Date) -> UndoOffer? {
        top(now: now).map { UndoOffer(id: $0.id, title: $0.title, expiresAt: $0.expiresAt) }
    }
}
