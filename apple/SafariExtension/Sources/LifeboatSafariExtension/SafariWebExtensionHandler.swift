import Foundation
import LifeboatHostKit
import SafariServices

/// Where Safari delivers what the Lifeboat extension sends with `browser.runtime.sendNativeMessage`
/// (shared/schema/pairing-protocol.md, "Transport", Safari). Safari has no stdio host: each message
/// arrives here, inside the app bundle, on its own. The handler forwards it over the app's pairing
/// socket with the same framing and the same messages as `lifeboat-host`, and returns what the
/// app has queued for the extension as the reply, `{"messages":[ ... ]}`. `{"type":"poll"}` is the
/// extension asking for what is queued; it is answered and never forwarded.
///
/// All of the relaying is `SafariBridge` in LifeboatHostKit, which the native host's tests cover.
/// What is decided here is only what this process alone can know: where the app's socket really
/// is, and which Safari profile is talking.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let request = context.inputItems.first as? NSExtensionItem
        let message = request?.userInfo?[SFExtensionMessageKey]
        let profile = request?.userInfo?[SFExtensionProfileKey] as? UUID
        let body = SafariRelay.encode(message)
        let completion = Completion(context: context)
        // An exchange can wait up to half a second for the app; Safari's calling thread is not kept.
        SafariRelay.queue.async {
            completion.finish(with: SafariRelay.shared.reply(to: body, profile: profile))
        }
    }
}

/// Hands the reply back to Safari. The context is used once, from the relay's queue only.
private struct Completion: @unchecked Sendable {
    let context: NSExtensionContext

    func finish(with reply: Data) {
        let item = NSExtensionItem()
        item.userInfo = [SFExtensionMessageKey: SafariRelay.decode(reply)]
        context.completeRequest(returningItems: [item], completionHandler: nil)
    }
}

/// One bridge to the app per Safari profile. Each profile runs its own copy of the extension,
/// with its own storage and its own pairing, so each gets its own connection to the app.
final class SafariRelay: @unchecked Sendable {
    static let shared = SafariRelay()
    static let queue = DispatchQueue(label: "app.lifeboat.safari-extension", qos: .userInitiated, attributes: .concurrent)

    private let lock = NSLock()
    private var bridges: [String: SafariBridge] = [:]
    private let socketPath: String

    init(socketPath: String = SafariRelay.appSocketPath) {
        self.socketPath = socketPath
    }

    /// `~/Library/Application Support/Lifeboat/pairing.sock` in the user's real home folder.
    /// This process is sandboxed, so `NSHomeDirectory()` and FileManager both answer with its
    /// container; the app's socket is not there. The one exception in the entitlements file lets
    /// this process connect to exactly this socket and nothing else outside its container.
    static var appSocketPath: String {
        var home = NSHomeDirectory()
        if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
            home = String(cString: directory)
        }
        return home + "/Library/Application Support/Lifeboat/pairing.sock"
    }

    /// One message from the extension as UTF-8 JSON; the reply as UTF-8 JSON.
    func reply(to message: Data, profile: UUID?) -> Data {
        bridge(for: profile).exchange(message)
    }

    private func bridge(for profile: UUID?) -> SafariBridge {
        let key = profile?.uuidString ?? ""
        lock.lock()
        defer { lock.unlock() }
        if let existing = bridges[key] { return existing }
        // The origin is only a note for the app: which profile's copy of the extension this is.
        let origin = key.isEmpty ? "safari-web-extension://app.lifeboat.Lifeboat.Extension/" : "safari-web-extension://app.lifeboat.Lifeboat.Extension/?profile=\(key)"
        let made = SafariBridge(configuration: .init(socketPath: socketPath, browser: "safari", origin: origin))
        bridges[key] = made
        return made
    }

    /// What Safari handed over, as JSON. Anything that is not a JSON object becomes an empty
    /// message, which the bridge answers with what is queued and forwards nowhere.
    static func encode(_ message: Any?) -> Data {
        guard let object = message as? [String: Any], JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object) else { return Data("{}".utf8) }
        return data
    }

    /// The reply as the dictionary Safari gives back to the extension's promise.
    static func decode(_ reply: Data) -> [String: Any] {
        ((try? JSONSerialization.jsonObject(with: reply)) as? [String: Any]) ?? ["messages": [Any]()]
    }
}
