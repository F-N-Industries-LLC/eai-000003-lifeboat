import Foundation

/// The AppleScript text sent to Safari or Safari Technology Preview. Written against the scripting
/// dictionary Safari ships (`Contents/Resources/Safari.sdef`, read from Safari 27.0.1): the standard
/// window (`id`, `name`, `index`, `bounds`, `miniaturized`) extended with `current tab` and tabs; tabs
/// with `URL`, `name` and `index`; `make new tab`, `make new document`, `close`, `exists`.
///
/// Rules every script here follows:
/// - It never starts Safari: it returns `{"not-running"}` instead.
/// - Its Apple Events time out after `timeout` seconds (`with timeout`).
/// - It never uses `do JavaScript`, and never reads a page's `source` or `text` (constitution 12).
/// - A tab has no id in Safari's dictionary, so a tab is addressed by window id and position, and
///   every script that changes or closes a tab first checks that the tab at that position still
///   shows the address the driver expects. If not it answers `{"stale"}` and touches nothing.
public struct SafariScripts: Sendable {
    public let bundleIdentifier: String
    public let timeout: TimeInterval

    public init(bundleIdentifier: String, timeout: TimeInterval) {
        self.bundleIdentifier = bundleIdentifier
        self.timeout = timeout
    }

    /// First item of a snapshot reply. Bumped if the shape of the reply ever changes.
    public static let snapshotMarker = "lifeboat-safari-1"

    /// Every Safari window that has tabs and is not recognised as private, in one script.
    ///
    /// Reply: `{marker, {window, ...}}`, each window being `{id, position, name, bounds, miniaturized,
    /// index of current tab, {tab URL, ...}, {tab name, ...}}`. `position` counts browser windows front
    /// to back, private ones included, so 1 means "the front browser window".
    ///
    /// A window whose name carries a private-browsing marker is skipped inside the script, before its
    /// tabs are read: their addresses and titles are never sent to Lifeboat.
    public func snapshot(markers: SafariPrivateWindowMarkers) -> BrowserScript {
        let exact = markers.exactNames.map(AppleScriptLiteral.string).joined(separator: ", ")
        let patterns = markers.patterns
            .map { "{\(AppleScriptLiteral.string($0.prefix)), \(AppleScriptLiteral.string($0.suffix))}" }
            .joined(separator: ", ")
        let handler = """
        on lifeboatIsPrivate(windowName, exactNames, namePatterns)
        \tif windowName is missing value then return false
        \tif exactNames contains windowName then return true
        \trepeat with namePattern in namePatterns
        \t\tset {prefixText, suffixText} to contents of namePattern
        \t\tif (prefixText is "" or windowName starts with prefixText) and (suffixText is "" or windowName ends with suffixText) then return true
        \tend repeat
        \treturn false
        end lifeboatIsPrivate
        """
        let body = """
        set exactNames to {\(exact)}
        set namePatterns to {\(patterns)}
        set foundWindows to {}
        set browserWindowPosition to 0
        tell \(application)
        \trepeat with w in (get windows)
        \t\ttry
        \t\t\tif (count of tabs of w) > 0 then
        \t\t\t\tset browserWindowPosition to browserWindowPosition + 1
        \t\t\t\tset windowName to name of w
        \t\t\t\tif not my lifeboatIsPrivate(windowName, exactNames, namePatterns) then
        \t\t\t\t\tset end of foundWindows to {id of w, browserWindowPosition, windowName, bounds of w, miniaturized of w, index of current tab of w, URL of tabs of w, name of tabs of w}
        \t\t\t\tend if
        \t\t\tend if
        \t\ton error errorText number errorNumber
        \t\t\t-- A window without tabs, or one that closed meanwhile, is skipped. Anything that says
        \t\t\t-- Safari cannot be reached at all is passed on.
        \t\t\tif {-1712, -1711, -1743, -1744, -600, -609} contains errorNumber then error errorText number errorNumber
        \t\tend try
        \tend repeat
        end tell
        return {"\(Self.snapshotMarker)", foundWindows}
        """
        return script("safari.snapshot", body, handlers: handler, reusable: true)
    }

    /// A new tab at the end of a window. Reply: `{"ok", window id, tab index}` or `{"no-window"}`.
    public func openTab(inWindow windowID: Int, url: String, activate: Bool) -> BrowserScript {
        let w = "window id \(windowID)"
        var lines = [
            "if not (exists \(w)) then return {\"no-window\"}",
            "set newTab to make new tab at end of tabs of \(w) with properties {URL:\(AppleScriptLiteral.string(url))}",
            "set newIndex to index of newTab",
        ]
        if activate {
            lines.append("set current tab of \(w) to newTab")
            lines += raise(w)
        }
        lines.append("return {\"ok\", \(windowID), newIndex}")
        return tell("safari.openTab", lines)
    }

