import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// Fuzzy matching as shared/schema/README.md requires it, and the command bar's search built on it.
@Suite("Command bar engine")
struct CommandBarEngineTests {
    func score(_ query: String, _ title: String, _ url: String = "") -> Int? {
        FuzzyMatcher.score(query, title: title, url: url)
    }

    // MARK: The matching contract

    @Test("Every word of the query must be a subsequence of the title or of the address, ignoring case")
    func everyWordMustMatch() {
        #expect(score("q3 bud", "Q3 budget") != nil)
        #expect(score("Q3 BUD", "q3 budget") != nil)
        // Letters in order with gaps.
        #expect(score("qbdg", "Q3 budget") != nil)
        // One word in the title, the other in the address.
        #expect(score("budget docs", "Q3 budget", "https://docs.example.com/sheet") != nil)
        // A word that is in neither.
        #expect(score("q3 zebra", "Q3 budget", "https://docs.example.com/sheet") == nil)
        // The letters are there but not in this order.
        #expect(score("tegdub", "Q3 budget") == nil)
        // A word may not be put together from the title and the address.
        #expect(score("budgetdocs", "Q3 budget", "docs.example.com") == nil)
        // Nothing typed matches everything.
        #expect(score("", "Q3 budget") == 0)
        #expect(score("   ", "Q3 budget") == 0)
        #expect(score("a", "", "") == nil)
    }

    @Test("A query that is a subsequence in order ranks above items that only match scattered letters")
    func inOrderBeatsScattered() throws {
        let target = try unwrap(score("q3 bud", "Q3 budget", "https://docs.example.com/q3"))
        // The same letters, scattered through other words.
        let scattered = try unwrap(score("q3 bud", "Quarterly 3D build update", "https://example.com/quiz"))
        let alsoScattered = try unwrap(score("q3 bud", "Squad 3 hub: undo", "https://example.com/"))
        #expect(target > scattered)
        #expect(target > alsoScattered)
    }

    @Test("An exact substring ranks above a scattered subsequence")
    func substringBeatsSubsequence() throws {
        let substring = try unwrap(score("budget", "Annual budget plan"))
        let subsequence = try unwrap(score("budget", "Build a gadget today"))
        #expect(substring > subsequence)
        let inAddress = try unwrap(score("budget", "Sheet", "https://docs.example.com/budget"))
        #expect(inAddress > subsequence)
    }

    @Test("A match at the start of a word ranks above a match in the middle of one")
    func wordStartBeatsMidWord() throws {
        let wordStart = try unwrap(score("bud", "Q3 budget"))
        let midWord = try unwrap(score("bud", "Rosebud cottage"))
        #expect(wordStart > midWord)
        // The start of the whole title is the best place of all.
        let titleStart = try unwrap(score("bud", "Budget for Q3"))
        #expect(titleStart > wordStart)
        // Punctuation starts a word too.
        let afterSlash = try unwrap(score("bud", "", "https://example.com/budget"))
        let insideWord = try unwrap(score("bud", "", "https://example.com/rosebud"))
        #expect(afterSlash > insideWord)
    }

    @Test("Words in the order typed, a match in the title over one in the address, and the shorter title")
    func tieBreakers() throws {
        let inOrder = try unwrap(score("q3 budget", "Q3 budget"))
        let reversed = try unwrap(score("q3 budget", "Budget for Q3"))
        #expect(inOrder > reversed)
        let inTitle = try unwrap(score("lisbon", "Lisbon trip", "https://travel.example.org/t/1"))
        let inAddress = try unwrap(score("lisbon", "Trip", "https://travel.example.org/lisbon"))
        #expect(inTitle > inAddress)
        let short = try unwrap(score("mail", "Mail"))
        let long = try unwrap(score("mail", "Mail from the building committee about the roof"))
        #expect(short > long)
    }

    @Test("Characters outside ASCII match as whole characters")
    func otherScripts() {
        #expect(score("café", "Überraschung im Café") != nil)
        #expect(score("über", "Überraschung im Café") != nil)
        #expect(score("天気", "東京の天気予報") != nil)
        #expect(score("東予", "東京の天気予報") != nil)
        #expect(score("予東", "東京の天気予報") == nil)
        // "é" is two bytes; its second byte alone must not match another character's.
        #expect(score("é", "Über") == nil)
    }

