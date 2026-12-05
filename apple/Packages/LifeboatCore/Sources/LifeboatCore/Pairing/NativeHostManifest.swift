import BrowserDriverKit
import Foundation

/// The native-messaging host manifest that tells a Chromium-family browser where `lifeboat-host`
/// is and which extension may start it (shared/schema/pairing-protocol.md, "Transport").
public enum NativeHostManifest {
    public static let fileName = "\(PairingProtocol.hostName).json"

    /// Each browser's folder under `~/Library/Application Support`.
    public static let browserDirectories: [(browser: BrowserID, directory: String)] = [
        (.chrome, "Google/Chrome"), (.chromeBeta, "Google/Chrome Beta"), (.chromeDev, "Google/Chrome Dev"),
        (.chromeCanary, "Google/Chrome Canary"), (.chromium, "Chromium"), (.brave, "BraveSoftware/Brave-Browser"),
        (.edge, "Microsoft Edge"), (.vivaldi, "Vivaldi"),
    ]

    /// The manifest's contents.
    public static func contents(hostPath: String, extensionIDs: [String] = PairingProtocol.extensionIDs) -> Data {
        let manifest: JSONObject = [
            "name": .string(PairingProtocol.hostName),
            "description": "Lifeboat pairing host",
            "path": .string(hostPath),
            "type": "stdio",
            "allowed_origins": .array(extensionIDs.map { .string("chrome-extension://\($0)/") }),
        ]
        return JSONValue.object(manifest).serialized(pretty: true)
    }

    /// Where a browser reads the manifest from. Nil for a browser that has no native messaging
    /// host folder (Safari reaches the app through its own handler).
    public static func url(for browser: BrowserID, home: URL = URL(fileURLWithPath: NSHomeDirectory())) -> URL? {
        guard let entry = browserDirectories.first(where: { $0.browser == browser }) else { return nil }
        return home.appendingPathComponent("Library/Application Support").appendingPathComponent(entry.directory)
            .appendingPathComponent("NativeMessagingHosts").appendingPathComponent(fileName)
    }

    /// Writes the manifest for every browser that has been used on this Mac (its folder exists),
    /// or for the ones named. Returns the files written. A browser whose folder cannot be written
    /// is skipped; nothing else about another app's data is read or changed.
    /// - Parameter hostPath: the absolute path of the `lifeboat-host` executable inside the app bundle.
    @discardableResult
    public static func install(hostPath: String, for browsers: [BrowserID]? = nil,
                               home: URL = URL(fileURLWithPath: NSHomeDirectory()),
                               extensionIDs: [String] = PairingProtocol.extensionIDs) -> [URL] {
        let data = contents(hostPath: hostPath, extensionIDs: extensionIDs)
        var written: [URL] = []
        let manager = FileManager.default
        for entry in browserDirectories where browsers?.contains(entry.browser) ?? true {
            guard let target = url(for: entry.browser, home: home) else { continue }
            let browserFolder = target.deletingLastPathComponent().deletingLastPathComponent()
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: browserFolder.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            do {
                try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if (try? Data(contentsOf: target)) != data { try data.write(to: target, options: .atomic) }
                written.append(target)
            } catch {
                continue
            }
        }
        return written
    }

    /// Removes the manifests this app wrote, for uninstalling. Returns the files removed.
    @discardableResult
    public static func uninstall(home: URL = URL(fileURLWithPath: NSHomeDirectory())) -> [URL] {
        var removed: [URL] = []
        for entry in browserDirectories {
            guard let target = url(for: entry.browser, home: home), FileManager.default.fileExists(atPath: target.path) else { continue }
            if (try? FileManager.default.removeItem(at: target)) != nil { removed.append(target) }
        }
        return removed
    }
}
