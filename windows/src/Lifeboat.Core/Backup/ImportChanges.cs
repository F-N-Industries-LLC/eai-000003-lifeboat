using System.Text.Json;
using System.Text.Json.Nodes;
using Lifeboat.Core.Model;
using Lifeboat.Core.Sidebar;
using Lifeboat.Core.Store;

namespace Lifeboat.Core.Backup;

/// <summary>
/// What an import did to the document, record by record, so that its Undo can take back exactly
/// that and nothing else (constitution principle 8). Undoing never puts back a whole earlier
/// document: whatever the user or a paired extension changed after the import stays as it is. A
/// record is only taken back while it is still exactly as the import left it.
/// </summary>
public sealed class ImportChanges
{
    private sealed record Change<T>(string Id, T? Before, T? After, int Index) where T : class;

    private readonly List<Change<Space>> _spaces;
    private readonly List<Change<Item>> _items;
    private readonly List<Change<Rule>> _rules;
    private readonly List<Change<Boost>> _boosts;
    private readonly List<(string Key, string? Before, string? After)> _settings;
    private readonly List<(string Key, JsonElement? Before, JsonElement? After)> _extra;
    private readonly (RoutingFallback Before, RoutingFallback After)? _fallback;
    private readonly List<(Tombstone? Before, Tombstone? After)> _tombstones;

    private ImportChanges(LifeboatDocument before, LifeboatDocument after)
    {
        _spaces = Compare(before.Spaces, after.Spaces, s => s.Id);
        _items = Compare(before.Items, after.Items, i => i.Id);
        _rules = Compare(before.Rules, after.Rules, r => r.Id);
        _boosts = Compare(before.Boosts ?? [], after.Boosts ?? [], b => b.Id);
        _settings = before.Settings.Raw.Select(p => p.Key).Union(after.Settings.Raw.Select(p => p.Key), StringComparer.Ordinal)
            .Where(key => key != Settings.UpdatedAtKey)
            .Select(key => (key, Text(before.Settings.Raw[key], before.Settings.Has(key)), Text(after.Settings.Raw[key], after.Settings.Has(key))))
            .Where(c => c.Item2 != c.Item3)
            .ToList();
        var beforeExtra = before.Extra ?? [];
        var afterExtra = after.Extra ?? [];
        _extra = beforeExtra.Keys.Union(afterExtra.Keys, StringComparer.Ordinal)
            .Select(key => (key, beforeExtra.TryGetValue(key, out var b) ? b.Clone() : (JsonElement?)null, afterExtra.TryGetValue(key, out var a) ? a.Clone() : (JsonElement?)null))
            .Where(c => Text(c.Item2) != Text(c.Item3))
            .ToList();
        if (LifeboatJson.Serialize(before.RoutingFallback) != LifeboatJson.Serialize(after.RoutingFallback))
            _fallback = (LifeboatJson.Clone(before.RoutingFallback), LifeboatJson.Clone(after.RoutingFallback));
        var beforeTombstones = (before.Tombstones ?? []).GroupBy(t => t.Id).ToDictionary(g => g.Key, g => g.Last());
        var afterTombstones = (after.Tombstones ?? []).GroupBy(t => t.Id).ToDictionary(g => g.Key, g => g.Last());
        _tombstones = beforeTombstones.Keys.Union(afterTombstones.Keys)
            .Select(id => (beforeTombstones.GetValueOrDefault(id), afterTombstones.GetValueOrDefault(id)))
            .Where(c => Text(c.Item1) != Text(c.Item2))
            .Select(c => (c.Item1 is null ? null : LifeboatJson.Clone(c.Item1), c.Item2 is null ? null : LifeboatJson.Clone(c.Item2)))
            .ToList();
    }

    /// <summary>Work out what turning <paramref name="before"/> into <paramref name="after"/> changed. Neither is modified.</summary>
    public static ImportChanges Between(LifeboatDocument before, LifeboatDocument after) => new(before, after);

    /// <summary>True when the import changed nothing in the document.</summary>
    public bool IsEmpty => _spaces.Count == 0 && _items.Count == 0 && _rules.Count == 0 && _boosts.Count == 0 && _settings.Count == 0 &&
                           _extra.Count == 0 && _fallback is null && _tombstones.Count == 0;

