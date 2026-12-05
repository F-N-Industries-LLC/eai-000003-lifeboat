import Foundation

// Reads Arc's sidebar file (StorableSidebar.json) exactly as shared/fixtures/arc/FORMAT.md lays
// down. The format is undocumented, so the reader goes by shape and refuses whatever it does not
// recognise rather than guessing.

/// The part of an Arc sidebar file that could not be read.
public enum ArcFilePart: String, Sendable, CaseIterable {
    /// The file is not JSON: truncated, empty or not UTF-8.
    case json
    /// There is no main sidebar in the file.
    case sidebar
    /// There is no Space, or a Space does not say where its pinned tabs are.
    case spaces
    /// A tab or folder sits inside something that is not in the file.
    case items

    /// How the part is named to the user.
    public var title: String {
        switch self {
        case .json: return "the file itself"
        case .sidebar: return "the sidebar"
        case .spaces: return "the list of Spaces"
        case .items: return "the list of tabs and folders"
        }
    }
}

public enum ArcImportError: Error, Equatable, Sendable {
    /// No sidebar file where Arc keeps it.
    case fileNotFound(String)
    case fileUnreadable(String)
    /// The file is not a sidebar this reader recognises. Names the part that failed.
    case unrecognised(part: ArcFilePart, detail: String)
    /// Arc is running and may be writing the file.
    case arcIsRunning
    /// Every Space was unticked and there are no favorites, so there is nothing to import.
    case nothingSelected

    public var part: ArcFilePart? {
        if case .unrecognised(let part, _) = self { return part }
        return nil
    }

    /// The sentence shown to the user. Nothing has changed when it is shown.
    public var message: String {
        switch self {
        case .fileNotFound:
            return "Lifeboat could not find Arc's sidebar on this Mac. Choose the file StorableSidebar.json yourself."
        case .fileUnreadable(let detail): return "The file could not be opened. \(detail)"
        case .unrecognised(let part, _):
            switch part {
            case .json:
                return "Nothing was imported. The file itself is damaged or incomplete, so it could not be read."
            case .sidebar:
                return "Nothing was imported. The sidebar is not in this file, so it is not Arc's StorableSidebar.json. Choose that file."
            case .spaces:
                return "Nothing was imported. The list of Spaces in this file is missing or damaged."
            case .items:
                return "Nothing was imported. The list of tabs and folders in this file is damaged: a tab or folder sits inside a folder that is not there."
            }
        case .arcIsRunning: return "Quit Arc first. Arc may still be writing its sidebar file."
        case .nothingSelected: return "There is nothing to import. Tick at least one Space."
        }
    }
}

/// What the import summary reports as not imported (F2 requirement 8).
public struct ArcSkippedCounts: Equatable, Sendable {
    public var unpinnedTabs = 0
    public var easels = 0
    public var boosts = 0
    public var splitViews = 0
    /// Favorites or pinned tabs dropped because the same address was already imported in the same place.
    public var duplicates = 0
    /// Notes, live folders, the welcome card, tabs with no http or https address, unknown kinds.
    public var other = 0

    public init(unpinnedTabs: Int = 0, easels: Int = 0, boosts: Int = 0, splitViews: Int = 0, duplicates: Int = 0,
                other: Int = 0) {
        self.unpinnedTabs = unpinnedTabs
        self.easels = easels
        self.boosts = boosts
        self.splitViews = splitViews
        self.duplicates = duplicates
        self.other = other
    }

    public var total: Int { unpinnedTabs + easels + boosts + splitViews + duplicates + other }

    static func + (a: ArcSkippedCounts, b: ArcSkippedCounts) -> ArcSkippedCounts {
        ArcSkippedCounts(unpinnedTabs: a.unpinnedTabs + b.unpinnedTabs, easels: a.easels + b.easels,
                         boosts: a.boosts + b.boosts, splitViews: a.splitViews + b.splitViews,
                         duplicates: a.duplicates + b.duplicates, other: a.other + b.other)
    }
}

/// What the preview counts (F2 requirement 2).
public struct ArcImportCounts: Equatable, Sendable {
    public var spaces = 0
    public var folders = 0
    public var pinnedTabs = 0
    public var favorites = 0

