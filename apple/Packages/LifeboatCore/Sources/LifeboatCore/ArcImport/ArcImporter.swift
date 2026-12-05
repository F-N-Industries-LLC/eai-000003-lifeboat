import BrowserDriverKit
import Foundation

/// Where an Arc sidebar file comes from.
public enum ArcImportSource: Equatable, Sendable {
    /// Arc's own file, at the place Arc keeps it.
    case arcLibrary
    /// A file the user chose.
    case file(URL)
}

/// One Space of the file as the preview shows it: a tick box and a home browser (F2 requirements 2 to 4).
public struct ArcSpaceChoice: Identifiable, Equatable, Sendable {
    /// Position in the file.
    public var id: Int
    public var name: String
    public var color: String
    public var icon: String?
    public var folders: Int
    public var pinnedTabs: Int
    /// Unticked Spaces are left out.
    public var isIncluded: Bool
    public var homeBrowser: BrowserID
    /// True when a Space of this name is already in Lifeboat: the import adds to it and leaves its settings alone.
    public var alreadyExists: Bool
}

/// What the user sees before anything is written (F2 requirement 2).
public struct ArcImportPreview: Equatable, Sendable {
    public var source: ArcImportSource
    public var fileURL: URL
    public var spaces: [ArcSpaceChoice]
    /// The counts for the Spaces that are ticked.
    public var counts: ArcImportCounts
    /// What would not be imported, for the Spaces that are ticked.
    public var skipped: ArcSkippedCounts

    /// "3 Spaces, 40 pinned tabs".
    public var headline: String { counts.headline }
    public var canImport: Bool { !counts.isEmpty }
}

/// What an import did (F2 requirement 8).
public struct ArcImportSummary: Equatable, Sendable {
    /// What was added. Items that were already in Lifeboat are not counted.
    public var added: ArcImportCounts
    /// The items that were added, in sidebar order, in the shape of the fixtures.
    public var addedItems: [ArcImportedItem]
    /// Items of the file that were already in Lifeboat and were left as they are.
    public var alreadyPresent: Int
    public var skipped: ArcSkippedCounts

    /// One sentence for what was added: "Imported 3 Spaces, 40 pinned tabs, 8 folders."
    public var headline: String {
        guard !added.isEmpty else { return "Everything in this file was already in Lifeboat. Nothing was added." }
        var parts: [String] = []
        if added.spaces > 0 { parts.append(ArcImportCounts.plural(added.spaces, "Space", "Spaces")) }
        if added.pinnedTabs > 0 { parts.append(ArcImportCounts.plural(added.pinnedTabs, "pinned tab", "pinned tabs")) }
        if added.folders > 0 { parts.append(ArcImportCounts.plural(added.folders, "folder", "folders")) }
        if added.favorites > 0 { parts.append(ArcImportCounts.plural(added.favorites, "favorite", "favorites")) }
        return "Imported \(parts.joined(separator: ", "))."
    }

    /// One line for each kind of thing that could not be imported, each naming what and how many.
    public var notImported: [String] {
        var lines: [String] = []
        func add(_ count: Int, _ one: String, _ many: String, _ reason: String) {
            if count > 0 { lines.append("\(ArcImportCounts.plural(count, one, many)): \(reason)") }
        }
        add(skipped.unpinnedTabs, "unpinned tab", "unpinned tabs", "tabs that were only open in Arc are not imported.")
        add(skipped.easels, "Easel", "Easels", "Lifeboat has no Easels.")
        add(skipped.boosts, "Boost", "Boosts", "Arc Boosts cannot be converted. Recreate them in Lifeboat.")
        add(skipped.splitViews, "split view", "split views", "Arc split views are not imported.")
        add(skipped.duplicates, "duplicate", "duplicates", "the same address was already imported in the same place.")
        add(skipped.other, "other item", "other items", "notes, live folders and pages without a web address are not imported.")
        return lines
    }
}

