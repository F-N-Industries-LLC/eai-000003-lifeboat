import Foundation

// Reads Arc's sidebar file (StorableSidebar.json) exactly as shared/fixtures/arc/FORMAT.md lays
// down. The format is undocumented, so the reader goes by shape. Since build document X1 a real
// sidebar is never refused over one stray item: only a file that is too large, is not JSON, holds
// no sidebar or holds no Space is refused.

/// The part of an Arc sidebar file that could not be read.
public enum ArcFilePart: String, Sendable, CaseIterable {
    /// The file is not JSON: truncated, empty or not UTF-8.
    case json
    /// There is no sidebar in the file.
    case sidebar
    /// The sidebar holds no Space.
    case spaces
    /// No longer reported. A tab or folder whose parent is missing is counted as an orphan instead.
    case items
    /// The file is longer than 64 MB.
    case size

    /// How the part is named to the user.
    public var title: String {
        switch self {
        case .json: return "the file itself"
        case .sidebar: return "the sidebar"
        case .spaces: return "the list of Spaces"
        case .items: return "the list of tabs and folders"
        case .size: return "the size of the file"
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
                return "Nothing was imported. The list of Spaces in this sidebar is empty."
            case .items:
                return "Nothing was imported. The list of tabs and folders in this file is damaged."
            case .size:
                return "Nothing was imported. The size of the file is over 64 MB, which is far larger than any sidebar, so it was not read."
            }
        case .arcIsRunning: return "Quit Arc first, or import anyway. Arc may still be writing its sidebar file."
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
    /// Tabs and folders whose parent is not in the file (build document X1 item 1).
    public var orphans = 0
    /// Notes, live folders, the welcome card, tabs with no http or https address, unknown kinds,
    /// and a folder nested deeper than level 64.
    public var other = 0

    public init(unpinnedTabs: Int = 0, easels: Int = 0, boosts: Int = 0, splitViews: Int = 0, duplicates: Int = 0,
                orphans: Int = 0, other: Int = 0) {
        self.unpinnedTabs = unpinnedTabs
        self.easels = easels
        self.boosts = boosts
        self.splitViews = splitViews
        self.duplicates = duplicates
        self.orphans = orphans
        self.other = other
    }

    public var total: Int { unpinnedTabs + easels + boosts + splitViews + duplicates + orphans + other }

    static func + (a: ArcSkippedCounts, b: ArcSkippedCounts) -> ArcSkippedCounts {
        ArcSkippedCounts(unpinnedTabs: a.unpinnedTabs + b.unpinnedTabs, easels: a.easels + b.easels,
                         boosts: a.boosts + b.boosts, splitViews: a.splitViews + b.splitViews,
                         duplicates: a.duplicates + b.duplicates, orphans: a.orphans + b.orphans, other: a.other + b.other)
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

/// Something the preview says about one Space of the file.
public enum ArcSpaceNote: String, Sendable, CaseIterable {
    /// The file does not say where this Space's pinned tabs are, so it is imported empty.
    case noPinnedSection

    public var message: String {
        switch self {
        case .noPinnedSection:
            return "Arc's file does not say where this Space's pinned tabs are, so the Space will be imported empty."
        }
    }
}

public struct ArcImportedSpace: Equatable, Sendable {
    public var name: String
    /// `#RRGGBB`, upper case.
    public var color: String
    /// One emoji as the file wrote it, `symbol:<icon name>`, or nil. Compare with `comparableIcon`.
    public var icon: String?
    /// The Space's Arc profile, for the preview: `Default`, or the profile's directory name such
    /// as `Profile 1`. Nil for a Space that did not come from Arc.
    public var arcProfile: String?
    /// The Space's id in Arc's file, unchanged. Kept on the Lifeboat Space as the property `arcId`.
    public var arcId: String?
    public var note: ArcSpaceNote?
    /// The name of the profile the Space is in, in a `search-spaces` file. Nil for an Arc Space.
    public var searchProfile: String?

    /// The icon with U+FE0F removed, which is the form two icons are compared in.
    public var comparableIcon: String? { ImportText.comparableIcon(icon) }
    /// The profile the preview shows beside the Space, whichever kind of file it came from.
    public var sourceProfile: String? { arcProfile ?? searchProfile }
}

/// One imported row, in the shape of the fixtures' expected files.
public struct ArcImportedItem: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case favorite, pin, folder
    }

    /// The Space's name. Nil for a favorite, and for every row of a bookmarks file.
    public var space: String?
    public var kind: Kind
    public var title: String
    public var customTitle: String?
    /// As stored in the file, with surrounding white space and any user name and password removed. Nil for a folder.
    public var url: String?
    /// The folders the item is inside, outermost first.
    public var folderPath: [String]
    /// The item's id in Arc's file, unchanged. Kept on the Lifeboat item as the property `arcId`.
    /// Nil for a row that did not come from Arc.
    public var arcId: String?

    public init(space: String?, kind: Kind, title: String, customTitle: String? = nil, url: String? = nil,
                folderPath: [String] = [], arcId: String? = nil) {
        self.space = space
        self.kind = kind
        self.title = title
        self.customTitle = customTitle
        self.url = url
        self.folderPath = folderPath
        self.arcId = arcId
    }
}

/// The result of reading a file with a given set of Spaces ticked.
public struct ArcImportResult: Equatable, Sendable {
    public var counts: ArcImportCounts
    public var skipped: ArcSkippedCounts
    public var spaces: [ArcImportedSpace]
    /// Favorites first, then each Space's pinned zone from top to bottom, each folder followed by its contents.
    public var items: [ArcImportedItem]
    /// For each favorite in `items`, in order: the Space that takes it as a pinned tab if
    /// Lifeboat's favorites grid turns out to be full already. Nil when no Space is imported.
    var favoriteHomes: [String?] = []
}

/// A parsed sidebar: Arc's, or a `search-spaces` file's. Parsing does everything that does not
/// depend on which Spaces the user ticks; `result(including:)` does the rest.
public struct ArcSidebar: Equatable, Sendable {
    public struct ParsedSpace: Equatable, Sendable {
        public var space: ArcImportedSpace
        /// The Space's pinned zone, top to bottom, duplicates within the Space already dropped.
        public var items: [ArcImportedItem]
        public var skipped: ArcSkippedCounts
        /// What tells this Space's profile from the others of the file.
        var profileKey: String = ""
    }

