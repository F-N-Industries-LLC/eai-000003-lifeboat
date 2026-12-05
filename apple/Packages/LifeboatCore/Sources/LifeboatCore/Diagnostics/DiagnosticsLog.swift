import BrowserDriverKit
import Foundation

// The local diagnostics log (build document X9 item 8): a rotating text file on this Mac that
// says what Lifeboat did, for the user to read or attach to a bug report by hand. It is never sent
// anywhere, and it never holds an address or a title.
//
// That second promise is kept by the types, not by care at each call site: a line is an event from
// a closed list plus fields whose values are numbers, flags, and words from closed vocabularies.
// There is no way to hand the log free text. The few values that start life as strings (a command
// id, a record id, a browser id) are written only when they are on a known list or have the exact
// shape of an id, and are replaced by a fixed word otherwise.

/// What happened. Each case is one kind of line.
public enum DiagnosticEvent: String, CaseIterable, Sendable {
    case appStarted
    case appStopped
    case storeRecovered
    case browserConnected
    case browserDisconnected
    case browserProblem
    case linkRouted
    case appLinkAccepted
    case appLinkRefused
    case openedWith
    case tabsClosed
    case tabsCleared
    case autoArchiveRan
    case handOffTabClosed
    case importFinished
    case importFailed
    case backupExported
    case backupImported
    case pairingChanged
    case externalSearch
    case commandRun
    case commandFailed
    case undone
    case errorShown
    case logRotated
}

/// The name of a field. A closed list, so a field name can never be made from user data either.
public enum DiagnosticKey: String, CaseIterable, Sendable {
    case count, spaces, folders, pins, favorites, skipped, tabs, browsers
    case browser, module, command, kind, part, reason, source, place, step
    case ok, paired, undone, live
    case ms, bytes, files
    case id
}

/// A word from a fixed vocabulary. It can only be written as a literal in the source, or taken
/// from an enumeration's case, so it cannot carry anything a user typed or a page said.
public struct DiagnosticCode: Sendable, Equatable, ExpressibleByStringLiteral {
    let text: String

    public init(stringLiteral value: StaticString) {
        text = Self.clean(value.description)
    }

    /// The raw value of a case of a closed enumeration.
    public init<Value: RawRepresentable & CaseIterable>(_ value: Value) where Value.RawValue == String {
        // Only a value that really is one of the enumeration's cases is taken.
        text = Value.allCases.contains { $0.rawValue == value.rawValue } ? Self.clean(value.rawValue) : "other"
    }

    /// The kind of an error: the name of its case or of its type, never its message, because a
    /// message can quote an address.
    public init(kindOf error: any Error) {
        let mirror = Mirror(reflecting: error)
        if mirror.displayStyle == .enum, let label = mirror.children.first?.label {
            // A case with a payload shows its name as the child's label.
            text = Self.clean(label)
        } else if mirror.displayStyle == .enum, !(type(of: error) is any CustomStringConvertible.Type) {
            // A case without one prints as its own name, unless the type words itself.
            let name = String(describing: error).prefix { $0.isLetter || $0.isNumber }
            // Only a short single word is a case name; anything longer is not trusted to be one.
            text = name.count <= 40 && name.count == String(describing: error).count ? Self.clean(String(name)) : Self.clean(String(describing: type(of: error)))
        } else {
            text = Self.clean(String(describing: type(of: error)))
        }
    }

    /// Letters, digits, dots, dashes and underscores only, 48 at most.
    private static func clean(_ value: String) -> String {
        let kept = value.unicodeScalars.filter { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39) || (scalar.value >= 0x41 && scalar.value <= 0x5A)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A) || scalar == "-" || scalar == "_"
        }
        let text = String(String.UnicodeScalarView(kept.prefix(48)))
        return text.isEmpty ? "other" : text
    }
}

/// A value the log may hold. There is deliberately no case that takes free text.
public enum DiagnosticValue: Sendable, Equatable {
    case count(Int)
    case flag(Bool)
    case milliseconds(Int)
    /// Written only when it is one of the browser ids of the shared schema; otherwise `other`.
    case browser(BrowserID)
    case module(FeatureModule)
    /// Written only when it is a command id the app has registered; otherwise `unknown`.
    case command(String)
    /// Written only when it has the exact shape of a Lifeboat record id (a lowercase UUID); otherwise `-`.
    case recordID(String)
    case code(DiagnosticCode)
}

/// One field of a line.
public struct DiagnosticField: Sendable, Equatable {
    public var key: DiagnosticKey
    public var value: DiagnosticValue

    public init(_ key: DiagnosticKey, _ value: DiagnosticValue) {
        self.key = key
        self.value = value
    }
}

/// The rotating log file. Thread-safe; writing never blocks the caller for longer than appending a
/// line to a file takes.
public final class DiagnosticsLog: @unchecked Sendable {
    /// The browser ids of shared/schema/backup.schema.json.
    public static let knownBrowsers: Set<String> = [
        "chrome", "chrome-beta", "chrome-dev", "chrome-canary", "chromium", "brave", "edge", "vivaldi", "opera", "safari",
        "safari-technology-preview",
    ]

    public static let fileName = "lifeboat.log"
    public static let defaultMaximumBytes = 512 * 1024
    public static let defaultKeptFiles = 3

    /// The folder the log files are in. Nil for a log that keeps nothing (previews, and tests that do not look).
    public let directory: URL?
    public let maximumBytes: Int
    /// How many older files are kept beside the current one.
    public let keptFiles: Int

    private let lock = NSLock()
    private let clock: @Sendable () -> Date
    private var knownCommands: Set<String> = []
    private var isEnabled = true
    private var handle: FileHandle?
    private var size = 0
    private var failed = false

