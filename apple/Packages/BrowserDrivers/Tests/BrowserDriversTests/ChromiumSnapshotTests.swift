import Foundation
import Testing
@testable import BrowserDrivers

@Suite("Chromium snapshot parsing")
struct ChromiumSnapshotParserTests {
    private let work = ChromeWindow(id: "101", index: 1, bounds: [40, 60, 1320, 860], activeTab: 2, tabs: [
        ChromeTab(id: "11", title: "Inbox", url: "https://mail.example.com/"),
        ChromeTab(id: "12", title: "Q3 budget", url: "https://docs.example.com/q3", loading: true),
    ])
    private let home = ChromeWindow(id: "102", index: 2, minimized: true, tabs: [
        ChromeTab(id: "21", title: "News", url: "https://news.example.com/"),
    ])

    @Test func readsWindowsTabsAndTheirState() throws {
        let result = try ChromiumSnapshotParser.parse(chromiumReply([work, home]), browser: .chrome)
        let snapshot = result.snapshot
        #expect(snapshot.browser == .chrome)
        #expect(snapshot.isRunning)
        #expect(snapshot.windows.count == 2)
        #expect(result.idsAreNumeric == false)

        let first = snapshot.windows[0]
        #expect(first.ref == WindowRef(browser: .chrome, id: "101"))
        #expect(first.kind == .normal)
        #expect(first.frame == WindowFrame(x: 40, y: 60, width: 1280, height: 800))
        #expect(first.isFrontmost)
        #expect(!first.isMinimized)
        #expect(first.tabs.map(\.title) == ["Inbox", "Q3 budget"])
        #expect(first.tabs.map(\.url) == ["https://mail.example.com/", "https://docs.example.com/q3"])
        #expect(first.tabs.map(\.index) == [0, 1])
        #expect(first.tabs.map(\.isActive) == [false, true])
        #expect(first.tabs.map(\.isLoading) == [false, true])
        #expect(first.tabs[1].ref == TabRef(browser: .chrome, windowID: "101", id: "12"))
        #expect(first.activeTab?.title == "Q3 budget")

        let second = snapshot.windows[1]
        #expect(!second.isFrontmost)
        #expect(second.isMinimized)
    }

    @Test func idsGivenAsIntegersReadTheSameAndAreRemembered() throws {
        let result = try ChromiumSnapshotParser.parse(chromiumReply([work], numericIDs: true), browser: .brave)
        #expect(result.idsAreNumeric)
        #expect(result.snapshot.windows[0].ref.id == "101")
        #expect(result.snapshot.windows[0].tabs.map(\.ref.id) == ["11", "12"])
        #expect(result.snapshot.windows[0].ref.browser == .brave)
    }

    @Test func incognitoWindowsAreNotInTheReplyAndNotInTheSnapshot() throws {
        let secret = ChromeWindow(id: "900", index: 1, mode: "incognito", tabs: [
            ChromeTab(id: "91", title: "Secret", url: "https://secret.example.com/"),
        ])
        var behind = work
        behind.index = 2
        let reply = chromiumReply([secret, behind])
        // The script itself asks only for ordinary windows, so nothing of the Incognito window is in the reply.
        #expect(!String(describing: reply).contains("secret"))
        let snapshot = try ChromiumSnapshotParser.parse(reply, browser: .chrome).snapshot
        #expect(snapshot.windows.map(\.ref.id) == ["101"])
        // The Incognito window is the front one, so no listed window claims to be frontmost.
        #expect(snapshot.windows[0].isFrontmost == false)
    }

    @Test func aWindowThatIsNotOrdinaryIsDroppedEvenIfTheBrowserSendsIt() throws {
        // A browser whose `whose` filter let an Incognito window through: the driver's own check drops it.
        let reply: ScriptValue = [
            .text(ChromiumScripts.snapshotMarker), ["incognito", "normal"], [1, 2],
            ["900", "101"], [1, 2], ["incognito", "normal"], [[0, 0, 10, 10], [0, 0, 10, 10]], [false, false], [1, 1],
            [["91"], ["11"]], [["Secret"], ["Inbox"]], [["https://secret.example.com/"], ["https://mail.example.com/"]],
            [[false], [false]],
        ]
        let snapshot = try ChromiumSnapshotParser.parse(reply, browser: .chrome).snapshot
        #expect(snapshot.windows.map(\.ref.id) == ["101"])
        #expect(snapshot.allTabs.map(\.title) == ["Inbox"])
        #expect(!snapshot.allTabs.contains { $0.url.contains("secret") })
    }