    public init(spaces: Int = 0, folders: Int = 0, pinnedTabs: Int = 0, favorites: Int = 0) {
        self.spaces = spaces
        self.folders = folders
        self.pinnedTabs = pinnedTabs
        self.favorites = favorites
    }

    /// The line the preview leads with: "3 Spaces, 40 pinned tabs".
    public var headline: String {
        "\(Self.plural(spaces, "Space", "Spaces")), \(Self.plural(pinnedTabs, "pinned tab", "pinned tabs"))"
    }

    /// The folders and favorites, when there are any: "8 folders, 2 favorites". Nil when there are none.
    public var detail: String? {
        var parts: [String] = []
        if folders > 0 { parts.append(Self.plural(folders, "folder", "folders")) }
        if favorites > 0 { parts.append(Self.plural(favorites, "favorite", "favorites")) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    public var isEmpty: Bool { spaces == 0 && folders == 0 && pinnedTabs == 0 && favorites == 0 }

    static func plural(_ count: Int, _ one: String, _ many: String) -> String { "\(count) \(count == 1 ? one : many)" }
}

public struct ArcImportedSpace: Equatable, Sendable {
    public var name: String
    /// `#RRGGBB`, upper case.
    public var color: String
    /// One emoji, `symbol:<Arc icon name>`, or nil.
    public var icon: String?
}

/// One imported row, in the shape of the fixtures' expected files.
public struct ArcImportedItem: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case favorite, pin, folder
    }

    /// The Space's name. Nil for a favorite.
    public var space: String?
    public var kind: Kind
    public var title: String
    public var customTitle: String?
    /// Exactly as stored in the file. Nil for a folder.
    public var url: String?
    /// The folders the item is inside, outermost first.
    public var folderPath: [String]
}

/// The result of reading a file with a given set of Spaces ticked.
public struct ArcImportResult: Equatable, Sendable {
    public var counts: ArcImportCounts
    public var skipped: ArcSkippedCounts
    public var spaces: [ArcImportedSpace]
    /// Favorites first, then each Space's pinned zone from top to bottom, each folder followed by its contents.
    public var items: [ArcImportedItem]
}

/// A parsed Arc sidebar. Parsing does everything that does not depend on which Spaces the user
/// ticks; `result(including:)` does the rest.
public struct ArcSidebar: Equatable, Sendable {
    public struct ParsedSpace: Equatable, Sendable {
        public var space: ArcImportedSpace
        /// The Space's pinned zone, top to bottom, duplicates within the Space already dropped.
        public var items: [ArcImportedItem]
        public var skipped: ArcSkippedCounts
    }

    public var spaces: [ParsedSpace]
    /// Every favorite after duplicates were dropped. The first twelve fill the grid.
    public var favorites: [ArcImportedItem]
    /// Skipped while walking the favorites, plus Boosts.
    public var skippedOutsideSpaces: ArcSkippedCounts

    /// The import result with only the Spaces at `ticked` (positions in `spaces`) included. Nil means all.
    public func result(including ticked: Set<Int>? = nil) -> ArcImportResult {
        let included = spaces.indices.filter { ticked?.contains($0) ?? true }
        var skipped = skippedOutsideSpaces
        var items = Array(favorites.prefix(LifeboatDocument.maximumFavorites))
        let extras = Array(favorites.dropFirst(LifeboatDocument.maximumFavorites))
        var counts = ArcImportCounts(spaces: included.count, favorites: items.count)

        for (position, index) in included.enumerated() {
            let parsed = spaces[index]
            skipped = skipped + parsed.skipped
            var spaceItems = parsed.items
            if position == 0 {
                // Favorites beyond the twelfth become pinned tabs at the end of the first Space
                // that is imported, unless that Space already pins the same address.
                var pinned = Set(spaceItems.compactMap { $0.url.map(AddressNormalizer.normalize) })
                for extra in extras {
                    guard let url = extra.url else { continue }
                    if pinned.insert(AddressNormalizer.normalize(url)).inserted {
                        spaceItems.append(ArcImportedItem(space: parsed.space.name, kind: .pin, title: extra.title,
                                                          customTitle: extra.customTitle, url: url, folderPath: []))
                    } else {
                        skipped.duplicates += 1
                    }
                }
            }
            counts.folders += spaceItems.filter { $0.kind == .folder }.count
            counts.pinnedTabs += spaceItems.filter { $0.kind == .pin }.count
            items.append(contentsOf: spaceItems)
        }
        if included.isEmpty {
            // With no Space to take them, the extra favorites cannot be imported.
            skipped.other += extras.count
        }
        return ArcImportResult(counts: counts, skipped: skipped, spaces: included.map { spaces[$0].space }, items: items)
    }
}

