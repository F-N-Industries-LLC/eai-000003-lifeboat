import AppKit
import BrowserDriverKit
import Carbon.HIToolbox
import Foundation
import LifeboatCore
import Testing
@testable import LifeboatUI

/// The Cmd+T takeover's safety: it exists only while wanted, acts only for connected browsers, and
/// lets the key through whenever Lifeboat cannot answer in time.
@MainActor
@Suite("Cmd+T takeover", .serialized)
struct NewTabTakeoverTests {
    @Test("only Cmd+T with no other modifier is looked at")
    func onlyCommandT() {
        #expect(TappedKey.commandT(to: 1).isCommandT)
        #expect(!TappedKey(keyCode: kVK_ANSI_T, characters: "t", modifiers: [.command, .shift], targetProcess: 1).isCommandT)
        #expect(!TappedKey(keyCode: kVK_ANSI_T, characters: "t", modifiers: [], targetProcess: 1).isCommandT)
        #expect(!TappedKey(keyCode: kVK_ANSI_N, characters: "n", modifiers: .command, targetProcess: 1).isCommandT)
        // A layout that types "t" on another key: the character decides.
        #expect(TappedKey(keyCode: kVK_ANSI_K, characters: "t", modifiers: .command, targetProcess: 1).isCommandT)
        #expect(!TappedKey(keyCode: kVK_ANSI_T, characters: "y", modifiers: .command, targetProcess: 1).isCommandT)
        #expect(TappedKey(keyCode: kVK_ANSI_T, characters: "", modifiers: .command, targetProcess: 1).isCommandT)
    }

    @Test("when Lifeboat's main thread does not answer in time, Cmd+T goes to the browser")
    func hungAppPassesTheKey() async throws {
        try await withStage(.bare) { stage in
            let taps = try #require(stage.controller.system.keyTaps as? FakeKeyTaps)
            let trust = try #require(stage.controller.system.accessibility as? FakeAccessibilityTrust)
            trust.isTrusted = true
            stage.controller.noteFrontmost(bundleIdentifier: stage.world.chrome.descriptor.bundleIdentifier, isLifeboat: false)
            try stage.model.setCommandBarReplacesNewTab(true)
            #expect(await eventually { stage.controller.newTab.state == .active })
            let tap = try #require(taps.live)

            // The key arrives on the tap's thread while the main thread is busy for longer than
            // the answer window.
            let verdict = Locked<KeyTapVerdict?>(nil)
            Thread.detachNewThread { verdict.set(tap.decide(.commandT(to: 0))) }
            blockMainThread(for: NewTabGate.answerWindow + 0.35)
            #expect(await eventually { verdict.value != nil })
            #expect(verdict.value == .pass, "the browser gets the key")
            // When the main thread comes back it does nothing: the key has already gone to Chrome.
            await stage.settle()
            #expect(!stage.model.commandBar.isOpen)

            // An answer in time takes the key. (Under the load of the whole suite the main
            // thread can itself be late now and then; the key then rightly goes to the browser.)
            var verdicts: [KeyTapVerdict] = []
            for _ in 0..<5 where verdicts.last != .consume {
                await stage.settle()
                verdicts.append(await taps.press(.commandT(to: 0)))
            }
            #expect(verdicts.last == .consume, "\(verdicts)")
            #expect(await eventually { stage.model.commandBar.isOpen })
        }
    }

    @Test("without Accessibility the tap is never made, and a refused tap is reported")
    func refusedTap() async throws {
        try await withStage(.bare) { stage in
            let taps = try #require(stage.controller.system.keyTaps as? FakeKeyTaps)
            let trust = try #require(stage.controller.system.accessibility as? FakeAccessibilityTrust)
            trust.trustAfterRequest = false
            try stage.model.setCommandBarReplacesNewTab(true)
            #expect(await eventually { stage.controller.newTab.state == .needsAccess })
            stage.controller.newTab.requestAccess()
            #expect(stage.controller.newTab.state == .waitingForAccess)
            #expect(taps.taps.isEmpty)

            // Access given later, but the system refuses the tap: Cmd+T stays the browser's.
            taps.refuses = true
            trust.isTrusted = true
            stage.controller.newTab.recheckAccess()
            #expect(stage.controller.newTab.state == .failed(NewTabTakeover.failedExplanation))
            #expect(await taps.press(.commandT(to: 0)) == .pass)
        }
    }

