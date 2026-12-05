import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// Reads the fixtures' expected files into the importer's own types.
enum ArcExpectation {
    static func counts(_ value: JSONValue?) -> ArcImportCounts {
        func number(_ key: String) -> Int { Int(value?.path(key)?.integerValue ?? -1) }
        return ArcImportCounts(spaces: number("spaces"), folders: number("folders"), pinnedTabs: number("pinnedTabs"),
                               favorites: number("favorites"))
    }

    static func skipped(_ value: JSONValue?) -> ArcSkippedCounts {
        func number(_ key: String) -> Int { Int(value?.path(key)?.integerValue ?? -1) }
        return ArcSkippedCounts(unpinnedTabs: number("unpinnedTabs"), easels: number("easels"), boosts: number("boosts"),
                                splitViews: number("splitViews"), duplicates: number("duplicates"), other: number("other"))
    }

    static func spaces(_ value: JSONValue?) -> [ArcImportedSpace] {
        (value?.arrayValue ?? []).map {
            ArcImportedSpace(name: $0.path("name")?.stringValue ?? "", color: $0.path("color")?.stringValue ?? "",
                             icon: $0.path("icon")?.stringValue)
        }
    }

    static func items(_ value: JSONValue?) -> [ArcImportedItem] {
        (value?.arrayValue ?? []).map {
            ArcImportedItem(space: $0.path("space")?.stringValue,
                            kind: ArcImportedItem.Kind(rawValue: $0.path("kind")?.stringValue ?? "") ?? .pin,
                            title: $0.path("title")?.stringValue ?? "", customTitle: $0.path("customTitle")?.stringValue,
                            url: $0.path("url")?.stringValue,
                            folderPath: ($0.path("folderPath")?.arrayValue ?? []).compactMap(\.stringValue))
        }
    }

    /// Every sample: a `.json` file that is not itself an expectation.
    static let samples: [String] = Fixtures.names(in: "arc", suffix: ".json")
        .filter { !$0.hasSuffix(".expected.json") }
        .map { String($0.dropLast(".json".count)) }

    static func parse(_ sample: String) throws -> ArcSidebar {
        let expected = try Fixtures.json("arc/\(sample).expected.json")
        let boosts = expected.path("boostsFolder")?.stringValue.map { Fixtures.url("arc/\($0)") }
        return try ArcSidebarParser.parse(try Fixtures.data("arc/\(sample).json"), boostsFolder: boosts)
    }
}

/// Why the parser refuses a file, or nil when it accepts it.
func arcRefusal(_ data: Data) -> ArcImportError? {
    do {
        _ = try ArcSidebarParser.parse(data)
        return nil
    } catch {
        return error
    }
}

@Suite("Arc import: fixtures")
struct ArcFixtureTests {
    @Test("Every sample has an expected file and every expected file is used")
    func everySampleIsCovered() {
        #expect(ArcExpectation.samples.count == 17)
        let expected = Fixtures.names(in: "arc", suffix: ".expected.json").map { String($0.dropLast(".expected.json".count)) }
        #expect(Set(expected) == Set(ArcExpectation.samples).union(["acceptance-reimport"]))
    }

    @Test("Every sample imports to exactly its expected result", arguments: ArcExpectation.samples)
    func sample(_ name: String) throws {
        let expected = try Fixtures.json("arc/\(name).expected.json")
        let data = try Fixtures.data("arc/\(name).json")
        let boosts = expected.path("boostsFolder")?.stringValue.map { Fixtures.url("arc/\($0)") }

        if let part = expected.path("error", "part")?.stringValue {
            #expect(name.hasPrefix("damaged-"))
            let error = try unwrap(arcRefusal(data), "a refusal of \(name)")
            #expect(error.part?.rawValue == part)
            #expect(!error.message.isEmpty)
            return
        }

        let result = try ArcSidebarParser.parse(data, boostsFolder: boosts).result()
        #expect(result.counts == ArcExpectation.counts(expected.path("counts")))
        #expect(result.skipped == ArcExpectation.skipped(expected.path("skipped")))
        #expect(result.spaces == ArcExpectation.spaces(expected.path("spaces")))
        let items = ArcExpectation.items(expected.path("items"))
        #expect(result.items.count == items.count)
        for (index, pair) in zip(result.items, items).enumerated() {
            #expect(pair.0 == pair.1, "item \(index)")
        }

        // Applied to an empty Lifeboat, the stored sidebar is the same again, nesting and order included.
        var document = LifeboatDocument()
        let summary = ArcImporter.apply(result, defaultBrowser: .chrome, to: &document)
        #expect(ArcImporter.describe(document) == items)
        #expect(document.sortedSpaces.map { ArcImportedSpace(name: $0.name, color: $0.color, icon: $0.icon) } == result.spaces)
        #expect(summary.added == result.counts)
        #expect(summary.alreadyPresent == 0)
        #expect(BackupValidator.firstViolation(in: document.json) == nil)
        #expect(BackupValidator.firstDanglingReference(in: document) == nil)

        // Importing the same file again adds nothing.
        let before = document
        let again = ArcImporter.apply(result, defaultBrowser: .chrome, to: &document)
        #expect(again.added.isEmpty)
        #expect(document == before)
    }