    @Test func onlyIncognitoWindowsMeansRunningWithNoWindows() throws {
        let secret = ChromeWindow(id: "900", index: 1, mode: "incognito", tabs: [ChromeTab(id: "91", title: "S", url: "https://s.example/")])
        let snapshot = try ChromiumSnapshotParser.parse(chromiumReply([secret]), browser: .chrome).snapshot
        #expect(snapshot == BrowserSnapshot(browser: .chrome, isRunning: true, windows: []))
        #expect(try ChromiumSnapshotParser.parse(chromiumReply([]), browser: .chrome).snapshot.windows.isEmpty)
    }

    @Test func notRunningReply() throws {
        let snapshot = try ChromiumSnapshotParser.parse(["not-running"], browser: .edge).snapshot
        #expect(snapshot == .notRunning(.edge))
    }

    @Test func windowsOpenedAsMiniWindowsAreMarkedApp() throws {
        let snapshot = try ChromiumSnapshotParser.parse(chromiumReply([work, home]), browser: .chrome, appWindowIDs: ["102"]).snapshot
        #expect(snapshot.windows.map(\.kind) == [.normal, .app])
    }

    @Test func aWindowWithNoTabYetIsLeftOut() throws {
        let empty = ChromeWindow(id: "103", index: 3, tabs: [])
        let snapshot = try ChromiumSnapshotParser.parse(chromiumReply([work, empty]), browser: .chrome).snapshot
        #expect(snapshot.windows.map(\.ref.id) == ["101"])
    }

    @Test func anActiveIndexOutsideTheTabsMarksNoTab() throws {
        var odd = work
        odd.activeTab = 9
        let snapshot = try ChromiumSnapshotParser.parse(chromiumReply([odd]), browser: .chrome).snapshot
        #expect(snapshot.windows[0].activeTab == nil)
    }

    @Test func titlesMayContainAnything() throws {
        let nasty = "a\u{1F}b\u{1E}c | \"quoted\" , {x} \n line"
        let window = ChromeWindow(id: "1", index: 1, tabs: [ChromeTab(id: "2", title: nasty, url: "https://e.example/?q=a,b|c")])
        let snapshot = try ChromiumSnapshotParser.parse(chromiumReply([window]), browser: .chrome).snapshot
        #expect(snapshot.windows[0].tabs[0].title == nasty)
        #expect(snapshot.windows[0].tabs[0].url == "https://e.example/?q=a,b|c")
    }

    @Test func listsOfDifferentLengthsAreReportedAsInconsistent() {
        // A tab closed between "ids" and "titles".
        let reply: ScriptValue = [
            .text(ChromiumScripts.snapshotMarker), ["normal"], [1],
            ["101"], [1], ["normal"], [[0, 0, 10, 10]], [false], [1],
            [["11", "12"]], [["Inbox"]], [["https://a.example/", "https://b.example/"]], [[false, false]],
        ]
        #expect(throws: SnapshotParseError.self) { try ChromiumSnapshotParser.parse(reply, browser: .chrome) }
        do {
            _ = try ChromiumSnapshotParser.parse(reply, browser: .chrome)
        } catch let error as SnapshotParseError {
            guard case .inconsistent = error else {
                Issue.record("expected inconsistent, got \(error)")
                return
            }
        } catch {
            Issue.record("unexpected \(error)")
        }

        // A window closed between "ids" and "bounds".
        let fewerWindows: ScriptValue = [
            .text(ChromiumScripts.snapshotMarker), ["normal", "normal"], [1, 2],
            ["101", "102"], [1, 2], ["normal", "normal"], [[0, 0, 10, 10]], [false, false], [1, 1],
            [["11"], ["21"]], [["A"], ["B"]], [["https://a.example/"], ["https://b.example/"]], [[false], [false]],
        ]
        #expect(throws: SnapshotParseError.self) { try ChromiumSnapshotParser.parse(fewerWindows, browser: .chrome) }
    }

    @Test(arguments: [
        ScriptValue.null,
        ScriptValue.text("hello"),
        ScriptValue.list([]),
        ScriptValue.list([.text("something-else"), [], []]),
        ScriptValue.list([.text(ChromiumScripts.snapshotMarker), [], [], []]),
        ScriptValue.list([.text(ChromiumScripts.snapshotMarker), [], "not a list"]),
    ])
    func repliesOfAnotherShapeAreRefused(reply: ScriptValue) {
        #expect(throws: SnapshotParseError.self) { try ChromiumSnapshotParser.parse(reply, browser: .chrome) }
    }