    @Test("switching the command bar off takes the tap down")
    func moduleOff() async throws {
        try await withStage(.bare) { stage in
            let taps = try #require(stage.controller.system.keyTaps as? FakeKeyTaps)
            (stage.controller.system.accessibility as? FakeAccessibilityTrust)?.isTrusted = true
            try stage.model.setCommandBarReplacesNewTab(true)
            #expect(await eventually { taps.live != nil })
            try stage.model.setModule(.commandBar, enabled: false)
            #expect(await eventually { taps.live == nil && stage.controller.newTab.state == .off })
        }
    }

    @Test("a key-down event from the system is read into a TappedKey")
    func readsCGEvents() throws {
        let source = CGEventSource(stateID: .privateState)
        let event = try #require(CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_T), keyDown: true))
        event.flags = .maskCommand
        let key = EventTapThread.press(from: event)
        #expect(key.keyCode == kVK_ANSI_T)
        #expect(key.modifiers == .command)
        #expect(key.isCommandT)
    }
}

/// Keeps the main thread busy, as a hung Lifeboat would.
func blockMainThread(for seconds: TimeInterval) {
    Thread.sleep(forTimeInterval: seconds)
}

/// A value shared with another thread.
final class Locked<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.lock(); defer { lock.unlock() }; return stored }
    func set(_ value: Value) { lock.lock(); stored = value; lock.unlock() }
}

/// The native messaging host manifests (shared/schema/pairing-protocol.md, "Transport").
@MainActor
@Suite("Native messaging host manifests", .serialized)
struct NativeHostInstallerTests {
    static func home() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("lifeboat-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    static func host(in home: URL) throws -> String {
        let folder = home.appendingPathComponent("Lifeboat.app/Contents/MacOS")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let host = folder.appendingPathComponent("lifeboat-host")
        try Data("#!/bin/sh\n".utf8).write(to: host)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: host.path)
        return host.path
    }

    @Test("writes the manifest for every Chromium browser used on this Mac, with the extension id of the schema")
    func installs() async throws {
        let home = try Self.home()
        defer { try? FileManager.default.removeItem(at: home) }
        let hostPath = try Self.host(in: home)
        for folder in ["Google/Chrome", "BraveSoftware/Brave-Browser", "Microsoft Edge"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent("Library/Application Support/\(folder)"),
                                                    withIntermediateDirectories: true)
        }
        try await withWorld { world in
            let installer = NativeHostInstaller(hostPath: hostPath, store: world.model.store, home: home)
            installer.installIfWanted(pairingEnabled: true)
            let installed = installer.rows.filter { $0.status == .installed }.map(\.browser)
            #expect(Set(installed) == [.chrome, .brave, .edge])
            #expect(installer.rows.first { $0.browser == .vivaldi }?.status == .browserNotUsed)
            #expect(installer.rows.first { $0.browser == .opera }.map { if case .notApplicable = $0.status { true } else { false } } == true)

            let manifest = home.appendingPathComponent("Library/Application Support/Google/Chrome/NativeMessagingHosts/com.lifeboat.host.json")
            let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
            #expect(object["name"] as? String == "com.lifeboat.host")
            #expect(object["path"] as? String == hostPath)
            #expect(object["type"] as? String == "stdio")
            let schema = try JSONSerialization.jsonObject(with: Data(contentsOf: SharedFixtures.root
                .deletingLastPathComponent().appendingPathComponent("schema/extension-id.json"))) as? [String: String]
            let id = try #require(schema?["chrome"])
            #expect(object["allowed_origins"] as? [String] == ["chrome-extension://\(id)/"])

            // Removed by the user: gone, and not written again at the next launch.
            installer.remove()
            #expect(!FileManager.default.fileExists(atPath: manifest.path))
            installer.installIfWanted(pairingEnabled: true)
            #expect(!FileManager.default.fileExists(atPath: manifest.path))
            installer.install()
            #expect(FileManager.default.fileExists(atPath: manifest.path))
        }
    }

    @Test("with pairing switched off, or the host missing, nothing is written")
    func nothingWithoutPairingOrHost() async throws {
        let home = try Self.home()
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Library/Application Support/Google/Chrome"),
                                                withIntermediateDirectories: true)
        try await withWorld { world in
            let missing = NativeHostInstaller(hostPath: home.appendingPathComponent("nowhere/lifeboat-host").path,
                                              store: world.model.store, home: home)
            missing.installIfWanted(pairingEnabled: false)
            #expect(missing.rows.first { $0.browser == .chrome }?.status == .notInstalled)
            missing.installIfWanted(pairingEnabled: true)
            #expect(missing.rows.first { $0.browser == .chrome }?.status == .notInstalled)
            #expect(missing.lastProblem?.contains("pairing helper is missing") == true)
        }
    }

    @Test("the host's path is beside the app's executable")
    func bundledPath() throws {
        let bundle = try #require(Bundle(path: "/System/Applications/Calculator.app"))
        let path = NativeHostInstaller.bundledHostPath(in: bundle)
        #expect(path.hasSuffix("Calculator.app/Contents/MacOS/lifeboat-host"))
    }
}

