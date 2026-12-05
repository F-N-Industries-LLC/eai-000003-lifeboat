import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// Build document X6 and shared/schema/README.md, "Typing mistakes": one wrong, missing, extra or
/// swapped letter in a word of four letters or more still finds a result, ranked below exact
/// matches; a command runs on Return only when the whole phrase names it.
@Suite("X6 Command bar: typing mistakes and whole phrases")
struct AdditionsX6Tests {
    static func index(_ titles: [String]) -> CommandBarIndex {
        CommandBarIndex(openTabs: titles.enumerated().map { index, title in
            CommandBarIndex.Candidate(target: .tab(TabRef(browser: .chrome, windowID: "w1", id: "t\(index)")), title: title,
                                      subtitle: "https://example.com/\(index)")
        })
    }

    @Test("Each kind of single mistake is forgiven in a word of four letters or more", arguments: [
        "budgte", // two neighbours swapped
        "budgeet", // one letter too many
        "budgat", // one letter wrong
        "bugdet", // swapped in the middle
    ])
    func forgiven(_ typed: String) throws {
        let match = try unwrap(FuzzyMatcher.match(typed, title: "Q3 Budget", url: "https://docs.example.com/x"))
        #expect(match.isTypo)
        #expect(FuzzyMatcher.match(typed, title: "Q3 Budget", url: "", typos: false) == nil)
        let results = CommandBarEngine.search(typed, in: Self.index(["Q3 Budget", "Holiday photos"]), settings: Settings())
        #expect(results.first?.title == "Q3 Budget")
        #expect(results.first?.isTypoMatch == true)
    }

    @Test("A letter missing from what was typed is no mistake at all: the word is still in order, so it is an exact match")
    func missingLetterIsExact() throws {
        #expect(try unwrap(FuzzyMatcher.match("budgt", title: "Budget", url: "")).isTypo == false)
    }

    @Test("Short words, two mistakes, and a mistake that is not at a word start are not forgiven")
    func notForgiven() {
        #expect(FuzzyMatcher.match("bgdt", title: "Plan", url: "") == nil)
        #expect(FuzzyMatcher.match("tset", title: "Best", url: "") == nil)
        #expect(FuzzyMatcher.match("bdugte", title: "Budget", url: "") == nil)
        #expect(FuzzyMatcher.match("udgex", title: "Budget", url: "") == nil)
        #expect(FuzzyMatcher.match("zzzz", title: "Budget", url: "") == nil)
        // Three letters: never forgiven.
        #expect(FuzzyMatcher.match("bdu", title: "Bud", url: "") == nil)
    }

    @Test("A forgiven match ranks below every exact match, whatever their other qualities")
    func ranksBelowExact() throws {
        // "budget" is exact (scattered) in the second title, near (typo) in the first.
        let index = Self.index(["Bugdet notes", "b u d g e t scattered over a very long title indeed"])
        let results = CommandBarEngine.search("budget", in: index, settings: Settings())
        #expect(results.map(\.title).prefix(2) == ["b u d g e t scattered over a very long title indeed", "Bugdet notes"])
        #expect(results.first?.isTypoMatch == false)
        #expect(results.dropFirst().first?.isTypoMatch == true)
        // Several words: one forgiven word makes the whole row a forgiven match.
        let two = CommandBarEngine.search("q3 budgte", in: Self.index(["Q3 Budget", "Q3 notes budget"]), settings: Settings())
        #expect(two.first?.isTypoMatch == true || two.first?.title == "Q3 notes budget")
    }

    @Test("Switched off, typing mistakes find nothing")
    func switchedOff() {
        var settings = Settings()
        settings.commandBarTypos = false
        #expect(CommandBarEngine.search("budgte", in: Self.index(["Budget"]), settings: settings).filter { $0.section == .openTabs }.isEmpty)
    }

    static func actions() -> CommandBarIndex {
        let actions = CommandCatalog.standard.commands.map { command in
            CommandBarIndex.Candidate(target: .command(command.id), title: command.title, subtitle: command.category,
                                      shortcut: command.defaultShortcut, aliases: command.aliases)
        }
        return CommandBarIndex(openTabs: [], pinned: [], archive: [], actions: actions)
    }

