import BrowserDriverKit
import Foundation

/// Where an import of a backup file stands. The UI shows one screen per case.
public enum BackupImportState: Equatable, Sendable {
    case idle
    /// The file was read and checked. Nothing has been written. The preview says what applying it would do.
    case preview(ImportPreview)
    /// The import was applied.
    case finished(ImportPreview)
    /// The file was refused or the import failed. Nothing was changed.
    case failed(message: String, reason: BackupRefusal?)
}

struct PendingBackupImport {
    var file: LifeboatDocument
    var mode: ImportMode
}

public extension LifeboatModel {
    // MARK: Export

    /// The name offered for an exported file: `Lifeboat-2026-12-04.lifeboat.json`.
    var suggestedBackupFileName: String {
        BackupExporter.fileName(for: now, calendar: environment.calendar)
    }

    /// The bytes of a backup file: Spaces, favorites, pinned items, folders, rules, Boosts and
    /// settings, and the archive when asked for.
    func exportBackup(includingArchive: Bool = false) async throws -> Data {
        try require(.backup)
        var entries: [ArchiveEntry]?
        if includingArchive {
            do {
                entries = try await archive.allEntries()
            } catch {
                throw LifeboatError.archiveFailed(String(describing: error))
            }
        }
        let data = BackupExporter.data(from: document, archive: entries, now: now, appVersion: store.appVersion)
        diagnostics.record(.backupExported, DiagnosticField(.bytes, .count(data.count)),
                           DiagnosticField(.spaces, .count(document.spaces.count)), DiagnosticField(.pins, .count(document.items.count)),
                           DiagnosticField(.ok, .flag(includingArchive)))
        return data
    }

