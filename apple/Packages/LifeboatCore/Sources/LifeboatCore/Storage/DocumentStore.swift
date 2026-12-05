import Foundation

public enum StoreError: Error, Equatable, Sendable {
    /// The data on disk was written by a newer Lifeboat. Nothing is read and nothing is overwritten.
    case newerVersion
    case cannotCreateDirectory(String)
    case writeFailed(String)
    /// A change would have produced a document that could not be read back, so it was not made.
    case invalidDocument(String)

    public var message: String {
        switch self {
        case .newerVersion:
            return "Lifeboat's data on this Mac was written by a newer version of Lifeboat. Update Lifeboat to open it."
        case .cannotCreateDirectory(let path): return "Lifeboat could not create its data folder at \(path)."
        case .writeFailed(let detail): return "Lifeboat could not save your data: \(detail)"
        case .invalidDocument(let detail): return "Lifeboat did not make this change, because the result could not be saved safely: \(detail)"
        }
    }
}

/// What happened when the store was opened.
public enum StoreRecovery: Equatable, Sendable {
    /// The data file was read as it was, or there was none yet.
    case none
    /// The data file was missing or damaged; the copy from before the last save was used.
    case restoredPreviousCopy(damagedCopy: String?)
    /// Neither the data file nor the previous copy could be read; the newest daily backup was used.
    case restoredDailyBackup(name: String, damagedCopy: String?)
    /// Nothing readable was left. Lifeboat started empty and kept the damaged file aside.
    case startedEmpty(damagedCopy: String?)

    public var message: String? {
        switch self {
        case .none: return nil
        case .restoredPreviousCopy:
            return "Lifeboat's data file was damaged, so the last good copy was restored. Your most recent change may be missing."
        case .restoredDailyBackup(let name, _):
            return "Lifeboat's data file was damaged, so the automatic backup \(name) was restored."
        case .startedEmpty:
            return "Lifeboat's data file was damaged and no backup could be read. The damaged file was kept beside the new one."
        }
    }
}

public struct TransactionOptions: Sendable {
    /// Register an undo entry for the change.
    public var undoable: Bool
    /// The undo entry is only offered for this long.
    public var undoExpiresAfter: TimeInterval?
    /// Stamp `updatedAt` on every record the change touches. Off for an import, which keeps the
    /// file's own times, and for observed changes such as a page title that was last seen.
    public var stampsUpdatedAt: Bool
    /// Give every record the change deletes a tombstone, and drop the tombstone of every record it
    /// writes. Off only for an undo, whose patch already says exactly which tombstones go back.
    public var recordsTombstones: Bool

    public init(undoable: Bool = true, undoExpiresAfter: TimeInterval? = nil, stampsUpdatedAt: Bool = true,
                recordsTombstones: Bool = true) {
        self.undoable = undoable
        self.undoExpiresAfter = undoExpiresAfter
        self.stampsUpdatedAt = stampsUpdatedAt
        self.recordsTombstones = recordsTombstones
    }

    public static let standard = TransactionOptions()
    /// A change the user did not make as an action of its own: stamped, but not on the undo stack.
    public static let notUndoable = TransactionOptions(undoable: false)
    /// Something Lifeboat observed, such as a page title: neither stamped nor undoable.
    public static let observed = TransactionOptions(undoable: false, stampsUpdatedAt: false)
    /// Putting back what an earlier change did. The records that come back are stamped, because an
    /// undo is itself the newest edit to them. The tombstones go back exactly as the patch says,
    /// except after a change that kept other times than now (an import, see
    /// `UndoEntry.restoresTimes`): its tombstones and its records' old times would lose to what a
    /// paired copy already holds, so its undo goes out as a new change of its own, stamped now,
    /// with a tombstone now for every record it removes.
    static func undoing(_ entry: UndoEntry) -> TransactionOptions {
        TransactionOptions(undoable: false, stampsUpdatedAt: true, recordsTombstones: entry.restoresTimes)
    }
}

public struct TransactionResult: Sendable {
    public var patch: DocumentPatch
    /// The undo entry that was registered, if any.
    public var undoID: UUID?
}

public enum StoreChange: Sendable {
    case document(DocumentPatch)
    case device
}