    // MARK: Reading what was typed

    @Test("Typed text is an address when it looks like one, and a web search otherwise")
    func addressOrSearch() throws {
        let settings = Settings()
        func address(_ text: String) -> String? {
            if case .address(let url)? = AddressInput.resolve(text, settings: settings) { return url.absoluteString }
            return nil
        }
        func search(_ text: String) -> String? {
            if case .search(_, let url)? = AddressInput.resolve(text, settings: settings) { return url.absoluteString }
            return nil
        }
        #expect(address("https://example.com/a?b=c") == "https://example.com/a?b=c")
        #expect(address("example.com") == "https://example.com")
        #expect(address("  docs.example.co.uk/path?q=1#top ") == "https://docs.example.co.uk/path?q=1#top")
        #expect(address("localhost:3000/admin") == "http://localhost:3000/admin")
        #expect(address("192.168.1.10") == "http://192.168.1.10")
        #expect(address("intranet:8080") == "http://intranet:8080")
        #expect(search("q3 budget") == "https://www.google.com/search?q=q3%20budget")
        #expect(search("budget") == "https://www.google.com/search?q=budget")
        #expect(search("what is 1.5 + 2") != nil)
        #expect(search("version 2.0") != nil)
        #expect(search("3.14") != nil)
        #expect(search("ftp://files.example.com") != nil)
        #expect(search("C++ & Rust?") == "https://www.google.com/search?q=C%2B%2B%20%26%20Rust%3F")
        #expect(AddressInput.resolve("   ", settings: settings) == nil)

        var custom = Settings()
        custom.searchEngine = "https://duckduckgo.com/?q=%s"
        if case .search(let words, let url)? = AddressInput.resolve("sourdough", settings: custom) {
            #expect(words == "sourdough")
            #expect(url.absoluteString == "https://duckduckgo.com/?q=sourdough")
        } else {
            Issue.record("Expected a search")
        }
    }

    // MARK: The list

    func tab(_ number: Int, _ title: String, _ url: String, detail: String = "Work · Google Chrome") -> CommandBarIndex.Candidate {
        CommandBarIndex.Candidate(target: .tab(TabRef(browser: .chrome, windowID: "w1", id: "t\(number)")), title: title,
                                  subtitle: url, detail: detail)
    }

    func sampleIndex() -> CommandBarIndex {
        CommandBarIndex(
            openTabs: [
                tab(1, "Inbox", "https://mail.example.com/inbox"),
                tab(2, "Q3 budget", "https://docs.example.com/q3-budget"),
                tab(3, "Budget tracker board", "https://tracker.example.com/board/budget", detail: "Home · Safari"),
            ],
            pinned: [
                CommandBarIndex.Candidate(target: .item("item-1"), title: "Budget template", subtitle: "https://docs.example.com/template",
                                          detail: "Pinned in Work"),
                CommandBarIndex.Candidate(target: .item("item-2"), title: "Calendar", subtitle: "https://calendar.example.com/", detail: "Favorite"),
            ],
            archive: [
                CommandBarIndex.Candidate(target: .archiveEntry("entry-1"), title: "Budget 2025 retrospective",
                                          subtitle: "https://wiki.example.org/budget-2025", detail: "Work"),
                CommandBarIndex.Candidate(target: .archiveEntry("entry-2"), title: "Sourdough starter",
                                          subtitle: "https://recipes.example.net/starter", detail: "Home"),
            ],
            actions: [
                CommandBarIndex.Candidate(target: .command("archive.open"), title: "Open the archive", subtitle: "Archive",
                                          shortcut: Shortcut("Ctrl+Cmd+Y")),
                CommandBarIndex.Candidate(target: .command("sidebar.clear"), title: "Clear open tabs", subtitle: "Sidebar"),
                CommandBarIndex.Candidate(target: .space("space-budget"), title: "Switch to Budget planning", subtitle: "Spaces"),
            ])
    }

