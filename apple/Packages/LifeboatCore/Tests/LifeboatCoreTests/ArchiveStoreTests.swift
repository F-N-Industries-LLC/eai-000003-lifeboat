import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// The archive store: SQLite with full-text search, and the in-memory one that must agree with it.
@Suite("Archive store")
struct ArchiveStoreTests {
    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    func entry(_ title: String, _ url: String, space: (id: SpaceID, name: String)? = ("space-work", "Work"),
               browser: BrowserID? = .chrome, minutesAgo: Double = 0, reason: ArchiveReason = .auto,
               extra: JSONObject = [:]) -> ArchiveEntry {
        ArchiveEntry(title: title, url: url, spaceId: space?.id, spaceName: space?.name, browser: browser,
                     closedAt: Self.start.addingTimeInterval(-minutesAgo * 60), reason: reason, extra: extra)
    }

    func sampleEntries() -> [ArchiveEntry] {
        [
            entry("Q3 budget review", "https://docs.example.com/spreadsheets/q3-budget", minutesAgo: 5),
            entry("Budget meeting notes", "https://notes.example.com/meetings/41", minutesAgo: 50),
            entry("Sourdough starter", "https://recipes.example.net/bread/starter", space: ("space-home", "Home"),
                  browser: .safari, minutesAgo: 20, reason: .manual),
            entry("Flight to Lisbon", "https://travel.example.org/trips/lisbon?ref=mail", space: ("space-home", "Home"),
                  browser: .safari, minutesAgo: 30, reason: .clear),
            entry("An article from Slack", "https://news.example.com/2026/12/a-long-read", space: nil, minutesAgo: 10,
                  reason: .miniWindow),
            entry("100% of_the budget", "https://example.com/a_b%20c", minutesAgo: 40),
        ]
    }

    func bothStores() throws -> [(name: String, store: any ArchiveStore)] {
        [("SQLite", try SQLiteArchive(directory: temporaryDirectory())), ("in memory", InMemoryArchive())]
    }

    @Test("The archive file sits in the data directory and an entry keeps every field")
    func fileAndFields() async throws {
        let directory = temporaryDirectory()
        let archive = try SQLiteArchive(directory: directory)
        #expect(archive.url == directory.appendingPathComponent("archive.sqlite"))
        let original = entry("Q3 budget", "https://docs.example.com/q3", minutesAgo: 3, reason: .spaceDeleted,
                             extra: ["note": "kept", "nested": ["a": 1]])
        try await archive.add([original])
        let read = try unwrap(try await archive.entry(id: original.id))
        #expect(read == original)
        #expect(read.title == "Q3 budget")
        #expect(read.url == "https://docs.example.com/q3")
        #expect(read.spaceId == "space-work")
        #expect(read.spaceName == "Work")
        #expect(read.browser == .chrome)
        #expect(read.closedAt == original.closedAt)
        #expect(read.reason == .spaceDeleted)
        // Only this user can read the file.
        let mode = try FileManager.default.attributesOfItem(atPath: archive.url.path)[.posixPermissions] as? Int
        #expect(mode.map { $0 & 0o077 } == 0)
    }

    @Test("Adding twice does no harm, and removing ignores unknown ids")
    func addIsIdempotent() async throws {
        for (name, store) in try bothStores() {
            let entries = sampleEntries()
            try await store.add(entries)
            try await store.add(Array(entries.prefix(3)))
            #expect(try await store.count(ArchiveQuery()) == entries.count, "\(name)")
            try await store.remove(ids: [entries[0].id, "no-such-id"])
            #expect(try await store.count(ArchiveQuery()) == entries.count - 1, "\(name)")
            #expect(try await store.entry(id: entries[0].id) == nil, "\(name)")
        }
    }

