import Foundation

/// The AppleScript text sent to a Chromium-family browser. Written against the scripting dictionary
/// Google Chrome ships (`Contents/Resources/scripting.sdef`, read from Chrome 158): windows with `id`,
/// `index`, `bounds`, `minimized`, `mode`, `active tab index`; tabs with `id`, `title`, `URL`, `loading`;
/// `make`, `close`, `exists`. Brave, Edge, Vivaldi, Opera and Chromium carry the same dictionary.
///
/// Rules every script here follows:
/// - It never starts the browser: it returns `{"not-running"}` instead.
/// - Its Apple Events time out after `timeout` seconds (`with timeout`).
/// - It never reads an Incognito window. Content is only ever asked of `every window whose mode is "normal"`,
///   so the titles and addresses of Incognito tabs are not even sent to Lifeboat.
/// - It never changes an Incognito window either. Every script that acts on a window first checks
///   that the window exists and is an ordinary one, and answers `{"no-window"}` otherwise, so an
///   Incognito window cannot be moved, focused, filled or closed even by a caller that guessed its id.
/// - It never uses `execute` (JavaScript) and never reads page content.
public struct ChromiumScripts: Sendable {
    public let bundleIdentifier: String
    public let timeout: TimeInterval

    public init(bundleIdentifier: String, timeout: TimeInterval) {
        self.bundleIdentifier = bundleIdentifier
        self.timeout = timeout
    }

    /// First item of a snapshot reply. Bumped if the shape of the reply ever changes.
    public static let snapshotMarker = "lifeboat-chromium-1"

    private static let ordinary = "(every window whose mode is \"normal\")"

    /// The whole browser in one script: twelve Apple Events however many windows and tabs there are.
    ///
    /// Reply: `{marker, modes of all windows, indexes of all windows}` when no ordinary window is
    /// open, otherwise those three followed by ten parallel lists over the ordinary windows:
    /// ids, indexes, modes, bounds, minimized flags, active tab indexes, and per window the lists of
    /// tab ids, titles, addresses and loading flags. Of Incognito windows only the mode and the
    /// front-to-back position are read, to know whether an ordinary window is really the front one.
    public var snapshot: BrowserScript {
        let w = Self.ordinary
        let body = """
        set allModes to mode of windows
        set allIndexes to index of windows
        if allModes does not contain "normal" then return {"\(Self.snapshotMarker)", allModes, allIndexes}
        return {"\(Self.snapshotMarker)", allModes, allIndexes, id of \(w), index of \(w), mode of \(w), bounds of \(w), minimized of \(w), active tab index of \(w), id of tabs of \(w), title of tabs of \(w), URL of tabs of \(w), loading of tabs of \(w)}
        """
        return script("chromium.snapshot", body, reusable: true)
    }

    /// A new tab at the end of a window. Reply: `{"ok", window id, tab id}` or `{"no-window"}`.
    public func openTab(in window: ChromiumObjectID, url: String, activate: Bool) -> BrowserScript {
        let w = "window id \(window.literal)"
        var lines = [
            Self.guardWindow(w),
            "set previousIndex to active tab index of \(w)",
            "set newTab to make new tab at end of tabs of \(w) with properties {URL:\(AppleScriptLiteral.string(url))}",
            "set newTabID to id of newTab",
        ]
        if activate {
            lines += raise(w)
        } else {
            // A new tab becomes the active one. Put the user's tab back.
            lines.append("set active tab index of \(w) to previousIndex")
        }
        lines.append("return {\"ok\", id of \(w), newTabID}")
        return script("chromium.openTab", lines.joined(separator: "\n"))
    }

    /// A new ordinary window showing one address. Reply: `{"ok", window id, tab id}`.
    ///
    /// Measured with Chrome 158: `make new window` brings Chrome to the front by itself, about 8 ms
    /// after the request, whether or not `activate` follows. Nothing in the dictionary makes a
    /// window without that, so `activate: false` cannot keep Chrome in the background for a new
    /// window; it only means this script does not ask for it as well.
    ///
    /// Measured with Opera 141: `make new window` makes the window but then fails to hand it back
    /// ("AppleEvent handler failed", -10000). Every other command works on that window. So on that
    /// one error the script takes the new window to be the front-most ordinary window whose id was
    /// not there just before, and answers `{"no-window"}` when there is none. Other errors are not
    /// caught.
    public func openWindow(url: String, frame: WindowFrame?, activate: Bool) -> BrowserScript {
        var lines = [
            "set priorWindowIDs to id of windows",
            "try",
            "\tset newWindow to make new window",
            "on error number -10000",
            "\tset newWindow to missing value",
            "\trepeat with candidate in (every window whose mode is \"normal\")",
            "\t\tif priorWindowIDs does not contain (id of candidate) then",
            "\t\t\tset newWindow to contents of candidate",
            "\t\t\texit repeat",
            "\t\tend if",
            "\tend repeat",
            "\tif newWindow is missing value then return {\"no-window\"}",
            "end try",
            "set URL of active tab of newWindow to \(AppleScriptLiteral.string(url))",
        ]
        if let frame { lines.append("set bounds of newWindow to \(AppleScriptLiteral.bounds(frame))") }
        if activate { lines.append("activate") }
        lines.append("return {\"ok\", id of newWindow, id of active tab of newWindow}")
        return script("chromium.openWindow", lines.joined(separator: "\n"))
    }

