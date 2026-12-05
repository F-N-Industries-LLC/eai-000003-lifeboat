import AppKit
import Foundation
import OSAKit
import Testing
@testable import BrowserDrivers

// Two kinds of test that involve a real browser's files or a real browser.
//
// 1. Compile only (always on, skipped when the browser is not installed): every script the drivers
//    generate is compiled against the scripting dictionary of the installed browser. Compiling reads
//    the dictionary from the application's bundle. It does not start the browser, sends it nothing
//    and needs no consent, so it can run anywhere. It proves that the words the scripts use exist in
//    that browser's dictionary; it does not prove what the browser does with them.
//
// 2. Live (off unless LIFEBOAT_LIVE=1): read-only requests to the running browser, with short
//    timeouts. They never ask for consent: without it they fail saying so, and nothing is sent.

private func installed(_ bundleIdentifier: String) -> Bool {
    NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) != nil
}

/// Compiles without running. Nil when it compiles, otherwise the compiler's message.
private func compileError(_ script: BrowserScript) -> String? {
    guard let language = OSALanguage(forName: "AppleScript") else { return "AppleScript is not available" }
    let compiled = OSAScript(source: script.source, from: nil, languageInstance: OSALanguageInstance(language: language), using: [])
    var info: NSDictionary?
    if compiled.compileAndReturnError(&info) { return nil }
    let message = info?[OSAScriptErrorMessageKey] as? String ?? "unknown error"
    let number = (info?[OSAScriptErrorNumberKey] as? NSNumber)?.intValue ?? 0
    return "\(message) (\(number))\n\(script.source)"
}

@Suite("Scripts compile against the installed browsers' dictionaries", .serialized, .timeLimit(.minutes(1)))
struct ScriptCompilationTests {
    private static let frame = WindowFrame(x: 40, y: 60, width: 480, height: 640)

    static func chromiumScripts(_ bundleIdentifier: String, numericIDs: Bool) -> [BrowserScript] {
        let scripts = ChromiumScripts(bundleIdentifier: bundleIdentifier, timeout: 5)
        let window = ChromiumObjectID("1234", numeric: numericIDs)
        let tab = ChromiumObjectID("5678", numeric: numericIDs)
        return [
            scripts.snapshot,
            scripts.openTab(in: window, url: "https://example.com/a?b=\"c\"", activate: true),
            scripts.openTab(in: window, url: "https://example.com/", activate: false),
            scripts.openWindow(url: "https://example.com/", frame: nil, activate: true),
            scripts.openWindow(url: "https://example.com/", frame: frame, activate: false),
            scripts.focusTab(window: window, tab: tab),
            scripts.focusWindow(window),
            scripts.closeTab(window: window, tab: tab),
            scripts.closeWindow(window),
            scripts.navigate(window: window, tab: tab, url: "https://example.org/"),
            scripts.setFrame(frame, of: window),
        ]
    }

    static func safariScripts(_ bundleIdentifier: String) -> [BrowserScript] {
        let scripts = SafariScripts(bundleIdentifier: bundleIdentifier, timeout: 5)
        return [
            scripts.snapshot(markers: .builtIn),
            scripts.snapshot(markers: SafariPrivateWindowMarkers(localisations: [])),
            scripts.openTab(inWindow: 12, url: "https://example.com/a?b=\"c\"", activate: true),
            scripts.openTab(inWindow: 12, url: "https://example.com/", activate: false),
            scripts.openWindow(url: "https://example.com/", frame: nil, activate: true),
            scripts.openWindow(url: "https://example.com/", frame: frame, activate: false),
            scripts.focusTab(windowID: 12, index: 3, expectedURL: "https://example.com/"),
            scripts.closeTab(windowID: 12, index: 3, expectedURL: ""),
            scripts.navigate(windowID: 12, index: 3, expectedURL: "https://example.com/", to: "https://example.org/"),
            scripts.focusWindow(12),
            scripts.closeWindow(12),
            scripts.setFrame(frame, ofWindow: 12),
        ]
    }

    @Test(arguments: BrowserCatalogEntry.all.filter { $0.family == .chromium }.map(\.bundleIdentifier))
    func chromiumFamily(bundleIdentifier: String) throws {
        guard installed(bundleIdentifier) else { return }
        // Both ways an id may have to be written, whichever this build's dictionary declares.
        for script in Self.chromiumScripts(bundleIdentifier, numericIDs: false) {
            #expect(compileError(script) == nil, "\(script.label)")
        }
        for script in Self.chromiumScripts(bundleIdentifier, numericIDs: true) {
            #expect(compileError(script) == nil, "\(script.label) with numeric ids")
        }
    }