    @Test("Results come in the documented order: open tabs, favorites and pinned, archive, actions, then the web row")
    func sectionOrder() {
        let results = CommandBarEngine.search("budget", in: sampleIndex(), settings: Settings())
        #expect(results.map(\.section) == [.openTabs, .openTabs, .pinned, .archive, .actions, .web])
        #expect(results.map(\.title) == ["Budget tracker board", "Q3 budget", "Budget template", "Budget 2025 retrospective",
                                         "Switch to Budget planning", "Search the web"])
        #expect(results.map(\.section) == results.map(\.section).sorted())
        #expect(results.last?.target == .searchWeb(query: "budget", url: URL(string: "https://www.google.com/search?q=budget")!))
        #expect(Set(results.map(\.id)).count == results.count)

        // A better match never jumps the queue: an archive entry that matches perfectly still
        // comes after an open tab that matches loosely.
        let loose = CommandBarEngine.search("starter", in: CommandBarIndex(
            openTabs: [tab(9, "Site map: restart error", "https://example.com/")],
            archive: [CommandBarIndex.Candidate(target: .archiveEntry("entry-2"), title: "Starter", subtitle: "https://recipes.example.net/")]),
            settings: Settings())
        #expect(loose.map(\.section) == [.openTabs, .archive, .web])
    }

    @Test("The last row is \"Open address\" for an address and \"Search the web\" for anything else")
    func webRow() {
        let address = CommandBarEngine.search("docs.example.com/q3", in: sampleIndex(), settings: Settings())
        #expect(address.last?.title == "Open address")
        #expect(address.last?.target == .openAddress(URL(string: "https://docs.example.com/q3")!))
        #expect(address.last?.returnHint == "Open in this Space")
        #expect(address.last?.alternateHint == "Open in a mini window")
        #expect(address.filter { $0.section == .web }.count == 1)

        let search = CommandBarEngine.search("how to bake bread", in: sampleIndex(), settings: Settings())
        #expect(search.map(\.title) == ["Search the web"])
        #expect(search.first?.subtitle == "how to bake bread")
    }

    @Test("With nothing typed every part lists its first rows in their own order, and there is no web row")
    func emptyQuery() {
        let results = CommandBarEngine.search("", in: sampleIndex(), settings: Settings())
        #expect(results.map(\.title) == ["Inbox", "Q3 budget", "Budget tracker board", "Budget template", "Calendar",
                                         "Budget 2025 retrospective", "Sourdough starter", "Open the archive", "Clear open tabs",
                                         "Switch to Budget planning"])
        let limited = CommandBarEngine.search("", in: sampleIndex(), settings: Settings(),
                                              limits: CommandBarLimits(openTabs: 2, pinned: 1, archive: 0, actions: 1))
        #expect(limited.map(\.title) == ["Inbox", "Q3 budget", "Budget template", "Open the archive"])
    }

    @Test("Each part keeps its best rows, and equal matches keep the order they were given in")
    func limitsAndTies() {
        var tabs: [CommandBarIndex.Candidate] = []
        for number in 0..<60 { tabs.append(tab(number, "Report \(number)", "https://reports.example.com/\(number)")) }
        tabs.append(tab(99, "Annual summary", "https://reports.example.com/report-archive"))
        let results = CommandBarEngine.search("report", in: CommandBarIndex(openTabs: tabs), settings: Settings())
        let rows = results.filter { $0.section == .openTabs }
        #expect(rows.count == CommandBarLimits.standard.openTabs)
        // Sixty equal title matches: the first twenty as given. The address-only match is weaker and is left out.
        #expect(rows.prefix(10).map(\.title) == (0..<10).map { "Report \($0)" })
        #expect(!rows.contains { $0.title == "Annual summary" })
        #expect(rows.map(\.score) == rows.map(\.score).sorted(by: >))
    }

    @Test("A row says what Return does, shows its shortcut, and reads well to VoiceOver")
    func rowDetails() throws {
        let results = CommandBarEngine.search("archive", in: sampleIndex(), settings: Settings())
        let action = try unwrap(results.first { $0.target == .command("archive.open") })
        #expect(action.returnHint == "Run")
        #expect(action.alternateHint == nil)
        #expect(action.shortcut?.description == "Ctrl+Cmd+Y")
        #expect(action.accessibilityLabel == "Open the archive, action, Control Command Y")

        let all = CommandBarEngine.search("", in: sampleIndex(), settings: Settings())
        let tabRow = try unwrap(all.first { $0.title == "Q3 budget" })
        #expect(tabRow.returnHint == "Switch to tab")
        #expect(tabRow.subtitle == "https://docs.example.com/q3-budget")
        #expect(tabRow.accessibilityLabel == "Q3 budget, open tab, Work · Google Chrome")
        #expect(try unwrap(all.first { $0.title == "Sourdough starter" }).returnHint == "Restore")
        #expect(try unwrap(all.first { $0.title == "Calendar" }).accessibilityLabel == "Calendar, pinned, Favorite")
        #expect(try unwrap(all.first { $0.title == "Switch to Budget planning" }).id == "space:space-budget")
    }

    // MARK: Performance (F7 requirement 6)

    static func largeIndex() -> CommandBarIndex {
        let subjects = ["budget", "roadmap", "invoice", "release notes", "design review", "holiday plans", "recipe",
                        "pull request", "meeting notes", "weekly report", "architecture", "onboarding"]
        let hosts = ["docs.example.com", "tracker.example.com", "mail.example.com", "wiki.example.org", "news.example.net"]
        var tabs: [CommandBarIndex.Candidate] = []
        for index in 0..<500 {
            let subject = subjects[index % subjects.count]
            tabs.append(CommandBarIndex.Candidate(
                target: .tab(TabRef(browser: index % 2 == 0 ? .chrome : .safari, windowID: "w\(index % 6)", id: "t\(index)")),
                title: "\(subject.capitalized) \(index): quarterly planning for team \(index % 17)",
                subtitle: "https://\(hosts[index % hosts.count])/workspace/\(index)/\(subject.replacingOccurrences(of: " ", with: "-"))?tab=\(index)",
                detail: "Work · Google Chrome"))
        }
        let archive = ArchiveStoreTests.manyEntries(10_000).map { entry in
            CommandBarIndex.Candidate(target: .archiveEntry(entry.id), title: entry.title, subtitle: entry.url, detail: entry.spaceName)
        }
        let pinned = (0..<120).map { index in
            CommandBarIndex.Candidate(target: .item("item-\(index)"), title: "Pinned \(subjects[index % subjects.count]) \(index)",
                                      subtitle: "https://pins.example.com/\(index)", detail: "Pinned in Work")
        }
        let actions = CommandCatalog.standard.commands.map { command in
            CommandBarIndex.Candidate(target: .command(command.id), title: command.title, subtitle: command.category,
                                      shortcut: command.defaultShortcut)
        }
        return CommandBarIndex(openTabs: tabs, pinned: pinned, archive: archive, actions: actions)
    }

    @Test("Results update within 50 ms per keystroke with 500 tabs and 10,000 archive entries")
    func keystrokePerformance() {
        let index = Self.largeIndex()
        #expect(index.openTabCount == 500)
        #expect(index.archiveCount == 10_000)
        let settings = Settings()
        // Typed one letter at a time, as a person would, including words that match almost
        // everything, words that match nothing, and letters scattered through long titles.
        let typed = ["q3 budget planning", "release notes 4827", "wiki.example.org/items", "rdmp tm 12", "zzzz qqqq",
                     "e", "meeting notes for team", "docs.example.com", "pull request architecture review"]
        var worst: Duration = .zero
        var slowest = ""
        let clock = ContinuousClock()
        var keystrokes = 0
        for text in typed {
            var query = ""
            for character in text {
                query.append(character)
                var results: [CommandBarResult] = []
                // The best of three: what the search costs, not what else the machine was doing
                // while the other tests ran beside this one.
                var elapsed = Duration.seconds(1)
                for _ in 0..<3 {
                    elapsed = min(elapsed, clock.measure { results = CommandBarEngine.search(query, in: index, settings: settings) })
                }
                keystrokes += 1
                if elapsed > worst {
                    worst = elapsed
                    slowest = query
                }
                #expect(results.count <= 51)
            }
        }
        #expect(keystrokes > 100)
        #expect(worst < KeystrokeBudget.limit, "The slowest keystroke (\"\(slowest)\") took \(worst)")

        // And the answers are right, not just fast.
        let found = CommandBarEngine.search("release notes 4827", in: index, settings: settings)
        #expect(found.first { $0.section == .archive }?.title == "Release Notes 4827 for team 17")
        #expect(found.last?.title == "Search the web")
    }
}
