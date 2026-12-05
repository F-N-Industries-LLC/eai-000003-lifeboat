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
    /// Second item of a snapshot reply when the set of windows changed while it was being read.
    public static let snapshotChanged = "changed"

    /// Every Safari window that has tabs and is not recognised as private, in one script.
    ///
    /// Reply: `{marker, {window, ...}}`, each window being `{id, position, name, bounds, miniaturized,
    /// index of current tab, {tab URL, ...}, {tab name, ...}}`. `position` counts browser windows front
    /// to back, private ones included, so 1 means "the front browser window". `{marker, "changed"}`
    /// means the set of windows changed while it was being read; the driver asks again.
    ///
    /// How it reads, and why. One Apple Event to Safari takes about 14 ms on a current Mac
    /// (measured against Safari 27), so the number of events is what a snapshot costs:
    ///
    /// 1. Four events for all windows at once: ids, names, bounds, miniaturized.
    /// 2. The names are checked for a private-browsing marker here in the script. Nothing has been
    ///    read of any tab at this point. (An ordinary name is ruled out in one operation; trying
    ///    every pattern on every window took about 9 ms of processor time per window.)
    /// 3. If no window is private (the usual case): three events for the tabs of all windows at once,
    ///    and the ids once more. If the ids differ, a window opened or closed meanwhile, possibly a
    ///    private one, and nothing that was read is returned. Eight events however many windows.
    /// 4. If a window is private, or Safari cannot answer for all windows at once: the tabs of each
    ///    window that is not private are read one window at a time, three events each. A private
    ///    window's tabs are never asked for, so their addresses and titles never reach Lifeboat.
    ///
    /// A window without tabs (Settings, or a window Safari has closed but still lists) is left out.
    public func snapshot(markers: SafariPrivateWindowMarkers) -> BrowserScript {
        let exact = markers.exactNames.map(AppleScriptLiteral.string).joined(separator: ", ")
        let patterns = markers.patterns
            .map { "{\(AppleScriptLiteral.string($0.prefix)), \(AppleScriptLiteral.string($0.suffix))}" }
            .joined(separator: ", ")
        let needles = markers.needles.map(AppleScriptLiteral.string).joined(separator: ", ")
        // The first step rules out an ordinary name in one operation: a name that holds none of
        // the marker texts cannot match any pattern. Only a name that does is tried against them.
        let handler = """
        on lifeboatIsPrivate(windowName, exactNames, namePatterns, nameNeedles)
        \tif windowName is missing value then return false
        \tif nameNeedles is not {} then
        \t\tset pieceCount to 0
        \t\tset previousDelimiters to AppleScript's text item delimiters
        \t\ttry
        \t\t\tignoring case
        \t\t\t\tset AppleScript's text item delimiters to nameNeedles
        \t\t\t\tset pieceCount to count of text items of windowName
        \t\t\tend ignoring
        \t\tend try
        \t\tset AppleScript's text item delimiters to previousDelimiters
        \t\tif pieceCount is 1 then return false
        \tend if
        \tif exactNames contains windowName then return true
        \trepeat with namePattern in namePatterns
        \t\tset {prefixText, suffixText} to contents of namePattern
        \t\tif (prefixText is "" or windowName starts with prefixText) and (suffixText is "" or windowName ends with suffixText) then return true
        \tend repeat
        \treturn false
        end lifeboatIsPrivate
        """
        // Errors that say Safari cannot be reached at all are passed on; anything else about one
        // window only means that window is skipped.
        let fatal = "{-1712, -1711, -1743, -1744, -600, -609}"
        let changed = "{\"\(Self.snapshotMarker)\", \"\(Self.snapshotChanged)\"}"
        let body = """
        set exactNames to {\(exact)}
        set namePatterns to {\(patterns)}
        set nameNeedles to {\(needles)}
        tell \(application)
        \tset windowIDs to id of windows
        \tset windowNames to name of windows
        \tset windowBounds to bounds of windows
        \tset windowMinimized to miniaturized of windows
        end tell
        set windowCount to count of windowIDs
        if (count of windowNames) is not windowCount or (count of windowBounds) is not windowCount or (count of windowMinimized) is not windowCount then return \(changed)
        set privateFlags to {}
        set anyPrivate to false
        repeat with i from 1 to windowCount
        \tset isPrivate to my lifeboatIsPrivate(item i of windowNames, exactNames, namePatterns, nameNeedles)
        \tset end of privateFlags to isPrivate
        \tif isPrivate then set anyPrivate to true
        end repeat
        set readTogether to false
        if windowCount > 0 and not anyPrivate then
        \ttry
        \t\ttell \(application)
        \t\t\tset currentIndexes to index of current tab of windows
        \t\t\tset tabURLs to URL of tabs of windows
        \t\t\tset tabNames to name of tabs of windows
        \t\t\tset windowIDsAfter to id of windows
        \t\tend tell
        \t\tif windowIDsAfter is not windowIDs then return \(changed)
        \t\tif (count of currentIndexes) is not windowCount or (count of tabURLs) is not windowCount or (count of tabNames) is not windowCount then return \(changed)
        \t\tset readTogether to true
        \ton error errorText number errorNumber
        \t\tif \(fatal) contains errorNumber then error errorText number errorNumber
        \tend try
        end if
        set foundWindows to {}
        set browserWindowPosition to 0
        repeat with i from 1 to windowCount
        \tif item i of privateFlags then
        \t\tset browserWindowPosition to browserWindowPosition + 1
        \telse
        \t\tset currentIndex to missing value
        \t\tset theseURLs to {}
        \t\tset theseNames to {}
        \t\tif readTogether then
        \t\t\tset currentIndex to item i of currentIndexes
        \t\t\tset theseURLs to item i of tabURLs
        \t\t\tset theseNames to item i of tabNames
        \t\telse
        \t\t\ttry
        \t\t\t\ttell \(application)
        \t\t\t\t\tset w to window id (item i of windowIDs)
        \t\t\t\t\tset theseURLs to URL of tabs of w
        \t\t\t\t\tset theseNames to name of tabs of w
        \t\t\t\t\tif (count of theseURLs) > 0 then set currentIndex to index of current tab of w
        \t\t\t\tend tell
        \t\t\ton error errorText number errorNumber
        \t\t\t\tif \(fatal) contains errorNumber then error errorText number errorNumber
        \t\t\t\tset theseURLs to {}
        \t\t\tend try
        \t\tend if
        \t\tif (count of theseURLs) > 0 then
        \t\t\tset browserWindowPosition to browserWindowPosition + 1
        \t\t\tset end of foundWindows to {item i of windowIDs, browserWindowPosition, item i of windowNames, item i of windowBounds, item i of windowMinimized, currentIndex, theseURLs, theseNames}
        \t\tend if
        \tend if
        end repeat
        return {"\(Self.snapshotMarker)", foundWindows}
        """
        return script("safari.snapshot", body, handlers: handler, reusable: true)
    }

    /// A new tab at the end of a window. Reply: `{"ok", window id, tab index}` or `{"no-window"}`.
    public func openTab(inWindow windowID: Int, url: String, activate: Bool) -> BrowserScript {
        let w = "window id \(windowID)"
        var lines = [
            Self.guardWindow(w),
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
        return tell("safari.focusWindow", [Self.guardWindow(w)] + raise(w) + ["return {\"ok\"}"])
    }

    public func closeWindow(_ windowID: Int) -> BrowserScript {
        let w = "window id \(windowID)"
        return tell("safari.closeWindow", [Self.guardWindow(w), "close \(w)", "return {\"ok\"}"])
    }

    public func setFrame(_ frame: WindowFrame, ofWindow windowID: Int) -> BrowserScript {
        let w = "window id \(windowID)"
        return tell("safari.setFrame", [
            Self.guardWindow(w),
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
            Self.guardWindow(w),
            "if (count of tabs of \(w)) < \(index) then return {\"stale\"}",
            "set currentURL to URL of tab \(index) of \(w)",
            "if currentURL is missing value then set currentURL to \"\"",
            "considering case",
            "\tif currentURL is not \(AppleScriptLiteral.string(expectedURL)) then return {\"stale\"}",
            "end considering",
        ]
    }

    /// The check in front of everything that acts on one window. Safari keeps a window it has
    /// closed in its list for a while: `exists` still says true, it has no tabs and it is not shown,
    /// and `close`, `set bounds` and `make new tab` on it report success and do nothing (seen in
    /// Safari 27.0.1). A window without tabs is therefore treated as gone.
    /// (`exists` comes first: AppleScript stops at the first false.)
    static func guardWindow(_ w: String) -> String {
        "if not ((exists \(w)) and ((count of tabs of \(w)) > 0)) then return {\"no-window\"}"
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
