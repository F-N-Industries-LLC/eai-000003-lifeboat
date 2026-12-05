import Foundation
import LifeboatCore

// The update check: the one network call Lifeboat makes of its own (constitution principle 6).
//
// - The feed is the address in Info.plist under `LifeboatUpdateFeedURL`: a GitHub "latest
//   release" API address, or any address that answers with the same JSON. A build whose key is
//   empty or still holds the placeholder makes no request at all.
// - On by default and switched off in settings (`settings.checkForUpdates`). Checked once a day,
//   the first time a minute after launch.
// - The request is a plain GET with no cookies, no cache, no credentials, no identifier and no
//   version in it: the server learns only that some copy of Lifeboat asked.
// - Every failure is silent. Settings shows when the last check succeeded; nothing else changes.
// - Lifeboat never downloads or installs anything itself. A newer release is shown in settings
//   with a button that opens the release page in the user's browser.

/// A release the feed announced.
public struct UpdateRelease: Equatable, Sendable {
    public var version: String
    public var title: String
    public var pageURL: URL
}

/// What fetching the feed needs. Behind a protocol so the tests never reach the network.
public protocol UpdateTransport: Sendable {
    /// Returns the body and the HTTP status.
    func get(_ request: URLRequest) async throws -> (Data, Int)
}

/// URLSession with nothing remembered: no cookies, no cache, no credential store.
public struct URLSessionUpdateTransport: UpdateTransport {
    public init() {}

    public func get(_ request: URLRequest) async throws -> (Data, Int) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

@MainActor
@Observable
public final class UpdateChecker {
    public struct Configuration: Equatable, Sendable {
        /// Nil when this build has no feed: nothing is ever requested.
        public var feedURL: URL?
        public var currentVersion: String
        /// How long after a successful check the next one is due.
        public var interval: TimeInterval = 24 * 60 * 60
        /// How long after launch the first check waits.
        public var firstDelay: TimeInterval = 60

        public static let infoKey = "LifeboatUpdateFeedURL"
        /// The value project.yml ships with until a release sets the real feed.
        public static let placeholder = "https://api.github.com/repos/OWNER/REPOSITORY/releases/latest"

        public init(feedURL: URL?, currentVersion: String) {
            self.feedURL = feedURL
            self.currentVersion = currentVersion
        }

        /// Reads the feed address and the version from a bundle's Info.plist.
        public init(bundle: Bundle) {
            let text = (bundle.object(forInfoDictionaryKey: Self.infoKey) as? String ?? "").trimmingCharacters(in: .whitespaces)
            self.init(feedURL: Self.feed(from: text),
                      currentVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0")
        }

        /// Nil for an empty value, the placeholder, or anything that is not an https address.
        public static func feed(from text: String) -> URL? {
            guard !text.isEmpty, text != placeholder, !text.contains("/OWNER/"), let url = URL(string: text),
                  url.scheme?.lowercased() == "https", url.host != nil else { return nil }
            return url
        }
    }

    public enum State: Equatable, Sendable {
        /// Nothing checked yet in this run.
        case idle
        case checking
        case upToDate
        case available(UpdateRelease)
        /// This build has no feed.
        case notSetUp
    }

    public private(set) var state: State
    /// When a check last succeeded, from any run.
    public private(set) var lastSuccess: Date?
    public let configuration: Configuration

    @ObservationIgnored private let store: DocumentStore
    @ObservationIgnored private let transport: any UpdateTransport
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var loop: ObservationLoop?
    /// How many checks failed in this run. Never shown; for the tests.
    @ObservationIgnored public private(set) var failures = 0
    static let lastCheckKey = "updateLastCheck"

    public init(configuration: Configuration, store: DocumentStore, transport: any UpdateTransport,
                clock: @escaping @Sendable () -> Date = { Date() }) {
        self.configuration = configuration
        self.store = store
        self.transport = transport
        self.clock = clock
        state = configuration.feedURL == nil ? .notSetUp : .idle
        if case .string(let text)? = store.device.preferences[Self.lastCheckKey] {
            lastSuccess = ISO8601DateFormatter().date(from: text)
        }
    }