    @Test(arguments: BrowserCatalogEntry.all.filter { $0.family == .safari }.map(\.bundleIdentifier))
    func safariFamily(bundleIdentifier: String) throws {
        guard installed(bundleIdentifier) else { return }
        for script in Self.safariScripts(bundleIdentifier) {
            #expect(compileError(script) == nil, "\(script.label)")
        }
    }

    @Test func whichBrowsersThisRunCouldCompileAgainst() {
        // Not an assertion about the Mac: a record in the test log of what the two tests above covered.
        let covered = BrowserCatalogEntry.all.filter { installed($0.bundleIdentifier) }.map(\.id.rawValue)
        print("Script compilation covered: \(covered.isEmpty ? "no installed browser" : covered.joined(separator: ", "))")
    }

    @Test func theCheckItselfCatchesAWordThatIsNotInTheDictionary() {
        // Without this, "everything compiles" could mean "nothing was checked".
        let broken = BrowserScript(label: "broken", source: "tell application id \"com.apple.Safari\"\n\treturn frobnicated widgets of window 1 whose\nend tell", timeout: 5)
        #expect(compileError(broken) != nil)
    }
}

private let liveEnabled = ProcessInfo.processInfo.environment["LIFEBOAT_LIVE"] == "1"

/// Read-only, opt-in: `LIFEBOAT_LIVE=1 swift test --filter LiveBrowserTests`.
/// Prints counts only, never a title or an address.
@Suite("Live browsers (opt-in)", .enabled(if: liveEnabled), .serialized, .timeLimit(.minutes(1)))
struct LiveBrowserTests {
    private static let timing = DriverTiming(scriptTimeout: 5, launchTimeout: 5, resolveTimeout: 2, coldResolveTimeout: 3)

    private func check(_ driver: any BrowserDriver, name: String) async throws {
        guard await driver.isInstalled() else {
            print("LIVE \(name): not installed")
            return
        }
        guard await driver.isRunning() else {
            print("LIVE \(name): installed, not running; nothing sent (a live test never starts a browser)")
            #expect(try await driver.snapshot() == .notRunning(driver.descriptor.id))
            return
        }
        // Reads the consent database. Never shows the prompt.
        let status = await driver.accessStatus()
        print("LIVE \(name): running, access \(status.rawValue)")
        guard status == .granted else {
            Issue.record("No Automation consent for \(name) in this session (\(status.rawValue)). Nothing was sent to it and nothing was verified.")
            return
        }
        let started = Date()
        let first = try await driver.snapshot()
        let seconds = Date().timeIntervalSince(started)
        let second = try await driver.snapshot()
        print("LIVE \(name): \(first.windows.count) windows, \(first.allTabs.count) tabs, first snapshot \(String(format: "%.2f", seconds)) s")
        #expect(first.isRunning)
        #expect(seconds < 2)
        // Ids are unique, and the same tabs keep them from one look to the next.
        #expect(Set(first.allTabs.map(\.ref)).count == first.allTabs.count)
        #expect(Set(first.windows.map(\.ref)).count == first.windows.count)
        let kept = Set(first.allTabs.map(\.ref)).intersection(second.allTabs.map(\.ref)).count
        #expect(kept >= min(first.allTabs.count, second.allTabs.count) - 2)
        for window in first.windows {
            #expect(!window.tabs.isEmpty)
            #expect(window.tabs.map(\.index) == Array(window.tabs.indices))
            #expect(window.tabs.filter(\.isActive).count <= 1)
            if let frame = window.frame { #expect(frame.width > 0 && frame.height > 0) }
        }
        #expect(first.windows.filter(\.isFrontmost).count <= 1)

        // The stream starts with the current state within a poll.
        let log = EventLog(driver.events())
        let received = await log.wait(timeout: 4) { events in
            events.contains { if case .snapshot = $0 { return true } else { return false } }
        }
        log.cancel()
        #expect(received)
    }

    @Test func chrome() async throws {
        let driver = try #require(ChromiumDriver(browser: .chrome, environment: DriverEnvironment(timing: Self.timing)))
        try await check(driver, name: "Chrome")
        if await driver.isInstalled() {
            // Reading profiles needs the browser's own folder; a restricted session gets an empty list.
            print("LIVE Chrome: \(await driver.profiles().count) profiles readable from Local State")
        }
    }

    @Test func safari() async throws {
        let driver = try #require(SafariDriver(browser: .safari, environment: DriverEnvironment(timing: Self.timing)))
        try await check(driver, name: "Safari")
    }
}
