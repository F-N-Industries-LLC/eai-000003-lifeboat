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

    /// All seven numbers of an Arc file's `skipped`.
    static func skipped(_ value: JSONValue?) -> ArcSkippedCounts {
        func number(_ key: String) -> Int { Int(value?.path(key)?.integerValue ?? -1) }
        return ArcSkippedCounts(unpinnedTabs: number("unpinnedTabs"), easels: number("easels"), boosts: number("boosts"),
                                splitViews: number("splitViews"), duplicates: number("duplicates"), orphans: number("orphans"),
                                other: number("other"))
    }

    /// The Spaces exactly as the expected file gives them: name, colour, icon (without U+FE0F),
    /// Arc profile, Arc id and note.
    static func spaces(_ value: JSONValue?) -> [ArcImportedSpace] {
        (value?.arrayValue ?? []).map {
            ArcImportedSpace(name: $0.path("name")?.stringValue ?? "", color: $0.path("color")?.stringValue ?? "",
                             icon: $0.path("icon")?.stringValue, arcProfile: $0.path("arcProfile")?.stringValue,
                             arcId: $0.path("arcId")?.stringValue,
                             note: $0.path("note")?.stringValue.flatMap(ArcSpaceNote.init(rawValue:)))
        }
    }

    /// An imported Space in the form the expected files compare it in: the icon without U+FE0F.
    static func comparable(_ space: ArcImportedSpace) -> ArcImportedSpace {
        var space = space
        space.icon = space.comparableIcon
        return space
    }

    /// What a stored Space keeps of an imported one.
    static func stored(_ space: Space) -> ArcImportedSpace {
        ArcImportedSpace(name: space.name, color: space.color, icon: ImportText.comparableIcon(space.icon), arcId: ArcImporter.arcID(of: space))
    }

    static func stored(_ space: ArcImportedSpace) -> ArcImportedSpace {
        ArcImportedSpace(name: space.name, color: space.color, icon: space.comparableIcon, arcId: space.arcId)
    }

    static func items(_ value: JSONValue?) -> [ArcImportedItem] {
        (value?.arrayValue ?? []).map {
            ArcImportedItem(space: $0.path("space")?.stringValue,
                            kind: ArcImportedItem.Kind(rawValue: $0.path("kind")?.stringValue ?? "") ?? .pin,
                            title: $0.path("title")?.stringValue ?? "", customTitle: $0.path("customTitle")?.stringValue,
                            url: $0.path("url")?.stringValue,
                            folderPath: ($0.path("folderPath")?.arrayValue ?? []).compactMap(\.stringValue),
                            arcId: $0.path("arcId")?.stringValue)
        }
    }

    /// Every sample: a `.json` file that is not itself an expectation.
    static let samples: [String] = Fixtures.names(in: "arc", suffix: ".json")
        .filter { !$0.hasSuffix(".expected.json") }
        .map { String($0.dropLast(".json".count)) }

    /// The expected files that describe more than one sample, or a file each test makes for itself.
    static let expectationsWithoutSample: Set<String> = ["acceptance-reimport", "reimport-after-edits", "damaged-too-large"]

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

/// A copy of a fixture padded with one byte to an exact length, as the size-limit expectations
/// describe. Written in pieces, so the test never holds the whole file twice.
func paddedCopy(of fixture: String, toBytes length: Int, padByte: UInt8, in folder: URL, named name: String) throws -> URL {
    let url = folder.appendingPathComponent(name)
    let original = try Fixtures.data(fixture)
    #expect(original.count < length)
    FileManager.default.createFile(atPath: url.path, contents: original)
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.seekToEnd()
    let block = Data(repeating: padByte, count: 1 << 20)
    var remaining = length - original.count
    while remaining > 0 {
        let step = min(remaining, block.count)
        try handle.write(contentsOf: step == block.count ? block : block.prefix(step))
        remaining -= step
    }
    try handle.synchronize()
    return url
}

