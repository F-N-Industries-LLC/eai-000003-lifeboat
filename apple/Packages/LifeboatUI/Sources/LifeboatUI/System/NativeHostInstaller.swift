import BrowserDriverKit
import BrowserDrivers
import Foundation
import LifeboatCore

/// Puts the native messaging host manifest where each Chromium-family browser looks for it
/// (shared/schema/pairing-protocol.md, "Transport"), pointing at the `lifeboat-host` inside this
/// copy of Lifeboat.app and allowing exactly the extension ids of shared/schema/extension-id.json.
///
/// The manifests are written when Lifeboat starts with pairing switched on, for every browser
/// that has been used on this Mac, and again whenever settings asks. Removing them from settings
/// is remembered, so they are not written again until the user installs them again.
@MainActor
@Observable
public final class NativeHostInstaller {
    /// Where one browser stands.
    public struct Row: Identifiable, Equatable, Sendable {
        public enum Status: Equatable, Sendable {
            /// The manifest is there and points at this copy of the host.
            case installed
            /// The manifest is there but points somewhere else (another copy of Lifeboat).
            case pointsElsewhere(String)
            /// The browser has been used on this Mac, and there is no manifest.
            case notInstalled
            /// The browser's folder does not exist: it has never run on this Mac.
            case browserNotUsed
            /// The browser cannot pair with this kind of host (Safari pairs through its own
            /// extension handler; Opera has no native messaging location in the protocol).
            case notApplicable(String)
        }

        public var browser: BrowserID
        public var name: String
        public var status: Status
        public var manifestURL: URL?
        public var id: BrowserID { browser }

        public var statusText: String {
            switch status {
            case .installed: return "Ready to pair"
            case .pointsElsewhere: return "Set up for another copy of Lifeboat"
            case .notInstalled: return "Not set up"
            case .browserNotUsed: return "Not used on this Mac yet"
            case .notApplicable(let reason): return reason
            }
        }
    }

    /// The host executable the manifests point at.
    public let hostPath: String
    public private(set) var rows: [Row] = []
    /// The last thing that went wrong, in words.
    public private(set) var lastProblem: String?

    @ObservationIgnored private let store: DocumentStore
    @ObservationIgnored private let home: URL
    @ObservationIgnored private let extensionIDs: [String]
    static let removedKey = "nativeHostRemoved"

    public init(hostPath: String, store: DocumentStore, home: URL = URL(fileURLWithPath: NSHomeDirectory()),
                extensionIDs: [String] = PairingProtocol.extensionIDs) {
        self.hostPath = hostPath
        self.store = store
        self.home = home
        self.extensionIDs = extensionIDs
        reload()
    }

    /// `lifeboat-host` beside the app's own executable, where project.yml embeds it.
    public nonisolated static func bundledHostPath(in bundle: Bundle) -> String {
        let executable = bundle.executableURL ?? bundle.bundleURL.appendingPathComponent("Contents/MacOS/Lifeboat")
        return executable.deletingLastPathComponent().appendingPathComponent("lifeboat-host").path
    }

    /// True once the user removed the manifests in settings.
    public var wasRemovedByUser: Bool {
        store.device.preferences[Self.removedKey]?.boolValue ?? false
    }

    /// At launch: writes the manifests unless the user removed them or the host is missing.
    public func installIfWanted(pairingEnabled: Bool) {
        guard pairingEnabled, !wasRemovedByUser else {
            reload()
            return
        }
        write()
    }

    /// The user asked for the manifests.
    public func install() {
        store.updateDevice { $0.preferences[Self.removedKey] = nil }
        write()
    }

    /// The user asked to take the manifests away. Pairing then stops working in those browsers
    /// until they are installed again; nothing else changes.
    public func remove() {
        store.updateDevice { $0.preferences[Self.removedKey] = .bool(true) }
        let removed = NativeHostManifest.uninstall(home: home)
        lastProblem = nil
        for url in removed where FileManager.default.fileExists(atPath: url.path) {
            lastProblem = "Lifeboat could not remove \(url.path)."
        }
        reload()
    }

    private func write() {
        guard FileManager.default.isExecutableFile(atPath: hostPath) else {
            lastProblem = "The pairing helper is missing from this copy of Lifeboat, so browsers cannot start it. Reinstall Lifeboat."
            reload()
            return
        }
        lastProblem = nil
        NativeHostManifest.install(hostPath: hostPath, home: home, extensionIDs: extensionIDs)
        reload()
        if rows.contains(where: { $0.status == .notInstalled }) {
            lastProblem = "Lifeboat could not write the pairing file for every browser. Check that their folders in Application Support can be written."
        }
    }

    /// Reads again what is on disk.
    public func reload() {
        var result: [Row] = []
        let manager = FileManager.default
        for entry in NativeHostManifest.browserDirectories {
            let name = BrowserCatalogNames.name(of: entry.browser)
            guard let url = NativeHostManifest.url(for: entry.browser, home: home) else { continue }
            let browserFolder = url.deletingLastPathComponent().deletingLastPathComponent()
            var status: Row.Status
            if let data = try? Data(contentsOf: url) {
                let path = (try? JSONSerialization.jsonObject(with: data)) .flatMap { ($0 as? [String: Any])?["path"] as? String }
                status = path == hostPath && data == NativeHostManifest.contents(hostPath: hostPath, extensionIDs: extensionIDs)
                    ? .installed : .pointsElsewhere(path ?? "")
            } else if manager.fileExists(atPath: browserFolder.path) {
                status = .notInstalled
            } else {
                status = .browserNotUsed
            }
            result.append(Row(browser: entry.browser, name: name, status: status, manifestURL: url))
        }
        result.append(Row(browser: .opera, name: BrowserCatalogNames.name(of: .opera),
                          status: .notApplicable("Opera cannot pair: it has no place for the pairing file."), manifestURL: nil))
        result.append(Row(browser: .safari, name: BrowserCatalogNames.name(of: .safari),
                          status: .notApplicable("Pairs through the Safari extension inside Lifeboat"), manifestURL: nil))
        if rows != result { rows = result }
    }
}

/// The names the browsers show, for places that have only an id.
enum BrowserCatalogNames {
    static func name(of browser: BrowserID) -> String {
        BrowserCatalogEntry.entry(for: browser)?.displayName ?? browser.rawValue
    }

    static func entry(of browser: BrowserID) -> BrowserCatalogEntry? {
        BrowserCatalogEntry.entry(for: browser)
    }
}
