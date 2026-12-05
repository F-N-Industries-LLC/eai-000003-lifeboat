import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// Build document X9 items 2 (bookmarks and history), 5 (hand-off tabs) and 8 (the diagnostics log).
@MainActor
@Suite("X9 Bookmarks and history, hand-off tabs, diagnostics log")
struct AdditionsX9MoreTests {
    // MARK: Item 2: bookmarks and history in the command bar

    @Test("Item 2: off until turned on; then the paired extension's bookmarks and history follow the archive, and nothing is kept")
    func bookmarksAndHistory() async throws {
        let e6 = AcceptanceE6Tests()
        let pair = try await e6.paired()
        let model = pair.model
        model.externalSearchDelay = 0
        pair.ext.setSearchable("bookmarks.search", [
            ["title": "Recipe box", "url": "https://recipes.example.org/box"],
            ["title": "Not a page", "url": "javascript:void(0)"],
        ])
        pair.ext.setSearchable("history.search", [
            ["title": "Recipe from last week", "url": "https://food.example.net/old", "lastVisited": "2026-11-01T10:00:00Z"],
            ["title": "Recipe from today", "url": "https://food.example.net/new", "lastVisited": "2026-12-04T10:00:00Z"],
            ["title": "Recipe box again", "url": "https://recipes.example.org/box"],
        ])
        #expect(!model.settings.bookmarksInCommandBar && !model.settings.historyInCommandBar)
        #expect(model.externalSources.isAvailable)
        #expect(!model.externalSources.bookmarksEnabled)

        // Off: the extension is not asked.
        await model.openCommandBar()
        model.setCommandBarQuery("recipe")
        await model.awaitExternalResults()
        #expect(!model.commandBar.results.contains { $0.section == .bookmarks || $0.section == .history })
        #expect(pair.ext.commands(named: "bookmarks.search").isEmpty)
        model.closeCommandBar()

        try model.setBookmarksInCommandBar(true)
        try model.setHistoryInCommandBar(true)
        #expect(model.externalSources.bookmarksEnabled && model.externalSources.historyEnabled)
        let document = model.store.document
        let entries = await pair.harness.entries()
        await model.openCommandBar()
        model.setCommandBarQuery("recipe")
        await model.awaitExternalResults()
        let results = model.commandBar.results
        let bookmarks = results.filter { $0.section == .bookmarks }
        let history = results.filter { $0.section == .history }
        #expect(bookmarks.map(\.title) == ["Recipe box"])
        // Most recently visited first; an address already listed as a bookmark is not repeated.
        #expect(history.map(\.title) == ["Recipe from today", "Recipe from last week"])
        #expect(bookmarks.first?.detail == "Bookmark · Google Chrome")
        // After archive entries, before actions and the web row.
        let sections = results.map(\.section)
        #expect(sections == sections.sorted())
        #expect(pair.ext.commands(named: "bookmarks.search").last?["query"] as? String == "recipe")

        // Return opens it in this Space; Option+Return offers the other places.
        let row = try unwrap(bookmarks.first)
        model.selectCommandBarResult(id: row.id)
        #expect(try model.beginCommandBarOpenWith())
        model.cancelOpenWith()
        // Nothing that came back was kept.
        #expect(model.store.document == document)
        #expect(await pair.harness.entries() == entries)
        model.closeCommandBar()

        // The extension says the source is off there: the group stays empty.
        pair.ext.setUnsupported(["bookmarks.search", "history.search"])
        await model.openCommandBar()
        model.setCommandBarQuery("recipe box")
        await model.awaitExternalResults()
        #expect(!model.commandBar.results.contains { $0.section == .bookmarks || $0.section == .history })
    }

