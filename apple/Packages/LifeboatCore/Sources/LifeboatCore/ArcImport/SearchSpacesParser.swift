import Foundation

// Reads the `search-spaces` JSON file, the Spaces export of the Search browser, exactly as
// shared/fixtures/search-spaces/README.md lays down (build document X2). The result has the shape
// of a parsed Arc sidebar, so the preview, the matching and the saving are the ones Arc import uses.

public enum SearchSpacesParser {
    public static let formatName = "search-spaces"
    public static let supportedVersion = 1
    /// The export's palette by index, as `#RRGGBB`. Index 0 is "no colour".
    public static let palette: [Int: String] = [1: "#4285F5", 2: "#33A873", 3: "#F59E33", 4: "#E65466", 5: "#9E66E6"]

    /// Reads a `search-spaces` file from disk. A file over 64 MB is refused without being read.
    public static func read(_ url: URL) throws(SidebarImportError) -> ArcSidebar {
        try parse(SidebarImportFile.contents(of: url, kind: .searchSpaces))
    }

    /// Parses the bytes of a `search-spaces` file. In the result, `skipped.unpinnedTabs` counts the
    /// file's open tabs, and each Space carries its profile's name as `searchProfile`.
    public static func parse(_ data: Data) throws(SidebarImportError) -> ArcSidebar {
        func refuse(_ part: ImportFilePart, _ detail: String) -> SidebarImportError {
            .unrecognised(kind: .searchSpaces, part: part, detail: detail)
        }
        guard data.count <= ImportLimits.maximumFileBytes else { throw refuse(.size, "The file is \(data.count) bytes long.") }
        let parsed: JSONValue
        do {
            parsed = try JSONValue.parse(data)
        } catch {
            throw refuse(.json, error.message)
        }
        guard let root = parsed.objectValue, root["format"]?.stringValue == formatName else {
            throw refuse(.format, "The file does not say that it is a search-spaces file.")
        }
        // Checked before the rest of the shape, so that a newer file is called newer, not damaged.
        if let version = root["version"]?.numberValue, root["version"]?.boolValue == nil, version > Double(supportedVersion) {
            throw refuse(.version, "The file is version \(version).")
        }
        guard let profileValues = root["profiles"]?.arrayValue else { throw refuse(.format, "profiles is not a list.") }
        let profiles = profileValues.compactMap(\.objectValue)

        var found: [(profile: Int, space: JSONObject)] = []
        var profileNames: [String] = []
        for (index, profile) in profiles.enumerated() {
            let name = ImportText.trimmed(profile["name"]?.stringValue)
            profileNames.append(name.isEmpty ? "Profile \(index + 1)" : name)
            for space in objects(profile["spaces"]) { found.append((index, space)) }
        }
        guard !found.isEmpty else { throw refuse(.spaces, "No profile holds a Space.") }

        var outside = ArcSkippedCounts()

        // Favorites: each profile's "every Space" pins, profile by profile, each address once.
        var favorites: [ArcImportedItem] = []
        var favoriteProfiles: [String] = []
        var seenFavorites: Set<String> = []
        for (index, profile) in profiles.enumerated() {
            for entry in objects(profile["everySpace"]) {
                guard let link = link(entry, skipped: &outside) else { continue }
                if seenFavorites.insert(AddressNormalizer.normalize(link.url)).inserted {
                    favorites.append(ArcImportedItem(space: nil, kind: .favorite, title: link.title, url: link.url))
                    favoriteProfiles.append(profileKey(index))
                } else {
                    outside.duplicates += 1
                }
            }
        }

        var spaces: [ArcSidebar.ParsedSpace] = []
        var usedNames: Set<String> = []
        for (position, entry) in found.enumerated() {
            let typed = ImportText.trimmed(entry.space["name"]?.stringValue)
            let name = ArcSidebarParser.unique(typed.isEmpty ? "Space \(position + 1)" : typed, among: &usedNames)
            let iconName = ImportText.trimmed(entry.space["icon"]?.stringValue)
            let imported = ArcImportedSpace(name: name, color: colour(of: entry.space, position: position),
                                            icon: iconName.isEmpty ? nil : "symbol:\(iconName)", arcProfile: nil, arcId: nil,
                                            note: nil, searchProfile: profileNames[entry.profile])
            var skipped = ArcSkippedCounts()
            let zone = pinnedZone(of: entry.space, named: name, skipped: &skipped)
            skipped.unpinnedTabs += objects(entry.space["tabs"]).count
            // Within one Space a later pinned tab with the same address is dropped.
            var seen: Set<String> = []
            var kept: [ArcImportedItem] = []
            for item in zone {
                if item.kind == .pin, let url = item.url, !seen.insert(AddressNormalizer.normalize(url)).inserted {
                    skipped.duplicates += 1
                    continue
                }
                kept.append(item)
            }
            spaces.append(ArcSidebar.ParsedSpace(space: imported, items: kept, skipped: skipped,
                                                 profileKey: profileKey(entry.profile)))
        }
        return ArcSidebar(spaces: spaces, favorites: favorites, skippedOutsideSpaces: outside,
                          favoriteProfileKeys: favoriteProfiles)
    }