    public var spaces: [ParsedSpace]
    /// Every favorite after duplicates were dropped, profile by profile. The first twelve fill the grid.
    public var favorites: [ArcImportedItem]
    /// Skipped while walking the favorites, plus Boosts and orphans.
    public var skippedOutsideSpaces: ArcSkippedCounts
    /// For each favorite, the key of the profile it belongs to.
    var favoriteProfileKeys: [String] = []

    /// The import result with only the Spaces at `ticked` (positions in `spaces`) included. Nil means all.
    public func result(including ticked: Set<Int>? = nil) -> ArcImportResult {
        let included = spaces.indices.filter { ticked?.contains($0) ?? true }
        var skipped = skippedOutsideSpaces
        var items = Array(favorites.prefix(LifeboatDocument.maximumFavorites))
        var counts = ArcImportCounts(spaces: included.count, favorites: items.count)

        // The first imported Space of a favorite's own profile, or failing that the first of all.
        func home(ofFavorite index: Int) -> Int? {
            let key = favoriteProfileKeys.indices.contains(index) ? favoriteProfileKeys[index] : ""
            return included.first { spaces[$0].profileKey == key } ?? included.first
        }
        let favoriteHomes = items.indices.map { index in home(ofFavorite: index).map { spaces[$0].space.name } }

        // Favorites beyond the twelfth become pinned tabs at the end of that Space, unless it
        // already pins the same address.
        var extras: [Int: [ArcImportedItem]] = [:]
        for index in favorites.indices.dropFirst(LifeboatDocument.maximumFavorites) {
            guard let target = home(ofFavorite: index) else {
                // With no Space to take them, the extra favorites cannot be imported.
                skipped.other += 1
                continue
            }
            extras[target, default: []].append(favorites[index])
        }

        for index in included {
            let parsed = spaces[index]
            skipped = skipped + parsed.skipped
            var spaceItems = parsed.items
            if let more = extras[index] {
                var pinned = Set(spaceItems.compactMap { $0.kind == .pin ? $0.url.map(AddressNormalizer.normalize) : nil })
                for extra in more {
                    guard let url = extra.url else { continue }
                    if pinned.insert(AddressNormalizer.normalize(url)).inserted {
                        spaceItems.append(ArcImportedItem(space: parsed.space.name, kind: .pin, title: extra.title,
                                                          customTitle: extra.customTitle, url: url, folderPath: [],
                                                          arcId: extra.arcId))
                    } else {
                        skipped.duplicates += 1
                    }
                }
            }
            counts.folders += spaceItems.filter { $0.kind == .folder }.count
            counts.pinnedTabs += spaceItems.filter { $0.kind == .pin }.count
            items.append(contentsOf: spaceItems)
        }
        return ArcImportResult(counts: counts, skipped: skipped, spaces: included.map { spaces[$0].space }, items: items,
                               favoriteHomes: favoriteHomes)
    }
}

public enum ArcSidebarParser {
    public static let defaultSpaceID = "thebrowser.company.defaultPersonalSpaceID"
    public static let fallbackPalette = [
        "#3B82F6", "#EF4444", "#F59E0B", "#10B981", "#8B5CF6", "#EC4899", "#14B8A6", "#64748B",
    ]
    public static let defaultProfileName = "Default"