@Suite("Arc import: fixtures")
struct ArcFixtureTests {
    @Test("Every sample has an expected file and every expected file is used")
    func everySampleIsCovered() {
        #expect(ArcExpectation.samples.count == 24)
        let expected = Fixtures.names(in: "arc", suffix: ".expected.json").map { String($0.dropLast(".expected.json".count)) }
        #expect(Set(expected) == Set(ArcExpectation.samples).union(ArcExpectation.expectationsWithoutSample))
        // The three that were refused before the revision are samples that import now.
        #expect(ArcExpectation.samples.filter { $0.hasPrefix("lenient-") }.count == 3)
        #expect(ArcExpectation.samples.filter { $0.hasPrefix("damaged-") } == ["damaged-no-spaces", "damaged-truncated", "damaged-wrong-shape"])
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
        #expect(!name.hasPrefix("damaged-"))

        let result = try ArcSidebarParser.parse(data, boostsFolder: boosts).result()
        #expect(result.counts == ArcExpectation.counts(expected.path("counts")))
        #expect(result.skipped == ArcExpectation.skipped(expected.path("skipped")))
        // Icons are compared with every U+FE0F removed from the importer's value.
        #expect(result.spaces.map(ArcExpectation.comparable) == ArcExpectation.spaces(expected.path("spaces")))
        let items = ArcExpectation.items(expected.path("items"))
        #expect(result.items.count == items.count)
        for (index, pair) in zip(result.items, items).enumerated() {
            #expect(pair.0 == pair.1, "item \(index)")
        }
        // The counts equal the number of entries of each kind.
        #expect(result.counts.spaces == result.spaces.count)
        #expect(result.counts.folders == result.items.filter { $0.kind == .folder }.count)
        #expect(result.counts.pinnedTabs == result.items.filter { $0.kind == .pin }.count)
        #expect(result.counts.favorites == result.items.filter { $0.kind == .favorite }.count)
        // No imported address carries a user name or a password, and every one is http or https.
        for item in result.items {
            guard let url = item.url else { continue }
            #expect(ImportText.isImportable(url))
            #expect(ImportText.removingCredentials(url) == url)
        }

        // Applied to an empty Lifeboat, the stored sidebar is the same again, nesting and order
        // included, and every Space and item remembers its Arc id.
        var document = LifeboatDocument()
        let summary = ArcImporter.apply(result, defaultBrowser: .chrome, to: &document)
        #expect(ArcImporter.describe(document) == items)
        #expect(document.sortedSpaces.map(ArcExpectation.stored) == result.spaces.map(ArcExpectation.stored))
        #expect(document.sortedSpaces.map { ArcImporter.arcID(of: $0) } == result.spaces.map(\.arcId))
        #expect(document.spaces.allSatisfy { $0.extra["arcId"]?.stringValue?.isEmpty == false })
        #expect(document.items.allSatisfy { $0.extra["arcId"]?.stringValue?.isEmpty == false })
        #expect(summary.added == result.counts)
        #expect(summary.alreadyPresent == 0)
        #expect(BackupValidator.firstViolation(in: document.json) == nil)
        #expect(BackupValidator.firstDanglingReference(in: document) == nil)
        // The Arc id survives the backup file: it is an extra property the format keeps.
        let reread = try unwrap(LifeboatDocument(json: try unwrap(JSONValue.parse(JSONValue.object(document.json).serialized()).objectValue)))
        #expect(ArcImporter.describe(reread) == items)

        // Importing the same file again adds nothing.
        let before = document
        let again = ArcImporter.apply(result, defaultBrowser: .chrome, to: &document)
        #expect(again.added.isEmpty)
        #expect(document == before)
    }