    @Test func boundsThatAreNotARectangleGiveNoFrame() throws {
        var odd = work
        odd.bounds = [1, 2, 3]
        let snapshot = try ChromiumSnapshotParser.parse(chromiumReply([odd]), browser: .chrome).snapshot
        #expect(snapshot.windows[0].frame == nil)
        #expect(ChromiumSnapshotParser.frame(from: [10, 10, 5, 5]) == nil)
        #expect(ChromiumSnapshotParser.frame(from: [-100.0, 20, 400, 300]) == WindowFrame(x: -100, y: 20, width: 500, height: 280))
    }

    @Test func fiveHundredTabsParseQuickly() throws {
        let tabs = (0..<500).map { ChromeTab(id: "\($0 + 1000)", title: "Tab \($0)", url: "https://example.com/\($0)") }
        let reply = chromiumReply([ChromeWindow(id: "1", index: 1, tabs: tabs)])
        let started = Date()
        var count = 0
        for _ in 0..<20 { count = try ChromiumSnapshotParser.parse(reply, browser: .chrome).snapshot.allTabs.count }
        let each = Date().timeIntervalSince(started) / 20
        #expect(count == 500)
        // A poll every second must stay far below 1% of a core (constitution 11): 10 ms would be 1%.
        #expect(each < 0.01, "parsing 500 tabs took \(each) s")
    }
}

@Suite("Chromium scripts")
struct ChromiumScriptsTests {
    private let scripts = ChromiumScripts(bundleIdentifier: "com.google.Chrome", timeout: 5)

    @Test func everyScriptGuardsAgainstStartingTheBrowserAndTimesOut() {
        let all = [
            scripts.snapshot,
            scripts.openTab(in: ChromiumObjectID("1", numeric: false), url: "https://example.com/", activate: true),
            scripts.openWindow(url: "https://example.com/", frame: nil, activate: false),
            scripts.focusTab(window: ChromiumObjectID("1", numeric: false), tab: ChromiumObjectID("2", numeric: false)),
            scripts.focusWindow(ChromiumObjectID("1", numeric: false)),
            scripts.closeTab(window: ChromiumObjectID("1", numeric: false), tab: ChromiumObjectID("2", numeric: false)),
            scripts.closeWindow(ChromiumObjectID("1", numeric: false)),
            scripts.navigate(window: ChromiumObjectID("1", numeric: false), tab: ChromiumObjectID("2", numeric: false), url: "https://example.com/"),
            scripts.setFrame(WindowFrame(x: 0, y: 0, width: 10, height: 10), of: ChromiumObjectID("1", numeric: false)),
        ]
        for script in all {
            #expect(script.source.hasPrefix("with timeout of 5 seconds\n"), "\(script.label)")
            #expect(script.source.contains("if application id \"com.google.Chrome\" is not running then return {\"not-running\"}"), "\(script.label)")
            #expect(script.source.hasSuffix("end timeout"), "\(script.label)")
            #expect(script.timeout == 5)
            // Constitution 12: never JavaScript, never page content.
            #expect(!script.source.lowercased().contains("javascript"), "\(script.label)")
            #expect(!script.source.contains("execute"), "\(script.label)")
        }
        #expect(scripts.snapshot.isReusable)
        #expect(all.dropFirst().allSatisfy { !$0.isReusable })
    }

    @Test func theSnapshotAsksContentOnlyOfOrdinaryWindows() {
        let source = scripts.snapshot.source
        // Of every window, only the mode and the position are read.
        #expect(source.contains("set allModes to mode of windows"))
        #expect(source.contains("set allIndexes to index of windows"))
        for property in ["id of tabs", "title of tabs", "URL of tabs", "loading of tabs", "bounds", "minimized", "active tab index"] {
            #expect(source.contains("\(property) of (every window whose mode is \"normal\")"), "\(property)")
        }
        #expect(!source.contains("URL of tabs of windows"))
        #expect(!source.contains("title of tabs of windows"))
        // No loop: the number of Apple Events does not grow with the number of tabs.
        #expect(!source.contains("repeat"))
    }

