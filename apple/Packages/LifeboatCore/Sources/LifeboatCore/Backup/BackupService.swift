import Foundation

/// Writes backup files: the one the user exports, and the automatic daily copy (F9).
public enum BackupExporter {
    public static let fileExtension = "lifeboat.json"
    /// How many automatic daily copies are kept.
    public static let dailyCopiesKept = 7

    /// `Lifeboat-2026-12-04.lifeboat.json`
    public static func fileName(for date: Date, calendar: Calendar = .current) -> String {
        "Lifeboat-\(LifeboatTime.dayStamp(date, calendar: calendar)).\(fileExtension)"
    }

    /// The document as a backup file holds it: stamped with when and by what it was written, with
    /// the archive only when it was asked for.
    public static func document(from document: LifeboatDocument, archive: [ArchiveEntry]?, now: Date,
                                appVersion: String) -> LifeboatDocument {
        var result = document
        result.version = LifeboatDocument.currentVersion
        result.exportedAt = now
        var app = result.app ?? [:]
        app["product"] = "mac"
        app["version"] = .string(appVersion)
        result.app = app
        result.archive = archive
        return result
    }

    /// The bytes of a backup file.
    public static func data(from document: LifeboatDocument, archive: [ArchiveEntry]?, now: Date,
                            appVersion: String) -> Data {
        self.document(from: document, archive: archive, now: now, appVersion: appVersion).serialized()
    }

    // MARK: Daily backup

    /// The automatic copies in a folder, newest first.
    public static func dailyBackups(in folder: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix("Lifeboat-") && $0.hasSuffix("." + fileExtension) }
            .sorted(by: >)
            .map { folder.appendingPathComponent($0) }
    }

    /// Writes today's copy if there is none yet, then removes all but the newest seven. Returns
    /// the file written, or nil when today's copy already exists or there is nothing to protect.
    ///
    /// An empty document is never backed up, so a week without data cannot push the last good
    /// copies out of the folder.
    @discardableResult
    public static func runDailyBackupIfDue(document: LifeboatDocument, folder: URL, now: Date,
                                           calendar: Calendar = .current, appVersion: String) throws -> URL? {
        let hasData = !(document.spaces.isEmpty && document.items.isEmpty && document.rules.isEmpty && document.boosts.isEmpty)
        guard hasData else { return nil }
        let fileManager = FileManager.default
        let target = folder.appendingPathComponent(fileName(for: now, calendar: calendar))
        guard !fileManager.fileExists(atPath: target.path) else { return nil }
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileWriter.atomicWrite(data(from: document, archive: nil, now: now, appVersion: appVersion), to: target, previous: nil)
        for old in dailyBackups(in: folder).dropFirst(dailyCopiesKept) {
            try? fileManager.removeItem(at: old)
        }
        return target
    }
}
