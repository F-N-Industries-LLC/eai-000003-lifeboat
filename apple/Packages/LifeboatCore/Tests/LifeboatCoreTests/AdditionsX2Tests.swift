import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// Reads the bookmarks and search-spaces expected files.
enum OtherImportExpectation {
    static func samples(_ folder: String, _ suffix: String) -> [String] {
        Fixtures.names(in: folder, suffix: suffix).filter { !$0.hasSuffix(".expected.json") }.map { String($0.dropLast(suffix.count)) }
    }

    static func rows(_ value: JSONValue?, space: Bool) -> [ArcImportedItem] {
        (value?.arrayValue ?? []).map {
            ArcImportedItem(space: space ? $0.path("space")?.stringValue : nil,
                            kind: ArcImportedItem.Kind(rawValue: $0.path("kind")?.stringValue ?? "") ?? .pin,
                            title: $0.path("title")?.stringValue ?? "", customTitle: $0.path("customTitle")?.stringValue,
                            url: $0.path("url")?.stringValue,
                            folderPath: ($0.path("folderPath")?.arrayValue ?? []).compactMap(\.stringValue))
        }
    }

    static func number(_ value: JSONValue?, _ key: String) -> Int { Int(value?.path(key)?.integerValue ?? -1) }

    /// The same rows with folder names compared without regard to case.
    static func folded(_ rows: [ArcImportedItem]) -> [ArcImportedItem] {
        rows.map { row in
            var row = row
            row.folderPath = row.folderPath.map { $0.lowercased() }
            row.arcId = nil
            return row
        }
    }
}

@Suite("X2 bookmarks HTML: fixtures")
struct BookmarksFixtureTests {
    static let samples = OtherImportExpectation.samples("bookmarks-html", ".html")

    @Test("Every bookmarks sample has an expected file")
    func everySampleIsCovered() {
        #expect(Self.samples.count == 16)
        let expected = Set(Fixtures.names(in: "bookmarks-html", suffix: ".expected.json").map { String($0.dropLast(".expected.json".count)) })
        #expect(expected == Set(Self.samples).union(["into-existing-space"]))
    }

    @Test("Every bookmarks sample reads to exactly its expected result", arguments: samples)
    func sample(_ name: String) throws {
        let expected = try Fixtures.json("bookmarks-html/\(name).expected.json")
        let data = try Fixtures.data("bookmarks-html/\(name).html")
        if let part = expected.path("error", "part")?.stringValue {
            #expect(name.hasPrefix("damaged-"))
            do {
                _ = try BookmarksHTMLParser.parse(data)
                Issue.record("\(name) was not refused")
            } catch {
                #expect(error.part?.rawValue == part)
                #expect(error.message.hasPrefix("Nothing was imported."))
            }
            return
        }
        let file = try BookmarksHTMLParser.parse(data)
        #expect(file.counts.folders == OtherImportExpectation.number(expected.path("counts"), "folders"))
        #expect(file.counts.pinnedTabs == OtherImportExpectation.number(expected.path("counts"), "pinnedTabs"))
        #expect(file.skipped.duplicates == OtherImportExpectation.number(expected.path("skipped"), "duplicates"))
        #expect(file.skipped.nonWeb == OtherImportExpectation.number(expected.path("skipped"), "nonWeb"))
        let rows = OtherImportExpectation.rows(expected.path("items"), space: false)
        #expect(file.items.count == rows.count)
        for (index, pair) in zip(file.items, rows).enumerated() { #expect(pair.0 == pair.1, "row \(index)") }

        // Into an empty Space the stored pinned zone is the same again, and a second import adds nothing.
        var document = LifeboatDocument()
        let space = Space(name: "Target", color: "#3B82F6", homeBrowser: .chrome, order: 1)
        document.spaces.append(space)
        let summary = ArcImporter.apply(file.result, defaultBrowser: .chrome, into: space.id, to: &document)
        #expect(ArcImporter.describe(document, space: space.id) == rows)
        #expect(summary.added == file.counts)
        #expect(BackupValidator.firstDanglingReference(in: document) == nil)
        let before = document
        #expect(ArcImporter.apply(file.result, defaultBrowser: .chrome, into: space.id, to: &document).added.isEmpty)
        #expect(document == before)
    }

    @Test("A file over 64 MB is refused by its size before it is read, and one of exactly 64 MB is read")
    func sizeLimit() throws {
        let folder = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let big = try paddedCopy(of: "bookmarks-html/chrome.html", toBytes: ImportLimits.maximumFileBytes + 1, padByte: 32,
                                 in: folder, named: "big.html")
        #expect(throws: SidebarImportError.unrecognised(kind: .bookmarks, part: .size, detail: "The file is \(ImportLimits.maximumFileBytes + 1) bytes long.")) {
            try BookmarksHTMLParser.read(big)
        }
        try FileManager.default.removeItem(at: big)
        let atLimit = try paddedCopy(of: "bookmarks-html/chrome.html", toBytes: ImportLimits.maximumFileBytes, padByte: 32,
                                     in: folder, named: "limit.html")
        let file = try BookmarksHTMLParser.read(atLimit)
        let expected = try Fixtures.json("bookmarks-html/chrome.expected.json")
        #expect(file.items == OtherImportExpectation.rows(expected.path("items"), space: false))
    }