    @Test("Item 2: without a paired extension the switches say why they would do nothing")
    func notPaired() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        try harness.model.setBookmarksInCommandBar(true)
        #expect(!harness.model.externalSources.isAvailable)
        #expect(harness.model.externalSources.note?.contains("Pair one") == true)
        #expect(await harness.model.searchExternalSources("anything").isEmpty)
    }

    // MARK: Item 5: leftover hand-off tabs

    @Test("Item 5: a Zoom join link and the user's patterns are hand-off pages; broad patterns are refused")
    func patterns() throws {
        #expect(HandOffPatterns.isZoomJoin("https://zoom.us/j/1234567890"))
        #expect(HandOffPatterns.isZoomJoin("https://us02web.zoom.us/j/1234567890?pwd=abc"))
        #expect(HandOffPatterns.isZoomJoin("https://www.zoom.us/j/12345/"))
        #expect(!HandOffPatterns.isZoomJoin("https://zoom.us/j/abc"))
        #expect(!HandOffPatterns.isZoomJoin("https://zoom.us/signin"))
        #expect(!HandOffPatterns.isZoomJoin("https://notzoom.us/j/123"))
        #expect(!HandOffPatterns.isZoomJoin("zoommtg://zoom.us/join?confno=123"))
        #expect(HandOffPatterns.clean("https://www.Example.com/launch/*") == "example.com/launch/*")
        #expect(HandOffPatterns.clean("*.teams.example.com") == "teams.example.com")
        #expect(HandOffPatterns.clean("*") == nil)
        #expect(HandOffPatterns.clean("localhost") == nil)
        #expect(HandOffPatterns.clean("") == nil)
        #expect(HandOffPatterns.matches("example.com/launch/*", "https://app.example.com/launch/abc?x=1"))
        #expect(!HandOffPatterns.matches("example.com/launch/*", "https://example.com/other"))
        #expect(HandOffPatterns.matches("example.com", "https://example.com/anything"))
        #expect(!HandOffPatterns.matches("example.com", "https://example.org/"))
    }

    @Test("Item 5: off by default; when on, a hand-off tab is archived and closed 60 seconds after it opens")
    func handOffTabsClose() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        let clock = setup.harness.clock
        #expect(!model.settings.closeHandoffTabs)
        let early = try unwrap(setup.harness.chrome.simOpenTab(in: setup.workWindow.ref, title: "Join", url: "https://zoom.us/j/111", activate: false))
        await setup.harness.settle()
        clock.advance(120)
        await model.runHousekeeping()
        #expect(model.session.tab(early) != nil)
        #expect(model.handOffTabs.isEmpty)

        try model.setCloseHandOffTabs(true)
        try model.addHandOffPattern("https://www.Example.com/launch/*")
        #expect(model.handOffPatterns == ["example.com/launch/*"])
        #expect(throws: LifeboatError.self) { try model.addHandOffPattern("*") }
        let zoom = try unwrap(setup.harness.chrome.simOpenTab(in: setup.workWindow.ref, title: "Join meeting", url: "https://us02web.zoom.us/j/987654?pwd=x", activate: false))
        let launch = try unwrap(setup.harness.chrome.simOpenTab(in: setup.workWindow.ref, title: "Launching", url: "https://app.example.com/launch/abc", activate: false))
        let kept = try unwrap(setup.harness.chrome.simOpenTab(in: setup.workWindow.ref, title: "Kept", url: "https://zoom.us/j/222", activate: false))
        await setup.harness.settle()
        model.keepHandOffTab(kept)
        #expect(Set(model.handOffTabs.map(\.ref)) == [early, zoom, launch])
        let waiting = try unwrap(model.handOffTabs.first { $0.ref == zoom })
        #expect(waiting.closesAt == waiting.since.addingTimeInterval(60))

        clock.advance(59)
        #expect(await model.closeHandOffTabs().isEmpty)
        clock.advance(2)
        let closed = await model.closeHandOffTabs()
        await setup.harness.settle()
        #expect(Set(closed.map(\.tab.ref)) == [early, zoom, launch])
        #expect(model.session.tab(kept) != nil)
        let archived = await setup.harness.entries()
        #expect(Set(archived.map(\.url)) == ["https://zoom.us/j/111", "https://us02web.zoom.us/j/987654?pwd=x", "https://app.example.com/launch/abc"])
        #expect(model.handOffTabs.isEmpty)

        // The tab of a pinned item is never closed this way.
        _ = try model.addPinnedItem(url: "https://zoom.us/j/333", title: "Standup", inSpace: setup.work.id)
        let pin = try unwrap(model.store.document.items.first { $0.url == "https://zoom.us/j/333" })
        try await model.activateItem(pin.id)
        await setup.harness.settle()
        clock.advance(120)
        #expect(await model.closeHandOffTabs().isEmpty)
        #expect(model.session.tab(linkedTo: pin.id) != nil)
    }

    // MARK: Item 8: the diagnostics log

    @Test("Item 8: the log rotates, keeps a fixed number of files readable only by this user, and writes nothing when off")
    func rotation() throws {
        let folder = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = DiagnosticsLog(directory: folder, maximumBytes: 1024, keptFiles: 2)
        for index in 0..<200 { log.record(.commandRun, DiagnosticField(.count, .count(index))) }
        log.flush()
        #expect(log.fileURLs.count == 3)
        for url in log.fileURLs {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect((attributes[.size] as? NSNumber)?.intValue ?? 0 <= 1024 + 64)
            #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        }
        #expect(log.text().contains("logRotated"))
        #expect(log.text().contains("count=199"))
        log.clear()
        #expect(log.fileURLs.isEmpty)
        log.setEnabled(false)
        log.record(.appStarted)
        #expect(log.fileURLs.isEmpty)
        // A log with no folder keeps nothing.
        let none = DiagnosticsLog(directory: nil)
        none.record(.appStarted)
        #expect(none.text().isEmpty)
    }

    @Test("Item 8: values that start as strings are written only when they are known or have the shape of an id")
    func closedVocabulary() throws {
        let folder = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = DiagnosticsLog(directory: folder)
        log.setKnownCommands(["space.next"])
        log.record(.commandRun, DiagnosticField(.command, .command("space.next")))
        log.record(.commandRun, DiagnosticField(.command, .command("https://secret.example.com/")))
        log.record(.commandRun, DiagnosticField(.id, .recordID("3f2b6c1e-0d4a-4b8e-9c7f-1a2b3c4d5e6f")))
        log.record(.commandRun, DiagnosticField(.id, .recordID("Secret Title")))
        log.record(.browserConnected, DiagnosticField(.browser, .browser(BrowserID(rawValue: "secret-title"))))
        log.record(.errorShown, DiagnosticField(.kind, .code(DiagnosticCode(kindOf: LifeboatError.invalidAddress("https://secret.example.com/")))))
        log.record(.errorShown, DiagnosticField(.kind, .code(DiagnosticCode(kindOf: NSError(domain: "https://secret.example.com", code: 1)))))
        struct Wordy: Error, CustomStringConvertible { var description: String { "Secret Title at https://secret.example.com" } }
        log.record(.errorShown, DiagnosticField(.kind, .code(DiagnosticCode(kindOf: Wordy()))))
        let text = log.text()
        #expect(text.contains("command=space.next"))
        #expect(text.contains("command=unknown"))
        #expect(text.contains("id=3f2b6c1e-0d4a-4b8e-9c7f-1a2b3c4d5e6f"))
        #expect(text.contains("id=-"))
        #expect(text.contains("browser=other"))
        #expect(text.contains("kind=invalidAddress"))
        #expect(!text.lowercased().contains("secret"))
    }

    /// The marker every title, address and name in the next test carries.
    static let marker = "zqxmarker"

    @Test("Item 8: logging through every code path with marker titles and addresses leaves no marker, address or title in the log")
    func noAddressesOrTitles() async throws {
        let m = Self.marker
        let e6 = AcceptanceE6Tests()
        let pair = try await e6.paired()
        let model = pair.model
        let harness = pair.harness
        model.externalSearchDelay = 0

        // Names, titles and addresses that all carry the marker.
        let space = try model.createSpace(name: "Space \(m)", homeBrowser: .safari)
        try model.renameSpace(space.id, to: "Renamed \(m)")
        let folder = try model.createFolder(named: "Folder \(m)", in: nil, space: pair.work.id)
        let pin = try model.addPinnedItem(url: "https://\(m).example.com/pin?q=\(m)", title: "Pin \(m)", inSpace: pair.work.id, folder: folder.id)
        _ = try model.addFavorite(url: "https://fav.\(m).example.org/", title: "Favorite \(m)")
        try model.renameItem(pin.id, to: "Custom \(m)")
        _ = try model.addRule(RuleDraft(matchType: .hostIs, matchValue: "rule.\(m).example.com", destination: .space(space.id)))
        _ = try model.addRule(RuleDraft(matchType: .contains, matchValue: m, sourceApp: "App \(m)", destination: .miniWindow))
        try model.setMiniWindowEnabled(true)

        // Links from other apps, with and without a rule; the archive and Open With.
        _ = try await model.linkArrived("https://rule.\(m).example.com/page", from: SourceApp(identifier: "com.\(m).app", displayName: "App \(m)"))
        _ = try? await model.linkArrived("https://\(m).example.net/other?title=\(m)")
        _ = try? await model.openLink("https://\(m).example.net/third")
        _ = try await model.open(.address("https://open-with.\(m).example.com/"), with: .browser(.safari))
        // lifeboat:// links, accepted and refused.
        _ = try await model.openAppLink("lifeboat://space/Renamed%20\(m)")
        _ = try? await model.openAppLink("lifeboat://space/Missing%20\(m)")
        _ = try? await model.openAppLink("lifeboat://open?url=https%3A%2F%2F\(m).example.com%2F&space=Nowhere%20\(m)")
        _ = try await model.openAppLink("lifeboat://open?url=https%3A%2F%2Flink.\(m).example.com%2F")
        _ = try? await model.openAppLink("lifeboat://command/\(m)")
        // Errors shown to the user, with the marker in their words.
        await model.run { throw LifeboatError.invalidAddress("https://error.\(m).example.com/") }
        await model.run { throw LifeboatError.importFailed("Import of \(m) failed") }
        await model.run { _ = try model.renameItem(pin.id, to: "") }
        // Tabs: opened, closed by hand, selected and closed, cleared, auto-archived, hand-off.
        for index in 0..<7 {
            pair.ext.userOpensTab(in: pair.window.ref, title: "Tab \(m) \(index)", url: "https://tab\(index).\(m).example.com/?q=\(m)", activate: false)
        }
        #expect(await eventually { model.session.openTabs(in: pair.work.id).count >= 9 })
        try await model.activateSpace(pair.work.id)
        let order = model.tabOrder(in: pair.work.id)
        model.selectTab(order[order.count - 1])
        model.selectTab(order[order.count - 2], .toggle)
        _ = try await model.closeSelection()
        try await model.undo()
        if let request = try await model.requestClear() { _ = try await model.confirmClear(request) }
        try await model.undo()
        try model.setCloseHandOffTabs(true)
        try model.addHandOffPattern("handoff.\(m).example.com")
        pair.ext.userOpensTab(in: pair.window.ref, title: "Hand-off \(m)", url: "https://handoff.\(m).example.com/go", activate: false)
        #expect(await eventually { model.session.allTabs.contains { $0.url.contains("handoff.") } })
        harness.clock.advance(61)
        await model.runHousekeeping()
        try model.setSpaceArchivePeriod(pair.work.id, to: .hours12)
        harness.clock.advance(13 * 3600)
        await model.runHousekeeping()
        // Commands, from the command bar with a marker query, including one that fails.
        await model.openCommandBar()
        try model.setBookmarksInCommandBar(true)
        pair.ext.setSearchable("bookmarks.search", [["title": "Bookmark \(m)", "url": "https://bookmark.\(m).example.com/"]])
        model.setCommandBarQuery("bookmark \(m)")
        await model.awaitExternalResults()
        model.setCommandBarQuery("Open the archive")
        try await model.submitCommandBar()
        _ = try? await model.perform(CommandCatalog.ID.tabMoveToSpace, context: CommandContext(tab: TabRef(browser: .chrome, windowID: m, id: m), space: m))
        _ = try? await model.perform("\(m).command")
        // Imports: Arc, bookmarks and search-spaces, each finished and refused.
        let folderURL = temporaryDirectory()
        let arcFile = folderURL.appendingPathComponent("arc-\(m).json")
        let arc = """
        {"sidebar":{"containers":[{"global":{}},{"spaces":["S1",{"id":"S1","title":"Arc \(m)","containerIDs":["pinned","P1"]}],
        "items":["P1",{"id":"P1","childrenIds":["T1"],"data":{"itemContainer":{}}},"T1",{"id":"T1","parentID":"P1","title":"Arc tab \(m)",
        "data":{"tab":{"savedTitle":"Arc tab \(m)","savedURL":"https://arc.\(m).example.com/"}}}],"topAppsContainerIDs":[]}]}}
        """
        try Data(arc.utf8).write(to: arcFile)
        _ = await model.beginArcImport(from: .file(arcFile))
        _ = await model.confirmArcImport()
        let damaged = folderURL.appendingPathComponent("damaged-\(m).json")
        try Data("{\"\(m)\": [".utf8).write(to: damaged)
        _ = await model.beginArcImport(from: .file(damaged))
        let bookmarksFile = folderURL.appendingPathComponent("bookmarks-\(m).html")
        try Data("<!DOCTYPE NETSCAPE-Bookmark-file-1><DL><DT><H3>Folder \(m)</H3><DL><DT><A HREF=\"https://bm.\(m).example.com/\">BM \(m)</A></DL></DL>".utf8)
            .write(to: bookmarksFile)
        _ = await model.beginBookmarksImport(from: bookmarksFile, into: pair.work.id)
        _ = await model.confirmSidebarImport()
        _ = await model.beginBookmarksImport(from: damaged)
        _ = await model.beginSearchSpacesImport(from: damaged)
        _ = await model.beginSearchSpacesImport(from: Fixtures.url("search-spaces/simple.json"))
        _ = await model.confirmSidebarImport()
        // Backup out and back in, and a refused one.
        let backup = try await model.exportBackup()
        _ = model.beginBackupImport(data: backup, mode: .merge)
        _ = await model.confirmBackupImport()
        _ = model.beginBackupImport(data: Data("{\"\(m)\":1}".utf8), mode: .merge)
        // Pairing: a second extension asks and is declined; the first is unpaired.
        let other = FakeExtension(browser: harness.chrome)
        try other.connect(to: pair.path)
        #expect(await eventually { !model.pairing.requests.isEmpty })
        if let request = model.pairing.requests.first { try model.declinePairing(request.id) }
        if let known = model.pairing.knownPairs.first { await model.unpair(known.id) }
        // Browsers disconnected and connected again; then Lifeboat quits.
        try model.disconnectBrowser(.safari)
        await harness.settle()
        try await model.connectBrowser(.safari)
        await harness.settle()
        await model.shutDown()

        let text = model.diagnosticsLogText()
        let lowered = text.lowercased()
        #expect(!text.isEmpty)
        #expect(!lowered.contains(m), "the marker reached the log")
        #expect(!lowered.contains("example."), "an address reached the log")
        #expect(!lowered.contains("http"), "an address reached the log")
        // Every line is a time, an event from the list and key=value fields from the closed lists.
        let events = Set(DiagnosticEvent.allCases.map(\.rawValue))
        let keys = Set(DiagnosticKey.allCases.map(\.rawValue))
        var seen: Set<String> = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ")
            #expect(parts.count >= 2)
            #expect(LifeboatTime.parse(String(parts[0])) != nil)
            #expect(events.contains(String(parts[1])), "\(parts[1])")
            seen.insert(String(parts[1]))
            for field in parts.dropFirst(2) {
                let pair = field.split(separator: "=", maxSplits: 1)
                #expect(pair.count == 2 && keys.contains(String(pair[0])), "\(field)")
                #expect(pair.count == 2 && pair[1].allSatisfy { $0.isLetter || $0.isNumber || "-_.".contains($0) }, "\(field)")
            }
        }
        // The paths walked above really were logged.
        for event: DiagnosticEvent in [.appStopped, .browserConnected, .browserDisconnected, .linkRouted, .appLinkAccepted,
                                       .appLinkRefused, .openedWith, .tabsClosed, .tabsCleared, .autoArchiveRan, .handOffTabClosed,
                                       .importFinished, .importFailed, .backupExported, .backupImported, .pairingChanged,
                                       .externalSearch, .commandRun, .commandFailed, .undone, .errorShown] {
            #expect(seen.contains(event.rawValue), "\(event.rawValue) was never logged")
        }
        // The log is files in Logs/ inside the data folder, never anywhere else.
        let logURL = try unwrap(model.diagnosticsLogURL)
        #expect(logURL.deletingLastPathComponent().lastPathComponent == "Logs")
        #expect(logURL.path.hasPrefix(harness.directory.path))
        // Revealing it goes through the environment (the app shows the Finder there).
        var revealed: URL?
        model.environment.revealFile = { revealed = $0 }
        try await model.perform(CommandCatalog.ID.helpRevealLog)
        #expect(revealed == logURL)
    }

    @Test("Item 8: the log starts and stops with the app, and is switched off with its feature")
    func startStopAndSwitch() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        #expect(harness.model.diagnosticsLogText().contains("appStarted"))
        try harness.model.setModule(.diagnostics, enabled: false)
        let before = harness.model.diagnosticsLogText()
        await harness.model.run { throw LifeboatError.noCurrentTab }
        #expect(harness.model.diagnosticsLogText() == before)
        #expect(throws: LifeboatError.moduleDisabled(.diagnostics)) { try harness.model.revealDiagnosticsLog() }
        try harness.model.setModule(.diagnostics, enabled: true)
        harness.model.clearDiagnosticsLog()
        #expect(harness.model.diagnosticsLogText().isEmpty)
    }
}