    @Test("Return runs a command only when the whole phrase is its title or an alias, ignoring case and spaces")
    func wholePhrase() throws {
        let index = Self.actions()
        for phrase in ["open the archive", "  OPEN   the Archive ", "compact mode", "Recent tabs"] {
            let results = CommandBarEngine.search(phrase, in: index, settings: Settings())
            let selected = results[CommandBarEngine.defaultSelection(in: results, query: phrase)]
            #expect(selected.isWholeMatch, "\(phrase)")
            if case .command = selected.target {} else { Issue.record("\(phrase) did not select a command") }
        }
        // Partly typed, or misspelt: the command is offered, but Return does something else.
        for phrase in ["open the arch", "open the archvie", "compact"] {
            let results = CommandBarEngine.search(phrase, in: index, settings: Settings())
            #expect(results.contains { if case .command = $0.target { return true } else { return false } }, "\(phrase)")
            let selected = results[CommandBarEngine.defaultSelection(in: results, query: phrase)]
            #expect(!selected.isWholeMatch, "\(phrase)")
            if case .command = selected.target { Issue.record("\(phrase) selected a command") }
            #expect(selected.section == .web)
        }
        #expect(CommandBarEngine.phraseKey("  A   b\tC ") == "a b c")
        #expect(try unwrap(CommandCatalog.standard.command(CommandCatalog.ID.archiveOpen)).isNamed(by: " open the ARCHIVE "))
    }

    @Test("Typing mistakes keep every keystroke within 50 ms with 500 tabs and 10,000 archive entries")
    func performanceWithTypos() {
        let index = CommandBarEngineTests.largeIndex()
        var settings = Settings()
        settings.commandBarTypos = true
        let typed = ["budgte plannign", "relaese notse 4827", "arhcitecture reveiw", "xqzv wjkp", "meetign ntoes team",
                     "onbaording quartrely", "open the archvie"]
        var worst: Duration = .zero
        var slowest = ""
        let clock = ContinuousClock()
        for text in typed {
            var query = ""
            for character in text {
                query.append(character)
                var elapsed = Duration.seconds(1)
                for _ in 0..<3 {
                    elapsed = min(elapsed, clock.measure { _ = CommandBarEngine.search(query, in: index, settings: settings) })
                }
                if elapsed > worst {
                    worst = elapsed
                    slowest = query
                }
            }
        }
        #expect(worst < KeystrokeBudget.limit, "The slowest keystroke (\"\(slowest)\") took \(worst)")
        let found = CommandBarEngine.search("relaese notse 4827", in: index, settings: settings)
        #expect(found.first { $0.section == .archive }?.title == "Release Notes 4827 for team 17")
    }
}

@MainActor
@Suite("X6 Command bar through the model")
struct AdditionsX6ModelTests {
    @Test("A misspelt command is offered but Return does not run it; the whole phrase runs it")
    func returnRunsOnlyWholePhrases() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        await model.openCommandBar()
        model.setCommandBarQuery("open the archvie")
        #expect(model.commandBar.results.contains { $0.target == .command(CommandCatalog.ID.archiveOpen) })
        #expect(model.commandNamedByQuery == nil)
        #expect(model.commandBar.selectedResult?.target != .command(CommandCatalog.ID.archiveOpen))

        model.setCommandBarQuery("Open the archive")
        #expect(model.commandNamedByQuery?.id == CommandCatalog.ID.archiveOpen)
        try await model.submitCommandBar()
        #expect(model.panel == .archive)

        // Once the user moves to a command, Return runs it whatever was typed.
        model.dismissPanel()
        await model.openCommandBar()
        model.setCommandBarQuery("open the arch")
        let row = try unwrap(model.commandBar.results.first { $0.target == .command(CommandCatalog.ID.archiveOpen) })
        model.selectCommandBarResult(id: row.id)
        try await model.submitCommandBar()
        #expect(model.panel == .archive)
    }

    @Test("A tab title with a typing mistake is found, and the setting turns it off")
    func typoFindsTab() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        await model.openCommandBar()
        model.setCommandBarQuery("budegt")
        #expect(model.commandBar.selectedResult?.title == "Q3 budget")
        #expect(model.commandBar.selectedResult?.isTypoMatch == true)
        try model.updateSettings("Typos") { $0.commandBarTypos = false }
        model.setCommandBarQuery("budegt")
        #expect(!model.commandBar.results.contains { $0.title == "Q3 budget" })
    }
}