    @Test("Into a Space that already holds some of it: duplicates are counted, a folder of the same name is reused, nothing existing changes")
    func intoExistingSpace() throws {
        let expected = try Fixtures.json("bookmarks-html/into-existing-space.expected.json")
        let sample = try unwrap(expected.path("sample")?.stringValue)
        let file = try BookmarksHTMLParser.parse(try Fixtures.data("bookmarks-html/\(sample)"))

        var document = LifeboatDocument()
        let space = Space(name: "Target", color: "#3B82F6", homeBrowser: .chrome, order: 1)
        document.spaces.append(space)
        // The existing rows, as items of that Space.
        var folders: [String: ItemID] = [:]
        var order = 1.0
        for row in OtherImportExpectation.rows(expected.path("existing"), space: false) {
            let parent = row.folderPath.last.flatMap { folders[$0] }
            let item = Item(spaceId: space.id, parentId: parent, kind: row.kind == .folder ? .folder : .pin, title: row.title,
                            url: row.url, order: order)
            order += 1
            if row.kind == .folder { folders[row.title] = item.id }
            document.items.append(item)
        }
        let existing = document.items

        let summary = ArcImporter.apply(file.result, defaultBrowser: .chrome, into: space.id, to: &document)
        #expect(summary.added.folders == OtherImportExpectation.number(expected.path("addedCounts"), "folders"))
        #expect(summary.added.pinnedTabs == OtherImportExpectation.number(expected.path("addedCounts"), "pinnedTabs"))
        #expect(file.skipped.duplicates + summary.alreadyPresentPinnedTabs == OtherImportExpectation.number(expected.path("skipped"), "duplicates"))
        let added = OtherImportExpectation.rows(expected.path("added"), space: false)
        // The summary lists the added rows in sidebar order, the expected file in file order.
        func sorted(_ rows: [ArcImportedItem]) -> [ArcImportedItem] {
            OtherImportExpectation.folded(rows).sorted { ($0.title, $0.url ?? "") < ($1.title, $1.url ?? "") }
        }
        #expect(sorted(summary.addedItems.map { var row = $0; row.space = nil; return row }) == sorted(added))
        // Each added row sits where the file puts it, in the reused folder where there is one.
        let stored = OtherImportExpectation.folded(ArcImporter.describe(document, space: space.id))
        for row in OtherImportExpectation.folded(added) { #expect(stored.contains(row), "\(row.title)") }
        let addedOrder = stored.filter { OtherImportExpectation.folded(added).contains($0) }
        let byFolder = Dictionary(grouping: OtherImportExpectation.folded(added), by: \.folderPath)
        for (path, rows) in byFolder { #expect(addedOrder.filter { $0.folderPath == path } == rows) }
        for item in existing { #expect(document.item(item.id) == item) }
        #expect(document.items.filter { $0.kind == .folder && $0.title.lowercased() == "work" }.count == 1)
        let before = document
        #expect(ArcImporter.apply(file.result, defaultBrowser: .chrome, into: space.id, to: &document).added.isEmpty)
        #expect(document == before)
    }
}

@Suite("X2 search-spaces: fixtures")
struct SearchSpacesFixtureTests {
    static let samples = OtherImportExpectation.samples("search-spaces", ".json")

    @Test("Every search-spaces sample has an expected file")
    func everySampleIsCovered() {
        #expect(Self.samples.count == 12)
        let expected = Set(Fixtures.names(in: "search-spaces", suffix: ".expected.json").map { String($0.dropLast(".expected.json".count)) })
        #expect(expected == Set(Self.samples))
    }

    @Test("Every search-spaces sample reads to exactly its expected result", arguments: samples)
    func sample(_ name: String) throws {
        let expected = try Fixtures.json("search-spaces/\(name).expected.json")
        let data = try Fixtures.data("search-spaces/\(name).json")
        if let part = expected.path("error", "part")?.stringValue {
            #expect(name.hasPrefix("damaged-"))
            do {
                _ = try SearchSpacesParser.parse(data)
                Issue.record("\(name) was not refused")
            } catch {
                #expect(error.part?.rawValue == part)
                #expect(error.message.hasPrefix("Nothing was imported."))
            }
            return
        }
        let result = try SearchSpacesParser.parse(data).result()
        let counts = expected.path("counts")
        #expect(result.counts == ArcImportCounts(spaces: OtherImportExpectation.number(counts, "spaces"),
                                                 folders: OtherImportExpectation.number(counts, "folders"),
                                                 pinnedTabs: OtherImportExpectation.number(counts, "pinnedTabs"),
                                                 favorites: OtherImportExpectation.number(counts, "favorites")))
        let skipped = expected.path("skipped")
        #expect(result.skipped.unpinnedTabs == OtherImportExpectation.number(skipped, "openTabs"))
        #expect(result.skipped.duplicates == OtherImportExpectation.number(skipped, "duplicates"))
        #expect(result.skipped.other == OtherImportExpectation.number(skipped, "other"))
        let spaces = (expected.path("spaces")?.arrayValue ?? []).map {
            [$0.path("name")?.stringValue, $0.path("color")?.stringValue, $0.path("icon")?.stringValue, $0.path("searchProfile")?.stringValue]
        }
        #expect(result.spaces.map { [$0.name, $0.color, $0.icon, $0.searchProfile] } == spaces)
        let rows = OtherImportExpectation.rows(expected.path("items"), space: true)
        #expect(result.items.count == rows.count)
        for (index, pair) in zip(result.items, rows).enumerated() { #expect(pair.0 == pair.1, "row \(index)") }

        var document = LifeboatDocument()
        _ = ArcImporter.apply(result, defaultBrowser: .chrome, to: &document)
        #expect(ArcImporter.describe(document) == rows)
        let before = document
        // The file has no ids, so a second import matches by name and address and adds nothing.
        #expect(ArcImporter.apply(result, defaultBrowser: .chrome, to: &document).added.isEmpty)
        #expect(document == before)
    }

    @Test("A file over 64 MB is refused by its size")
    func sizeLimit() throws {
        let folder = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let big = try paddedCopy(of: "search-spaces/simple.json", toBytes: ImportLimits.maximumFileBytes + 1, padByte: 32,
                                 in: folder, named: "big.json")
        do {
            _ = try SearchSpacesParser.read(big)
            Issue.record("not refused")
        } catch {
            #expect(error.part == .size)
        }
    }
}

/// The two imports through the model: the same preview, no-duplicates and nothing-changes-on-failure
/// rules as Arc import.
@MainActor
@Suite("X2 More ways in")
struct AdditionsX2Tests {
    @Test("A bookmarks file goes into the Space the user chose, after a preview; a second import adds nothing")
    func bookmarksIntoAChosenSpace() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        let model = harness.model
        let work = try model.createSpace(name: "Work", color: "#3B82F6", icon: nil, homeBrowser: .chrome)
        let file = Fixtures.url("bookmarks-html/chrome.html")
        let expected = try Fixtures.json("bookmarks-html/chrome.expected.json")

        guard case .preview(let preview) = await model.beginBookmarksImport(from: file) else {
            Issue.record("no preview: \(model.sidebarImport)")
            return
        }
        // The active Space is offered first; the user picks another.
        #expect(preview.targetSpace == model.activeSpaceID)
        model.setImportTargetSpace(work.id)
        guard case .preview(let chosen) = model.sidebarImport else { return }
        #expect(chosen.targetSpaceName == "Work")
        #expect(chosen.headline.hasSuffix(" into Work"))
        #expect(chosen.willAdd.pinnedTabs == OtherImportExpectation.number(expected.path("counts"), "pinnedTabs"))
        #expect(model.store.document.items.isEmpty)

        guard case .finished(let summary) = await model.confirmSidebarImport() else {
            Issue.record("did not finish: \(model.sidebarImport)")
            return
        }
        #expect(summary.spaceName == "Work")
        #expect(summary.headline.hasPrefix("Imported "))
        #expect(ArcImporter.describe(model.store.document, space: work.id) == OtherImportExpectation.rows(expected.path("items"), space: false))
        #expect(model.undoOffer?.title == "Import bookmarks into “Work”")

        // Again: the preview already says nothing would be added, and confirming adds nothing.
        guard case .preview(let again) = await model.beginBookmarksImport(from: file, into: work.id) else { return }
        #expect(!again.canImport)
        #expect(again.nothingNewNote != nil)
        let before = model.store.document.items
        guard case .finished(let second) = await model.confirmSidebarImport() else { return }
        #expect(second.added.isEmpty)
        #expect(model.store.document.items == before)

        // One Undo takes the first import back.
        try await model.undo()
        try await model.undo()
        #expect(model.store.document.items.isEmpty)
    }

    @Test("A damaged bookmarks or search-spaces file is refused with the part named, and nothing changes", arguments: [
        "bookmarks-html/damaged-chrome-json.html", "bookmarks-html/damaged-empty.html", "bookmarks-html/damaged-not-a-bookmarks-file.html",
        "search-spaces/damaged-newer-version.json", "search-spaces/damaged-no-spaces.json", "search-spaces/damaged-other-format.json",
        "search-spaces/damaged-profiles-not-a-list.json", "search-spaces/damaged-truncated.json",
    ])
    func damagedChangesNothing(_ path: String) async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        let model = harness.model
        _ = try model.addPinnedItem(url: "https://example.com/", title: "Example", inSpace: try unwrap(model.activeSpaceID))
        let before = model.store.document
        let onDisk = try Data(contentsOf: harness.store.documentURL)
        let stem = path.hasSuffix(".html") ? String(path.dropLast(".html".count)) : String(path.dropLast(".json".count))
        let expected = try Fixtures.json(stem + ".expected.json")
        let url = Fixtures.url(path)
        let state = path.hasSuffix(".html") ? await model.beginBookmarksImport(from: url) : await model.beginSearchSpacesImport(from: url)
        guard case .failed(let message, let part) = state else {
            Issue.record("\(path) was not refused: \(state)")
            return
        }
        #expect(part?.rawValue == expected.path("error", "part")?.stringValue)
        #expect(message.lowercased().contains(try unwrap(part).title.lowercased()))
        _ = await model.confirmSidebarImport()
        #expect(model.store.document == before)
        #expect(try Data(contentsOf: harness.store.documentURL) == onDisk)
    }