    @Test("X1 item 7: a file over 64 MB is refused by its size before it is read, and one of exactly 64 MB imports")
    func sizeLimit() throws {
        let expected = try Fixtures.json("arc/damaged-too-large.expected.json")
        let limit = Int(try unwrap(expected.path("limitBytes")?.integerValue))
        #expect(limit == ImportLimits.maximumFileBytes)
        #expect(limit == 67_108_864)
        let from = try unwrap(expected.path("generate", "from")?.stringValue)
        let pad = UInt8(try unwrap(expected.path("generate", "padByte")?.integerValue))
        let refusedAt = Int(try unwrap(expected.path("generate", "refusedAtBytes")?.integerValue))
        let acceptedAt = Int(try unwrap(expected.path("generate", "acceptedAtBytes")?.integerValue))
        let acceptedExpected = try Fixtures.json("arc/\(try unwrap(expected.path("generate", "acceptedExpected")?.stringValue))")
        #expect(refusedAt == limit + 1)
        #expect(acceptedAt == limit)

        let folder = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        // One byte over: refused, and the part named is the size.
        let tooLarge = try paddedCopy(of: "arc/\(from)", toBytes: refusedAt, padByte: pad, in: folder, named: "too-large.json")
        #expect(ImportText.length(of: tooLarge) == refusedAt)
        do {
            _ = try ArcImporter.read(tooLarge)
            Issue.record("a file of \(refusedAt) bytes was not refused")
        } catch {
            #expect(error.part == .size)
            #expect(error.part?.rawValue == expected.path("error", "part")?.stringValue)
            #expect(error.message.hasPrefix("Nothing was imported."))
        }
        // The reader given the bytes themselves refuses them the same way, without parsing them.
        let bytes = try Data(contentsOf: tooLarge, options: .alwaysMapped)
        #expect(arcRefusal(bytes)?.part == .size)
        try FileManager.default.removeItem(at: tooLarge)

        // Exactly at the limit: imported, and equal to the sample's own expected result.
        let atLimit = try paddedCopy(of: "arc/\(from)", toBytes: acceptedAt, padByte: pad, in: folder, named: "at-limit.json")
        #expect(ImportText.length(of: atLimit) == acceptedAt)
        let result = try ArcImporter.read(atLimit).result()
        #expect(result.counts == ArcExpectation.counts(acceptedExpected.path("counts")))
        #expect(result.skipped == ArcExpectation.skipped(acceptedExpected.path("skipped")))
        #expect(result.spaces.map(ArcExpectation.comparable) == ArcExpectation.spaces(acceptedExpected.path("spaces")))
        #expect(result.items == ArcExpectation.items(acceptedExpected.path("items")))
    }

    @Test("X1 item 8: an icon written with U+FE0F and the same icon without it are one icon")
    func variationSelector() throws {
        let sidebar = try ArcExpectation.parse("space-appearance")
        let expected = ArcExpectation.spaces(try Fixtures.json("arc/space-appearance.expected.json").path("spaces"))
        let heart = try unwrap(sidebar.spaces.first { $0.space.name == "Heart" }?.space)
        let oldHeart = try unwrap(sidebar.spaces.first { $0.space.name == "Old heart" }?.space)
        #expect(heart.comparableIcon == expected.first { $0.name == "Heart" }?.icon)
        #expect(heart.comparableIcon == oldHeart.comparableIcon)
        #expect(heart.comparableIcon?.unicodeScalars.contains("\u{FE0F}") == false)
        #expect(ImportText.comparableIcon("\u{2764}\u{FE0F}") == "\u{2764}")
        #expect(ImportText.comparableIcon("symbol:star") == "symbol:star")
        #expect(ImportText.comparableIcon(nil) == nil)
        // A second import of a file whose only difference is the selector changes nothing.
        var document = LifeboatDocument()
        _ = ArcImporter.apply(sidebar.result(), defaultBrowser: .chrome, to: &document)
        let before = document
        var respelt = sidebar
        for index in respelt.spaces.indices {
            respelt.spaces[index].space.icon = respelt.spaces[index].space.comparableIcon
        }
        let again = ArcImporter.apply(respelt.result(), defaultBrowser: .chrome, to: &document)
        #expect(again.added.isEmpty)
        #expect(document == before)
    }