/// The update check: one plain request, failing silently, never without the setting.
@MainActor
@Suite("Update check", .serialized)
struct UpdateCheckerTests {
    final class Transport: UpdateTransport, @unchecked Sendable {
        private let requests = Locked<[URLRequest]>([])
        private let stored: Locked<Result<(Data, Int), URLError>>

        init(_ answer: Result<(Data, Int), URLError>) { stored = Locked(answer) }

        var sent: [URLRequest] { requests.value }
        var answer: Result<(Data, Int), URLError> {
            get { stored.value }
            set { stored.set(newValue) }
        }

        func get(_ request: URLRequest) async throws -> (Data, Int) {
            requests.set(requests.value + [request])
            return try stored.value.get()
        }
    }

    static let feed = URL(string: "https://api.github.com/repos/example/lifeboat/releases/latest")!

    static func release(_ tag: String, draft: Bool = false, prerelease: Bool = false) -> [String: Any] {
        ["tag_name": tag, "name": "Lifeboat \(tag)", "html_url": "https://github.com/example/lifeboat/releases/tag/\(tag)",
         "draft": draft, "prerelease": prerelease]
    }

    @Test("the placeholder and anything but an https address mean no feed")
    func feedAddress() {
        #expect(UpdateChecker.Configuration.feed(from: UpdateChecker.Configuration.placeholder) == nil)
        #expect(UpdateChecker.Configuration.feed(from: "") == nil)
        #expect(UpdateChecker.Configuration.feed(from: "http://example.com/feed") == nil)
        #expect(UpdateChecker.Configuration.feed(from: Self.feed.absoluteString) == Self.feed)
    }

    @Test("versions compare by number")
    func versions() {
        #expect(UpdateChecker.isNewer("1.10.0", than: "1.9.3"))
        #expect(UpdateChecker.isNewer("v2", than: "1.9"))
        #expect(!UpdateChecker.isNewer("1.2", than: "1.2.0"))
        #expect(!UpdateChecker.isNewer("1.0.0", than: "1.0.1"))
    }