/// The one place Lifeboat's data lives. Storage is the only source of truth (constitution
/// principle 9): a change is on disk before it is visible in memory, and every change to the
/// document goes through `transact`, which stamps `updatedAt`, records tombstones and registers
/// the undo entry.
///
/// Files, all inside one directory (default `~/Library/Application Support/Lifeboat/`):
/// - `lifeboat.json`: the document, in the backup-file format.
/// - `lifeboat.previous.json`: the document as it was before the last save (the last good copy).
/// - `device.json`, `device.previous.json`: state of this device alone.
/// - `Backups/`: automatic daily backups.
@MainActor
public final class DocumentStore {
    public let directory: URL
    public private(set) var document: LifeboatDocument
    public private(set) var device: DeviceState
    /// Goes up by one with every committed change to the document.
    public private(set) var revision = 0
    public let recovery: StoreRecovery
    public let undoStack = UndoStack()
    public let clock: @Sendable () -> Date
    public let codec: BackupCodec
    public let appVersion: String
    /// The last error from saving device state in the background, if any.
    public private(set) var lastDeviceWriteError: String?

    public static let documentFileName = "lifeboat.json"
    public static let previousDocumentFileName = "lifeboat.previous.json"
    public static let deviceFileName = "device.json"
    public static let previousDeviceFileName = "device.previous.json"
    public static let backupsFolderName = "Backups"
    /// Tombstones older than this may be dropped.
    public static let tombstoneLifetime: TimeInterval = 90 * 86_400