    /// Writes a backup file. `destination` is the file to write, or a folder to write
    /// `suggestedBackupFileName` into. Returns the file written.
    @discardableResult
    func exportBackup(to destination: URL, includingArchive: Bool = false) async throws -> URL {
        let data = try await exportBackup(includingArchive: includingArchive)
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: destination.path, isDirectory: &isDirectory)
        let target = exists && isDirectory.boolValue ? destination.appendingPathComponent(suggestedBackupFileName) : destination
        do {
            try FileWriter.atomicWrite(data, to: target, previous: nil)
        } catch {
            throw LifeboatError.storage(.writeFailed(String(describing: error)))
        }
        return target
    }

    // MARK: Import

    /// Reads and checks a backup file and shows what importing it would do. A file from a newer
    /// version, a damaged file or a file of the wrong kind is refused here, before anything changes.
    @discardableResult
    func beginBackupImport(from url: URL, mode: ImportMode = .merge) -> BackupImportState {
        do {
            return beginBackupImport(data: try Data(contentsOf: url), mode: mode)
        } catch {
            pendingBackupImport = nil
            backupImport = .failed(message: "The file could not be opened. \(error.localizedDescription)", reason: nil)
            return backupImport
        }
    }

    @discardableResult
    func beginBackupImport(data: Data, mode: ImportMode = .merge) -> BackupImportState {
        pendingBackupImport = nil
        guard document.settings.isEnabled(.backup) else {
            backupImport = .failed(message: LifeboatError.moduleDisabled(.backup).message, reason: nil)
            return backupImport
        }
        do {
            let file = try store.codec.decode(data)
            pendingBackupImport = PendingBackupImport(file: file, mode: mode)
            backupImport = .preview(BackupImporter.plan(file: file, mode: mode, device: document).preview)
        } catch {
            backupImport = .failed(message: error.message, reason: error.reason)
            diagnostics.record(.importFailed, DiagnosticField(.source, .code("backup")), DiagnosticField(.kind, .code(DiagnosticCode(kindOf: error))))
        }
        return backupImport
    }

    /// Switches the import being previewed between Merge and Replace.
    func setBackupImportMode(_ mode: ImportMode) {
        guard var pending = pendingBackupImport else { return }
        pending.mode = mode
        pendingBackupImport = pending
        backupImport = .preview(BackupImporter.plan(file: pending.file, mode: mode, device: document).preview)
    }

    /// Applies the import shown in the preview, as one change that can be undone.
    ///
    /// - The file's archive entries are added to the archive first.
    /// - With Merge, a Space the file deletes has its open tabs archived and closed before it goes.
    /// - With Replace, open tabs are left open and join the Spaces that are there afterwards.
    @discardableResult
    func confirmBackupImport() async -> BackupImportState {
        guard let pending = pendingBackupImport else { return backupImport }
        // Planned again now: the device may have changed since the preview was drawn.
        let plan = BackupImporter.plan(file: pending.file, mode: pending.mode, device: document)
        var closed: [ClosedTab] = []
        var waiting: [ParkedTab] = []
        var waitingEntries: [ArchiveEntry] = []
        do {
            if !plan.archiveEntries.isEmpty {
                do {
                    try await archive.add(plan.archiveEntries)
                } catch {
                    throw LifeboatError.archiveFailed(String(describing: error))
                }
            }
            for spaceID in plan.tombstonedSpaceIDs {
                let refs = session.tabs(in: spaceID).map(\.ref)
                if !refs.isEmpty { closed += try await session.close(refs, archiving: .spaceDeleted) }
                let parked = session.parked.filter { $0.spaceId == spaceID }
                waitingEntries += try await session.archiveParkedTabs(parked.map(\.id), reason: .spaceDeleted)
                waiting += parked
            }
            let result = try edit(pending.mode == .merge ? "Import with Merge" : "Import with Replace",
                                  options: TransactionOptions(stampsUpdatedAt: false)) { draft in
                draft = plan.result
            }
            if let undoID = result.undoID {
                let session = self.session
                let archive = self.archive
                let closedTabs = closed
                let parkedTabs = waiting
                let entryIDs = waitingEntries.map(\.id)
                store.undoStack.attach(to: undoID) { [weak self] in
                    await session.reopen(closedTabs)
                    session.restoreParkedTabs(parkedTabs)
                    try? await archive.remove(ids: entryIDs)
                    await session.syncConnectionsWithSettings()
                    self?.refresh()
                }
            }
        } catch {
            backupImport = .failed(message: "The import could not be applied. \(Self.describe(error))", reason: nil)
            diagnostics.record(.importFailed, DiagnosticField(.source, .code("backup")), DiagnosticField(.part, .code("save")))
            refresh()
            return backupImport
        }
        diagnostics.record(.backupImported, DiagnosticField(.kind, .code(pending.mode == .merge ? "merge" : "replace")),
                           DiagnosticField(.spaces, .count(plan.result.spaces.count)), DiagnosticField(.pins, .count(plan.result.items.count)))
        pendingBackupImport = nil
        await session.syncConnectionsWithSettings()
        session.ensureActiveSpace()
        backupImport = .finished(plan.preview)
        refresh()
        return backupImport
    }

    /// Leaves the import without changing anything.
    func cancelBackupImport() {
        pendingBackupImport = nil
        backupImport = .idle
    }

    // MARK: Automatic daily backup

    /// The automatic copies, newest first. At most seven are kept.
    var dailyBackups: [URL] {
        BackupExporter.dailyBackups(in: store.backupsDirectory)
    }

    /// Writes today's automatic copy if there is none yet and removes all but the newest seven.
    /// Called when the model starts; the app layer also calls it when the day changes. Returns
    /// the file written, or nil when nothing was due.
    @discardableResult
    func runDailyBackupIfDue() throws -> URL? {
        guard document.settings.isEnabled(.backup) else { return nil }
        return try BackupExporter.runDailyBackupIfDue(document: document, folder: store.backupsDirectory, now: now,
                                                      calendar: environment.calendar, appVersion: store.appVersion)
    }
}