public enum ArcSidebarParser {
    public static let defaultSpaceID = "thebrowser.company.defaultPersonalSpaceID"
    public static let fallbackPalette = [
        "#3B82F6", "#EF4444", "#F59E0B", "#10B981", "#8B5CF6", "#EC4899", "#14B8A6", "#64748B",
    ]

    /// Parses the bytes of a sidebar file.
    /// - Parameter boostsFolder: Arc's Boosts folder, if one was found. Only counted, never read.
    public static func parse(_ data: Data, boostsFolder: URL? = nil) throws(ArcImportError) -> ArcSidebar {
        let root: JSONValue
        do {
            root = try JSONValue.parse(data)
        } catch {
            throw .unrecognised(part: .json, detail: error.message)
        }

        // The main sidebar is the element right after the first `global` marker.
        guard let containers = root.path("sidebar", "containers")?.arrayValue else {
            throw .unrecognised(part: .sidebar, detail: "sidebar.containers is not a list.")
        }
        guard let marker = containers.firstIndex(where: { $0.objectValue?["global"] != nil }),
              marker + 1 < containers.count, let main = containers[marker + 1].objectValue,
              let rawSpaces = main["spaces"]?.arrayValue, let rawItems = main["items"]?.arrayValue else {
            throw .unrecognised(part: .sidebar, detail: "There is no main sidebar with spaces and items.")
        }

        let spaceObjects = rawSpaces.compactMap(\.objectValue)
        guard !spaceObjects.isEmpty else { throw .unrecognised(part: .spaces, detail: "The file holds no Space.") }

        var sections: [(pinned: String, unpinned: String?)] = []
        var knownSectionIDs: Set<String> = []
        for (index, space) in spaceObjects.enumerated() {
            let found = sectionIDs(of: space)
            knownSectionIDs.formUnion(found.all)
            guard let pinned = found.pinned else {
                throw .unrecognised(part: .spaces, detail: "Space \(index + 1) does not say where its pinned tabs are.")
            }
            sections.append((pinned, found.unpinned))
        }

        var favoriteRoots: [String] = []
        for value in main["topAppsContainerIDs"]?.arrayValue ?? [] {
            if let id = value.stringValue, !favoriteRoots.contains(id) { favoriteRoots.append(id) }
        }
        knownSectionIDs.formUnion(favoriteRoots)

        var tree = Tree(rawItems: rawItems)
        if let orphan = tree.firstOrphan(sectionIDs: knownSectionIDs) {
            throw .unrecognised(part: .items, detail: "Item \(orphan) is inside something that is not in the file.")
        }

        // Favorites first, in the order of topAppsContainerIDs.
        var outside = ArcSkippedCounts()
        var favorites: [ArcImportedItem] = []
        var seenFavorites: Set<String> = []
        for root in favoriteRoots {
            var found: [ArcImportedItem] = []
            tree.walk(parent: root, context: .favorites, space: nil, path: [], into: &found, skipped: &outside)
            for favorite in found {
                guard let url = favorite.url else { continue }
                if seenFavorites.insert(AddressNormalizer.normalize(url)).inserted {
                    favorites.append(favorite)
                } else {
                    outside.duplicates += 1
                }
            }
        }

        // Then each Space: its pinned section, then its unpinned section.
        var spaces: [ArcSidebar.ParsedSpace] = []
        var usedNames: Set<String> = []
        for (index, object) in spaceObjects.enumerated() {
            let name = spaceName(object, position: index, used: &usedNames)
            let imported = ArcImportedSpace(name: name, color: color(of: object, position: index), icon: icon(of: object))
            var skipped = ArcSkippedCounts()
            var found: [ArcImportedItem] = []
            tree.walk(parent: sections[index].pinned, context: .pinned, space: name, path: [], into: &found,
                      skipped: &skipped)
            if let unpinned = sections[index].unpinned {
                var ignored: [ArcImportedItem] = []
                tree.walk(parent: unpinned, context: .unpinned, space: name, path: [], into: &ignored, skipped: &skipped)
            }
            // Within one Space a later pinned tab with the same address is dropped.
            var seen: Set<String> = []
            var kept: [ArcImportedItem] = []
            for item in found {
                if item.kind == .pin, let url = item.url, !seen.insert(AddressNormalizer.normalize(url)).inserted {
                    skipped.duplicates += 1
                    continue
                }
                kept.append(item)
            }
            spaces.append(ArcSidebar.ParsedSpace(space: imported, items: kept, skipped: skipped))
        }

        outside.boosts = boostsFolder.map(countBoosts(in:)) ?? 0
        return ArcSidebar(spaces: spaces, favorites: favorites, skippedOutsideSpaces: outside)
    }