    public static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Lifeboat", isDirectory: true)
    }

    public var documentURL: URL { directory.appendingPathComponent(Self.documentFileName) }
    public var previousDocumentURL: URL { directory.appendingPathComponent(Self.previousDocumentFileName) }
    public var deviceURL: URL { directory.appendingPathComponent(Self.deviceFileName) }
    public var previousDeviceURL: URL { directory.appendingPathComponent(Self.previousDeviceFileName) }
    public var backupsDirectory: URL { directory.appendingPathComponent(Self.backupsFolderName, isDirectory: true) }

    /// In the order they were added, so whoever listens first hears first.
    private var observers: [(token: UUID, handler: @MainActor (StoreChange) -> Void)] = []
    private let writer = FileWriter()
    private var deviceDirty = false
    private var deviceWrite: Task<Void, Never>?
    private var deviceSaveTask: Task<Void, Never>?

    /// Opens the store, creating the directory if needed. A missing or damaged data file falls back
    /// to the last good copy, then to the newest daily backup.
    public init(directory: URL? = nil, clock: @escaping @Sendable () -> Date = { Date() },
                codec: BackupCodec = .standard, appVersion: String = "1.0.0") throws {
        let directory = directory ?? Self.defaultDirectory
        self.directory = directory
        self.clock = clock
        self.codec = codec
        self.appVersion = appVersion
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw StoreError.cannotCreateDirectory(directory.path)
        }

        let loaded = try Self.loadDocument(directory: directory, codec: codec, now: clock())
        var document = loaded.document
        let cutoff = clock().addingTimeInterval(-Self.tombstoneLifetime)
        document.tombstones.removeAll { $0.deletedAt < cutoff }
        document.archive = nil
        self.document = document
        self.recovery = loaded.recovery

        var device = Self.loadDevice(directory: directory)
        if let active = device.activeSpaceId, document.space(active) == nil { device.activeSpaceId = nil }
        self.device = device

        if loaded.needsWrite {
            // Put a readable data file back in place at once.
            try persist(document)
        }
    }

    // MARK: Loading

    private struct Loaded {
        var document: LifeboatDocument
        var recovery: StoreRecovery
        var needsWrite: Bool
    }

    private static func loadDocument(directory: URL, codec: BackupCodec, now: Date) throws -> Loaded {
        let fileManager = FileManager.default
        let main = directory.appendingPathComponent(documentFileName)
        let previous = directory.appendingPathComponent(previousDocumentFileName)
        let mainExists = fileManager.fileExists(atPath: main.path)
        var damagedCopy: String?

        if mainExists {
            do {
                let document = try codec.decode(try Data(contentsOf: main))
                return Loaded(document: document, recovery: .none, needsWrite: false)
            } catch let error as BackupError where error.reason == .newerVersion {
                throw StoreError.newerVersion
            } catch {
                // Keep the damaged file for whoever wants to look at it, out of the way of the next save.
                let stamp = Int(now.timeIntervalSince1970)
                let aside = directory.appendingPathComponent("lifeboat.damaged-\(stamp).json")
                if (try? fileManager.moveItem(at: main, to: aside)) != nil { damagedCopy = aside.lastPathComponent }
            }
        }
        // A write that stopped after the new file was complete and flushed, but before it was moved
        // into place (an earlier version moved the main file away first), left the newest change
        // in the staging file. It is used only if it reads as a whole, valid document.
        let staging = main.appendingPathExtension("new")
        if !mainExists, let data = try? Data(contentsOf: staging), let document = try? codec.decode(data) {
            let movedIntoPlace = rename(staging.path, main.path) == 0
            return Loaded(document: document, recovery: .none, needsWrite: !movedIntoPlace)
        }
        if let data = try? Data(contentsOf: previous), let document = try? codec.decode(data) {
            return Loaded(document: document, recovery: .restoredPreviousCopy(damagedCopy: damagedCopy), needsWrite: true)
        }
        let backups = directory.appendingPathComponent(backupsFolderName, isDirectory: true)
        let names = ((try? fileManager.contentsOfDirectory(atPath: backups.path)) ?? [])
            .filter { $0.hasSuffix(".lifeboat.json") }.sorted(by: >)
        for name in names {
            if let data = try? Data(contentsOf: backups.appendingPathComponent(name)),
               let document = try? codec.decode(data) {
                return Loaded(document: document, recovery: .restoredDailyBackup(name: name, damagedCopy: damagedCopy),
                              needsWrite: true)
            }
        }
        let empty = LifeboatDocument(exportedAt: now)
        if mainExists || fileManager.fileExists(atPath: previous.path) {
            return Loaded(document: empty, recovery: .startedEmpty(damagedCopy: damagedCopy), needsWrite: true)
        }
        return Loaded(document: empty, recovery: .none, needsWrite: false)
    }

    private static func loadDevice(directory: URL) -> DeviceState {
        for name in [deviceFileName, deviceFileName + ".new", previousDeviceFileName] {
            if let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
               let state = try? JSONDecoder().decode(DeviceState.self, from: data) {
                return state
            }
        }
        return DeviceState()
    }

    // MARK: Observing

    /// Calls `handler` after every committed change. Returns a token for `removeObserver`.
    @discardableResult
    public func observe(_ handler: @escaping @MainActor (StoreChange) -> Void) -> UUID {
        let token = UUID()
        observers.append((token, handler))
        return token
    }

    public func removeObserver(_ token: UUID) {
        observers.removeAll { $0.token == token }
    }

    private func notify(_ change: StoreChange) {
        for observer in observers { observer.handler(change) }
    }

    // MARK: The document

    /// The one place the document changes. `body` edits a draft; if it throws, nothing changes.
    /// On success the change is written to disk, then becomes visible, then observers are told.
    @discardableResult
    public func transact(_ title: String, options: TransactionOptions = .standard,
                         _ body: (inout LifeboatDocument) throws -> Void) throws -> TransactionResult {
        var draft = document
        try body(&draft)
        var patch = DocumentPatch.diff(from: document, to: draft)
        guard !patch.isEmpty else { return TransactionResult(patch: patch, undoID: nil) }
        let now = clock()

        if options.stampsUpdatedAt {
            for index in draft.spaces.indices where patch.spaces[draft.spaces[index].id] != nil { draft.spaces[index].updatedAt = now }
            for index in draft.items.indices where patch.items[draft.items[index].id] != nil { draft.items[index].updatedAt = now }
            for index in draft.rules.indices where patch.rules[draft.rules[index].id] != nil { draft.rules[index].updatedAt = now }
            for index in draft.boosts.indices where patch.boosts[draft.boosts[index].id] != nil { draft.boosts[index].updatedAt = now }
            // Settings have no record of their own: each one that changed is stamped by name, so
            // that a paired extension can merge them key by key.
            draft.settings.stampChanges(since: document.settings, at: now)
        }

        if options.recordsTombstones {
            // A record that is back is no longer deleted; a record that is gone gets a tombstone.
            let written = Set(patch.writtenIDs)
            draft.tombstones.removeAll { written.contains($0.id) }
            let recorded = Set(draft.tombstones.map(\.id))
            for id in patch.deletedIDs.sorted() where !recorded.contains(id) {
                draft.tombstones.append(Tombstone(id: id, deletedAt: now))
            }
        }
        let cutoff = now.addingTimeInterval(-Self.tombstoneLifetime)
        draft.tombstones.removeAll { $0.deletedAt < cutoff }
        draft.archive = nil
        draft.version = LifeboatDocument.currentVersion
        // The patch that is kept describes the whole change, stamps and tombstones included.
        patch = DocumentPatch.diff(from: document, to: draft)

        try persist(draft)
        document = draft
        revision += 1

        var undoID: UUID?
        if options.undoable {
            let entry = UndoEntry(title: title, createdAt: now,
                                  expiresAt: options.undoExpiresAfter.map { now.addingTimeInterval($0) },
                                  inverse: patch.inverted, restoresTimes: !options.stampsUpdatedAt)
            undoStack.push(entry)
            undoID = entry.id
        }
        notify(.document(patch))
        return TransactionResult(patch: patch, undoID: undoID)
    }

    /// Undoes the most recent action that can still be undone. Returns nil when there is none.
    @discardableResult
    public func undo() async throws -> UndoEntry? {
        guard let entry = undoStack.pop(now: clock()) else { return nil }
        do {
            try transact("Undo \(entry.title)", options: .undoing(entry)) { entry.inverse.apply(to: &$0) }
        } catch {
            undoStack.push(entry)
            throw error
        }
        await entry.afterUndo?()
        return entry
    }

    private func persist(_ draft: LifeboatDocument) throws {
        var toWrite = draft
        toWrite.exportedAt = clock()
        toWrite.app = ["product": "mac", "version": .string(appVersion)]
        // Nothing is written that the next launch would refuse to read: the same checks that guard
        // reading (the shared schema, and every reference pointing at something that exists) run first.
        let object = toWrite.json
        if let problem = BackupValidator.firstViolation(in: object) ?? BackupValidator.firstDanglingReference(in: toWrite) {
            throw StoreError.invalidDocument(problem)
        }
        do {
            try FileWriter.atomicWrite(JSONValue.object(object).serialized(), to: documentURL, previous: previousDocumentURL)
        } catch {
            throw StoreError.writeFailed(String(describing: error))
        }
    }

    // MARK: Device state

    /// Changes state that belongs to this device alone. Visible at once; written to disk shortly
    /// after, off the main thread, so a burst of tab changes costs one write.
    public func updateDevice(_ body: (inout DeviceState) -> Void) {
        var draft = device
        body(&draft)
        guard draft != device else { return }
        device = draft
        deviceDirty = true
        if deviceSaveTask == nil {
            deviceSaveTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                await self?.writeDeviceNow()
            }
        }
        notify(.device)
    }

    /// Writes any pending device state now and waits until it is on disk. Call before quitting.
    public func flush() async {
        deviceSaveTask?.cancel()
        await writeDeviceNow()
    }

    /// Starts a write of the current device state if there is anything new, then waits until every
    /// write that was started, this one and any earlier one still under way, is on disk. Writes are
    /// chained, so a later state never lands before an earlier one.
    private func writeDeviceNow() async {
        deviceSaveTask = nil
        if deviceDirty {
            deviceDirty = false
            let snapshot = device
            let earlier = deviceWrite
            let writer = self.writer
            let url = deviceURL
            let previous = previousDeviceURL
            deviceWrite = Task { @MainActor [weak self] in
                await earlier?.value
                let result = await writer.write(snapshot, to: url, previous: previous)
                self?.lastDeviceWriteError = result
                if result != nil { self?.deviceDirty = true }
            }
        }
        await deviceWrite?.value
    }
}

