import Foundation

/// One record before and after a change. `before` nil means it was added, `after` nil that it was deleted.
public struct RecordChange<Value: Equatable & Sendable>: Equatable, Sendable {
    public var before: Value?
    public var after: Value?

    public init(before: Value?, after: Value?) {
        self.before = before
        self.after = after
    }

    var inverted: RecordChange<Value> { RecordChange(before: after, after: before) }
}

/// The exact difference between two documents, record by record. Applying the inverse undoes a
/// change without touching anything else that changed since.
public struct DocumentPatch: Equatable, Sendable {
    public var spaces: [SpaceID: RecordChange<Space>] = [:]
    public var items: [ItemID: RecordChange<Item>] = [:]
    public var rules: [RuleID: RecordChange<RoutingRule>] = [:]
    public var boosts: [BoostID: RecordChange<Boost>] = [:]
    /// Top-level settings keys.
    public var settings: [String: RecordChange<JSONValue>] = [:]
    public var fallback: RecordChange<RoutingFallback>?
    /// Unknown top-level properties of the document.
    public var extra: [String: RecordChange<JSONValue>] = [:]
    /// Deletion records, by the id of the record that was deleted. They are part of the patch so
    /// that undoing a change puts them back exactly: undoing a deletion removes its tombstone, and
    /// undoing an import does not leave tombstones that would keep the same file from being imported again.
    public var tombstones: [String: RecordChange<Tombstone>] = [:]

    public init() {}

    public var isEmpty: Bool {
        hasNoRecordChanges && tombstones.isEmpty
    }

    /// True when nothing but tombstones changed.
    public var hasNoRecordChanges: Bool {
        spaces.isEmpty && items.isEmpty && rules.isEmpty && boosts.isEmpty && settings.isEmpty && fallback == nil
            && extra.isEmpty
    }

    public var inverted: DocumentPatch {
        var patch = DocumentPatch()
        patch.spaces = spaces.mapValues(\.inverted)
        patch.items = items.mapValues(\.inverted)
        patch.rules = rules.mapValues(\.inverted)
        patch.boosts = boosts.mapValues(\.inverted)
        patch.settings = settings.mapValues(\.inverted)
        patch.fallback = fallback?.inverted
        patch.extra = extra.mapValues(\.inverted)
        patch.tombstones = tombstones.mapValues(\.inverted)
        return patch
    }

    /// Records (Spaces, items, rules, Boosts) the patch adds, changes and deletes.
    public var addedCount: Int { count { !$0 && $1 } }
    public var changedCount: Int { count { $0 && $1 } }
    public var deletedCount: Int { count { $0 && !$1 } }

    /// Ids of every record the patch deletes.
    public var deletedIDs: [String] {
        spaces.filter { $0.value.after == nil }.map(\.key) + items.filter { $0.value.after == nil }.map(\.key)
            + rules.filter { $0.value.after == nil }.map(\.key) + boosts.filter { $0.value.after == nil }.map(\.key)
    }

    /// Ids of every record the patch adds or changes.
    public var writtenIDs: [String] {
        spaces.filter { $0.value.after != nil }.map(\.key) + items.filter { $0.value.after != nil }.map(\.key)
            + rules.filter { $0.value.after != nil }.map(\.key) + boosts.filter { $0.value.after != nil }.map(\.key)
    }

    private func count(_ test: (_ hadBefore: Bool, _ hasAfter: Bool) -> Bool) -> Int {
        func tally<V>(_ changes: [String: RecordChange<V>]) -> Int {
            changes.values.filter { test($0.before != nil, $0.after != nil) }.count
        }
        return tally(spaces) + tally(items) + tally(rules) + tally(boosts)
    }

    // MARK: Diff

    public static func diff(from old: LifeboatDocument, to new: LifeboatDocument) -> DocumentPatch {
        var patch = DocumentPatch()
        patch.spaces = changes(old.spaces, new.spaces)
        patch.items = changes(old.items, new.items)
        patch.rules = changes(old.rules, new.rules)
        patch.boosts = changes(old.boosts, new.boosts)
        patch.settings = changes(old.settings.raw, new.settings.raw)
        patch.extra = changes(old.extra, new.extra)
        patch.tombstones = changes(old.tombstones, new.tombstones)
        if old.routingFallback != new.routingFallback {
            patch.fallback = RecordChange(before: old.routingFallback, after: new.routingFallback)
        }
        return patch
    }

    private static func changes<R: Identifiable & Equatable & Sendable>(_ old: [R], _ new: [R]) -> [String: RecordChange<R>]
    where R.ID == String {
        if old == new { return [:] }
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [String: RecordChange<R>] = [:]
        var seen: Set<String> = []
        for record in new where seen.insert(record.id).inserted {
            if let previous = before[record.id] {
                if previous != record { result[record.id] = RecordChange(before: previous, after: record) }
            } else {
                result[record.id] = RecordChange(before: nil, after: record)
            }
        }
        for record in old where !seen.contains(record.id) {
            result[record.id] = RecordChange(before: record, after: nil)
        }
        return result
    }

    private static func changes(_ old: JSONObject, _ new: JSONObject) -> [String: RecordChange<JSONValue>] {
        if old == new { return [:] }
        var result: [String: RecordChange<JSONValue>] = [:]
        for (key, value) in new where old[key] != value { result[key] = RecordChange(before: old[key], after: value) }
        for (key, value) in old where new[key] == nil { result[key] = RecordChange(before: value, after: nil) }
        return result
    }

    // MARK: Apply

    /// Sets every record the patch names to its `after` state. Records the patch does not name are left alone.
    public func apply(to document: inout LifeboatDocument) {
        Self.apply(spaces, to: &document.spaces)
        Self.apply(items, to: &document.items)
        Self.apply(rules, to: &document.rules)
        Self.apply(boosts, to: &document.boosts)
        for (key, change) in settings { document.settings.raw[key] = change.after }
        for (key, change) in extra { document.extra[key] = change.after }
        if let after = fallback?.after { document.routingFallback = after }
        Self.apply(tombstones, to: &document.tombstones)
    }

    private static func apply<R: Identifiable & Equatable & Sendable>(_ changes: [String: RecordChange<R>], to records: inout [R])
    where R.ID == String {
        guard !changes.isEmpty else { return }
        var remaining = changes
        var result: [R] = []
        result.reserveCapacity(records.count)
        for record in records {
            if let change = remaining.removeValue(forKey: record.id) {
                if let after = change.after { result.append(after) }
            } else {
                result.append(record)
            }
        }
        // Additions go in a stable order so the same patch always gives the same document.
        for key in remaining.keys.sorted() {
            if let after = remaining[key]?.after { result.append(after) }
        }
        records = result
    }
}
