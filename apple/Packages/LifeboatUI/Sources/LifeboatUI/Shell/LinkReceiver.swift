import AppKit
import LifeboatCore

/// Receives the links macOS hands to Lifeboat as the default browser, and `lifeboat://` links
/// (build document X4). Each arrives as a "get URL" Apple Event; the event also says which app
/// sent it, and that is what lets a routing rule say "links from Slack go to Work". The address
/// and the sender go to `model.urlArrived`, which carries out a `lifeboat://` link (refusing any
/// that could destroy something) and routes everything else.
///
/// Receiving an Apple Event needs no permission. Lifeboat sends none here.
@MainActor
public final class LinkReceiver: NSObject {
    /// One link, as it arrived.
    public struct Arrival: Equatable, Sendable {
        public var address: String
        public var source: SourceApp?
    }

    /// Names the app behind a process: its bundle identifier and the name the user sees.
    public typealias SourceLookup = @MainActor (pid_t) -> SourceApp?

    /// Links handled so far, newest last, for the tests and the diagnostics.
    public private(set) var handledCount = 0
    /// Called after each link with what became of it.
    public var onOutcome: (@MainActor (Arrival, LinkOutcome?) -> Void)?

    private var model: LifeboatModel?
    private var waiting: [Arrival] = []
    private let lookup: SourceLookup
    private let ownProcess: pid_t
    private var isInstalled = false

    public init(lookup: @escaping SourceLookup = LinkReceiver.runningApplication,
                ownProcess: pid_t = ProcessInfo.processInfo.processIdentifier) {
        self.lookup = lookup
        self.ownProcess = ownProcess
    }

    /// Looks the sender up among the running apps.
    public static let runningApplication: SourceLookup = { pid in
        guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        guard app.bundleIdentifier != nil || app.localizedName != nil else { return nil }
        return SourceApp(identifier: app.bundleIdentifier, displayName: app.localizedName)
    }

    /// Starts receiving. Call before the app finishes launching: the link that started the app
    /// arrives during launch. Links wait until `attach(_:)` gives them a model.
    public func install() {
        guard !isInstalled else { return }
        isInstalled = true
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleGetURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    public func uninstall() {
        guard isInstalled else { return }
        isInstalled = false
        NSAppleEventManager.shared().removeEventHandler(forEventClass: AEEventClass(kInternetEventClass),
                                                        andEventID: AEEventID(kAEGetURL))
    }

    /// Gives the receiver its model and delivers the links that arrived before it existed.
    public func attach(_ model: LifeboatModel) {
        self.model = model
        let queued = waiting
        waiting.removeAll()
        for arrival in queued { deliver(arrival) }
    }

    @objc func handleGetURL(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let arrival = arrival(from: event) else { return }
        receive(arrival)
    }

    /// Reads the address and the sender out of a "get URL" event.
    public func arrival(from event: NSAppleEventDescriptor) -> Arrival? {
        guard let address = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Arrival(address: address, source: source(of: event))
    }

    /// The app that sent the event. Nil when the event does not say, when the sender has gone,
    /// and when Lifeboat sent it to itself.
    public func source(of event: NSAppleEventDescriptor) -> SourceApp? {
        source(ofProcess: event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value)
    }

    /// The app running as `process`, as a link's source. macOS fills in the sender's process on
    /// events it delivers; an event that names none, or names Lifeboat, has no source.
    public func source(ofProcess process: pid_t?) -> SourceApp? {
        guard let process, process > 0, process != ownProcess else { return nil }
        return lookup(process)
    }

    /// A link, from an event or from `application(_:open:)`.
    public func receive(_ arrival: Arrival) {
        guard model != nil else {
            waiting.append(arrival)
            return
        }
        deliver(arrival)
    }

    public func receive(_ url: URL, from source: SourceApp? = nil) {
        receive(Arrival(address: url.absoluteString, source: source))
    }

    private func deliver(_ arrival: Arrival) {
        guard let model else { return }
        handledCount += 1
        Task { [weak self] in
            var outcome: LinkOutcome?
            await model.run { outcome = try await model.urlArrived(arrival.address, from: arrival.source) }
            self?.onOutcome?(arrival, outcome)
        }
    }
}
