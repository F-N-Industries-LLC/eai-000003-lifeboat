import AppKit
import Foundation
import OSAKit
import Testing
@testable import BrowserDrivers

// Compile only (always on, skipped when the browser is not installed): every script the drivers
// generate is compiled against the scripting dictionary of the installed browser. Compiling reads
// the dictionary from the application's bundle. It does not start the browser, sends it nothing
// and needs no consent, so it can run anywhere. It proves that the words the scripts use exist in
// that browser's dictionary; it does not prove what the browser does with them. That is what the
// opt-in live suite in LiveBrowserTests.swift is for.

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