    @Test("Without the Boosts folder the result is the same except that no Boosts are counted")
    func withoutBoostsFolder() throws {
        let expected = try Fixtures.json("arc/skipped-kinds.expected.json")
        let with = try ArcExpectation.parse("skipped-kinds").result()
        let without = try ArcSidebarParser.parse(try Fixtures.data("arc/skipped-kinds.json")).result()
        #expect(with.skipped.boosts == 2)
        #expect(without.skipped.boosts == 0)
        var adjusted = ArcExpectation.skipped(expected.path("skipped"))
        adjusted.boosts = 0
        #expect(without.skipped == adjusted)
        #expect(without.items == with.items)
        #expect(ArcSidebarParser.countBoosts(in: Fixtures.url("arc/skipped-kinds.boosts")) == 2)
    }

    @Test("The Boosts folder beside a chosen file is found without being asked for")
    func boostsFolderBesideFile() throws {
        let folder = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("StorableSidebar.json")
        try FileManager.default.copyItem(at: Fixtures.url("arc/skipped-kinds.json"), to: file)
        try FileManager.default.copyItem(at: Fixtures.url("arc/skipped-kinds.boosts"), to: folder.appendingPathComponent("Boosts"))
        #expect(try ArcImporter.read(file).result().skipped.boosts == 2)
    }

    @Test("Unticking a Space leaves it and everything counted for it out")
    func untick() throws {
        let sidebar = try ArcExpectation.parse("acceptance-3-spaces-40-pins")
        let all = sidebar.result()
        #expect(all.counts.headline == "3 Spaces, 40 pinned tabs")
        let two = sidebar.result(including: [0, 2])
        #expect(two.counts.spaces == 2)
        #expect(two.spaces == [all.spaces[0], all.spaces[2]])
        let dropped = all.spaces[1].name
        #expect(!two.items.contains { $0.space == dropped })
        #expect(two.counts.pinnedTabs == all.items.filter { $0.kind == .pin && $0.space != dropped }.count)
        #expect(two.counts.folders == all.items.filter { $0.kind == .folder && $0.space != dropped }.count)
        #expect(two.skipped.unpinnedTabs <= all.skipped.unpinnedTabs)
        let none = sidebar.result(including: [])
        #expect(none.counts.spaces == 0)
        #expect(none.counts.pinnedTabs == 0)
    }

    @Test("Favorites that do not fit the grid go to the first Space that is ticked")
    func overflowFollowsTheFirstTickedSpace() throws {
        let sidebar = try ArcExpectation.parse("favorites-overflow")
        #expect(sidebar.favorites.count > LifeboatDocument.maximumFavorites)
        let all = sidebar.result()
        #expect(all.counts.favorites == 12)
        #expect(all.items.filter { $0.kind == .favorite }.count == 12)
    }

    @Test("Re-import matches by Space name and address: only what is new is added")
    func reimportAddsOnlyWhatIsNew() throws {
        let expected = try Fixtures.json("arc/acceptance-reimport.expected.json")
        let first = try unwrap(expected.path("first")?.stringValue).replacingOccurrences(of: ".json", with: "")
        let second = try unwrap(expected.path("second")?.stringValue).replacingOccurrences(of: ".json", with: "")
        let after = try unwrap(expected.path("afterSecondImport")?.stringValue)

        var document = LifeboatDocument()
        _ = ArcImporter.apply(try ArcExpectation.parse(first).result(), defaultBrowser: .chrome, to: &document)
        let ids = Set(document.items.map(\.id))
        let summary = ArcImporter.apply(try ArcExpectation.parse(second).result(), defaultBrowser: .safari, to: &document)

        #expect(summary.added == ArcExpectation.counts(expected.path("addedCounts")))
        #expect(summary.addedItems == ArcExpectation.items(expected.path("added")))
        #expect(document.items.filter { !ids.contains($0.id) }.count == 2)
        #expect(ArcImporter.describe(document) == ArcExpectation.items(try Fixtures.json("arc/\(after)").path("items")))
        // The Spaces that were already there keep their settings.
        #expect(document.spaces.allSatisfy { $0.homeBrowser == .chrome })

        let third = ArcImporter.apply(try ArcExpectation.parse(second).result(), defaultBrowser: .chrome, to: &document)
        #expect(third.added.isEmpty)
        #expect(third.addedItems.isEmpty)
    }

    @Test("The summary names what could not be imported")
    func summaryNamesWhatWasSkipped() throws {
        var document = LifeboatDocument()
        let summary = ArcImporter.apply(try ArcExpectation.parse("skipped-kinds").result(), defaultBrowser: .chrome, to: &document)
        let text = summary.notImported.joined(separator: "\n")
        #expect(text.contains("6 unpinned tabs"))
        #expect(text.contains("4 Easels"))
        #expect(text.contains("2 Boosts"))
        #expect(text.contains("3 split views"))
        #expect(text.contains("7 other items"))
        #expect(summary.headline.hasPrefix("Imported "))
    }

    @Test("An existing favorite grid that is full sends new favorites to the first imported Space")
    func fullGrid() throws {
        var document = LifeboatDocument()
        for index in 0..<12 {
            document.items.append(Item(spaceId: nil, kind: .favorite, title: "F\(index)", url: "https://f\(index).example.net/", order: Double(index + 1)))
        }
        let result = try ArcExpectation.parse("simple").result()
        let favorites = result.items.filter { $0.kind == .favorite }
        #expect(favorites.count == 2)
        let summary = ArcImporter.apply(result, defaultBrowser: .chrome, to: &document)
        #expect(document.favorites.count == 12)
        #expect(summary.added.favorites == 0)
        let space = try unwrap(document.spaces.first)
        let pins = document.children(of: nil, in: space.id).filter { $0.kind == .pin }
        for favorite in favorites { #expect(pins.contains { $0.url == favorite.url }) }
    }
}
