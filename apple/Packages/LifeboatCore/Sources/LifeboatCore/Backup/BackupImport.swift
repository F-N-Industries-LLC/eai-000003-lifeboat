import Foundation

public enum ImportMode: String, Sendable, CaseIterable {
    /// Records are matched and combined; nothing the file merely lacks is deleted.
    case merge
    /// The file's Spaces, items, rules, fallback, Boosts and settings replace the device's.
    case replace
}

/// How many records of each kind a document holds.
public struct RecordCounts: Equatable, Sendable {
    public var spaces = 0
    public var favorites = 0
    public var pins = 0
    public var folders = 0
    public var splitPairs = 0
    public var rules = 0
    public var boosts = 0
    public var archive = 0
    public var tombstones = 0

    public init() {}

    public init(_ document: LifeboatDocument) {
        spaces = document.spaces.count
        for item in document.items {
            switch item.kind {
            case .favorite: favorites += 1
            case .pin: pins += 1
            case .folder: folders += 1
            case .splitPair: splitPairs += 1
            }
        }
        rules = document.rules.count
        boosts = document.boosts.count
        archive = document.archive?.count ?? 0
        tombstones = document.tombstones.count
    }
}

/// What an import would do, shown to the user before anything is applied (F9 requirement 2).
public struct ImportPreview: Equatable, Sendable {
    public var mode: ImportMode
    /// What the file holds.
    public var file: RecordCounts
    /// What the device holds now, and what it would hold afterwards.
    public var before: RecordCounts
    public var after: RecordCounts
    /// Records that would be new, changed and deleted on the device (Spaces, items, rules and Boosts together).
    public var added: Int
    public var changed: Int
    public var deleted: Int
    /// Sites of imported Boosts whose JavaScript arrives switched off.
    public var javascriptTurnedOff: [String]
    /// Spaces a tombstone in the file deletes. Their open tabs are archived first.
    public var spacesDeleted: [String]

    /// One sentence per line, ready to show.
    public var lines: [String] {
        var lines: [String] = []
        switch mode {
        case .replace:
            lines.append("Everything in Lifeboat on this Mac is replaced by the file: \(Self.describe(after)).")
        case .merge:
            lines.append("The file is combined with what is already here: \(added) added, \(changed) updated, \(deleted) deleted.")
            lines.append("Afterwards: \(Self.describe(after)).")
        }
        if file.archive > 0 { lines.append("\(file.archive) archive entries in the file are added to the archive.") }
        if !spacesDeleted.isEmpty {
            lines.append("Deleted elsewhere and deleted here too: \(spacesDeleted.joined(separator: ", ")). Their open tabs go to the archive first.")
        }
        if !javascriptTurnedOff.isEmpty {
            lines.append("JavaScript in imported Boosts arrives switched off: \(javascriptTurnedOff.joined(separator: ", ")).")
        }
        return lines
    }

    private static func describe(_ counts: RecordCounts) -> String {
        func plural(_ count: Int, _ one: String, _ many: String) -> String { "\(count) \(count == 1 ? one : many)" }
        return [
            plural(counts.spaces, "Space", "Spaces"), plural(counts.favorites, "favorite", "favorites"),
            plural(counts.pins + counts.splitPairs, "pinned item", "pinned items"),
            plural(counts.folders, "folder", "folders"), plural(counts.rules, "routing rule", "routing rules"),
        ].joined(separator: ", ")
    }
}

/// The outcome of planning an import: the document the device would hold, and what must happen around it.
public struct ImportPlan: Equatable, Sendable {
    public var mode: ImportMode
    public var result: LifeboatDocument
    /// Device records the import deletes, in the order of the file's tombstones (Merge) or of the device (Replace).
    public var deletedIDs: [String]
    /// Spaces deleted by a tombstone in the file. Their open tabs must be archived before the plan is applied.
    public var tombstonedSpaceIDs: [SpaceID]
    /// The file's archive entries, to be added to the device's archive (ids already there are skipped).
    public var archiveEntries: [ArchiveEntry]
    public var preview: ImportPreview
    /// Spaces a deletion would have removed but that come back, because something in them was
    /// changed after the deletion (a pin added on the other side while the two were apart).
    public var revivedSpaceIDs: [SpaceID] = []
}

