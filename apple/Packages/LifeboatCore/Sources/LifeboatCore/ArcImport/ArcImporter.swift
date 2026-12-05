import BrowserDriverKit
import Foundation

/// Where an Arc sidebar file comes from.
public enum ArcImportSource: Equatable, Sendable {
    /// Arc's own file, at the place Arc keeps it.
    case arcLibrary
    /// A file the user chose.
    case file(URL)
}

/// A browser profile the preview suggests for a Space: a connected Chromium browser has a profile
/// whose display name equals the Space's Arc profile (build document X1 item 5).
public struct ArcProfileSuggestion: Equatable, Sendable {
    public var browser: BrowserID
    public var browserName: String
    /// The profile's directory, which is what a Space's `profile` holds.
    public var directory: String
    /// The name the browser shows for the profile.
    public var name: String
    /// "Use Google Chrome's profile “Work”"
    public var title: String { "Use \(browserName)'s profile “\(name)”" }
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
    /// True when this Space is already in Lifeboat (the same Arc id, or failing that the same
    /// name): the import adds to it and leaves its settings alone.
    public var alreadyExists: Bool
    /// The Space's profile in the file it came from: Arc's `Default` or `Profile 1`, or the
    /// profile's name in a `search-spaces` file. Shown beside the Space.
    public var sourceProfile: String?
    /// Something the user should know about this Space before importing it.
    public var note: ArcSpaceNote?
    /// The note in words. Nil when there is none.
    public var noteText: String?
    /// The profile of the home browser the new Space will use. Nil for the browser's own choice.
    public var profile: String?
    /// A profile of a connected browser with the same display name as `sourceProfile`, offered,
    /// never applied by itself. `useSuggestedProfile` on the model takes it.
    public var suggestedProfile: ArcProfileSuggestion?

    /// The same value under the name the Arc fixtures use.
    public var arcProfile: String? { sourceProfile }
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
    /// True when the user chose Import Anyway while Arc was running (build document X1 item 10).
    public var arcWasRunning = false

    /// "3 Spaces, 40 pinned tabs".
    public var headline: String { counts.headline }
    public var canImport: Bool { !counts.isEmpty }
    /// Shown when `arcWasRunning`: the copy that was read may be a few seconds old.
    public var staleNote: String? { arcWasRunning ? ArcImportPreview.staleCopyNote : nil }
    /// One line per Space that has a note, naming the Space.
    public var notes: [String] {
        spaces.compactMap { choice in choice.noteText.map { "\(choice.name): \($0)" } }
    }

    public static let staleCopyNote =
        "Arc is running, so this is the sidebar as Arc last saved it. It may be a few seconds old. Arc's file was only read, never changed."
    /// What the UI says when Arc is running, beside its Quit Arc and Import Anyway buttons.
    public static let arcIsRunningMessage =
        "Arc is running and may still be writing its sidebar. Quit Arc for an exact copy, or import anyway: the copy may be a few seconds old."
}

/// What an import did (F2 requirement 8).
public struct ArcImportSummary: Equatable, Sendable {
    /// What was added. Items that were already in Lifeboat are not counted.
    public var added: ArcImportCounts
    /// The items that were added, in sidebar order, in the shape of the fixtures, with the names
    /// their Space and folders have in Lifeboat now.
    public var addedItems: [ArcImportedItem]
    /// Items of the file that were already in Lifeboat and were left as they are.
    public var alreadyPresent: Int
    public var skipped: ArcSkippedCounts
    /// How many of `alreadyPresent` are pinned tabs.
    public var alreadyPresentPinnedTabs = 0
    /// The Spaces that were imported empty because the file does not say where their pinned tabs are.
    public var emptySpaces: [String] = []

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
        add(skipped.orphans, "stray item", "stray items", "the parent folder named in the file is missing, so there is no place to put it.")
        add(skipped.other, "other item", "other items", "notes, live folders and pages without a web address are not imported.")
        for name in emptySpaces {
            lines.append("\(name): imported empty, because the file does not say where its pinned tabs are.")
        }
        return lines
    }
}