/// Reads an Arc sidebar file and turns it into Lifeboat records. Opens no tabs and touches no browser.
public enum ArcImporter {
    /// Reads and parses a sidebar file, counting the Boosts folder beside it if there is one.
    public static func read(_ url: URL, boostsFolder: URL? = nil) throws(ArcImportError) -> ArcSidebar {
        guard FileManager.default.fileExists(atPath: url.path) else { throw ArcImportError.fileNotFound(url.path) }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ArcImportError.fileUnreadable(error.localizedDescription)
        }
        return try ArcSidebarParser.parse(data, boostsFolder: boostsFolder ?? self.boostsFolder(beside: url))
    }

    /// Arc keeps its Boosts in a folder next to the sidebar file.
    public static func boostsFolder(beside file: URL) -> URL? {
        let parent = file.deletingLastPathComponent()
        for name in ["Boosts", "boosts"] {
            let candidate = parent.appendingPathComponent(name, isDirectory: true)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory), isDirectory.boolValue {
                return candidate
            }
        }
        return nil
    }

    static func nameKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Adds what a file holds to a document. Anything already there is left exactly as it is, so
    /// importing the same file twice creates no duplicates (F2 requirement 6).
    ///
    /// - A Space matches an existing Space of the same name, ignoring case.
    /// - A favorite matches an existing favorite with the same normalised address.
    /// - A pinned tab matches a pinned tab with the same normalised address anywhere in its Space.
    /// - A folder matches a folder of the same name under the same parent.
    ///
    /// - Parameter homeBrowsers: the home browser for each new Space, by Space name; others get `defaultBrowser`.
    public static func apply(_ result: ArcImportResult, homeBrowsers: [String: BrowserID] = [:],
                             defaultBrowser: BrowserID, to document: inout LifeboatDocument) -> ArcImportSummary {
        var added = ArcImportCounts()
        var addedItems: [ArcImportedItem] = []
        var alreadyPresent = 0

        // Spaces.
        var spaceIDByName: [String: SpaceID] = [:]
        var existingSpaces: [String: SpaceID] = [:]
        for space in document.sortedSpaces where existingSpaces[nameKey(space.name)] == nil {
            existingSpaces[nameKey(space.name)] = space.id
        }
        for imported in result.spaces {
            let key = nameKey(imported.name)
            if let existing = existingSpaces[key] {
                spaceIDByName[imported.name] = existing
                alreadyPresent += 1
                continue
            }
            var space = Space(name: imported.name, color: imported.color, icon: imported.icon,
                              homeBrowser: homeBrowsers[imported.name] ?? defaultBrowser, order: document.nextSpaceOrder)
            space.archivePeriod = .hours12
            document.spaces.append(space)
            existingSpaces[key] = space.id
            spaceIDByName[imported.name] = space.id
            added.spaces += 1
        }

        // Favorites: the grid holds twelve. What does not fit is pinned in the first imported Space.
        var favoriteAddresses = Set(document.favorites.compactMap { $0.url.map(AddressNormalizer.normalize) })
        var favoriteCount = document.favorites.count
        var overflow: [ArcImportedItem] = []
        for imported in result.items where imported.kind == .favorite {
            guard let url = imported.url else { continue }
            let address = AddressNormalizer.normalize(url)
            if favoriteAddresses.contains(address) {
                alreadyPresent += 1
            } else if favoriteCount < LifeboatDocument.maximumFavorites {
                document.items.append(Item(spaceId: nil, kind: .favorite, title: imported.title, customTitle: imported.customTitle,
                                           url: url, order: document.nextItemOrder(space: nil, parent: nil, favorite: true)))
                favoriteAddresses.insert(address)
                favoriteCount += 1
                added.favorites += 1
                addedItems.append(imported)
            } else {
                overflow.append(imported)
            }
        }

        // Pinned zones, Space by Space, each folder followed by its contents.
        var pinnedAddresses: [SpaceID: Set<String>] = [:]
        var claimedFolders: Set<ItemID> = []
        var folderIDByPath: [String: ItemID] = [:]
        func pathKey(_ space: SpaceID, _ path: [String]) -> String {
            ([space] + path).joined(separator: "\u{1F}")
        }
        func addresses(in space: SpaceID) -> Set<String> {
            Set(document.items.filter { $0.spaceId == space && $0.kind != .folder && $0.kind != .favorite }
                .compactMap { $0.url.map(AddressNormalizer.normalize) })
        }

        for imported in result.items where imported.kind != .favorite {
            guard let spaceName = imported.space, let spaceID = spaceIDByName[spaceName] else { continue }
            let parent: ItemID? = imported.folderPath.isEmpty ? nil : folderIDByPath[pathKey(spaceID, imported.folderPath)]
            if !imported.folderPath.isEmpty, parent == nil { continue }
            switch imported.kind {
            case .folder:
                let path = imported.folderPath + [imported.title]
                let match = document.children(of: parent, in: spaceID).first {
                    $0.kind == .folder && !claimedFolders.contains($0.id) && nameKey($0.title) == nameKey(imported.title)
                }
                if let match {
                    claimedFolders.insert(match.id)
                    // Two folders of one name under one parent each keep their own place.
                    if folderIDByPath[pathKey(spaceID, path)] == nil { folderIDByPath[pathKey(spaceID, path)] = match.id }
                    alreadyPresent += 1
                } else {
                    let folder = Item(spaceId: spaceID, parentId: parent, kind: .folder, title: imported.title, collapsed: false,
                                      order: document.nextItemOrder(space: spaceID, parent: parent, favorite: false))
                    document.items.append(folder)
                    claimedFolders.insert(folder.id)
                    folderIDByPath[pathKey(spaceID, path)] = folder.id
                    added.folders += 1
                    addedItems.append(imported)
                }
            case .pin:
                guard let url = imported.url else { continue }
                var known = pinnedAddresses[spaceID] ?? addresses(in: spaceID)
                let address = AddressNormalizer.normalize(url)
                if known.contains(address) {
                    alreadyPresent += 1
                } else {
                    document.items.append(Item(spaceId: spaceID, parentId: parent, kind: .pin, title: imported.title,
                                               customTitle: imported.customTitle, url: url,
                                               order: document.nextItemOrder(space: spaceID, parent: parent, favorite: false)))
                    known.insert(address)
                    added.pinnedTabs += 1
                    addedItems.append(imported)
                }
                pinnedAddresses[spaceID] = known
            case .favorite:
                continue
            }
        }

        // Favorites that found the grid full.
        var skipped = result.skipped
        if let first = result.spaces.first, let spaceID = spaceIDByName[first.name] {
            var known = pinnedAddresses[spaceID] ?? addresses(in: spaceID)
            for imported in overflow {
                guard let url = imported.url else { continue }
                if known.insert(AddressNormalizer.normalize(url)).inserted {
                    document.items.append(Item(spaceId: spaceID, kind: .pin, title: imported.title, customTitle: imported.customTitle,
                                               url: url, order: document.nextItemOrder(space: spaceID, parent: nil, favorite: false)))
                    added.pinnedTabs += 1
                    addedItems.append(ArcImportedItem(space: first.name, kind: .pin, title: imported.title,
                                                      customTitle: imported.customTitle, url: url, folderPath: []))
                } else {
                    alreadyPresent += 1
                }
            }
        } else {
            skipped.other += overflow.count
        }
        return ArcImportSummary(added: added, addedItems: addedItems, alreadyPresent: alreadyPresent, skipped: skipped)
    }

    /// The sidebar a document holds, in the shape of the fixtures' expected files, for comparing
    /// what is stored with what a file describes.
    public static func describe(_ document: LifeboatDocument) -> [ArcImportedItem] {
        var rows: [ArcImportedItem] = document.favorites.map {
            ArcImportedItem(space: nil, kind: .favorite, title: $0.title, customTitle: $0.customTitle, url: $0.url, folderPath: [])
        }
        for space in document.sortedSpaces {
            func visit(_ parent: ItemID?, _ path: [String]) {
                for item in document.children(of: parent, in: space.id) {
                    if item.kind == .folder {
                        rows.append(ArcImportedItem(space: space.name, kind: .folder, title: item.title, customTitle: nil,
                                                    url: nil, folderPath: path))
                        visit(item.id, path + [item.title])
                    } else {
                        rows.append(ArcImportedItem(space: space.name, kind: .pin, title: item.title,
                                                    customTitle: item.customTitle, url: item.url, folderPath: path))
                    }
                }
            }
            visit(nil, [])
        }
        return rows
    }
}