    @Test("X1 item 5: each Space says which Arc profile it is on, and favorites are taken profile by profile")
    func profiles() throws {
        let sidebar = try ArcExpectation.parse("favorites-two-profiles")
        let expected = try Fixtures.json("arc/favorites-two-profiles.expected.json")
        #expect(sidebar.spaces.map(\.space.arcProfile) == ArcExpectation.spaces(expected.path("spaces")).map(\.arcProfile))
        #expect(Set(sidebar.spaces.compactMap(\.space.arcProfile)).count == 2)
        #expect(sidebar.spaces.allSatisfy { $0.space.sourceProfile == $0.space.arcProfile })
        // With only the custom profile's Spaces ticked, its extra favorites still go to its first Space.
        let custom = sidebar.spaces.indices.filter { sidebar.spaces[$0].space.arcProfile != ArcSidebarParser.defaultProfileName }
        let onlyCustom = sidebar.result(including: Set(custom))
        #expect(onlyCustom.spaces.allSatisfy { $0.arcProfile != ArcSidebarParser.defaultProfileName })
        #expect(onlyCustom.counts.favorites == min(sidebar.favorites.count, LifeboatDocument.maximumFavorites))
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

    @Test("Favorites that do not fit the grid go to the first ticked Space of their own profile")
    func overflowFollowsTheFirstTickedSpace() throws {
        let sidebar = try ArcExpectation.parse("favorites-overflow")
        #expect(sidebar.favorites.count > LifeboatDocument.maximumFavorites)
        let all = sidebar.result()
        #expect(all.counts.favorites == 12)
        #expect(all.items.filter { $0.kind == .favorite }.count == 12)
        // With no Space ticked there is nowhere for the extras to go: they are counted, not lost silently.
        let none = sidebar.result(including: [])
        #expect(none.counts.favorites == 12)
        #expect(none.skipped.other == all.skipped.other + (sidebar.favorites.count - 12))
    }

    @Test("Re-import matches by Arc id, then by Space name and address: only what is new is added")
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

    /// Applies the edits of `reimport-after-edits.expected.json` to the records with those Arc ids.
    static func applyEdits(_ edits: [JSONValue], to document: inout LifeboatDocument) throws {
        for edit in edits {
            let arcId = try unwrap(edit.path("arcId")?.stringValue)
            switch edit.path("what")?.stringValue {
            case "space":
                let index = try unwrap(document.spaces.firstIndex { ArcImporter.arcID(of: $0) == arcId }, "the Space \(arcId)")
                document.spaces[index].name = try unwrap(edit.path("set", "name")?.stringValue)
            case "item":
                let index = try unwrap(document.items.firstIndex { ArcImporter.arcID(of: $0) == arcId }, "the item \(arcId)")
                if let title = edit.path("set", "title")?.stringValue { document.items[index].title = title }
                if let url = edit.path("set", "url")?.stringValue { document.items[index].url = url }
                if let custom = edit.path("set", "customTitle")?.stringValue { document.items[index].customTitle = custom }
                if let move = edit.path("moveTo") {
                    let spaceName = try unwrap(move.path("space")?.stringValue)
                    let space = try unwrap(document.spaces.first { $0.name == spaceName }, "the Space \(spaceName)")
                    #expect(move.path("folderPath")?.arrayValue?.isEmpty != false)
                    document.items[index].spaceId = space.id
                    document.items[index].parentId = nil
                    document.items[index].order = (document.children(of: nil, in: space.id).map(\.order).max() ?? 0) + 1
                }
            default:
                Issue.record("an edit this test does not know: \(edit)")
            }
        }
    }

    @Test("X1 item 9: after edits in Lifeboat, a second import still adds exactly the two new pins and every edit survives")
    func reimportAfterEdits() throws {
        let expected = try Fixtures.json("arc/reimport-after-edits.expected.json")
        let first = try unwrap(expected.path("first")?.stringValue).replacingOccurrences(of: ".json", with: "")
        let second = try unwrap(expected.path("second")?.stringValue).replacingOccurrences(of: ".json", with: "")
        let edits = try unwrap(expected.path("edits")?.arrayValue)
        #expect(edits.count == 5)

        var document = LifeboatDocument()
        _ = ArcImporter.apply(try ArcExpectation.parse(first).result(), defaultBrowser: .chrome, to: &document)
        try Self.applyEdits(edits, to: &document)
        #expect(BackupValidator.firstDanglingReference(in: document) == nil)
        let edited = document

        let summary = ArcImporter.apply(try ArcExpectation.parse(second).result(), defaultBrowser: .chrome, to: &document)
        #expect(summary.added == ArcExpectation.counts(expected.path("addedCounts")))
        #expect(summary.addedItems == ArcExpectation.items(expected.path("added")))
        // No second Work Space, no second Q3 folder, no second copy of an edited pin.
        #expect(document.spaces.count == edited.spaces.count)
        #expect(document.items.count == edited.items.count + 2)
        #expect(document.spaces.map(\.name).sorted() == edited.spaces.map(\.name).sorted())
        // Every edit still holds: each record that was there is exactly as the user left it.
        for space in edited.spaces { #expect(document.space(space.id) == space) }
        for item in edited.items { #expect(document.item(item.id) == item) }
        let arcIDs = document.items.compactMap { ArcImporter.arcID(of: $0) }
        #expect(Set(arcIDs).count == arcIDs.count)
        #expect(BackupValidator.firstViolation(in: document.json) == nil)
        #expect(BackupValidator.firstDanglingReference(in: document) == nil)

        // And a third import adds nothing.
        let before = document
        let third = ArcImporter.apply(try ArcExpectation.parse(second).result(), defaultBrowser: .chrome, to: &document)
        #expect(third.added.isEmpty)
        #expect(document == before)
    }

    @Test("A record imported before Arc ids were kept is matched by name and address, and then remembers its Arc id")
    func olderImportsLearnTheirArcIDs() throws {
        let result = try ArcExpectation.parse("acceptance-3-spaces-40-pins").result()
        var document = LifeboatDocument()
        _ = ArcImporter.apply(result, defaultBrowser: .chrome, to: &document)
        for index in document.spaces.indices { document.spaces[index].extra["arcId"] = nil }
        for index in document.items.indices { document.items[index].extra["arcId"] = nil }
        let counts = (document.spaces.count, document.items.count)

        let again = ArcImporter.apply(result, defaultBrowser: .chrome, to: &document)
        #expect(again.added.isEmpty)
        #expect((document.spaces.count, document.items.count) == counts)
        #expect(document.spaces.allSatisfy { ArcImporter.arcID(of: $0) != nil })
        #expect(document.items.allSatisfy { ArcImporter.arcID(of: $0) != nil })
        #expect(ArcImporter.describe(document) == result.items)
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

        // Items whose parent is not in the file are named too (X1 item 1).
        var second = LifeboatDocument()
        let lenient = ArcImporter.apply(try ArcExpectation.parse("lenient-missing-parent").result(), defaultBrowser: .chrome, to: &second)
        #expect(lenient.skipped.orphans == 3)
        #expect(lenient.notImported.contains { $0.hasPrefix("3 ") && $0.lowercased().contains("parent") })
    }

    @Test("X1 item 2: a Space whose pinned section the file does not name is imported empty, with a note")
    func spaceWithoutSections() throws {
        let sidebar = try ArcExpectation.parse("lenient-space-without-sections")
        let noted = sidebar.spaces.filter { $0.space.note == .noPinnedSection }
        #expect(noted.map(\.space.name) == ["Broken", "Half"])
        #expect(noted.allSatisfy { $0.items.isEmpty })
        #expect(ArcSpaceNote.noPinnedSection.message.contains("pinned"))
        var document = LifeboatDocument()
        let summary = ArcImporter.apply(sidebar.result(), defaultBrowser: .chrome, to: &document)
        #expect(document.spaces.count == 4)
        #expect(summary.added.spaces == 4)
    }

    @Test("X1 item 7: folders are followed to level 64 and no further, whatever the file holds")
    func depthGuard() throws {
        #expect(ImportLimits.arcWalkLevels == 64)
        let result = try ArcExpectation.parse("lenient-very-deep-folders").result()
        #expect(result.skipped.other >= 1)
        #expect(result.items.allSatisfy { $0.folderPath.count <= LifeboatDocument.maximumFolderDepth })
        // A chain far deeper than any sample, made here, neither crashes nor is refused.
        var items: [JSONValue] = []
        let pinned = "PINNED-ROOT"
        var parent = pinned
        var objects: [JSONValue] = [.object(["id": .string(pinned), "childrenIds": .array([.string("F0")]), "data": .object(["itemContainer": .object([:])])])]
        for level in 0..<5000 {
            let id = "F\(level)"
            objects.append(.object(["id": .string(id), "parentID": .string(parent), "title": .string("L\(level)"),
                                    "childrenIds": .array([.string("F\(level + 1)")]), "data": .object(["list": .object([:])])]))
            parent = id
        }
        for object in objects {
            items.append(object.path("id") ?? .null)
            items.append(object)
        }
        let space: JSONValue = .object(["id": "S1", "title": "Deep", "containerIDs": .array(["pinned", .string(pinned)])])
        let file: JSONValue = .object(["sidebar": .object(["containers": .array([
            .object(["global": .object([:])]),
            .object(["spaces": .array(["S1", space]), "items": .array(items), "topAppsContainerIDs": .array([])]),
        ])])])
        let deep = try ArcSidebarParser.parse(file.serialized()).result()
        #expect(deep.counts.spaces == 1)
        #expect(deep.counts.folders == LifeboatDocument.maximumFolderDepth)
        #expect(deep.skipped.other == 1)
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