    /// A new window showing one address. Reply: `{"ok", window id, 1}`, or `{"opened"}` when Safari
    /// opened the address without a window of its own that could be identified.
    public func openWindow(url: String, frame: WindowFrame?, activate: Bool) -> BrowserScript {
        var lines = [
            "set knownIDs to id of windows",
            "make new document with properties {URL:\(AppleScriptLiteral.string(url))}",
            "set newWindowID to missing value",
            "repeat with candidate in (get id of windows)",
            "\tif knownIDs does not contain (contents of candidate) then",
            "\t\tset newWindowID to (contents of candidate)",
            "\t\texit repeat",
            "\tend if",
            "end repeat",
        ]
        if activate { lines.append("activate") }
        lines.append("if newWindowID is missing value then return {\"opened\"}")
        if let frame { lines.append("set bounds of window id newWindowID to \(AppleScriptLiteral.bounds(frame))") }
        lines.append("return {\"ok\", newWindowID, 1}")
        return tell("safari.openWindow", lines)
    }

    public func focusTab(windowID: Int, index: Int, expectedURL: String) -> BrowserScript {
        let w = "window id \(windowID)"
        let lines = guardTab(windowID: windowID, index: index, expectedURL: expectedURL)
            + ["set current tab of \(w) to tab \(index) of \(w)"] + raise(w) + ["return {\"ok\"}"]
        return tell("safari.focusTab", lines)
    }

    public func closeTab(windowID: Int, index: Int, expectedURL: String) -> BrowserScript {
        let lines = guardTab(windowID: windowID, index: index, expectedURL: expectedURL)
            + ["close tab \(index) of window id \(windowID)", "return {\"ok\"}"]
        return tell("safari.closeTab", lines)
    }

    public func navigate(windowID: Int, index: Int, expectedURL: String, to url: String) -> BrowserScript {
        let lines = guardTab(windowID: windowID, index: index, expectedURL: expectedURL)
            + ["set URL of tab \(index) of window id \(windowID) to \(AppleScriptLiteral.string(url))", "return {\"ok\"}"]
        return tell("safari.navigate", lines)
    }

    public func focusWindow(_ windowID: Int) -> BrowserScript {
        let w = "window id \(windowID)"
        return tell("safari.focusWindow", ["if not (exists \(w)) then return {\"no-window\"}"] + raise(w) + ["return {\"ok\"}"])
    }

    public func closeWindow(_ windowID: Int) -> BrowserScript {
        let w = "window id \(windowID)"
        return tell("safari.closeWindow", ["if not (exists \(w)) then return {\"no-window\"}", "close \(w)", "return {\"ok\"}"])
    }

    public func setFrame(_ frame: WindowFrame, ofWindow windowID: Int) -> BrowserScript {
        let w = "window id \(windowID)"
        return tell("safari.setFrame", [
            "if not (exists \(w)) then return {\"no-window\"}",
            "set bounds of \(w) to \(AppleScriptLiteral.bounds(frame))",
            "return {\"ok\"}",
        ])
    }

    // MARK: Building

    private var application: String { "application id \(AppleScriptLiteral.string(bundleIdentifier))" }

    /// The check in front of everything that acts on one tab: same window, same position, same address.
    /// Addresses are compared exactly (`considering case`).
    private func guardTab(windowID: Int, index: Int, expectedURL: String) -> [String] {
        let w = "window id \(windowID)"
        return [
            "if not (exists \(w)) then return {\"no-window\"}",
            "if (count of tabs of \(w)) < \(index) then return {\"stale\"}",
            "set currentURL to URL of tab \(index) of \(w)",
            "if currentURL is missing value then set currentURL to \"\"",
            "considering case",
            "\tif currentURL is not \(AppleScriptLiteral.string(expectedURL)) then return {\"stale\"}",
            "end considering",
        ]
    }

    private func raise(_ w: String) -> [String] {
        [
            "if miniaturized of \(w) then set miniaturized of \(w) to false",
            "set index of \(w) to 1",
            "activate",
        ]
    }

    private func tell(_ label: String, _ lines: [String]) -> BrowserScript {
        let body = (["tell \(application)"] + lines.map { "\t" + $0 } + ["end tell"]).joined(separator: "\n")
        return script(label, body, handlers: nil, reusable: false)
    }

    private func script(_ label: String, _ body: String, handlers: String?, reusable: Bool) -> BrowserScript {
        let indented = body.split(separator: "\n", omittingEmptySubsequences: false).map { "\t" + $0 }.joined(separator: "\n")
        let source = """
        \(handlers.map { $0 + "\n\n" } ?? "")with timeout of \(AppleScriptLiteral.timeoutSeconds(timeout)) seconds
        \tif \(application) is not running then return {"\(ScriptReply.notRunning)"}
        \(indented)
        end timeout
        """
        return BrowserScript(label: label, source: source, timeout: timeout, isReusable: reusable)
    }
}