    /// <summary>
    /// Take the import back inside one edit. A record the import added goes (and is tombstoned) only
    /// if it is still as the import wrote it, and a Space or folder it added stays while it holds
    /// anything else. A record it changed gets its earlier value back only if it still holds the
    /// imported one. A record it removed comes back only if it is still absent. The same holds for
    /// each setting, the routing fallback and each tombstone.
    /// </summary>
    public void Revert(DocumentEditor editor)
    {
        var document = editor.Document;

        // Tombstones first, so that the records brought back below are not marked deleted and the
        // records removed below are.
        var tombstones = document.Tombstones ??= [];
        foreach (var (before, after) in _tombstones)
        {
            var current = tombstones.LastOrDefault(t => t.Id == (after ?? before)!.Id);
            if (after is not null)
            {
                if (current is null || Text(current) != Text(after)) continue;
                tombstones.RemoveAll(t => t.Id == after.Id);
                if (before is not null) tombstones.Add(LifeboatJson.Clone(before));
            }
            else if (current is null && !HasRecord(document, before!.Id)) tombstones.Add(LifeboatJson.Clone(before));
        }

        // Bring back what the import removed, and give back what it changed.
        foreach (var change in _spaces)
        {
            if (change.After is null && document.Space(change.Id) is null) Insert(document.Spaces, Stamped(change.Before!, editor), change.Index, editor);
            else if (change is { Before: not null, After: not null } && document.Space(change.Id) is { } now && Same(now, change.After))
                document.Spaces[document.Spaces.IndexOf(now)] = Stamped(change.Before, editor);
        }
        RevertItems(document, editor);
        RevertSimple(document.Rules, _rules, document.Rule, editor);
        RevertSimple(document.Boosts ??= [], _boosts, document.Boost, editor);

        // Remove what the import added and nobody has touched since.
        var items = _items.Where(c => c.Before is null && document.Item(c.Id) is { } now && Same(now, c.After!)).Select(c => c.Id).ToHashSet(StringComparer.Ordinal);
        // A folder that now holds something else stays, and so does everything above it.
        for (var kept = true; kept;)
        {
            kept = false;
            foreach (var id in items.ToList())
            {
                if (!document.Items.Any(i => i.ParentId == id && !items.Contains(i.Id))) continue;
                items.Remove(id);
                kept = true;
            }
        }
        foreach (var item in document.Items.Where(i => items.Contains(i.Id)).ToList())
        {
            document.Items.Remove(item);
            editor.Tombstone(item.Id);
        }
        foreach (var change in _spaces.Where(c => c.Before is null))
        {
            if (document.Space(change.Id) is not { } space || !Same(space, change.After!)) continue;
            if (document.Items.Any(i => i.SpaceId == space.Id)) continue;
            document.Spaces.Remove(space);
            editor.Tombstone(space.Id);
        }
        RemoveAdded(document.Rules, _rules, editor);
        RemoveAdded(document.Boosts, _boosts, editor);
        if (document.Boosts is { Count: 0 }) document.Boosts = null;

        foreach (var (key, before, after) in _settings)
        {
            if (Text(document.Settings.Raw[key], document.Settings.Has(key)) != after) continue;
            if (before is null) document.Settings.Reset(key);
            else document.Settings.Raw[key] = JsonNode.Parse(before);
        }
        foreach (var (key, before, after) in _extra)
        {
            var extra = document.Extra ??= [];
            if (Text(extra.TryGetValue(key, out var now) ? (JsonElement?)now : null) != Text(after)) continue;
            if (before is { } value) extra[key] = value;
            else extra.Remove(key);
        }
        if (document.Extra is { Count: 0 }) document.Extra = null;
        if (_fallback is { } fallback && LifeboatJson.Serialize(document.RoutingFallback) == LifeboatJson.Serialize(fallback.After))
            document.RoutingFallback = LifeboatJson.Clone(fallback.Before);
    }