/// Writes files off the main thread, one at a time, so a later state never lands before an earlier one.
actor FileWriter {
    struct WriteError: Error, CustomStringConvertible {
        var description: String
    }

    /// Returns nil on success, otherwise what went wrong.
    func write(_ state: DeviceState, to url: URL, previous: URL) -> String? {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try Self.atomicWrite(try encoder.encode(state), to: url, previous: previous)
            return nil
        } catch {
            return String(describing: error)
        }
    }

    /// Writes `data` so that `url` always holds either the old or the new content, never a torn mix
    /// and never nothing: the bytes go to a sibling file and are flushed to disk; the current file
    /// is kept as the previous copy by a second link to it (a copy where a link cannot be made),
    /// so `url` itself is never moved away; then the new file is renamed over `url`, which
    /// replaces it in one step.
    static func atomicWrite(_ data: Data, to url: URL, previous: URL?) throws {
        let fileManager = FileManager.default
        let staging = url.appendingPathExtension("new")
        guard fileManager.createFile(atPath: staging.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw WriteError(description: "could not create \(staging.lastPathComponent)")
        }
        let handle = try FileHandle(forWritingTo: staging)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            try? fileManager.removeItem(at: staging)
            throw error
        }
        if let previous, fileManager.fileExists(atPath: url.path) {
            guard unlink(previous.path) == 0 || errno == ENOENT else {
                throw WriteError(description: "could not replace the previous copy (errno \(errno))")
            }
            if link(url.path, previous.path) != 0 {
                do {
                    try fileManager.copyItem(at: url, to: previous)
                } catch {
                    throw WriteError(description: "could not keep the previous copy (\(error))")
                }
            }
        }
        guard rename(staging.path, url.path) == 0 else {
            throw WriteError(description: "could not move the new file into place (errno \(errno))")
        }
    }
}
