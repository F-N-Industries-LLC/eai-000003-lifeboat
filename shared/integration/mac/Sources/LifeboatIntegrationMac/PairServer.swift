import BrowserDriverKit
import Foundation
import LifeboatCore

/// The Mac model with its real pairing socket and its real SQLite archive, in a temporary folder, for
/// the live pairing run (shared/integration/pairing/pairing.mjs). Every browser but the one that
/// pairs is a FakeBrowserDriver, so nothing reaches the owner's browsers.
///
/// The socket is `<folder>/pairing.sock`; the browser starts the real lifeboat-host with
/// LIFEBOAT_PAIRING_SOCKET set to it. The data folder is `<folder>/data`.
///
/// Control: one JSON object per line on standard input, `{"id":"…","cmd":"…",…}`; one reply per line
/// on standard output, `{"replyTo":"…","ok":true,"data":…}` or `{"replyTo":"…","ok":false,"error":"…"}`.
@MainActor
final class PairServer {
    let folder: URL
    let socketPath: String
    let device: Device
    var model: LifeboatModel { device.model }

    init(folder: String) throws {
        self.folder = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
        socketPath = self.folder.appendingPathComponent("pairing.sock").path
        let data = self.folder.appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        // Chrome for Testing calls itself Chromium in the extension's greeting.
        let chromium = FakeBrowserDriver(descriptor: BrowserDescriptor(
            id: .chromium, displayName: "Chromium", family: .chromium, bundleIdentifier: "org.chromium.Chromium",
            capabilities: BrowserCapabilities(profiles: true, chromelessMiniWindow: true)))
        device = try Device(directory: data, pairingSocket: .path(socketPath), extra: [chromium])
    }

    func run() async throws {
        await model.start()
        try await model.connectBrowser(.safari)
        try model.finishSetup()
        // The Space the extension's first-run Space merges with (same name, matched case-insensitively).
        if !model.spaces.contains(where: { $0.name.lowercased() == "personal" }) {
            _ = try model.createSpace(name: "Personal", homeBrowser: .chromium)
        }
        if let personal = model.spaces.first(where: { $0.name.lowercased() == "personal" }) {
            try await model.activateSpace(personal.id)
        }
        emit(["event": "ready", "socket": socketPath, "listening": model.pairing.isListening])

        let lines = AsyncStream<String> { continuation in
            Thread.detachNewThread {
                while let line = readLine(strippingNewline: true) { continuation.yield(line) }
                continuation.finish()
            }
        }
        for await line in lines {
            guard let data = line.data(using: .utf8),
                  let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let id = request["id"] as? String ?? ""
            let command = request["cmd"] as? String ?? ""
            if command == "quit" {
                await model.shutDown()
                reply(id, ["quit": true])
                return
            }
            Task { @MainActor in
                do {
                    reply(id, try await self.handle(command, request))
                } catch {
                    fail(id, LifeboatModel.describe(error))
                }
            }
        }
        await model.shutDown()
    }

    // MARK: Commands