    /// - Parameter directory: the folder for the log files (created on first write). Nil keeps nothing.
    public init(directory: URL?, maximumBytes: Int = DiagnosticsLog.defaultMaximumBytes,
                keptFiles: Int = DiagnosticsLog.defaultKeptFiles, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.maximumBytes = max(1024, maximumBytes)
        self.keptFiles = max(0, keptFiles)
        self.clock = clock
    }

    deinit {
        try? handle?.close()
    }

    /// The file being written. Nil for a log that keeps nothing.
    public var currentFileURL: URL? { directory?.appendingPathComponent(Self.fileName) }

    /// Every log file that exists, newest first: `lifeboat.log`, `lifeboat.1.log`, ...
    public var fileURLs: [URL] {
        guard let directory else { return [] }
        var urls = [directory.appendingPathComponent(Self.fileName)]
        for number in 1...max(1, keptFiles) where number <= keptFiles {
            urls.append(directory.appendingPathComponent("lifeboat.\(number).log"))
        }
        return urls.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The command ids that may be written. Anything else is written as `unknown`.
    public func setKnownCommands(_ ids: some Sequence<String>) {
        lock.lock()
        knownCommands = Set(ids)
        lock.unlock()
    }

    /// Switches the log off (the Diagnostics feature switch) or on again. Nothing is written while off.
    public func setEnabled(_ enabled: Bool) {
        lock.lock()
        isEnabled = enabled
        lock.unlock()
    }

    /// Writes one line.
    public func record(_ event: DiagnosticEvent, _ fields: DiagnosticField...) {
        record(event, fields)
    }

    public func record(_ event: DiagnosticEvent, _ fields: [DiagnosticField]) {
        lock.lock()
        defer { lock.unlock() }
        guard isEnabled, directory != nil else { return }
        var line = LifeboatTime.format(clock()) + " " + event.rawValue
        for field in fields { line += " " + field.key.rawValue + "=" + render(field.value) }
        line += "\n"
        append(Data(line.utf8))
    }

    /// The whole log, oldest line first, for showing in settings. Reads the files; nothing is cached.
    public func text() -> String {
        lock.lock()
        try? handle?.synchronize()
        lock.unlock()
        return fileURLs.reversed().compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
    }

    /// Makes sure everything written so far is in the file.
    public func flush() {
        lock.lock()
        try? handle?.synchronize()
        lock.unlock()
    }

    /// Removes every log file.
    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        try? handle?.close()
        handle = nil
        size = 0
        guard let directory else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(Self.fileName))
        for number in 1...max(1, keptFiles) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent("lifeboat.\(number).log"))
        }
    }

    // MARK: Internals (called with the lock held)

    private func render(_ value: DiagnosticValue) -> String {
        switch value {
        case .count(let number): return String(number)
        case .flag(let flag): return flag ? "yes" : "no"
        case .milliseconds(let number): return String(max(0, number))
        case .browser(let browser): return Self.knownBrowsers.contains(browser.rawValue) ? browser.rawValue : "other"
        case .module(let module): return module.rawValue
        case .command(let id): return knownCommands.contains(id) ? id : "unknown"
        case .recordID(let id): return Self.isRecordID(id) ? id : "-"
        case .code(let code): return code.text
        }
    }

    /// A lowercase UUID: 8-4-4-4-12 hexadecimal digits.
    static func isRecordID(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard bytes.count == 36 else { return false }
        for (index, byte) in bytes.enumerated() {
            if index == 8 || index == 13 || index == 18 || index == 23 {
                guard byte == 0x2D else { return false }
            } else {
                guard (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x66) else { return false }
            }
        }
        return true
    }

    private func open() -> Bool {
        if handle != nil { return true }
        guard let directory, let url = currentFileURL, !failed else { return false }
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            if !fileManager.fileExists(atPath: url.path) {
                // Only this user may read it.
                guard fileManager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                    failed = true
                    return false
                }
            }
            let opened = try FileHandle(forWritingTo: url)
            size = Int(try opened.seekToEnd())
            handle = opened
            return true
        } catch {
            // A log that cannot be written must never get in the way of the app.
            failed = true
            return false
        }
    }

    private func append(_ data: Data) {
        guard open() else { return }
        if size > 0, size + data.count > maximumBytes { rotate() }
        guard open(), let handle else { return }
        do {
            try handle.write(contentsOf: data)
            size += data.count
        } catch {
            try? handle.close()
            self.handle = nil
        }
    }

    /// The current file becomes `lifeboat.1.log`, the older ones move up by one, and the oldest goes.
    private func rotate() {
        guard let directory else { return }
        try? handle?.close()
        handle = nil
        size = 0
        let fileManager = FileManager.default
        let current = directory.appendingPathComponent(Self.fileName)
        if keptFiles == 0 {
            try? fileManager.removeItem(at: current)
        } else {
            try? fileManager.removeItem(at: directory.appendingPathComponent("lifeboat.\(keptFiles).log"))
            if keptFiles > 1 {
                for number in stride(from: keptFiles - 1, through: 1, by: -1) {
                    let from = directory.appendingPathComponent("lifeboat.\(number).log")
                    if fileManager.fileExists(atPath: from.path) {
                        try? fileManager.moveItem(at: from, to: directory.appendingPathComponent("lifeboat.\(number + 1).log"))
                    }
                }
            }
            try? fileManager.moveItem(at: current, to: directory.appendingPathComponent("lifeboat.1.log"))
        }
        guard open(), let handle else { return }
        let line = LifeboatTime.format(clock()) + " " + DiagnosticEvent.logRotated.rawValue + " "
            + DiagnosticKey.files.rawValue + "=\(fileURLs.count)\n"
        let data = Data(line.utf8)
        if (try? handle.write(contentsOf: data)) != nil { size += data.count }
    }
}