    @Test("a newer release is announced; the request carries nothing but itself")
    func announcesNewer() async throws {
        let fixed = DemoWorld.fixedDate
        try await withWorld { world in
            let data = try JSONSerialization.data(withJSONObject: Self.release("v1.2.0"))
            let transport = Transport(.success((data, 200)))
            let checker = UpdateChecker(configuration: .init(feedURL: Self.feed, currentVersion: "1.0.0"),
                                        store: world.model.store, transport: transport, clock: { fixed })
            #expect(checker.isDue)
            await checker.checkNow()
            #expect(checker.state == .available(UpdateRelease(version: "1.2.0", title: "Lifeboat v1.2.0",
                                                              pageURL: URL(string: "https://github.com/example/lifeboat/releases/tag/v1.2.0")!)))
            #expect(!checker.isDue, "once a day")
            let request = try #require(transport.sent.first)
            #expect(request.httpMethod == "GET")
            #expect(request.httpBody == nil)
            #expect(request.url == Self.feed)
            #expect(Set(request.allHTTPHeaderFields?.keys.map { $0.lowercased() } ?? []) == ["accept", "user-agent"])
            #expect(request.value(forHTTPHeaderField: "User-Agent") == "Lifeboat")
            #expect(!request.httpShouldHandleCookies)
        }
    }

    @Test("lists skip drafts and pre-releases; the same version is up to date")
    func listsAndSameVersion() async throws {
        try await withWorld { world in
            let list = [Self.release("v3.0.0", draft: true), Self.release("v2.0.0-beta", prerelease: true), Self.release("v1.0.0")]
            let transport = Transport(.success((try JSONSerialization.data(withJSONObject: list), 200)))
            let checker = UpdateChecker(configuration: .init(feedURL: Self.feed, currentVersion: "1.0.0"),
                                        store: world.model.store, transport: transport)
            await checker.checkNow()
            #expect(checker.state == .upToDate)
        }
    }

    @Test("failures are silent and change nothing")
    func failsSilently() async throws {
        try await withWorld { world in
            let transport = Transport(.failure(URLError(.notConnectedToInternet)))
            let checker = UpdateChecker(configuration: .init(feedURL: Self.feed, currentVersion: "1.0.0"),
                                        store: world.model.store, transport: transport)
            await checker.checkNow()
            #expect(checker.state == .idle)
            #expect(checker.failures == 1)
            #expect(checker.lastSuccess == nil)
            transport.answer = .success((Data("<html>".utf8), 200))
            await checker.checkNow()
            #expect(checker.state == .idle)
            transport.answer = .success((Data("{}".utf8), 500))
            await checker.checkNow()
            #expect(checker.failures == 3)
            #expect(world.model.lastError == nil, "nothing is shown")
        }
    }

    @Test("a build with no feed sends nothing; switching the setting off stops the checks")
    func noFeedAndOff() async throws {
        try await withWorld { world in
            let transport = Transport(.success((Data(), 200)))
            let none = UpdateChecker(configuration: .init(feedURL: nil, currentVersion: "1.0.0"), store: world.model.store,
                                     transport: transport)
            await none.checkNow()
            #expect(none.state == .notSetUp)
            #expect(transport.sent.isEmpty)

            var configuration = UpdateChecker.Configuration(feedURL: Self.feed, currentVersion: "1.0.0")
            configuration.firstDelay = 0.05
            let data = try JSONSerialization.data(withJSONObject: Self.release("v1.0.0"))
            transport.answer = .success((data, 200))
            try world.model.updateSettings { $0.checkForUpdates = false }
            let checker = UpdateChecker(configuration: configuration, store: world.model.store, transport: transport)
            checker.start(model: world.model)
            try await Task.sleep(nanoseconds: 300_000_000)
            #expect(transport.sent.isEmpty, "switched off: no request")
            try world.model.updateSettings { $0.checkForUpdates = true }
            #expect(await eventually { transport.sent.count == 1 })
            checker.stop()
        }
    }

    @Test("the last successful check is remembered across launches")
    func remembersLastCheck() async throws {
        let fixed = DemoWorld.fixedDate
        try await withWorld { world in
            let data = try JSONSerialization.data(withJSONObject: Self.release("v1.0.0"))
            let transport = Transport(.success((data, 200)))
            let first = UpdateChecker(configuration: .init(feedURL: Self.feed, currentVersion: "1.0.0"), store: world.model.store,
                                      transport: transport, clock: { fixed })
            await first.checkNow()
            let second = UpdateChecker(configuration: .init(feedURL: Self.feed, currentVersion: "1.0.0"), store: world.model.store,
                                       transport: transport, clock: { fixed.addingTimeInterval(3600) })
            #expect(second.lastSuccess != nil)
            #expect(!second.isDue)
        }
    }
}