    private void RevertItems(LifeboatDocument document, DocumentEditor editor)
    {
        // Items removed by the import come back where they were. A parent that is gone leaves the
        // item at the top of its Space, never orphaned; a Space that is gone leaves it out.
        var removed = _items.Where(c => c.After is null && document.Item(c.Id) is null).ToList();
        foreach (var change in removed)
        {
            var copy = Stamped(change.Before!, editor);
            if (copy.ParentId is not null && document.Item(copy.ParentId) is null && removed.All(r => r.Id != copy.ParentId)) copy.ParentId = null;
            if (copy.Kind != ItemKind.Favorite && document.Space(copy.SpaceId) is null) continue;
            Insert(document.Items, copy, change.Index, editor);
        }
        foreach (var change in _items.Where(c => c is { Before: not null, After: not null }))
        {
            if (document.Item(change.Id) is not { } now || !Same(now, change.After!)) continue;
            var copy = Stamped(change.Before!, editor);
            // The earlier place must still exist, or the item stays where it is.
            if (copy.Kind != ItemKind.Favorite && document.Space(copy.SpaceId) is null) continue;
            if (copy.ParentId is not null && document.Item(copy.ParentId) is null) continue;
            document.Items[document.Items.IndexOf(now)] = copy;
        }
    }

    private static void RevertSimple<T>(List<T> list, List<Change<T>> changes, Func<string, T?> find, DocumentEditor editor) where T : class
    {
        foreach (var change in changes)
        {
            if (change.After is null && find(change.Id) is null) Insert(list, Stamped(change.Before!, editor), change.Index, editor);
            else if (change is { Before: not null, After: not null } && find(change.Id) is { } now && Same(now, change.After))
                list[list.IndexOf(now)] = Stamped(change.Before, editor);
        }
    }

    private static void RemoveAdded<T>(List<T>? list, List<Change<T>> changes, DocumentEditor editor) where T : class
    {
        if (list is null) return;
        foreach (var change in changes.Where(c => c.Before is null))
        {
            var index = list.FindIndex(r => IdOf(r) == change.Id);
            if (index < 0 || !Same(list[index], change.After!)) continue;
            list.RemoveAt(index);
            editor.Tombstone(change.Id);
        }
    }

    private static void Insert<T>(List<T> list, T record, int index, DocumentEditor editor) where T : class
    {
        list.Insert(Math.Clamp(index, 0, list.Count), record);
        editor.Revive(IdOf(record));
    }

    /// <summary>A copy of an earlier value, stamped as changed now so that a paired extension takes the Undo rather than undoing it.</summary>
    private static T Stamped<T>(T record, DocumentEditor editor) where T : class
    {
        var copy = LifeboatJson.Clone(record);
        switch (copy)
        {
            case Space space: editor.Touch(space); break;
            case Item item: editor.Touch(item); break;
            case Rule rule: editor.Touch(rule); break;
            case Boost boost: editor.Touch(boost); break;
        }
        return copy;
    }

    private static List<Change<T>> Compare<T>(List<T> before, List<T> after, Func<T, string> id) where T : class
    {
        var changes = new List<Change<T>>();
        var afterById = after.GroupBy(id).ToDictionary(g => g.Key, g => g.First());
        var beforeIds = before.Select(id).ToHashSet(StringComparer.Ordinal);
        for (var index = 0; index < before.Count; index++)
        {
            var record = before[index];
            if (!afterById.TryGetValue(id(record), out var now)) changes.Add(new Change<T>(id(record), LifeboatJson.Clone(record), null, index));
            else if (!Same(record, now)) changes.Add(new Change<T>(id(record), LifeboatJson.Clone(record), LifeboatJson.Clone(now), index));
        }
        changes.AddRange(after.Where(r => !beforeIds.Contains(id(r))).Select(r => new Change<T>(id(r), null, LifeboatJson.Clone(r), -1)));
        return changes;
    }

    private static string IdOf<T>(T record) => record switch
    {
        Space s => s.Id,
        Item i => i.Id,
        Rule r => r.Id,
        Boost b => b.Id,
        _ => throw new ArgumentException($"{typeof(T).Name} has no id.", nameof(record)),
    };

    private static bool HasRecord(LifeboatDocument document, string id) =>
        document.Space(id) is not null || document.Item(id) is not null || document.Rule(id) is not null || document.Boost(id) is not null;

    private static bool Same<T>(T a, T b) => LifeboatJson.Serialize(a) == LifeboatJson.Serialize(b);

    private static string? Text<T>(T? value) where T : class => value is null ? null : LifeboatJson.Serialize(value);

    private static string? Text(JsonElement? value) => value?.GetRawText();

    /// <summary>A setting's value as text, or null when the key is not set.</summary>
    private static string? Text(JsonNode? node, bool present) => present ? node?.ToJsonString() ?? "null" : null;
}