    /// Shows a tab and brings its window and the browser forward. Reply: `{"ok"}`, `{"no-window"}` or `{"no-tab"}`.
    public func focusTab(window: ChromiumObjectID, tab: ChromiumObjectID) -> BrowserScript {
        let w = "window id \(window.literal)"
        var lines = [
            Self.guardWindow(w),
            "set tabIDs to id of tabs of \(w)",
            "set tabPosition to 0",
            "repeat with i from 1 to count of tabIDs",
            "\tif ((item i of tabIDs) as text) is \(AppleScriptLiteral.string(tab.text)) then",
            "\t\tset tabPosition to i",
            "\t\texit repeat",
            "\tend if",
            "end repeat",
            "if tabPosition is 0 then return {\"no-tab\"}",
            "set active tab index of \(w) to tabPosition",
        ]
        lines += raise(w)
        lines.append("return {\"ok\"}")
        return script("chromium.focusTab", lines.joined(separator: "\n"))
    }

    public func focusWindow(_ window: ChromiumObjectID) -> BrowserScript {
        let w = "window id \(window.literal)"
        let lines = [Self.guardWindow(w)] + raise(w) + ["return {\"ok\"}"]
        return script("chromium.focusWindow", lines.joined(separator: "\n"))
    }

    /// Closes one tab, named by its id so that no other tab can be hit if the strip changed meanwhile.
    public func closeTab(window: ChromiumObjectID, tab: ChromiumObjectID) -> BrowserScript {
        let w = "window id \(window.literal)"
        let t = "tab id \(tab.literal) of \(w)"
        let body = """
        \(Self.guardWindow(w))
        if not (exists \(t)) then return {"no-tab"}
        close \(t)
        return {"ok"}
        """
        return script("chromium.closeTab", body)
    }

    public func closeWindow(_ window: ChromiumObjectID) -> BrowserScript {
        let w = "window id \(window.literal)"
        let body = """
        \(Self.guardWindow(w))
        close \(w)
        return {"ok"}
        """
        return script("chromium.closeWindow", body)
    }

    public func navigate(window: ChromiumObjectID, tab: ChromiumObjectID, url: String) -> BrowserScript {
        let w = "window id \(window.literal)"
        let t = "tab id \(tab.literal) of \(w)"
        let body = """
        \(Self.guardWindow(w))
        if not (exists \(t)) then return {"no-tab"}
        set URL of \(t) to \(AppleScriptLiteral.string(url))
        return {"ok"}
        """
        return script("chromium.navigate", body)
    }

    public func setFrame(_ frame: WindowFrame, of window: ChromiumObjectID) -> BrowserScript {
        let w = "window id \(window.literal)"
        let body = """
        \(Self.guardWindow(w))
        set bounds of \(w) to \(AppleScriptLiteral.bounds(frame))
        return {"ok"}
        """
        return script("chromium.setFrame", body)
    }

    // MARK: Building

    /// The check in front of everything that acts on one window: it is there, and it is not Incognito.
    /// (`exists` comes first: AppleScript stops at the first false, so `mode` is never asked of a
    /// window that is gone.)
    static func guardWindow(_ w: String) -> String {
        "if not ((exists \(w)) and (mode of \(w) is \"normal\")) then return {\"no-window\"}"
    }

    private func raise(_ w: String) -> [String] {
        [
            "if minimized of \(w) then set minimized of \(w) to false",
            "set index of \(w) to 1",
            "activate",
        ]
    }

    private func script(_ label: String, _ body: String, reusable: Bool = false) -> BrowserScript {
        let application = "application id \(AppleScriptLiteral.string(bundleIdentifier))"
        let indented = body.split(separator: "\n", omittingEmptySubsequences: false).map { "\t\t" + $0 }.joined(separator: "\n")
        let source = """
        with timeout of \(AppleScriptLiteral.timeoutSeconds(timeout)) seconds
        \tif \(application) is not running then return {"\(ScriptReply.notRunning)"}
        \ttell \(application)
        \(indented)
        \tend tell
        end timeout
        """
        return BrowserScript(label: label, source: source, timeout: timeout, isReusable: reusable)
    }
}

/// A window or tab id as a Chromium browser's dictionary wants it written.
///
/// Current builds declare ids as text (`window id "1234"`); builds before that used integers
/// (`window id 1234`). The driver learns which from each snapshot and writes ids the same way back.
public struct ChromiumObjectID: Equatable, Sendable {
    public let text: String
    public let isNumeric: Bool

    public init(_ text: String, numeric: Bool) {
        self.text = text
        self.isNumeric = numeric && !text.isEmpty && text.count <= 18 && text.allSatisfy { $0.isASCII && $0.isNumber }
    }

    public var literal: String {
        isNumeric ? text : AppleScriptLiteral.string(text)
    }
}
