import Foundation
import Testing
@testable import BrowserDrivers

private func raw(_ id: String, _ tabs: [(String, String)], position: Int = 1) -> SafariRawWindow {
    SafariRawWindow(id: id, position: position, name: tabs.first?.1 ?? "", frame: nil, isMinimized: false,
                    currentTabIndex: 1, tabs: tabs.map { SafariRawWindow.Tab(url: $0.0, title: $0.1) })
}

private let a = ("https://a.example/", "A")
private let b = ("https://b.example/", "B")
private let c = ("https://c.example/", "C")
private let d = ("https://d.example/", "D")

@Suite("Safari private window markers")
struct SafariPrivateWindowMarkerTests {
    private let markers = SafariPrivateWindowMarkers.builtIn

    @Test(arguments: [
        "Private Browsing",
        "Private Browsing — Apple",
        "Private Browsing – Apple",
        "Private Browsing - Apple",
        "private browsing — apple",
        "Private Browsing: Start Page",
        "Private Browsing Is Locked",
        "Apple, Private Browsing",
        "  Private Browsing — Apple  ",
        "\u{200E}Private Browsing — Apple",
        "Navigation privée — Le Monde",
        "Privates Surfen – Tagesschau",
        "Privates Surfen",
        "Navegación privada — El País",
        "Anonymní procházení – Seznam",
        "Ιδιωτική περιήγηση",
    ])
    func recognised(name: String) {
        #expect(markers.matches(name))
    }

    @Test(arguments: [
        "",
        "Apple",
        "Start Page",
        "Untitled",
        "How to use Private Browsing in Safari",
        "Private Browsing101",
        "Private Browsingly",
        "Privates",
        "Navigation",
        "Le Monde — Actualités",
    ])
    func notRecognised(name: String) {
        #expect(!markers.matches(name))
    }

    @Test func theTableCoversSafarisLocalisations() {
        #expect(SafariPrivateWindowMarkers.builtInLocalisations.count >= 30)
        #expect(SafariPrivateWindowMarkers.builtInLocalisations.allSatisfy { !$0.title.isEmpty })
        #expect(markers.titles.contains("Private Browsing"))
        #expect(markers.exactNames.contains("Private Browsing Is Locked"))
        #expect(markers.patterns.contains(SafariPrivateWindowMarkers.Pattern(prefix: "Private Browsing \u{2014} ", suffix: "")))
        #expect(markers.patterns.contains(SafariPrivateWindowMarkers.Pattern(prefix: "", suffix: ", Private Browsing")))
        // Sorted, so the script text is the same every time and its compiled form can be reused.
        #expect(markers.titles == markers.titles.sorted())
        #expect(markers == SafariPrivateWindowMarkers(localisations: SafariPrivateWindowMarkers.builtInLocalisations.reversed()))
    }

    @Test func formatsAreTakenApart() {
        typealias Pattern = SafariPrivateWindowMarkers.Pattern
        #expect(SafariPrivateWindowMarkers.fill(format: "%@ — %@", firstWith: "Private") == Pattern(prefix: "Private — ", suffix: ""))
        #expect(SafariPrivateWindowMarkers.fill(format: "%1$@ – %2$@", firstWith: "Privat") == Pattern(prefix: "Privat – ", suffix: ""))
        // A language that puts the page title first.
        #expect(SafariPrivateWindowMarkers.fill(format: "%2$@ — %1$@", firstWith: "Private") == Pattern(prefix: "", suffix: " — Private"))
        // Direction marks around the placeholders are dropped.
        #expect(SafariPrivateWindowMarkers.fill(format: "\u{200F}%@ — %@\u{200F}", firstWith: "خاص") == Pattern(prefix: "خاص — ", suffix: ""))
        #expect(SafariPrivateWindowMarkers.fill(format: "%@", firstWith: "Private") == nil)
        #expect(SafariPrivateWindowMarkers.fill(format: "", firstWith: "Private") == nil)

        #expect(SafariPrivateWindowMarkers.split(format: "%@, Private Browsing") == Pattern(prefix: "", suffix: ", Private Browsing"))
        #expect(SafariPrivateWindowMarkers.split(format: "Privat: %@") == Pattern(prefix: "Privat: ", suffix: ""))
        #expect(SafariPrivateWindowMarkers.split(format: "%@") == nil)
        #expect(SafariPrivateWindowMarkers.split(format: " %@ ") == nil)
        #expect(SafariPrivateWindowMarkers.split(format: "no placeholder") == nil)
    }