    func handle(_ command: String, _ request: [String: Any]) async throws -> Any {
        switch command {
        case "status":
            return status()
        case "confirm":
            let deadline = Date().addingTimeInterval((request["timeoutMs"] as? Double ?? 10_000) / 1000)
            while model.pairing.requests.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
            guard let first = model.pairing.requests.first else { throw AdapterError.failed("no pairing request arrived") }
            try model.confirmPairing(first.id)
            return ["browser": first.browser.rawValue, "question": first.question, "profileHint": first.profileHint ?? NSNull()] as [String: Any]
        case "waitPaired":
            let deadline = Date().addingTimeInterval((request["timeoutMs"] as? Double ?? 10_000) / 1000)
            while Date() < deadline {
                if model.pairing.extensions.contains(where: { $0.isLive }) { return status() }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw AdapterError.failed("not paired in time")
        case "waitTab":
            // Polls the model (not the socket) every millisecond: the time is when the app's own
            // model, and so its sidebar, holds the tab.
            let url = request["url"] as? String ?? ""
            let deadline = Date().addingTimeInterval((request["timeoutMs"] as? Double ?? 5_000) / 1000)
            while Date() < deadline {
                if let tab = model.session.allTabs.first(where: { $0.url == url }) {
                    let seenAt = Date().timeIntervalSince1970 * 1000
                    let inSidebar = model.sidebar.open.contains { $0.url == url }
                    return ["seenAt": seenAt, "inSidebar": inSidebar, "tab": describe(tab)] as [String: Any]
                }
                try await Task.sleep(for: .milliseconds(1))
            }
            throw AdapterError.failed("the tab \(url) did not reach the model in time")
        case "tabs":
            return model.session.allTabs.map(describe)
        case "pin":
            let url = request["url"] as? String ?? ""
            let space = model.activeSpaceID ?? model.spaces.first?.id
            let item = try model.addPinnedItem(url: url, title: request["title"] as? String, inSpace: space)
            return ["itemId": item.id, "spaceId": item.spaceId ?? NSNull()] as [String: Any]
        case "focus":
            let tab = try findTab(request["url"] as? String)
            try await model.activateTab(tab.ref)
            return describe(tab)
        case "close":
            let tab = try findTab(request["url"] as? String)
            try await model.closeTab(tab.ref)
            let entries = try await model.searchArchive(ArchiveQuery(text: ""))
            return ["closed": describe(tab), "archive": entries.filter { $0.url == tab.url }.map(describe)] as [String: Any]
        case "archive":
            return try await model.searchArchive(ArchiveQuery(text: request["text"] as? String ?? "")).map(describe)
        case "document":
            return try JSONSerialization.jsonObject(with: model.store.document.serialized())
        default:
            throw AdapterError.badInput("unknown command \(command)")
        }
    }

    func findTab(_ url: String?) throws -> LiveTab {
        guard let url, let tab = model.session.allTabs.first(where: { $0.url == url }) else {
            throw AdapterError.failed("no tab at \(url ?? "nil")")
        }
        return tab
    }

    func status() -> [String: Any] {
        [
            "listening": model.pairing.isListening,
            "socketPath": model.pairing.socketPath ?? NSNull(),
            "requests": model.pairing.requests.map { ["browser": $0.browser.rawValue, "extensionVersion": $0.extensionVersion] },
            "extensions": model.pairing.extensions.map { ["browser": $0.browser.rawValue, "isLive": $0.isLive, "extensionVersion": $0.extensionVersion] as [String: Any] },
            "isPaired": model.isPaired(.chromium) || model.isPaired(.chrome),
            "spaces": model.spaces.map { ["id": $0.id, "name": $0.name] },
            "activeSpaceId": model.activeSpaceID ?? NSNull(),
            "lastError": ((model.pairing.lastError ?? model.lastError).map { $0 as Any } ?? NSNull()),
        ]
    }

    func describe(_ tab: LiveTab) -> [String: Any] {
        ["browser": tab.browser.rawValue, "window": tab.ref.windowID, "id": tab.ref.id, "title": tab.title, "url": tab.url,
         "spaceId": tab.spaceId ?? NSNull(), "isActive": tab.isActive]
    }

    func describe(_ entry: ArchiveEntry) -> [String: Any] {
        ["id": entry.id, "title": entry.title, "url": entry.url, "reason": entry.reason.rawValue,
         "browser": entry.browser?.rawValue ?? NSNull(), "spaceId": entry.spaceId ?? NSNull()]
    }

    // MARK: Output

    func emit(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return }
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }

    func reply(_ id: String, _ data: Any) { emit(["replyTo": id, "ok": true, "data": data]) }
    func fail(_ id: String, _ error: String) { emit(["replyTo": id, "ok": false, "error": error]) }
}