    /// Parses the bytes of a sidebar file.
    /// - Parameter boostsFolder: Arc's Boosts folder, if one was found. Only counted, never read.
    public static func parse(_ data: Data, boostsFolder: URL? = nil) throws(ArcImportError) -> ArcSidebar {
        guard data.count <= ImportLimits.maximumFileBytes else {
            throw .unrecognised(part: .size, detail: "The file is \(data.count) bytes long.")
        }
        let root: JSONValue
        do {
            root = try JSONValue.parse(data)
        } catch {
            throw .unrecognised(part: .json, detail: error.message)
        }

        // The main sidebar is the container object right after the first `global` marker. Without
        // a marker, or with nothing usable after it, it is the container object with the most Spaces.
        guard let containers = root.objectValue?["sidebar"]?.objectValue?["containers"]?.arrayValue else {
            throw .unrecognised(part: .sidebar, detail: "sidebar.containers is not a list.")
        }
        func container(_ value: JSONValue) -> JSONObject? {
            guard let object = value.objectValue, object["spaces"]?.arrayValue != nil, object["items"]?.arrayValue != nil else {
                return nil
            }
            return object
        }
        var found: JSONObject?
        if let marker = containers.firstIndex(where: { $0.objectValue?["global"] != nil }), marker + 1 < containers.count {
            found = container(containers[marker + 1])
        }
        if found == nil {
            var most = -1
            for value in containers {
                guard let candidate = container(value) else { continue }
                let count = (candidate["spaces"]?.arrayValue ?? []).filter { $0.objectValue != nil }.count
                if count > most {
                    found = candidate
                    most = count
                }
            }
        }
        guard let main = found else {
            throw .unrecognised(part: .sidebar, detail: "There is no sidebar with spaces and items.")
        }

        let spaceObjects = (main["spaces"]?.arrayValue ?? []).compactMap(\.objectValue)
        guard !spaceObjects.isEmpty else { throw .unrecognised(part: .spaces, detail: "The file holds no Space.") }

        var sections: [(pinned: String?, unpinned: String?)] = []
        var knownSectionIDs: Set<String> = []
        for space in spaceObjects {
            let ids = sectionIDs(of: space)
            knownSectionIDs.formUnion(ids.all)
            sections.append((ids.pinned, ids.unpinned))
        }
        let profiles = spaceObjects.map { profileName($0["profile"]) }

        // Favorites roots, each on the profile written just before it.
        var favoriteRoots: [(id: String, profile: String)] = []
        let top = main["topAppsContainerIDs"]?.arrayValue ?? []
        for (index, value) in top.enumerated() {
            guard let id = value.stringValue, !favoriteRoots.contains(where: { $0.id == id }) else { continue }
            let before: JSONValue? = index > 0 ? top[index - 1] : nil
            favoriteRoots.append((id, before?.objectValue != nil ? profileName(before) : defaultProfileName))
        }
        knownSectionIDs.formUnion(favoriteRoots.map(\.id))
        var profileOrder = [defaultProfileName]
        for root in favoriteRoots where !profileOrder.contains(root.profile) { profileOrder.append(root.profile) }

        var tree = Tree(rawItems: main["items"]?.arrayValue ?? [])
        var outside = ArcSkippedCounts()
        outside.orphans = tree.orphanCount(sectionIDs: knownSectionIDs)

        // Favorites first: profile by profile, the default profile first.
        var favorites: [ArcImportedItem] = []
        var favoriteProfiles: [String] = []
        var seenFavorites: Set<String> = []
        for profile in profileOrder {
            for root in favoriteRoots where root.profile == profile {
                var rows: [ArcImportedItem] = []
                tree.walk(parent: root.id, context: .favorites, space: nil, path: [], level: 1, into: &rows, skipped: &outside)
                for favorite in rows {
                    guard let url = favorite.url else { continue }
                    if seenFavorites.insert(AddressNormalizer.normalize(url)).inserted {
                        favorites.append(favorite)
                        favoriteProfiles.append(profile)
                    } else {
                        outside.duplicates += 1
                    }
                }
            }
        }

        // Then each Space: its pinned section, then its unpinned section.
        var spaces: [ArcSidebar.ParsedSpace] = []
        var usedNames: Set<String> = []
        for (index, object) in spaceObjects.enumerated() {
            let name = spaceName(object, position: index, used: &usedNames)
            let imported = ArcImportedSpace(name: name, color: color(of: object, position: index), icon: icon(of: object),
                                            arcProfile: profiles[index], arcId: object["id"]?.stringValue,
                                            note: sections[index].pinned == nil ? .noPinnedSection : nil, searchProfile: nil)
            var skipped = ArcSkippedCounts()
            var rows: [ArcImportedItem] = []
            if let pinned = sections[index].pinned {
                tree.walk(parent: pinned, context: .pinned, space: name, path: [], level: 1, into: &rows, skipped: &skipped)
            }
            if let unpinned = sections[index].unpinned {
                var ignored: [ArcImportedItem] = []
                tree.walk(parent: unpinned, context: .unpinned, space: name, path: [], level: 1, into: &ignored, skipped: &skipped)
            }
            // Within one Space a later pinned tab with the same address is dropped.
            var seen: Set<String> = []
            var kept: [ArcImportedItem] = []
            for item in rows {
                if item.kind == .pin, let url = item.url, !seen.insert(AddressNormalizer.normalize(url)).inserted {
                    skipped.duplicates += 1
                    continue
                }
                kept.append(item)
            }
            spaces.append(ArcSidebar.ParsedSpace(space: imported, items: kept, skipped: skipped, profileKey: profiles[index]))
        }

        outside.boosts = boostsFolder.map(countBoosts(in:)) ?? 0
        return ArcSidebar(spaces: spaces, favorites: favorites, skippedOutsideSpaces: outside,
                          favoriteProfileKeys: favoriteProfiles)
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

    /// The two section ids of a Space: `newContainerIDs` first, `containerIDs` for whatever it
    /// lacks, label by label. A label is the plain string or an object keyed by it. `all` is
    /// every id that follows a label in either list.
    static func sectionIDs(of space: JSONObject) -> (pinned: String?, unpinned: String?, all: [String]) {
        var pinned: String?
        var unpinned: String?
        var all: [String] = []
        for key in ["newContainerIDs", "containerIDs"] {
            guard let elements = space[key]?.arrayValue, elements.count > 1 else { continue }
            for index in 0..<(elements.count - 1) {
                guard let id = elements[index + 1].stringValue else { continue }
                let marker = elements[index]
                if marker.stringValue == "pinned" || marker.objectValue?["pinned"] != nil {
                    pinned = pinned ?? id
                    all.append(id)
                }
                if marker.stringValue == "unpinned" || marker.objectValue?["unpinned"] != nil {
                    unpinned = unpinned ?? id
                    all.append(id)
                }
            }
        }
        return (pinned, unpinned, all)
    }

    /// `Default`, or the directory of a custom profile, with or without the `_0` wrapper.
    static func profileName(_ value: JSONValue?) -> String {
        guard let custom = value?.objectValue?["custom"]?.objectValue else { return defaultProfileName }
        let inner = custom["_0"]?.objectValue ?? custom
        guard let name = inner["directoryBasename"]?.stringValue, !name.isEmpty else { return defaultProfileName }
        return name
    }

    private static func spaceName(_ space: JSONObject, position: Int, used: inout Set<String>) -> String {
        var name = ImportText.trimmed(space["title"]?.stringValue)
        if name.isEmpty {
            name = space["id"]?.stringValue == defaultSpaceID ? "Personal" : "Space \(position + 1)"
        }
        return unique(name, among: &used)
    }

    /// The name, or the name with ` 2`, ` 3` and so on appended until it differs from every name already given.
    static func unique(_ name: String, among used: inout Set<String>) -> String {
        var result = name
        var number = 2
        while used.contains(result.lowercased()) {
            result = "\(name) \(number)"
            number += 1
        }
        used.insert(result.lowercased())
        return result
    }

    private static func color(of space: JSONObject, position: Int) -> String {
        let theme = space["customInfo"]?.objectValue?["windowTheme"]
        let style = theme?.path("background", "single", "_0", "style", "color", "_0")
        if let value = theme?.path("primaryColorPalette", "midTone").flatMap(hex) { return value }
        if let value = style?.path("blendedSingleColor", "_0", "color").flatMap(hex) { return value }
        for stop in style?.path("blendedGradient", "_0", "baseColors")?.arrayValue ?? [] {
            if let value = hex(stop) { return value }
        }
        return fallbackPalette[position % fallbackPalette.count]
    }

    private static func hex(_ value: JSONValue) -> String? {
        guard let object = value.objectValue, let red = object["red"]?.numberValue, let green = object["green"]?.numberValue,
              let blue = object["blue"]?.numberValue else { return nil }
        func byte(_ component: Double) -> Int { Int((min(1, max(0, component)) * 255 + 0.5).rounded(.down)) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    private static func icon(of space: JSONObject) -> String? {
        guard let type = space["customInfo"]?.objectValue?["iconType"]?.objectValue else { return nil }
        if let emoji = type["emoji_v2"]?.stringValue, !emoji.isEmpty { return emoji }
        if case .int(let code)? = type["emoji"], code > 0, code <= 0x10FFFF, let scalar = Unicode.Scalar(UInt32(code)) {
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
                guard let object = value.objectValue, let id = object["id"]?.stringValue, indexByID[id] == nil else { continue }
                indexByID[id] = nodes.count
                let parent = object["parentID"]?.stringValue
                if let parent { childrenByParent[parent, default: []].append(nodes.count) }
                nodes.append(Node(id: id, object: object, parent: parent))
            }
        }

        /// How many tabs and folders have a parent that names nothing: not an item, and not a
        /// section id. Counted over the whole list, so it does not depend on what the walk reaches.
        func orphanCount(sectionIDs: Set<String>) -> Int {
            var count = 0
            for node in nodes {
                guard let parent = node.parent, indexByID[parent] == nil, !sectionIDs.contains(parent),
                      let data = node.object["data"]?.objectValue, data["tab"] != nil || data["list"] != nil else { continue }
                count += 1
            }
            return count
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

        /// Visits the children of `parent`. `level` is their level: 1 for a section's own items.
        /// The recursion is bounded by `ImportLimits.arcWalkLevels`, and an item is visited at most
        /// once, so no file can make this loop or run out of stack.
        mutating func walk(parent: String, context: Context, space: String?, path: [String], level: Int,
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
                    let stored = ImportText.trimmed(tab["savedURL"]?.stringValue)
                    guard ImportText.isImportable(stored) else {
                        skipped.other += 1
                        continue
                    }
                    let url = ImportText.removingCredentials(stored)
                    let saved = ImportText.trimmed(tab["savedTitle"]?.stringValue)
                    let title = saved.isEmpty ? url : saved
                    let typed = ImportText.trimmed(node.object["title"]?.stringValue)
                    let custom = typed.isEmpty || typed == title ? nil : typed
                    items.append(ArcImportedItem(space: context == .favorites ? nil : space,
                                                 kind: context == .favorites ? .favorite : .pin, title: title,
                                                 customTitle: custom, url: url,
                                                 folderPath: context == .favorites ? [] : path, arcId: node.id))
                case .folder:
                    guard level <= ImportLimits.arcWalkLevels else {
                        // Too deep to follow: skipped whole, and counted once.
                        skipped.other += 1
                        continue
                    }
                    var inner = path
                    if context == .pinned, path.count < LifeboatDocument.maximumFolderDepth {
                        let typed = ImportText.trimmed(node.object["title"]?.stringValue)
                        let title = typed.isEmpty ? "Untitled Folder" : typed
                        items.append(ArcImportedItem(space: space, kind: .folder, title: title, customTitle: nil,
                                                     url: nil, folderPath: path, arcId: node.id))
                        inner.append(title)
                    }
                    // Elsewhere, and below level 3, the folder is not kept but its contents still are.
                    walk(parent: node.id, context: context, space: space, path: inner, level: level + 1, into: &items,
                         skipped: &skipped)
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