    @Test func aRewordedMarkerInTheInstalledSafariIsPickedUp() throws {
        // A Safari whose strings say something the built-in table does not know.
        let resources = FileManager.default.temporaryDirectory.appendingPathComponent("lifeboat-\(UUID().uuidString)")
        let english = resources.appendingPathComponent("en.lproj")
        try FileManager.default.createDirectory(at: english, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: resources) }
        let strings: NSDictionary = [
            "Private Browsing (window title)": "Hidden Session",
            "Local tab groups display title": "%@ | %@",
            "%@, Private Browsing": "%@ (hidden)",
            "Private Browsing Is Locked": "Hidden Session Locked",
            "Something else": "Unrelated",
        ]
        try strings.write(to: english.appendingPathComponent("Localizable.strings"))
        try FileManager.default.createDirectory(at: resources.appendingPathComponent("Base.lproj"), withIntermediateDirectories: true)

        let found = SafariPrivateWindowMarkers.localisations(inResources: resources)
        #expect(found == [SafariPrivateWindowMarkers.Localisation(
            title: "Hidden Session", titleFormat: "%@ | %@", spokenFormat: "%@ (hidden)", locked: "Hidden Session Locked")])
        let merged = SafariPrivateWindowMarkers.builtIn.union(SafariPrivateWindowMarkers(localisations: found))
        #expect(merged.matches("Hidden Session | Bank"))
        #expect(merged.matches("Bank (hidden)"))
        #expect(merged.matches("Private Browsing — Bank"))
        #expect(!SafariPrivateWindowMarkers.builtIn.matches("Hidden Session | Bank"))
        #expect(SafariPrivateWindowMarkers.localisations(inResources: URL(fileURLWithPath: "/nonexistent")).isEmpty)
    }

    @Test func whateverSafariIsInstalledTheBuiltInMarkersStillApply() {
        let none = SafariPrivateWindowMarkers.installed(safariAt: nil)
        let missing = SafariPrivateWindowMarkers.installed(safariAt: URL(fileURLWithPath: "/nonexistent/Safari.app"))
        for markers in [none, missing] {
            #expect(markers.matches("Private Browsing — Apple"))
            #expect(markers.matches("Navigation privée"))
            #expect(!markers.matches("Apple"))
            #expect(Set(SafariPrivateWindowMarkers.builtIn.exactNames).isSubset(of: markers.exactNames))
        }
    }

    /// The check the snapshot script makes before it reads a window's tabs, run for real: the handler
    /// is cut out of the script and called with window names, with no application involved.
    @Test func theScriptsOwnCheckAgreesWithTheDriversCheck() async throws {
        let source = SafariScripts(bundleIdentifier: "com.apple.Safari", timeout: 5).snapshot(markers: markers).source
        let handler = try #require(source.components(separatedBy: "\n\nwith timeout").first)
        let lines = source.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let exact = try #require(lines.first { $0.hasPrefix("set exactNames to ") })
        let patterns = try #require(lines.first { $0.hasPrefix("set namePatterns to ") })
        let names = [
            "Private Browsing", "Private Browsing — Apple", "private browsing — apple", "Private Browsing - Apple",
            "Private Browsing: Start Page", "Private Browsing Is Locked", "Apple, Private Browsing",
            "Navigation privée — Le Monde", "Privates Surfen – Tagesschau", "Ιδιωτική περιήγηση",
            "Apple", "Start Page", "How to use Private Browsing in Safari", "Private Browsingly", "Le Monde — Actualités", "",
        ]
        let script = """
        \(handler)

        \(exact)
        \(patterns)
        set answers to {}
        repeat with candidate in {\(names.map(AppleScriptLiteral.string).joined(separator: ", "))}
        \tset end of answers to my lifeboatIsPrivate(contents of candidate, exactNames, namePatterns)
        end repeat
        set end of answers to my lifeboatIsPrivate(missing value, exactNames, namePatterns)
        return answers
        """
        let reply = try await AppleScriptRunner().run(BrowserScript(label: "markers", source: script, timeout: 10))
        let answers = try #require(reply.listValue).map { $0.boolValue ?? false }
        #expect(answers.count == names.count + 1)
        for (name, inScript) in zip(names, answers) {
            #expect(inScript == markers.matches(name), "\(name.debugDescription): script \(inScript)")
        }
        #expect(answers.last == false)
    }

    @Test func theDriversCheckIsTheBroaderOfTheTwo() {
        // A page whose own title merely begins with the marker is hidden by the driver's second check.
        // That errs towards hiding, on purpose.
        #expect(markers.matches("Private Browsing tips and tricks"))
        #expect(markers.matches("Private Browsing | Apple"))
    }
}