    /// Checks when due, as long as the setting allows. Follows the setting: switching it off
    /// stops the timer at once.
    public func start(model: LifeboatModel) {
        loop = ObservationLoop { [weak self, weak model] in
            guard let self, let model else { return }
            if model.settings.checkForUpdates { self.schedule() } else { self.cancel() }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        cancel()
    }

    private func schedule() {
        guard timer == nil, configuration.feedURL != nil else { return }
        timer = Task { [weak self] in
            guard let first = self?.configuration.firstDelay else { return }
            try? await Task.sleep(nanoseconds: UInt64(first * 1_000_000_000))
            while !Task.isCancelled {
                guard let self else { return }
                if self.isDue { await self.checkNow() }
                // Look again in an hour; a Mac that slept through the day checks soon after waking.
                try? await Task.sleep(nanoseconds: 3_600 * 1_000_000_000)
            }
        }
    }

    private func cancel() {
        timer?.cancel()
        timer = nil
    }

    public var isDue: Bool {
        guard configuration.feedURL != nil else { return false }
        guard let lastSuccess else { return true }
        return clock().timeIntervalSince(lastSuccess) >= configuration.interval
    }

    /// The request, exactly as it is sent.
    public func request() -> URLRequest? {
        guard let feed = configuration.feedURL else { return nil }
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 20)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/vnd.github+json, application/json", forHTTPHeaderField: "Accept")
        // GitHub refuses requests without one; it names the program and nothing else.
        request.setValue("Lifeboat", forHTTPHeaderField: "User-Agent")
        return request
    }

    /// Checks now. Failures change nothing the user sees.
    public func checkNow() async {
        guard let request = request() else {
            state = .notSetUp
            return
        }
        let previous = state
        state = .checking
        do {
            let (data, status) = try await transport.get(request)
            guard (200..<300).contains(status), let release = Self.release(from: data) else {
                throw URLError(.badServerResponse)
            }
            let now = clock()
            lastSuccess = now
            store.updateDevice { $0.preferences[Self.lastCheckKey] = .string(ISO8601DateFormatter().string(from: now)) }
            state = Self.isNewer(release.version, than: configuration.currentVersion) ? .available(release) : .upToDate
        } catch {
            failures += 1
            state = previous == .checking ? .idle : previous
        }
    }

    // MARK: Reading the feed

    /// The newest published release in a GitHub answer: one release object ("latest"), or a list
    /// of them, in which drafts and pre-releases are passed over.
    public static func release(from data: Data) -> UpdateRelease? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let candidates: [[String: Any]]
        if let one = json as? [String: Any] { candidates = [one] } else { candidates = json as? [[String: Any]] ?? [] }
        let releases = candidates.compactMap { object -> UpdateRelease? in
            guard (object["draft"] as? Bool) != true, (object["prerelease"] as? Bool) != true,
                  let tag = object["tag_name"] as? String, let version = version(fromTag: tag),
                  let page = (object["html_url"] as? String).flatMap(URL.init(string:)),
                  page.scheme?.lowercased() == "https" else { return nil }
            let name = (object["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Lifeboat \(version)"
            return UpdateRelease(version: version, title: name, pageURL: page)
        }
        // `max(by:)` wants "a comes before b": b is the newer one.
        return releases.max { isNewer($1.version, than: $0.version) }
    }

    /// "v1.2.0" and "1.2" are versions; anything without a number first is not.
    static func version(fromTag tag: String) -> String? {
        var text = tag.trimmingCharacters(in: .whitespaces)
        if text.lowercased().hasPrefix("v") { text.removeFirst() }
        let parts = text.split(separator: ".")
        guard !parts.isEmpty, parts.allSatisfy({ Int($0.prefix { $0.isNumber }) != nil }) else { return nil }
        return text
    }

    /// Compares dotted numbers: 1.10 is newer than 1.9, and 1.2 equals 1.2.0.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        func numbers(_ text: String) -> [Int] {
            var trimmed = text
            if trimmed.lowercased().hasPrefix("v") { trimmed.removeFirst() }
            return trimmed.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let a = numbers(candidate)
        let b = numbers(current)
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return false
    }
}