/// Reads an Arc sidebar file and turns it into Lifeboat records. Opens no tabs and touches no browser.
public enum ArcImporter {
    /// The name of the property an imported Space or item keeps its Arc id under.
    public static let arcIDKey = "arcId"

    /// Reads and parses a sidebar file, counting the Boosts folder beside it if there is one. The
    /// file is opened for reading only, and a file over 64 MB is refused without being read.
    public static func read(_ url: URL, boostsFolder: URL? = nil) throws(ArcImportError) -> ArcSidebar {
        let data = try contents(of: url)
        return try ArcSidebarParser.parse(data, boostsFolder: boostsFolder ?? self.boostsFolder(beside: url))
    }

    /// The bytes of a file that is to be imported, refused by its length before it is read.
    static func contents(of url: URL) throws(ArcImportError) -> Data {
        guard FileManager.default.fileExists(atPath: url.path) else { throw ArcImportError.fileNotFound(url.path) }
        if let length = ImportText.length(of: url), length > ImportLimits.maximumFileBytes {
            throw ArcImportError.unrecognised(part: .size, detail: "The file is \(length) bytes long.")
        }
        do {
            return try Data(contentsOf: url, options: [.mappedIfSafe])
        } catch {
            throw ArcImportError.fileUnreadable(error.localizedDescription)
        }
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

    static func nameKey(_ name: String) -> String { ImportText.nameKey(name) }

    /// The Arc id a Space or item was imported with.
    public static func arcID(of space: Space) -> String? { space.extra[arcIDKey]?.stringValue }
    public static func arcID(of item: Item) -> String? { item.extra[arcIDKey]?.stringValue }

    /// The Lifeboat Space an imported Space would be matched with: the one with the same Arc id,
    /// or failing that the same name.
    static func match(for imported: ArcImportedSpace, in document: LifeboatDocument) -> Space? {
        if let arcId = imported.arcId, let space = document.sortedSpaces.first(where: { arcID(of: $0) == arcId }) { return space }
        let key = nameKey(imported.name)
        return document.sortedSpaces.first { nameKey($0.name) == key }
    }

    /// Adds what a file holds to a document. Anything already there is left exactly as it is, so
    /// importing the same file twice creates no duplicates (F2 requirement 6), and an edit made in
    /// Lifeboat is never undone. Matching, first hit wins (shared/fixtures/arc/FORMAT.md,
    /// "Importing again"):
    ///
    /// 1. a Space by Arc id, then by name, ignoring case;
    /// 2. an item by Arc id, wherever it now is and whatever it is now called;
    /// 3. a pinned tab by the same normalised address anywhere in its matched Space;
    /// 4. a folder by the same name under the same matched parent;
    /// 5. a favorite by the same normalised address.
    ///
    /// A record matched without an Arc id takes the incoming one and nothing else about it changes.
    /// What does not match is added after what is there, in the Lifeboat folder and Space its
    /// parent and Space matched.
    ///
    /// - Parameters:
    ///   - homeBrowsers: the home browser for each new Space, by Space name; others get `defaultBrowser`.
    ///   - profiles: the browser profile for each new Space, by Space name.
    ///   - target: for a file that has no Spaces of its own (a bookmarks file): the Space every row goes into.
    public static func apply(_ result: ArcImportResult, homeBrowsers: [String: BrowserID] = [:],
                             profiles: [String: BrowserProfile] = [:], defaultBrowser: BrowserID,
                             into target: SpaceID? = nil, to document: inout LifeboatDocument) -> ArcImportSummary {
        var added = ArcImportCounts()
        var addedIDs: [ItemID] = []
        var alreadyPresent = 0
        var alreadyPresentPins = 0
        var skipped = result.skipped

        // What is there now, by Arc id.
        var itemByArcID: [String: ItemID] = [:]
        for item in document.items {
            if let arcId = arcID(of: item), itemByArcID[arcId] == nil { itemByArcID[arcId] = item.id }
        }
        var itemIndex: [ItemID: Int] = [:]
        for (index, item) in document.items.enumerated() { itemIndex[item.id] = index }
        func remember(_ arcId: String?, on id: ItemID) {
            guard let arcId, let index = itemIndex[id], arcID(of: document.items[index]) == nil,
                  itemByArcID[arcId] == nil else { return }
            document.items[index].extra[arcIDKey] = .string(arcId)
            itemByArcID[arcId] = id
        }
        func append(_ item: Item, arcId: String?) {
            var item = item
            if let arcId {
                item.extra[arcIDKey] = .string(arcId)
                if itemByArcID[arcId] == nil { itemByArcID[arcId] = item.id }
            }
            itemIndex[item.id] = document.items.count
            document.items.append(item)
            addedIDs.append(item.id)
        }

        // The next order value in each place, kept here so that a large import stays quick.
        struct Place: Hashable {
            var space: SpaceID?
            var parent: ItemID?
            var favorite: Bool
        }
        var nextOrder: [Place: Double] = [:]
        func order(in place: Place) -> Double {
            let next = nextOrder[place] ?? document.nextItemOrder(space: place.space, parent: place.parent, favorite: place.favorite)
            nextOrder[place] = next + 1
            return next
        }

        // Spaces.
        var spaceIDByName: [String: SpaceID] = [:]
        var emptySpaces: [String] = []
        for imported in result.spaces {
            if let existing = match(for: imported, in: document) {
                spaceIDByName[imported.name] = existing.id
                alreadyPresent += 1
                if let arcId = imported.arcId, arcID(of: existing) == nil,
                   !document.spaces.contains(where: { arcID(of: $0) == arcId }),
                   let index = document.spaces.firstIndex(where: { $0.id == existing.id }) {
                    document.spaces[index].extra[arcIDKey] = .string(arcId)
                }
                continue
            }
            let browser = homeBrowsers[imported.name] ?? defaultBrowser
            var space = Space(name: imported.name, color: imported.color, icon: imported.icon, homeBrowser: browser,
                              order: document.nextSpaceOrder)
            space.archivePeriod = .hours12
            if let profile = profiles[imported.name] {
                space.profile = profile.directory
                space.profileName = profile.name
            }
            if let arcId = imported.arcId { space.extra[arcIDKey] = .string(arcId) }
            document.spaces.append(space)
            spaceIDByName[imported.name] = space.id
            added.spaces += 1
            if imported.note == .noPinnedSection { emptySpaces.append(imported.name) }
        }

        var pinnedAddresses: [SpaceID: [String: ItemID]] = [:]
        func addresses(in space: SpaceID) -> [String: ItemID] {
            if let known = pinnedAddresses[space] { return known }
            var known: [String: ItemID] = [:]
            for item in document.items where item.spaceId == space && item.kind != .folder && item.kind != .favorite {
                guard let url = item.url else { continue }
                let key = AddressNormalizer.normalize(url)
                if known[key] == nil { known[key] = item.id }
            }
            pinnedAddresses[space] = known
            return known
        }
        func addPin(_ imported: ArcImportedItem, url: String, space: SpaceID, parent: ItemID?) {
            append(Item(spaceId: space, parentId: parent, kind: .pin, title: imported.title, customTitle: imported.customTitle,
                        url: url, order: order(in: Place(space: space, parent: parent, favorite: false))),
                   arcId: imported.arcId)
            var known = addresses(in: space)
            let key = AddressNormalizer.normalize(url)
            if known[key] == nil, let id = addedIDs.last { known[key] = id }
            pinnedAddresses[space] = known
            added.pinnedTabs += 1
        }

        // Favorites: the grid holds twelve. What does not fit is pinned in a Space of its own profile.
        var favoriteAddresses: [String: ItemID] = [:]
        for favorite in document.favorites {
            guard let url = favorite.url else { continue }
            let key = AddressNormalizer.normalize(url)
            if favoriteAddresses[key] == nil { favoriteAddresses[key] = favorite.id }
        }
        var favoriteCount = document.favorites.count
        var overflow: [(item: ArcImportedItem, home: String?)] = []
        var favoritePosition = 0
        for imported in result.items where imported.kind == .favorite {
            let home = result.favoriteHomes.indices.contains(favoritePosition) ? result.favoriteHomes[favoritePosition] : result.spaces.first?.name
            favoritePosition += 1
            guard let url = imported.url else { continue }
            if let arcId = imported.arcId, itemByArcID[arcId] != nil {
                alreadyPresent += 1
                continue
            }
            let address = AddressNormalizer.normalize(url)
            if let existing = favoriteAddresses[address] {
                alreadyPresent += 1
                remember(imported.arcId, on: existing)
            } else if favoriteCount < LifeboatDocument.maximumFavorites {
                append(Item(spaceId: nil, kind: .favorite, title: imported.title, customTitle: imported.customTitle, url: url,
                            order: order(in: Place(space: nil, parent: nil, favorite: true))), arcId: imported.arcId)
                if let id = addedIDs.last { favoriteAddresses[address] = id }
                favoriteCount += 1
                added.favorites += 1
            } else {
                overflow.append((imported, home))
            }
        }

        // Pinned zones, Space by Space. Rows come with each folder followed at once by its
        // contents, so the folder a row is in is the last one seen with the row's path.
        struct OpenFolder {
            /// Where this folder's contents go. The parent is nil when they go to the top level.
            var space: SpaceID
            var parent: ItemID?
        }
        var claimedFolders: Set<ItemID> = []
        var stack: [OpenFolder] = []
        var currentSpace: String??
        func depth(of id: ItemID?) -> Int {
            var depth = 0
            var current = id
            var seen: Set<ItemID> = []
            while let folderID = current, seen.insert(folderID).inserted, let index = itemIndex[folderID] {
                depth += 1
                current = document.items[index].parentId
            }
            return depth
        }

        for imported in result.items where imported.kind != .favorite {
            let home: SpaceID
            if let target {
                home = target
            } else if let name = imported.space, let id = spaceIDByName[name] {
                home = id
            } else {
                continue
            }
            if currentSpace != .some(imported.space) {
                currentSpace = .some(imported.space)
                stack.removeAll()
            }
            if stack.count > imported.folderPath.count { stack.removeLast(stack.count - imported.folderPath.count) }
            let container = imported.folderPath.isEmpty ? OpenFolder(space: home, parent: nil)
                : (stack.last ?? OpenFolder(space: home, parent: nil))

            switch imported.kind {
            case .folder:
                var inside = container
                if let arcId = imported.arcId, let id = itemByArcID[arcId], let index = itemIndex[id],
                   document.items[index].kind == .folder, let space = document.items[index].spaceId {
                    claimedFolders.insert(id)
                    inside = OpenFolder(space: space, parent: id)
                    alreadyPresent += 1
                } else if let match = document.items.first(where: {
                    $0.kind == .folder && $0.spaceId == container.space && $0.parentId == container.parent
                        && !claimedFolders.contains($0.id) && nameKey($0.title) == nameKey(imported.title)
                }) {
                    claimedFolders.insert(match.id)
                    remember(imported.arcId, on: match.id)
                    inside = OpenFolder(space: match.spaceId ?? container.space, parent: match.id)
                    alreadyPresent += 1
                } else if depth(of: container.parent) < LifeboatDocument.maximumFolderDepth {
                    let folder = Item(spaceId: container.space, parentId: container.parent, kind: .folder, title: imported.title,
                                      collapsed: false,
                                      order: order(in: Place(space: container.space, parent: container.parent, favorite: false)))
                    append(folder, arcId: imported.arcId)
                    claimedFolders.insert(folder.id)
                    inside = OpenFolder(space: container.space, parent: folder.id)
                    added.folders += 1
                }
                // A folder with no room left for it in Lifeboat is not created: its contents take its place.
                while stack.count < imported.folderPath.count { stack.append(container) }
                stack.append(inside)
            case .pin:
                guard let url = imported.url else { continue }
                if let arcId = imported.arcId, itemByArcID[arcId] != nil {
                    alreadyPresent += 1
                    alreadyPresentPins += 1
                } else if let existing = addresses(in: home)[AddressNormalizer.normalize(url)] {
                    alreadyPresent += 1
                    alreadyPresentPins += 1
                    remember(imported.arcId, on: existing)
                } else if container.space != home, addresses(in: container.space)[AddressNormalizer.normalize(url)] != nil {
                    // Its folder was moved to another Space, and that Space pins this address already.
                    alreadyPresent += 1
                    alreadyPresentPins += 1
                } else {
                    addPin(imported, url: url, space: container.space, parent: container.parent)
                }
            case .favorite:
                continue
            }
        }

        // Favorites that found the grid full.
        for entry in overflow {
            guard let url = entry.item.url else { continue }
            guard let name = entry.home ?? result.spaces.first?.name, let space = spaceIDByName[name] ?? target else {
                skipped.other += 1
                continue
            }
            if addresses(in: space)[AddressNormalizer.normalize(url)] != nil {
                alreadyPresent += 1
            } else {
                addPin(entry.item, url: url, space: space, parent: nil)
            }
        }

        let rows = describe(document, only: Set(addedIDs))
        return ArcImportSummary(added: added, addedItems: rows, alreadyPresent: alreadyPresent, skipped: skipped,
                                alreadyPresentPinnedTabs: alreadyPresentPins, emptySpaces: emptySpaces)
    }

    /// The sidebar a document holds, in the shape of the fixtures' expected files, for comparing
    /// what is stored with what a file describes.
    public static func describe(_ document: LifeboatDocument) -> [ArcImportedItem] {
        describe(document, only: nil)
    }

    /// The same rows for one Space's pinned zone, without the Space's name: the shape of a
    /// bookmarks file's expected rows.
    public static func describe(_ document: LifeboatDocument, space: SpaceID) -> [ArcImportedItem] {
        describe(document, only: nil).filter { $0.kind != .favorite && $0.space == document.space(space)?.name }.map { row in
            var row = row
            row.space = nil
            return row
        }
    }

    static func describe(_ document: LifeboatDocument, only wanted: Set<ItemID>?) -> [ArcImportedItem] {
        func keep(_ item: Item) -> Bool { wanted?.contains(item.id) ?? true }
        var rows: [ArcImportedItem] = document.favorites.filter(keep).map {
            ArcImportedItem(space: nil, kind: .favorite, title: $0.title, customTitle: $0.customTitle, url: $0.url,
                            folderPath: [], arcId: arcID(of: $0))
        }
        var childrenByPlace: [String: [Item]] = [:]
        for item in document.items where item.kind != .favorite {
            guard let space = item.spaceId else { continue }
            childrenByPlace[space + "\u{1F}" + (item.parentId ?? ""), default: []].append(item)
        }
        for key in childrenByPlace.keys { childrenByPlace[key]?.sort(by: LifeboatDocument.byOrder) }
        for space in document.sortedSpaces {
            // Without recursion: a document may hold any tree, and this must not depend on its depth.
            var pending: [(item: Item, path: [String])] = (childrenByPlace[space.id + "\u{1F}"] ?? []).reversed().map { ($0, []) }
            var seen: Set<ItemID> = []
            while let next = pending.popLast() {
                guard seen.insert(next.item.id).inserted else { continue }
                if next.item.kind == .folder {
                    if keep(next.item) {
                        rows.append(ArcImportedItem(space: space.name, kind: .folder, title: next.item.title, customTitle: nil,
                                                    url: nil, folderPath: next.path, arcId: arcID(of: next.item)))
                    }
                    let inner = childrenByPlace[space.id + "\u{1F}" + next.item.id] ?? []
                    for child in inner.reversed() { pending.append((child, next.path + [next.item.title])) }
                } else if keep(next.item) {
                    rows.append(ArcImportedItem(space: space.name, kind: .pin, title: next.item.title,
                                                customTitle: next.item.customTitle, url: next.item.url, folderPath: next.path,
                                                arcId: arcID(of: next.item)))
                }
            }
        }
        return rows
    }
}