@Suite("Safari snapshot parsing")
struct SafariSnapshotParserTests {
    private let markers = SafariPrivateWindowMarkers.builtIn
    private let front = SafariWindow(id: 5, name: "B", bounds: [10, 30, 1210, 830], currentTab: 2, tabs: [
        SafariTab(url: "https://a.example/", title: "A"), SafariTab(url: "https://b.example/", title: "B"),
    ])
    private let back = SafariWindow(id: 7, name: "C", minimized: true, tabs: [SafariTab(url: "https://c.example/", title: "C")])
    private let hidden = SafariWindow(id: 9, name: "Private Browsing — Bank", tabs: [SafariTab(url: "https://bank.example/", title: "Bank")])

    @Test func readsWindowsAndTabs() throws {
        let windows = try #require(try SafariSnapshotParser.parse(safariReply([front, back]), markers: markers))
        #expect(windows == [
            SafariRawWindow(id: "5", position: 1, name: "B", frame: WindowFrame(x: 10, y: 30, width: 1200, height: 800),
                            isMinimized: false, currentTabIndex: 2, tabs: [
                                SafariRawWindow.Tab(url: "https://a.example/", title: "A"),
                                SafariRawWindow.Tab(url: "https://b.example/", title: "B"),
                            ]),
            SafariRawWindow(id: "7", position: 2, name: "C", frame: WindowFrame(x: 0, y: 25, width: 1280, height: 800),
                            isMinimized: true, currentTabIndex: 1, tabs: [SafariRawWindow.Tab(url: "https://c.example/", title: "C")]),
        ])
    }

    @Test func aPrivateWindowTheScriptLetThroughIsDroppedHere() throws {
        let reply = safariReply([hidden, front], filtering: false)
        #expect(String(describing: reply).contains("bank.example"))
        let windows = try #require(try SafariSnapshotParser.parse(reply, markers: markers))
        #expect(windows.map(\.id) == ["5"])
        // The private window is in front, so the ordinary one is second.
        #expect(windows[0].position == 2)
        #expect(!String(describing: windows).contains("bank"))
    }

    @Test func theScriptsFilterLeavesNothingOfAPrivateWindowInTheReply() {
        #expect(!String(describing: safariReply([hidden, front])).contains("bank"))
    }

    @Test func anEmptyTabHasNoAddress() throws {
        let window = SafariWindow(id: 5, name: "Untitled", tabs: [SafariTab(url: nil, title: "Untitled"), SafariTab(url: "https://a.example/", title: "A")])
        let windows = try #require(try SafariSnapshotParser.parse(safariReply([window]), markers: markers))
        #expect(windows[0].tabs.map(\.url) == ["", "https://a.example/"])
    }

    @Test func notRunningAndNoWindows() throws {
        #expect(try SafariSnapshotParser.parse(["not-running"], markers: markers) == nil)
        #expect(try SafariSnapshotParser.parse(safariReply([]), markers: markers) == [])
    }

    @Test func aTabThatClosedBetweenTwoEventsIsReportedAsInconsistent() {
        let reply: ScriptValue = [.text(SafariScripts.snapshotMarker), [[5, 1, "A", [0, 0, 10, 10], false, 1, ["https://a.example/", "https://b.example/"], ["A"]]]]
        do {
            _ = try SafariSnapshotParser.parse(reply, markers: markers)
            Issue.record("expected an error")
        } catch SnapshotParseError.inconsistent {
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test(arguments: [
        ScriptValue.null,
        ScriptValue.text("hello"),
        ScriptValue.list([]),
        ScriptValue.list([.text("lifeboat-safari-0"), []]),
        ScriptValue.list([.text(SafariScripts.snapshotMarker)]),
        ScriptValue.list([.text(SafariScripts.snapshotMarker), "rows"]),
        ScriptValue.list([.text(SafariScripts.snapshotMarker), [[5, 1, "A"]]]),
        ScriptValue.list([.text(SafariScripts.snapshotMarker), [[nil, 1, "A", [0, 0, 1, 1], false, 1, [], []]]]),
        ScriptValue.list([.text(SafariScripts.snapshotMarker), [[5, 1, "A", [0, 0, 1, 1], false, 1, "urls", []]]]),
    ])
    func repliesOfAnotherShapeAreRefused(reply: ScriptValue) {
        #expect(throws: SnapshotParseError.self) { try SafariSnapshotParser.parse(reply, markers: SafariPrivateWindowMarkers.builtIn) }
    }
}

@Suite("Safari tab ids")
struct SafariTabTrackerTests {
    @Test func idsAreHandedOutOnceAndKept() {
        var tracker = SafariTabTracker()
        #expect(tracker.assign([raw("1", [a, b, c])]) == [["s1", "s2", "s3"]])
        #expect(tracker.assign([raw("1", [a, b, c])]) == [["s1", "s2", "s3"]])
        #expect(tracker.location(of: "s2") == SafariTabTracker.Location(windowID: "1", index: 2, url: "https://b.example/"))
        #expect(tracker.location(of: "s9") == nil)
    }

    @Test func aTabDraggedAlongTheTabBarKeepsItsId() {
        var tracker = SafariTabTracker()
        _ = tracker.assign([raw("1", [a, b, c])])
        #expect(tracker.assign([raw("1", [c, a, b])]) == [["s3", "s1", "s2"]])
        #expect(tracker.location(of: "s3")?.index == 1)
        #expect(tracker.assign([raw("1", [a, c, b])]) == [["s1", "s3", "s2"]])
    }

    @Test func aTabThatGoesToAnotherAddressWhereItIsKeepsItsId() {
        var tracker = SafariTabTracker()
        _ = tracker.assign([raw("1", [a, b, c])])
        let elsewhere = ("https://elsewhere.example/page", "Elsewhere")
        #expect(tracker.assign([raw("1", [a, elsewhere, c])]) == [["s1", "s2", "s3"]])
        #expect(tracker.location(of: "s2")?.url == "https://elsewhere.example/page")
        // The first and the last tab too.
        #expect(tracker.assign([raw("1", [d, elsewhere, c])]) == [["s1", "s2", "s3"]])
        #expect(tracker.assign([raw("1", [d, elsewhere, b])]) == [["s1", "s2", "s3"]])
        // And a window with a single tab.
        var single = SafariTabTracker()
        _ = single.assign([raw("1", [a])])
        #expect(single.assign([raw("1", [b])]) == [["s1"]])
    }

    @Test func closingATabLeavesTheOthersAlone() {
        var tracker = SafariTabTracker()
        _ = tracker.assign([raw("1", [a, b, c])])
        #expect(tracker.assign([raw("1", [a, c])]) == [["s1", "s3"]])
        #expect(tracker.location(of: "s2") == nil)
        #expect(tracker.location(of: "s3") == SafariTabTracker.Location(windowID: "1", index: 2, url: "https://c.example/"))
        #expect(tracker.assign([raw("1", [c])]) == [["s3"]])
    }

    @Test func aNewTabGetsANewIdWhereverItOpens() {
        var tracker = SafariTabTracker()
        _ = tracker.assign([raw("1", [a, b])])
        #expect(tracker.assign([raw("1", [a, b, c])]) == [["s1", "s2", "s3"]])
        #expect(tracker.assign([raw("1", [a, d, b, c])]) == [["s1", "s4", "s2", "s3"]])
        // An id is never handed out twice, even after its tab has closed.
        #expect(tracker.assign([raw("1", [a])]) == [["s1"]])
        #expect(tracker.assign([raw("1", [a, b])]) == [["s1", "s5"]])
    }

    @Test func aTabMovedToAnotherWindowKeepsItsId() {
        var tracker = SafariTabTracker()
        #expect(tracker.assign([raw("1", [a, b, c]), raw("2", [d])]) == [["s1", "s2", "s3"], ["s4"]])
        #expect(tracker.assign([raw("1", [a, c]), raw("2", [d, b])]) == [["s1", "s3"], ["s4", "s2"]])
        #expect(tracker.location(of: "s2") == SafariTabTracker.Location(windowID: "2", index: 2, url: "https://b.example/"))
        // Dragged out into a window of its own.
        #expect(tracker.assign([raw("1", [a, c]), raw("2", [d]), raw("3", [b])]) == [["s1", "s3"], ["s4"], ["s2"]])
    }

    @Test func aWindowThatClosesTakesItsTabsWithIt() {
        var tracker = SafariTabTracker()
        _ = tracker.assign([raw("1", [a, b]), raw("2", [c])])
        #expect(tracker.assign([raw("1", [a, b])]) == [["s1", "s2"]])
        #expect(tracker.location(of: "s3") == nil)
    }

    @Test func twoTabsOnTheSameAddressAreToldApartByTitleWhenTheyMove() {
        var tracker = SafariTabTracker()
        let first = ("https://dup.example/", "First")
        let second = ("https://dup.example/", "Second")
        #expect(tracker.assign([raw("1", [a, first, second])]) == [["s1", "s2", "s3"]])
        #expect(tracker.assign([raw("1", [second, first, a])]) == [["s3", "s2", "s1"]])
    }

    @Test func theLimitTwoIdenticalTabsAreInterchangeable() {
        var tracker = SafariTabTracker()
        let same = ("https://dup.example/", "Same")
        _ = tracker.assign([raw("1", [same, same])])
        // One of them closes: one id survives, and it cannot be known which tab it was.
        let ids = tracker.assign([raw("1", [same])])
        #expect(ids.count == 1 && ids[0].count == 1)
        #expect(["s1", "s2"].contains(ids[0][0]))
    }

    @Test func aTabThatNavigatesWhileItsNeighbourClosesIsKeptOnlyIfItStayedOnItsSite() {
        var tracker = SafariTabTracker()
        _ = tracker.assign([raw("1", [a, b, c])])
        // b closed and c went to another page of the same site.
        #expect(tracker.assign([raw("1", [a, ("https://c.example/next", "C2")])]) == [["s1", "s3"]])
        // The limit: a closed and the last tab went to another site. Reported as closed and opened.
        #expect(tracker.assign([raw("1", [("https://z.example/", "Z")])]) == [["s4"]])
    }

    @Test func idsStartOverButAreNotReusedWhenSafariQuits() {
        var tracker = SafariTabTracker()
        _ = tracker.assign([raw("1", [a, b])])
        tracker.reset()
        #expect(tracker.location(of: "s1") == nil)
        // The same window id and the same pages after a restart are new tabs.
        #expect(tracker.assign([raw("1", [a, b])]) == [["s3", "s4"]])
    }

    @Test func emptyTabsAreNotConfusedAcrossWindows() {
        var tracker = SafariTabTracker()
        let blank = ("", "Untitled")
        #expect(tracker.assign([raw("1", [blank, a]), raw("2", [blank])]) == [["s1", "s2"], ["s3"]])
        // A new empty tab in window 2 while window 1's empty tab closes: not "the same tab, moved".
        #expect(tracker.assign([raw("1", [a]), raw("2", [blank, blank])]) == [["s2"], ["s3", "s4"]])
    }

    @Test func fiveHundredTabsAreTrackedQuickly() {
        var tracker = SafariTabTracker()
        let tabs = (0..<500).map { ("https://example.com/\($0)", "Tab \($0)") }
        _ = tracker.assign([raw("1", tabs)])
        var shuffled = tabs
        shuffled.swapAt(3, 400)
        shuffled.remove(at: 250)
        let started = Date()
        var ids: [[String]] = []
        for _ in 0..<20 {
            ids = tracker.assign([raw("1", shuffled)])
            _ = tracker.assign([raw("1", tabs)])
        }
        let each = Date().timeIntervalSince(started) / 40
        #expect(ids[0].count == 499)
        #expect(ids[0][3] == "s401" && ids[0][399] == "s4")
        #expect(each < 0.01, "tracking 500 tabs took \(each) s")
    }
}

@Suite("Safari scripts")
struct SafariScriptsTests {
    private let scripts = SafariScripts(bundleIdentifier: "com.apple.Safari", timeout: 5)

    private var all: [BrowserScript] {
        [
            scripts.snapshot(markers: .builtIn),
            scripts.openTab(inWindow: 5, url: "https://example.com/", activate: true),
            scripts.openWindow(url: "https://example.com/", frame: WindowFrame(x: 1, y: 2, width: 3, height: 4), activate: false),
            scripts.focusTab(windowID: 5, index: 2, expectedURL: "https://example.com/"),
            scripts.closeTab(windowID: 5, index: 2, expectedURL: "https://example.com/"),
            scripts.navigate(windowID: 5, index: 2, expectedURL: "https://example.com/", to: "https://example.org/"),
            scripts.focusWindow(5),
            scripts.closeWindow(5),
            scripts.setFrame(WindowFrame(x: 1, y: 2, width: 3, height: 4), ofWindow: 5),
        ]
    }

    @Test func everyScriptGuardsAgainstStartingSafariAndTimesOut() {
        for script in all {
            #expect(script.source.contains("with timeout of 5 seconds\n"), "\(script.label)")
            #expect(script.source.contains("if application id \"com.apple.Safari\" is not running then return {\"not-running\"}"), "\(script.label)")
            #expect(script.source.hasSuffix("end timeout"), "\(script.label)")
            #expect(script.timeout == 5)
        }
        #expect(all[0].isReusable)
        #expect(all.dropFirst().allSatisfy { !$0.isReusable })
    }

    // Constitution 12: no JavaScript through Apple Events, ever, and no page content.
    @Test func noScriptRunsJavaScriptOrReadsAPage() {
        for script in all {
            let source = script.source.lowercased()
            #expect(!source.contains("javascript"), "\(script.label)")
            #expect(!source.contains("do shell"), "\(script.label)")
            #expect(!source.contains("source of"), "\(script.label)")
            #expect(!source.contains("text of"), "\(script.label)")
        }
    }

    @Test func aWindowIsCheckedForPrivacyBeforeItsTabsAreRead() throws {
        let source = scripts.snapshot(markers: .builtIn).source
        let check = try #require(source.range(of: "if not my lifeboatIsPrivate(windowName, exactNames, namePatterns) then"))
        let read = try #require(source.range(of: "URL of tabs of w"))
        #expect(check.upperBound < read.lowerBound)
        #expect(source.components(separatedBy: "URL of tabs").count == 2)
        #expect(source.components(separatedBy: "name of tabs").count == 2)
        #expect(source.contains("\"Private Browsing\""))
        #expect(source.contains("{\"Private Browsing \u{2014} \", \"\"}"))
    }

    @Test func tabActionsCheckPositionAndAddressFirst() {
        for script in [all[3], all[4], all[5]] {
            let source = script.source
            #expect(source.contains("if not (exists window id 5) then return {\"no-window\"}"), "\(script.label)")
            #expect(source.contains("if (count of tabs of window id 5) < 2 then return {\"stale\"}"), "\(script.label)")
            #expect(source.contains("considering case"), "\(script.label)")
            #expect(source.contains("if currentURL is not \"https://example.com/\" then return {\"stale\"}"), "\(script.label)")
        }
        #expect(all[4].source.contains("close tab 2 of window id 5"))
        #expect(all[5].source.contains("set URL of tab 2 of window id 5 to \"https://example.org/\""))
        #expect(all[3].source.contains("set current tab of window id 5 to tab 2 of window id 5"))
    }

    @Test func technologyPreviewIsAddressedByItsOwnIdentifier() {
        let preview = SafariScripts(bundleIdentifier: "com.apple.SafariTechnologyPreview", timeout: 3)
        let source = preview.focusWindow(1).source
        #expect(source.contains("tell application id \"com.apple.SafariTechnologyPreview\""))
        #expect(source.contains("with timeout of 3 seconds"))
        #expect(!source.contains("com.apple.Safari\""))
    }
}
