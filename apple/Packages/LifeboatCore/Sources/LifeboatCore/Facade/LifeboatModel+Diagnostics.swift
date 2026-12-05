import BrowserDriverKit
import Foundation

// The diagnostics log as the facade uses it (build document X9 item 8). The log itself, and why
// it cannot hold an address or a title, is `DiagnosticsLog`.

public extension LifeboatModel {
    /// The file the log is being written to, in `Logs/` inside the data folder.
    var diagnosticsLogURL: URL? { diagnostics.currentFileURL }

    /// The whole log as text, oldest line first, for showing in settings.
    func diagnosticsLogText() -> String {
        diagnostics.text()
    }

    /// Shows the log file in the Finder (the `help.revealLog` command). The folder is made first,
    /// with an empty log in it, so there is always something to show.
    func revealDiagnosticsLog() throws {
        try require(.diagnostics)
        guard let url = diagnostics.currentFileURL else { throw LifeboatError.commandUnavailable("Show the diagnostics log") }
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        diagnostics.flush()
        environment.revealFile(url)
    }

    /// Removes every log file.
    func clearDiagnosticsLog() {
        diagnostics.clear()
    }

    /// Follows the Diagnostics feature switch and the list of commands, and notes browsers that
    /// were connected, disconnected or ran into a problem since the last look.
    internal func refreshDiagnostics(connections: [BrowserConnection]) {
        diagnostics.setEnabled(document.settings.isEnabled(.diagnostics))
        diagnostics.setKnownCommands(commands.commands.map(\.id))
        let connected = Set(connections.filter(\.isConnected).map(\.id))
        if let before = lastLoggedConnected {
            for browser in connected.subtracting(before).sorted(by: { $0.rawValue < $1.rawValue }) {
                diagnostics.record(.browserConnected, DiagnosticField(.browser, .browser(browser)))
            }
            for browser in before.subtracting(connected).sorted(by: { $0.rawValue < $1.rawValue }) {
                diagnostics.record(.browserDisconnected, DiagnosticField(.browser, .browser(browser)))
            }
        }
        lastLoggedConnected = connected
        var problems: [BrowserID: String] = [:]
        for connection in connections where connection.isConnected {
            guard connection.problem != nil else { continue }
            let status = connection.status
            problems[connection.id] = String(describing: status)
            if lastLoggedProblems[connection.id] != problems[connection.id] {
                diagnostics.record(.browserProblem, DiagnosticField(.browser, .browser(connection.id)),
                                   DiagnosticField(.kind, .code(Self.code(for: status))))
            }
        }
        lastLoggedProblems = problems
    }

    internal static func code(for status: ConnectionStatus) -> DiagnosticCode {
        switch status {
        case .notInstalled: return "notInstalled"
        case .notConnected: return "notConnected"
        case .accessDenied: return "accessDenied"
        case .needsAccess: return "needsAccess"
        case .waitingForBrowser: return "waitingForBrowser"
        case .connected: return "connected"
        case .connectedNotRunning: return "connectedNotRunning"
        }
    }

    /// Notes an error the user was shown: its kind only, never its words.
    internal func logError(_ error: any Error) {
        diagnostics.record(.errorShown, DiagnosticField(.kind, .code(DiagnosticCode(kindOf: error))))
    }
}