    @Test("Entries come back newest first, and two closed at the same instant keep the later one first")
    func newestFirst() async throws {
        for (name, store) in try bothStores() {
            try await store.add(sampleEntries())
            let titles = try await store.allEntries().map(\.title)
            #expect(titles == ["Q3 budget review", "An article from Slack", "Sourdough starter", "Flight to Lisbon",
                               "100% of_the budget", "Budget meeting notes"], "\(name)")
            let first = entry("Same moment, first", "https://example.com/1", minutesAgo: 1)
            let second = entry("Same moment, second", "https://example.com/2", minutesAgo: 1)
            try await store.add([first])
            try await store.add([second])
            let top = try await store.search(ArchiveQuery(limit: 3)).map(\.title)
            #expect(top == ["Same moment, second", "Same moment, first", "Q3 budget review"], "\(name)")
        }
    }

    @Test("Search finds every word in the title or the address, ignoring case")
    func searchByText() async throws {
        for (name, store) in try bothStores() {
            try await store.add(sampleEntries())
            func titles(_ text: String, _ space: ArchiveSpaceFilter = .all) async throws -> [String] {
                try await store.search(ArchiveQuery(text: text, space: space)).map(\.title)
            }
            #expect(try await titles("budget") == ["Q3 budget review", "100% of_the budget", "Budget meeting notes"], "\(name)")
            #expect(try await titles("BUDGET q3") == ["Q3 budget review"], "\(name)")
            // In the address only.
            #expect(try await titles("lisbon?ref") == ["Flight to Lisbon"], "\(name)")
            #expect(try await titles("recipes.example") == ["Sourdough starter"], "\(name)")
            // A word in the title and another in the address.
            #expect(try await titles("flight travel.example.org") == ["Flight to Lisbon"], "\(name)")
            // Words shorter than the index's three letters still match.
            #expect(try await titles("q3") == ["Q3 budget review"], "\(name)")
            #expect(try await titles("to") == ["Flight to Lisbon"], "\(name)")
            // Characters that mean something to SQL or to the search syntax are plain text.
            #expect(try await titles("100%") == ["100% of_the budget"], "\(name)")
            #expect(try await titles("of_the") == ["100% of_the budget"], "\(name)")
            #expect(try await titles("a_b%20c") == ["100% of_the budget"], "\(name)")
            #expect(try await titles("\"budget\" OR").isEmpty, "\(name)")
            #expect(try await titles("budget*").isEmpty, "\(name)")
            #expect(try await titles("nothing-like-this").isEmpty, "\(name)")
            #expect(try await titles("   ").count == 6, "\(name)")
        }
    }

    @Test("Search can be limited to one Space, or to pages that had none")
    func filterBySpace() async throws {
        for (name, store) in try bothStores() {
            try await store.add(sampleEntries())
            let home = try await store.search(ArchiveQuery(space: .space("space-home"))).map(\.title)
            #expect(home == ["Sourdough starter", "Flight to Lisbon"], "\(name)")
            let workBudget = try await store.search(ArchiveQuery(text: "budget", space: .space("space-work"))).map(\.title)
            #expect(workBudget == ["Q3 budget review", "100% of_the budget", "Budget meeting notes"], "\(name)")
            #expect(try await store.search(ArchiveQuery(text: "budget", space: .space("space-home"))).isEmpty, "\(name)")
            #expect(try await store.search(ArchiveQuery(space: .noSpace)).map(\.title) == ["An article from Slack"], "\(name)")
            #expect(try await store.count(ArchiveQuery(space: .space("space-home"))) == 2, "\(name)")
            #expect(try await store.count(ArchiveQuery(text: "budget")) == 3, "\(name)")

            let facets = try await store.facets()
            #expect(facets.map(\.spaceId) == ["space-work", "space-home", nil], "\(name)")
            #expect(facets.map(\.count) == [3, 2, 1], "\(name)")
            #expect(facets.map(\.spaceName) == ["Work", "Home", nil], "\(name)")
        }
    }

    @Test("Results come in pages")
    func paging() async throws {
        for (name, store) in try bothStores() {
            try await store.add(sampleEntries())
            let all = try await store.allEntries().map(\.id)
            let firstPage = try await store.search(ArchiveQuery(limit: 4)).map(\.id)
            let secondPage = try await store.search(ArchiveQuery(limit: 4, offset: 4)).map(\.id)
            #expect(firstPage == Array(all.prefix(4)), "\(name)")
            #expect(secondPage == Array(all.dropFirst(4)), "\(name)")
        }
    }

    @Test("Retention removes what was closed before a date; clearing removes and returns everything")
    func purgeAndClear() async throws {
        for (name, store) in try bothStores() {
            let entries = sampleEntries()
            try await store.add(entries)
            let before = await store.revision()
            let purged = try await store.purge(closedBefore: Self.start.addingTimeInterval(-25 * 60))
            #expect(purged == 3, "\(name)")
            #expect(try await store.allEntries().map(\.title) == ["Q3 budget review", "An article from Slack", "Sourdough starter"], "\(name)")
            #expect(try await store.search(ArchiveQuery(text: "lisbon")).isEmpty, "\(name)")
            #expect(await store.revision() > before, "\(name)")
            #expect(try await store.purge(closedBefore: Self.start.addingTimeInterval(-25 * 60)) == 0, "\(name)")

            let removed = try await store.removeAll()
            #expect(Set(removed.map(\.id)) == Set(entries.filter { $0.closedAt >= Self.start.addingTimeInterval(-25 * 60) }.map(\.id)), "\(name)")
            #expect(try await store.count(ArchiveQuery()) == 0, "\(name)")
            #expect(try await store.search(ArchiveQuery(text: "budget")).isEmpty, "\(name)")
            // What was removed can be put back as it was.
            try await store.add(removed)
            #expect(try await store.search(ArchiveQuery(text: "sourdough")).map(\.title) == ["Sourdough starter"], "\(name)")
        }
    }

    @Test("The archive is still there, and still searchable, after Lifeboat restarts")
    func persistence() async throws {
        let directory = temporaryDirectory()
        let entries = sampleEntries()
        do {
            let archive = try SQLiteArchive(directory: directory)
            try await archive.add(entries)
        }
        let reopened = try SQLiteArchive(directory: directory)
        #expect(reopened.damagedCopy == nil)
        #expect(try await reopened.count(ArchiveQuery()) == entries.count)
        #expect(try await reopened.search(ArchiveQuery(text: "sourdough")).map(\.title) == ["Sourdough starter"])
        #expect(try await reopened.allEntries() == entries.sorted { $0.closedAt > $1.closedAt })
    }

    @Test("A damaged archive file is set aside, never deleted, and a fresh archive takes its place")
    func damagedFile() async throws {
        let directory = temporaryDirectory()
        let file = directory.appendingPathComponent(SQLiteArchive.fileName)
        try Data("this is not a database, it is a sentence that is long enough to look like one".utf8).write(to: file)
        let archive = try SQLiteArchive(directory: directory)
        let copy = try unwrap(archive.damagedCopy)
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent(copy).path))
        #expect(copy.hasPrefix("archive.damaged-"))
        #expect(try Data(contentsOf: directory.appendingPathComponent(copy)).starts(with: Data("this is not a database".utf8)))
        #expect(archive.recoveryMessage?.contains(copy) == true)
        try await archive.add(sampleEntries())
        #expect(try await archive.count(ArchiveQuery()) == 6)

        // The user is told once, through the model, and a sound archive says nothing.
        let model = try await MainActor.run { try LifeboatModel(directory: directory, drivers: [], environment: LifeboatEnvironment(pairingSocket: .disabled, housekeepingInterval: nil)) }
        #expect(await model.recoveryNotice == nil)
        let second = temporaryDirectory()
        try Data("neither is this one, however long it goes on for and whatever it says".utf8)
            .write(to: second.appendingPathComponent(SQLiteArchive.fileName))
        let recovered = try await MainActor.run { try LifeboatModel(directory: second, drivers: [], environment: LifeboatEnvironment(pairingSocket: .disabled, housekeepingInterval: nil)) }
        #expect(await recovered.recoveryNotice?.contains("archive.damaged-") == true)
        #expect(await recovered.recoveryNotice?.contains("a new one was started") == true)
    }

    @Test("An archive another process is holding is not taken for a damaged one: it is left alone and the error says so")
    func busyArchiveIsNotSetAside() async throws {
        let directory = temporaryDirectory()
        let file = directory.appendingPathComponent(SQLiteArchive.fileName)
        do {
            let archive = try SQLiteArchive(directory: directory)
            try await archive.add(sampleEntries())
        }
        // Another connection takes the database for itself, as a second copy of the app would
        // while it writes.
        var holder: SQLiteConnection? = try SQLiteConnection(path: file.path)
        try holder?.execute("PRAGMA locking_mode = EXCLUSIVE")
        try holder?.execute("BEGIN EXCLUSIVE")
        #expect(throws: ArchiveStoreError.self) { _ = try SQLiteArchive(directory: directory, busyTimeout: 0.05) }
        do {
            _ = try SQLiteArchive(directory: directory, busyTimeout: 0.05)
            Issue.record("A held archive opened.")
        } catch let error as ArchiveStoreError {
            guard case .busy = error else {
                Issue.record("Expected busy, got \(error)")
                return
            }
            #expect(error.description.contains("in use"))
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(!names.contains { $0.hasPrefix("archive.damaged-") })
        // Once the other one has let go (its connection closes), everything is still there.
        try holder?.execute("COMMIT")
        holder = nil
        let reopened = try SQLiteArchive(directory: directory)
        #expect(reopened.damagedCopy == nil)
        #expect(try await reopened.count(ArchiveQuery()) == 6)
    }

    @Test("The store that only writes still gets search through the adapter")
    func adapter() async throws {
        struct WriterOnly: ArchiveWriter {
            let inner = InMemoryArchive()
            func add(_ entries: [ArchiveEntry]) async throws { try await inner.add(entries) }
            func remove(ids: [String]) async throws { try await inner.remove(ids: ids) }
            func allEntries() async throws -> [ArchiveEntry] { try await inner.allEntries() }
        }
        let store = ArchiveWriterAdapter(WriterOnly())
        try await store.add(sampleEntries())
        #expect(try await store.search(ArchiveQuery(text: "budget q3")).map(\.title) == ["Q3 budget review"])
        #expect(try await store.facets().count == 3)
        #expect(await store.revision() == -1)
    }

    @Test("Non-Latin titles are found, in SQLite as in memory")
    func otherScripts() async throws {
        for (name, store) in try bothStores() {
            try await store.add([
                entry("Überraschung im Café", "https://beispiel.de/café", minutesAgo: 1),
                entry("東京の天気予報", "https://tenki.example.jp/tokyo", minutesAgo: 2),
                entry("Рецепт борща", "https://example.ru/borsch", minutesAgo: 3),
            ])
            #expect(try await store.search(ArchiveQuery(text: "天気予報")).count == 1, "\(name)")
            #expect(try await store.search(ArchiveQuery(text: "борща")).count == 1, "\(name)")
            #expect(try await store.search(ArchiveQuery(text: "café")).count == 1, "\(name)")
            #expect(try await store.search(ArchiveQuery(text: "tokyo")).count == 1, "\(name)")
        }
    }

    // MARK: Performance (F8 requirement 7, constitution: search over 10,000 entries well under 50 ms)

    static func manyEntries(_ count: Int) -> [ArchiveEntry] {
        let subjects = ["budget", "roadmap", "invoice", "release notes", "design review", "holiday plans", "recipe",
                        "pull request", "meeting notes", "weekly report", "architecture", "onboarding"]
        let hosts = ["docs.example.com", "tracker.example.com", "mail.example.com", "wiki.example.org", "news.example.net",
                     "shop.example.co.uk", "code.example.dev"]
        let spaces: [(SpaceID, String)?] = [("space-work", "Work"), ("space-home", "Home"), ("space-side", "Side project"), nil]
        return (0..<count).map { index in
            let subject = subjects[index % subjects.count]
            let host = hosts[(index / 3) % hosts.count]
            let space = spaces[index % spaces.count]
            return ArchiveEntry(title: "\(subject.capitalized) \(index) for team \(index % 37)",
                                url: "https://\(host)/items/\(index)/\(subject.replacingOccurrences(of: " ", with: "-"))?page=\(index % 9)",
                                spaceId: space?.0, spaceName: space?.1, browser: index % 2 == 0 ? .chrome : .safari,
                                closedAt: start.addingTimeInterval(-Double(index) * 60), reason: .auto)
        }
    }

    @Test("Searching 10,000 entries takes well under 50 ms")
    func searchPerformance() async throws {
        let archive = try SQLiteArchive(directory: temporaryDirectory())
        try await archive.add(Self.manyEntries(10_000))
        #expect(try await archive.count(ArchiveQuery()) == 10_000)
        #expect(archive.indexKind == .trigram)

        let queries: [ArchiveQuery] = [
            ArchiveQuery(text: "budget"),
            ArchiveQuery(text: "release notes 77"),
            ArchiveQuery(text: "tracker.example.com invoice"),
            ArchiveQuery(text: "q"),
            ArchiveQuery(text: "re", space: .space("space-home")),
            ArchiveQuery(text: "design review team 12", space: .space("space-work")),
            ArchiveQuery(text: "nothing-matches-this"),
            ArchiveQuery(text: "", space: .space("space-side")),
            ArchiveQuery(),
        ]
        // Once to warm the page cache, as the first search after launch would.
        for query in queries { _ = try await archive.search(query) }

        // The best of five for each query: what the search costs, not what else the machine was
        // doing while the other tests ran beside this one. The slowest query is what counts.
        var worst: Duration = .zero
        let clock = ContinuousClock()
        for query in queries {
            var best = Duration.seconds(1)
            for _ in 0..<5 {
                var found: [ArchiveEntry] = []
                let elapsed = try await clock.measure { found = try await archive.search(query) }
                best = min(best, elapsed)
                #expect(found.count <= query.limit)
            }
            worst = max(worst, best)
        }
        #expect(try await archive.search(ArchiveQuery(text: "budget")).count == 200)
        #expect(try await archive.count(ArchiveQuery(text: "budget")) == 834)
        #expect(try await archive.search(ArchiveQuery(text: "release notes 77")).allSatisfy { $0.title.lowercased().contains("release notes") })
        #expect(worst < .milliseconds(50), "The slowest search took \(worst)")
    }
}