    @Test("A search-spaces file: Spaces with their profiles, a tick per Space, open tabs counted and not imported")
    func searchSpaces() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        let model = harness.model
        let expected = try Fixtures.json("search-spaces/two-profiles.expected.json")
        guard case .preview(let preview) = await model.beginSearchSpacesImport(from: Fixtures.url("search-spaces/two-profiles.json")) else {
            Issue.record("no preview: \(model.sidebarImport)")
            return
        }
        let names = (expected.path("spaces")?.arrayValue ?? []).compactMap { $0.path("name")?.stringValue }
        #expect(preview.spaces.map(\.name) == names)
        #expect(preview.spaces.map(\.sourceProfile) == (expected.path("spaces")?.arrayValue ?? []).map { $0.path("searchProfile")?.stringValue })
        #expect(preview.skipped.unpinnedTabs == OtherImportExpectation.number(expected.path("skipped"), "openTabs"))
        // Untick the last Space.
        model.setImportSpaceIncluded(preview.spaces.count - 1, false)
        guard case .preview(let fewer) = model.sidebarImport else { return }
        #expect(fewer.counts.spaces == preview.counts.spaces - 1)
        guard case .finished(let summary) = await model.confirmSidebarImport() else {
            Issue.record("did not finish: \(model.sidebarImport)")
            return
        }
        #expect(summary.added.spaces == preview.counts.spaces - 1)
        #expect(!model.spaces.contains { $0.name == names.last })
        #expect(model.session.allTabs.isEmpty)
        #expect(summary.notImported.contains { $0.hasPrefix("2 duplicates") })

        // A file with open tabs: they are counted, named in the summary, and never opened.
        _ = await model.beginSearchSpacesImport(from: Fixtures.url("search-spaces/simple.json"))
        guard case .finished(let simple) = await model.confirmSidebarImport() else { return }
        #expect(simple.skipped.unpinnedTabs == 2)
        #expect(simple.notImported.contains { $0.hasPrefix("2 open tabs") })
        #expect(model.session.allTabs.isEmpty)
    }

    @Test("With other imports switched off, both are refused and nothing changes")
    func switchedOff() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        try harness.model.setModule(.otherImports, enabled: false)
        guard case .failed(let message, _) = await harness.model.beginBookmarksImport(from: Fixtures.url("bookmarks-html/chrome.html")) else {
            Issue.record("not refused")
            return
        }
        #expect(message == LifeboatError.moduleDisabled(.otherImports).message)
        #expect(harness.model.store.document.items.isEmpty)
    }

    @Test("The import.bookmarks command asks the UI for a file")
    func command() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        try await harness.model.perform(CommandCatalog.ID.importBookmarks)
        #expect(harness.model.auxiliaryPanel == .bookmarksImport)
    }
}