    private static func profileKey(_ index: Int) -> String { "profile \(index)" }

    private static func objects(_ value: JSONValue?) -> [JSONObject] {
        (value?.arrayValue ?? []).compactMap(\.objectValue)
    }

    /// A pin or favorite from `{title, url}`. Nil, and counted under `other`, when it is not a web address.
    private static func link(_ entry: JSONObject, skipped: inout ArcSkippedCounts) -> (title: String, url: String)? {
        let stored = ImportText.trimmed(entry["url"]?.stringValue)
        guard !stored.isEmpty, ImportText.isImportable(stored) else {
            skipped.other += 1
            return nil
        }
        let url = ImportText.removingCredentials(stored)
        let title = ImportText.trimmed(entry["title"]?.stringValue)
        return (title.isEmpty ? url : title, url)
    }

    private static func isHex(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard bytes.count == 7, bytes[0] == 0x23 else { return false }
        return bytes.dropFirst().allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x46) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    private static func colour(of space: JSONObject, position: Int) -> String {
        if let colours = space["gradient"]?.objectValue?["colours"]?.arrayValue {
            let readable = colours.compactMap(\.stringValue).filter(isHex)
            if readable.count >= 2 { return readable[0].uppercased() }
        }
        if let value = space["colour"], value.boolValue == nil, let number = value.numberValue, number == number.rounded(),
           abs(number) < 1_000_000, let hex = palette[Int(number)] {
            return hex
        }
        return ArcSidebarParser.fallbackPalette[position % ArcSidebarParser.fallbackPalette.count]
    }

    /// The Space's pinned zone, top to bottom: the squares first, then level by level the folders
    /// and after them the rows. No recursion: folders may nest to any depth.
    private static func pinnedZone(of space: JSONObject, named name: String, skipped: inout ArcSkippedCounts) -> [ArcImportedItem] {
        var folders: [String: JSONObject] = [:]
        var folderOrder: [String] = []
        var live: Set<String> = []
        for folder in objects(space["folders"]) {
            guard let id = folder["id"]?.stringValue, !id.isEmpty, folders[id] == nil, !live.contains(id) else { continue }
            if !ImportText.trimmed(folder["feed"]?.stringValue).isEmpty {
                // A live folder: its posts are not pins.
                live.insert(id)
                skipped.other += 1
                continue
            }
            folders[id] = folder
            folderOrder.append(id)
        }
        func parent(of id: String) -> String? {
            guard let named = folders[id]?["parent"]?.stringValue, folders[named] != nil else { return nil }
            // A folder on a loop of parents sits at the top level.
            var current: String? = named
            var steps = 0
            while let now = current, steps <= folders.count {
                if now == id { return nil }
                let next = folders[now]?["parent"]?.stringValue
                current = next.flatMap { folders[$0] != nil ? $0 : nil }
                steps += 1
            }
            return named
        }
        var inside: [String?: [String]] = [:]
        for id in folderOrder { inside[parent(of: id), default: []].append(id) }

        var squares: [(title: String, url: String)] = []
        var rows: [String?: [(title: String, url: String)]] = [:]
        for pin in objects(space["pins"]) {
            guard let link = link(pin, skipped: &skipped) else { continue }
            if pin["listed"]?.boolValue == true {
                let place = pin["folder"]?.stringValue.flatMap { folders[$0] != nil ? $0 : nil }
                rows[place, default: []].append(link)
            } else {
                squares.append(link)
            }
        }

        var out = squares.map { ArcImportedItem(space: name, kind: .pin, title: $0.title, url: $0.url) }
        // The folder being written, the path inside it, and the next of its folders to write.
        var stack: [(folder: String?, path: [String], next: Int)] = [(nil, [], 0)]
        while let frame = stack.last {
            let below = inside[frame.folder] ?? []
            if frame.next < below.count {
                stack[stack.count - 1].next += 1
                let id = below[frame.next]
                let typed = ImportText.trimmed(folders[id]?["name"]?.stringValue)
                let title = typed.isEmpty ? "Untitled Folder" : typed
                if frame.path.count >= LifeboatDocument.maximumFolderDepth {
                    // Too deep: not created, its contents take its place.
                    stack.append((id, frame.path, 0))
                } else {
                    out.append(ArcImportedItem(space: name, kind: .folder, title: title, folderPath: frame.path))
                    stack.append((id, frame.path + [title], 0))
                }
            } else {
                for row in rows[frame.folder] ?? [] {
                    out.append(ArcImportedItem(space: name, kind: .pin, title: row.title, url: row.url, folderPath: frame.path))
                }
                stack.removeLast()
            }
        }
        return out
    }
}