    /// The number of direct subfolders that hold `boost.config.json` or `manifest.json`.
    public static func countBoosts(in folder: URL) -> Int {
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else { return 0 }
        return names.filter { name in
            let subfolder = folder.appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: subfolder.path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
            return fileManager.fileExists(atPath: subfolder.appendingPathComponent("boost.config.json").path)
                || fileManager.fileExists(atPath: subfolder.appendingPathComponent("manifest.json").path)
        }.count
    }

    // MARK: Spaces

    private static func sectionIDs(of space: JSONObject) -> (pinned: String?, unpinned: String?, all: [String]) {
        var pinned: String?
        var unpinned: String?
        var all: [String] = []
        for key in ["containerIDs", "newContainerIDs"] {
            guard let elements = space[key]?.arrayValue else { continue }
            for (index, element) in elements.enumerated() {
                let label: String
                if let text = element.stringValue, text == "pinned" || text == "unpinned" {
                    label = text
                } else if let object = element.objectValue, object["pinned"] != nil {
                    label = "pinned"
                } else if let object = element.objectValue, object["unpinned"] != nil {
                    label = "unpinned"
                } else {
                    continue
                }
                guard index + 1 < elements.count, let id = elements[index + 1].stringValue,
                      id != "pinned", id != "unpinned" else { continue }
                all.append(id)
                if label == "pinned" { pinned = pinned ?? id } else { unpinned = unpinned ?? id }
            }
        }
        return (pinned, unpinned, all)
    }

    private static func spaceName(_ space: JSONObject, position: Int, used: inout Set<String>) -> String {
        var name = (space.string("title") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            name = space.string("id") == defaultSpaceID ? "Personal" : "Space \(position + 1)"
        }
        if used.contains(name.lowercased()) {
            var number = 2
            while used.contains("\(name) \(number)".lowercased()) { number += 1 }
            name = "\(name) \(number)"
        }
        used.insert(name.lowercased())
        return name
    }

    private static func color(of space: JSONObject, position: Int) -> String {
        let theme = JSONValue.object(space).path("customInfo", "windowTheme")
        let style = theme?.path("background", "single", "_0", "style", "color", "_0")
        let candidates: [JSONValue?] = [
            theme?.path("primaryColorPalette", "midTone"),
            style?.path("blendedSingleColor", "_0", "color"),
            style?.path("blendedGradient", "_0", "baseColors")?.arrayValue?.first(where: { hex($0) != nil }),
        ]
        for candidate in candidates {
            if let candidate, let value = hex(candidate) { return value }
        }
        return fallbackPalette[position % fallbackPalette.count]
    }