public struct MergeOptions: Sendable, Equatable {
    /// Match by id alone. Used between paired copies that descend from the same document.
    public var matchByIDOnly = false
    /// Keep `javascriptEnabled` as the incoming record has it. Off for a file import, where a Boost
    /// that has just been imported never arrives with its JavaScript running.
    public var keepJavaScriptEnabled = false
    /// Merge settings key by key, the later change winning by each side's `settingsUpdatedAt`.
    /// Used between an app and its paired extension. Off for a file import, where the file's
    /// settings only fill in what this device has never set.
    public var mergesSettingsByTime = false

    public init(matchByIDOnly: Bool = false, keepJavaScriptEnabled: Bool = false, mergesSettingsByTime: Bool = false) {
        self.matchByIDOnly = matchByIDOnly
        self.keepJavaScriptEnabled = keepJavaScriptEnabled
        self.mergesSettingsByTime = mergesSettingsByTime
    }
}

/// Import with Replace or Merge, exactly as shared/schema/README.md describes. Pure: it plans, the
/// caller applies.
public enum BackupImporter {
    public static func plan(file: LifeboatDocument, mode: ImportMode, device: LifeboatDocument,
                            options: MergeOptions = MergeOptions()) -> ImportPlan {
        var javascriptOff: [String] = []
        var deletedIDs: [String] = []
        var tombstonedSpaces: [SpaceID] = []
        var revivedSpaces: [SpaceID] = []
        var result: LifeboatDocument
        switch mode {
        case .replace:
            result = replace(device: device, file: file, options: options, javascriptOff: &javascriptOff,
                             deletedIDs: &deletedIDs)
        case .merge:
            result = merge(device: device, file: file, options: options, javascriptOff: &javascriptOff,
                           deletedIDs: &deletedIDs, tombstonedSpaces: &tombstonedSpaces, revivedSpaces: &revivedSpaces)
        }
        result.archive = nil
        result.version = LifeboatDocument.currentVersion

        let patch = DocumentPatch.diff(from: device, to: result)
        let spaceNames = Dictionary(device.spaces.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let preview = ImportPreview(
            mode: mode, file: RecordCounts(file), before: RecordCounts(device), after: RecordCounts(result),
            added: patch.addedCount, changed: patch.changedCount, deleted: patch.deletedCount,
            javascriptTurnedOff: javascriptOff, spacesDeleted: tombstonedSpaces.compactMap { spaceNames[$0] })
        return ImportPlan(mode: mode, result: result, deletedIDs: deletedIDs, tombstonedSpaceIDs: tombstonedSpaces,
                          archiveEntries: file.archive ?? [], preview: preview, revivedSpaceIDs: revivedSpaces)
    }

    // MARK: Replace

    private static func replace(device: LifeboatDocument, file: LifeboatDocument, options: MergeOptions,
                                javascriptOff: inout [String], deletedIDs: inout [String]) -> LifeboatDocument {
        var result = file
        if !options.keepJavaScriptEnabled {
            for index in result.boosts.indices where result.boosts[index].isJavaScriptEnabled {
                result.boosts[index].javascriptEnabled = false
                javascriptOff.append(result.boosts[index].site)
            }
        }
        let kept = Set(result.spaces.map(\.id)).union(result.items.map(\.id)).union(result.rules.map(\.id))
            .union(result.boosts.map(\.id))
        let deviceIDs = device.spaces.map(\.id) + device.items.map(\.id) + device.rules.map(\.id) + device.boosts.map(\.id)
        deletedIDs = deviceIDs.filter { !kept.contains($0) }
        result.tombstones = combinedTombstones(device.tombstones, file.tombstones, present: kept)
        return result
    }

    // MARK: Merge

    private static func later(_ incoming: Date?, than existing: Date?) -> Bool {
        // A missing updatedAt counts as the oldest. On a tie the device's copy stays.
        (incoming ?? .distantPast) > (existing ?? .distantPast)
    }

    /// The items of one Space that outlive its deletion at `deletedAt`: those changed after it, and
    /// the folders that hold them. Nothing is deleted that was changed after it was deleted.
    private static func survivors(of items: [Item], deletedAt: Date) -> Set<ItemID> {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var keep: Set<ItemID> = []
        for item in items where (item.updatedAt ?? .distantPast) > deletedAt {
            var current: Item? = item
            while let node = current, keep.insert(node.id).inserted {
                current = node.parentId.flatMap { byID[$0] }
            }
        }
        return keep
    }

    private static func merge(device: LifeboatDocument, file: LifeboatDocument, options: MergeOptions,
                              javascriptOff: inout [String], deletedIDs: inout [String],
                              tombstonedSpaces: inout [SpaceID], revivedSpaces: inout [SpaceID]) -> LifeboatDocument {
        var result = device
        let deviceTombstones = Dictionary(device.tombstones.map { ($0.id, $0.deletedAt) }, uniquingKeysWith: max)
        /// A record deleted on this device after the file's copy was last changed is not brought back.
        func deletedHere(_ id: String, _ updatedAt: Date?) -> Bool {
            guard let deletedAt = deviceTombstones[id] else { return false }
            return (updatedAt ?? .distantPast) < deletedAt
        }
        var usedIDs = Set(device.spaces.map(\.id)).union(device.items.map(\.id)).union(device.rules.map(\.id))
            .union(device.boosts.map(\.id))
        func freshID(_ wanted: String) -> String {
            let id = usedIDs.contains(wanted) ? LifeboatID.make() : wanted
            usedIDs.insert(id)
            return id
        }

        // Spaces: by id, then by name (trimmed, case-insensitive).
        var spaceMap: [SpaceID: SpaceID] = [:]
        var matchedSpaces: Set<Int> = []
        let spaceIndexByID = Dictionary(device.spaces.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let deviceSpaceOrder = device.spaces.indices.sorted { LifeboatDocument.byOrder(device.spaces[$0], device.spaces[$1]) }
        var nextSpaceOrder = device.nextSpaceOrder
        for incoming in file.sortedSpaces {
            var match = spaceIndexByID[incoming.id].flatMap { matchedSpaces.contains($0) ? nil : $0 }
            let matchedByID = match != nil
            if match == nil, !options.matchByIDOnly {
                let name = normalizedName(incoming.name)
                match = deviceSpaceOrder.first { !matchedSpaces.contains($0) && normalizedName(device.spaces[$0].name) == name }
            }
            if let index = match {
                matchedSpaces.insert(index)
                let existing = result.spaces[index]
                spaceMap[incoming.id] = existing.id
                if later(incoming.updatedAt, than: existing.updatedAt) {
                    var winner = incoming
                    winner.id = existing.id
                    // A record matched by content keeps its place on the device; one matched by id
                    // descends from the same record, so its place travels with it.
                    if !matchedByID { winner.order = existing.order }
                    result.spaces[index] = winner
                }
            } else if !deletedHere(incoming.id, incoming.updatedAt) {
                var added = incoming
                added.id = freshID(incoming.id)
                added.order = nextSpaceOrder
                nextSpaceOrder += 1
                result.spaces.append(added)
                spaceMap[incoming.id] = added.id
            }
        }

        // A Space deleted on this device comes back when the file holds something in it that was
        // changed after the deletion; only that, and the folders holding it, come back with it.
        var revivalKeep: [SpaceID: Set<ItemID>] = [:]
        for space in file.sortedSpaces where spaceMap[space.id] == nil {
            guard let deletedAt = deviceTombstones[space.id] else { continue }
            let children = file.items.filter { $0.spaceId == space.id && $0.kind != .favorite }
            let keep = survivors(of: children, deletedAt: deletedAt)
            guard let newest = children.filter({ keep.contains($0.id) }).compactMap(\.updatedAt).max() else { continue }
            var revived = space
            revived.id = freshID(space.id)
            revived.order = nextSpaceOrder
            nextSpaceOrder += 1
            // Stamped with the child's time, so the Space wins over the deletion on the other side too.
            revived.updatedAt = max(newest, space.updatedAt ?? .distantPast)
            result.spaces.append(revived)
            spaceMap[space.id] = revived.id
            revivalKeep[space.id] = keep
            revivedSpaces.append(revived.id)
        }

        // Items: parents before children, siblings in the file's order.
        var addressIndex: [String: [Int]] = [:]
        var folderIndex: [String: [Int]] = [:]
        let deviceItemOrder = device.items.indices.sorted { LifeboatDocument.byOrder(device.items[$0], device.items[$1]) }
        for index in deviceItemOrder {
            let item = device.items[index]
            if item.kind == .folder {
                folderIndex[folderKey(space: item.spaceId, parent: item.parentId, title: item.title), default: []].append(index)
            } else {
                addressIndex[addressKey(item, space: item.spaceId), default: []].append(index)
            }
        }
        let itemIndexByID = Dictionary(device.items.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        var matchedItems: Set<Int> = []
        var itemMap: [ItemID: ItemID] = [:]
        /// A file folder that was not brought in: its contents go to this parent instead.
        var replacementParent: [ItemID: ItemID?] = [:]
        var nextOrder: [String: Double] = [:]
        func zoneKey(_ item: Item) -> String {
            item.kind == .favorite ? "favorites" : "\(item.spaceId ?? "")|\(item.parentId ?? "")"
        }
        for item in device.items { nextOrder[zoneKey(item)] = max(nextOrder[zoneKey(item)] ?? 1, item.order + 1) }

        /// Children of a tombstoned Space that go with it; they are tombstoned so the other side drops them too.
        var childTombstones: [Tombstone] = []
        var childrenByParent: [ItemID?: [Item]] = [:]
        let fileItemIDs = Set(file.items.map(\.id))
        for item in file.items.sorted(by: LifeboatDocument.byOrder) {
            // A parent that is not in the file cannot be honoured; the item is treated as top level.
            let parent = item.parentId.flatMap { fileItemIDs.contains($0) ? $0 : nil }
            childrenByParent[parent, default: []].append(item)
        }
        var queue = childrenByParent[nil] ?? []
        var cursor = 0
        var visited: Set<ItemID> = []
        while cursor < queue.count {
            let incoming = queue[cursor]
            cursor += 1
            guard visited.insert(incoming.id).inserted else { continue }
            queue.append(contentsOf: childrenByParent[incoming.id] ?? [])

            let isFavorite = incoming.kind == .favorite
            if !isFavorite, let space = incoming.spaceId, let keep = revivalKeep[space], !keep.contains(incoming.id) {
                // In a Space that was deleted here and came back, but itself older than the deletion:
                // it went with the Space, so it is tombstoned and the other side drops it as well.
                replacementParent[incoming.id] = .some(nil)
                if let deletedAt = deviceTombstones[space] { childTombstones.append(Tombstone(id: incoming.id, deletedAt: deletedAt)) }
                continue
            }
            var mappedSpace: SpaceID?
            if !isFavorite {
                guard let space = incoming.spaceId.flatMap({ spaceMap[$0] }) else {
                    // Its Space was not brought in, so neither is the item.
                    replacementParent[incoming.id] = .some(nil)
                    continue
                }
                mappedSpace = space
            }
            var mappedParent: ItemID?
            if !isFavorite, let parent = incoming.parentId {
                if let mapped = itemMap[parent] {
                    mappedParent = mapped
                } else if let replacement = replacementParent[parent] {
                    mappedParent = replacement
                }
            }

            var match = itemIndexByID[incoming.id].flatMap { matchedItems.contains($0) ? nil : $0 }
            let matchedByID = match != nil
            if match == nil, !options.matchByIDOnly {
                let candidates: [Int]
                if incoming.kind == .folder {
                    candidates = folderIndex[folderKey(space: mappedSpace, parent: mappedParent, title: incoming.title)] ?? []
                } else {
                    candidates = addressIndex[addressKey(incoming, space: mappedSpace)] ?? []
                }
                match = candidates.first { !matchedItems.contains($0) }
            }

            if let index = match {
                matchedItems.insert(index)
                let existing = result.items[index]
                itemMap[incoming.id] = existing.id
                if later(incoming.updatedAt, than: existing.updatedAt) {
                    var winner = incoming
                    winner.id = existing.id
                    if matchedByID {
                        winner.spaceId = mappedSpace
                        winner.parentId = mappedParent
                    } else {
                        winner.spaceId = existing.spaceId
                        winner.parentId = existing.parentId
                        winner.order = existing.order
                    }
                    result.items[index] = winner
                }
            } else if deletedHere(incoming.id, incoming.updatedAt) {
                replacementParent[incoming.id] = .some(mappedParent)
            } else {
                var added = incoming
                added.id = freshID(incoming.id)
                added.spaceId = mappedSpace
                added.parentId = mappedParent
                let key = zoneKey(added)
                added.order = nextOrder[key] ?? 1
                nextOrder[key] = added.order + 1
                result.items.append(added)
                itemMap[incoming.id] = added.id
            }
        }

        // Rules: by id, then by everything that makes a rule what it is.
        func ruleKey(_ rule: RoutingRule, destination: String?) -> String {
            [rule.matchType.rawValue, rule.matchValue, rule.sourceApp ?? "\u{0}", rule.destinationKind.rawValue,
             destination ?? "\u{0}"].joined(separator: "\u{1}")
        }
        var ruleIndex: [String: [Int]] = [:]
        let deviceRuleOrder = device.rules.indices.sorted { LifeboatDocument.byOrder(device.rules[$0], device.rules[$1]) }
        for index in deviceRuleOrder {
            ruleIndex[ruleKey(device.rules[index], destination: device.rules[index].destinationValue), default: []].append(index)
        }
        let ruleIndexByID = Dictionary(device.rules.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        var matchedRules: Set<Int> = []
        var nextRuleOrder = device.nextRuleOrder
        for incoming in file.sortedRules {
            var destination = incoming.destinationValue
            if incoming.destinationKind == .space, let value = destination, let mapped = spaceMap[value] {
                destination = mapped
            }
            var match = ruleIndexByID[incoming.id].flatMap { matchedRules.contains($0) ? nil : $0 }
            let matchedByID = match != nil
            if match == nil, !options.matchByIDOnly {
                match = (ruleIndex[ruleKey(incoming, destination: destination)] ?? []).first { !matchedRules.contains($0) }
            }
            if let index = match {
                matchedRules.insert(index)
                let existing = result.rules[index]
                if later(incoming.updatedAt, than: existing.updatedAt) {
                    var winner = incoming
                    winner.id = existing.id
                    winner.destinationValue = destination
                    if !matchedByID { winner.order = existing.order }
                    result.rules[index] = winner
                }
            } else if !deletedHere(incoming.id, incoming.updatedAt) {
                var added = incoming
                added.id = freshID(incoming.id)
                added.destinationValue = destination
                added.order = nextRuleOrder
                nextRuleOrder += 1
                result.rules.append(added)
            }
        }

        // Boosts: by id, then by site.
        var matchedBoosts: Set<Int> = []
        for incoming in file.boosts {
            var match = device.boosts.firstIndex { $0.id == incoming.id }.flatMap { matchedBoosts.contains($0) ? nil : $0 }
            if match == nil, !options.matchByIDOnly {
                match = device.boosts.indices.first {
                    !matchedBoosts.contains($0) && device.boosts[$0].site.lowercased() == incoming.site.lowercased()
                }
            }
            var arriving = incoming
            var turnedOff = false
            if !options.keepJavaScriptEnabled, arriving.isJavaScriptEnabled {
                arriving.javascriptEnabled = false
                turnedOff = true
            }
            if let index = match {
                matchedBoosts.insert(index)
                let existing = result.boosts[index]
                if later(incoming.updatedAt, than: existing.updatedAt) {
                    arriving.id = existing.id
                    result.boosts[index] = arriving
                    if turnedOff { javascriptOff.append(arriving.site) }
                }
            } else if !deletedHere(incoming.id, incoming.updatedAt) {
                arriving.id = freshID(incoming.id)
                result.boosts.append(arriving)
                if turnedOff { javascriptOff.append(arriving.site) }
            }
        }

        // Tombstones in the file delete a device record only when the deletion is later than the
        // record's last change.
        let deviceIDs = Set(device.spaces.map(\.id)).union(device.items.map(\.id)).union(device.rules.map(\.id))
            .union(device.boosts.map(\.id))
        for tombstone in file.tombstones where deviceIDs.contains(tombstone.id) {
            let id = tombstone.id
            func isOlder(_ updatedAt: Date?) -> Bool { (updatedAt ?? .distantPast) < tombstone.deletedAt }
            if let index = result.spaces.firstIndex(where: { $0.id == id }) {
                guard isOlder(result.spaces[index].updatedAt) else { continue }
                // A Space's pinned items and folders go with it, except what was changed after the
                // deletion: that, and the folders holding it, stay, and keep their Space too.
                let children = result.items.filter { $0.spaceId == id }
                let keep = survivors(of: children, deletedAt: tombstone.deletedAt)
                let gone = children.filter { !keep.contains($0.id) }
                let goneIDs = Set(gone.map(\.id))
                result.items.removeAll { goneIDs.contains($0.id) }
                deletedIDs.append(contentsOf: gone.map(\.id).filter(deviceIDs.contains))
                childTombstones += gone.map { Tombstone(id: $0.id, deletedAt: tombstone.deletedAt) }
                if let newest = children.filter({ keep.contains($0.id) }).compactMap(\.updatedAt).max() {
                    result.spaces[index].updatedAt = newest
                    revivedSpaces.append(id)
                } else {
                    result.spaces.remove(at: index)
                    deletedIDs.append(id)
                    tombstonedSpaces.append(id)
                }
            } else if let index = result.items.firstIndex(where: { $0.id == id }) {
                guard isOlder(result.items[index].updatedAt) else { continue }
                let removed = result.items.remove(at: index)
                deletedIDs.append(id)
                if removed.kind == .folder {
                    // What was inside a deleted folder moves up; only the folder itself was deleted.
                    for child in result.items.indices where result.items[child].parentId == id {
                        result.items[child].parentId = removed.parentId
                    }
                }
            } else if let index = result.rules.firstIndex(where: { $0.id == id }) {
                guard isOlder(result.rules[index].updatedAt) else { continue }
                result.rules.remove(at: index)
                deletedIDs.append(id)
            } else if let index = result.boosts.firstIndex(where: { $0.id == id }) {
                guard isOlder(result.boosts[index].updatedAt) else { continue }
                result.boosts.remove(at: index)
                deletedIDs.append(id)
            }
        }

        if options.mergesSettingsByTime {
            result.settings = result.settings.merging(file.settings)
        }
        // Settings in the file win only for keys the device has never changed from the default.
        for (key, value) in file.settings.raw where !options.mergesSettingsByTime {
            guard let existing = result.settings.raw[key] else {
                result.settings.raw[key] = value
                continue
            }
            if key == Settings.Key.shortcuts.rawValue || key == Settings.Key.modules.rawValue,
               var merged = existing.objectValue, let incoming = value.objectValue {
                for (innerKey, innerValue) in incoming where merged[innerKey] == nil { merged[innerKey] = innerValue }
                result.settings.raw[key] = .object(merged)
            }
        }
        for (key, value) in file.extra where result.extra[key] == nil { result.extra[key] = value }

        let present = Set(result.spaces.map(\.id)).union(result.items.map(\.id)).union(result.rules.map(\.id))
            .union(result.boosts.map(\.id))
        result.tombstones = combinedTombstones(device.tombstones, file.tombstones + childTombstones, present: present)
        return result
    }

    // MARK: Helpers

    private static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func addressKey(_ item: Item, space: SpaceID?) -> String {
        let first = AddressNormalizer.normalize(item.url ?? "")
        let second = item.kind == .splitPair ? AddressNormalizer.normalize(item.secondUrl ?? "") : ""
        let scope = item.kind == .favorite ? "" : (space ?? "")
        return [item.kind.rawValue, scope, first, second].joined(separator: "\u{1}")
    }

    private static func folderKey(space: SpaceID?, parent: ItemID?, title: String) -> String {
        [space ?? "", parent ?? "", normalizedName(title)].joined(separator: "\u{1}")
    }

    /// Both sides' tombstones, the later one for an id that is on both, without ids that exist.
    private static func combinedTombstones(_ a: [Tombstone], _ b: [Tombstone], present: Set<String>) -> [Tombstone] {
        var byID: [String: Tombstone] = [:]
        var order: [String] = []
        for tombstone in a + b where !present.contains(tombstone.id) {
            if let existing = byID[tombstone.id] {
                if tombstone.deletedAt > existing.deletedAt { byID[tombstone.id] = tombstone }
            } else {
                byID[tombstone.id] = tombstone
                order.append(tombstone.id)
            }
        }
        return order.compactMap { byID[$0] }
    }
}