    // Incognito windows are never acted on, even by a caller that has guessed an id: every script
    // that names a window checks first that it is there and ordinary, before anything else names it.
    @Test func everyScriptThatNamesAWindowFirstChecksThatItIsThereAndOrdinary() throws {
        let window = ChromiumObjectID("101", numeric: false)
        let tab = ChromiumObjectID("12", numeric: false)
        let acting = [
            scripts.openTab(in: window, url: "https://example.com/", activate: true),
            scripts.openTab(in: window, url: "https://example.com/", activate: false),
            scripts.focusTab(window: window, tab: tab),
            scripts.focusWindow(window),
            scripts.closeTab(window: window, tab: tab),
            scripts.closeWindow(window),
            scripts.navigate(window: window, tab: tab, url: "https://example.org/"),
            scripts.setFrame(WindowFrame(x: 0, y: 0, width: 10, height: 10), of: window),
        ]
        let check = "if not ((exists window id \"101\") and (mode of window id \"101\" is \"normal\")) then return {\"no-window\"}"
        for script in acting {
            let source = script.source
            let first = try #require(source.range(of: "window id \"101\""), "\(script.label)")
            let guarded = try #require(source.range(of: check), "\(script.label)")
            // The first mention of the window is the one inside the check.
            #expect(guarded.lowerBound < first.lowerBound && first.upperBound <= guarded.upperBound, "\(script.label)")
        }
        // The same with ids written as numbers.
        let numeric = scripts.closeWindow(ChromiumObjectID("101", numeric: true)).source
        #expect(numeric.contains("if not ((exists window id 101) and (mode of window id 101 is \"normal\")) then return {\"no-window\"}"))
    }

    @Test func idsAreWrittenTheWayTheBrowserGaveThem() {
        #expect(ChromiumObjectID("123", numeric: false).literal == "\"123\"")
        #expect(ChromiumObjectID("123", numeric: true).literal == "123")
        // Anything that is not a plain number is always quoted, whatever the mode.
        #expect(ChromiumObjectID("12 of window 1", numeric: true).literal == "\"12 of window 1\"")
        #expect(ChromiumObjectID("1\" & (do shell script \"id\") & \"", numeric: true).literal
            == "\"1\\\" & (do shell script \\\"id\\\") & \\\"\"")
        #expect(ChromiumObjectID("", numeric: true).literal == "\"\"")
    }

    @Test func closingNamesTheTabByItsId() {
        let script = scripts.closeTab(window: ChromiumObjectID("101", numeric: false), tab: ChromiumObjectID("12", numeric: false))
        #expect(script.source.contains("close tab id \"12\" of window id \"101\""))
        #expect(script.source.contains("if not (exists tab id \"12\" of window id \"101\") then return {\"no-tab\"}"))
    }

    // Opera 141 makes the window but answers `make new window` with "AppleEvent handler failed"
    // (-10000). Only that error is caught, and only an ordinary window that was not there just before
    // is taken for the new one.
    @Test func aNewWindowThatIsMadeButNotHandedBackIsFoundAmongTheNewOrdinaryWindows() throws {
        let source = scripts.openWindow(url: "https://example.com/", frame: nil, activate: false).source
        let ids = try #require(source.range(of: "set priorWindowIDs to id of windows"))
        let make = try #require(source.range(of: "set newWindow to make new window"))
        #expect(ids.upperBound <= make.lowerBound, "the ids are read before the window is made")
        #expect(source.contains("on error number -10000"))
        #expect(!source.contains("on error\n"), "no other error is swallowed")
        #expect(source.contains("repeat with candidate in (every window whose mode is \"normal\")"))
        #expect(source.contains("if priorWindowIDs does not contain (id of candidate) then"))
        #expect(source.contains("if newWindow is missing value then return {\"no-window\"}"))
    }

    @Test func openingATabInTheBackgroundRestoresTheActiveTab() {
        let window = ChromiumObjectID("101", numeric: false)
        let background = scripts.openTab(in: window, url: "https://example.com/a?b=\"c\"", activate: false).source
        #expect(background.contains("make new tab at end of tabs of window id \"101\" with properties {URL:\"https://example.com/a?b=\\\"c\\\"\"}"))
        #expect(background.contains("set active tab index of window id \"101\" to previousIndex"))
        #expect(!background.contains("\t\tactivate"))
        let foreground = scripts.openTab(in: window, url: "https://example.com/", activate: true).source
        #expect(foreground.contains("set index of window id \"101\" to 1"))
        #expect(foreground.contains("\t\tactivate"))
        #expect(!foreground.contains("to previousIndex"))
    }
}