    private static func hex(_ value: JSONValue) -> String? {
        guard let red = value["red"]?.numberValue, let green = value["green"]?.numberValue,
              let blue = value["blue"]?.numberValue else { return nil }
        func byte(_ component: Double) -> Int { Int((min(1, max(0, component)) * 255 + 0.5).rounded(.down)) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    private static func icon(of space: JSONObject) -> String? {
        guard let type = JSONValue.object(space).path("customInfo", "iconType") else { return nil }
        if let emoji = type["emoji_v2"]?.stringValue, !emoji.isEmpty { return emoji }
        if let code = type["emoji"]?.integerValue, code >= 0, code <= 0x10FFFF, let scalar = Unicode.Scalar(UInt32(code)) {
            return String(Character(scalar))
        }
        if let name = type["icon"]?.stringValue, !name.isEmpty { return "symbol:\(name)" }
        return nil
    }

    // MARK: Items

    private enum Context {
        case favorites, pinned, unpinned
    }

    private enum Kind {
        case tab(JSONObject)
        case folder
        case liveFolder
        case splitView
        case easel
        case other
    }

    private struct Tree {
        struct Node {
            var id: String
            var object: JSONObject
            /// A string parent. Nil when `parentID` is null, absent or not a string.
            var parent: String?
        }

        /// Item objects in file order, the first of each id.
        var nodes: [Node] = []
        var indexByID: [String: Int] = [:]
        var childrenByParent: [String: [Int]] = [:]
        var visited: Set<String> = []

        init(rawItems: [JSONValue]) {
            for value in rawItems {
                guard let object = value.objectValue, let id = object.string("id"), indexByID[id] == nil else { continue }
                indexByID[id] = nodes.count
                let parent = object.string("parentID")
                if let parent { childrenByParent[parent, default: []].append(nodes.count) }
                nodes.append(Node(id: id, object: object, parent: parent))
            }
        }

        /// A tab or folder whose parent names nothing in the file: not an item and not a section.
        func firstOrphan(sectionIDs: Set<String>) -> String? {
            for node in nodes {
                guard let parent = node.parent, indexByID[parent] == nil, !sectionIDs.contains(parent) else { continue }
                let data = node.object["data"]?.objectValue
                if data?["tab"] != nil || data?["list"] != nil { return node.id }
            }
            return nil
        }

        /// `parentID` decides where an item is; `childrenIds` decides the order.
        func children(of parent: String) -> [Int] {
            var result: [Int] = []
            var listed: Set<Int> = []
            if let index = indexByID[parent], let ids = nodes[index].object["childrenIds"]?.arrayValue {
                for id in ids.compactMap(\.stringValue) {
                    guard let child = indexByID[id], !listed.contains(child) else { continue }
                    let childParent = nodes[child].parent
                    if childParent == nil || childParent == parent {
                        listed.insert(child)
                        result.append(child)
                    }
                }
            }
            for child in childrenByParent[parent] ?? [] where !listed.contains(child) {
                result.append(child)
            }
            return result
        }

        func kind(of node: Node) -> Kind {
            guard let data = node.object["data"]?.objectValue else { return .other }
            if let tab = data["tab"] { return .tab(tab.objectValue ?? [:]) }
            if let list = data["list"] {
                return list.objectValue?["automaticLiveFolderData"] != nil ? .liveFolder : .folder
            }
            if data["splitView"] != nil { return .splitView }
            if data["easel"] != nil { return .easel }
            return .other
        }

        mutating func walk(parent: String, context: Context, space: String?, path: [String],
                           into items: inout [ArcImportedItem], skipped: inout ArcSkippedCounts) {
            for index in children(of: parent) {
                let node = nodes[index]
                guard visited.insert(node.id).inserted else { continue }
                switch kind(of: node) {
                case .tab(let tab):
                    if context == .unpinned {
                        skipped.unpinnedTabs += 1
                        continue
                    }
                    let url = (tab.string("savedURL") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard AddressNormalizer.isWebAddress(url) else {
                        skipped.other += 1
                        continue
                    }
                    let saved = (tab.string("savedTitle") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let title = saved.isEmpty ? url : saved
                    let typed = (node.object.string("title") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let custom = typed.isEmpty || typed == title ? nil : typed
                    items.append(ArcImportedItem(space: context == .favorites ? nil : space,
                                                 kind: context == .favorites ? .favorite : .pin, title: title,
                                                 customTitle: custom, url: url,
                                                 folderPath: context == .favorites ? [] : path))
                case .folder:
                    var inner = path
                    if context == .pinned, path.count < LifeboatDocument.maximumFolderDepth {
                        let typed = (node.object.string("title") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let title = typed.isEmpty ? "Untitled Folder" : typed
                        items.append(ArcImportedItem(space: space, kind: .folder, title: title, customTitle: nil,
                                                     url: nil, folderPath: path))
                        inner.append(title)
                    }
                    // Elsewhere, and below level 3, the folder is not kept but its contents still are.
                    walk(parent: node.id, context: context, space: space, path: inner, into: &items, skipped: &skipped)
                case .liveFolder:
                    skipped.other += 1
                case .splitView:
                    skipped.splitViews += 1
                case .easel:
                    skipped.easels += 1
                case .other:
                    skipped.other += 1
                }
            }
        }
    }
}
