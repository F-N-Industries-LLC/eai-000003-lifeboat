using Lifeboat.Core.Model;
using Lifeboat.Core.Search;
using Lifeboat.Core.Session;
using Lifeboat.Drivers;

namespace Lifeboat.Core.Commands;

/// <summary>The sections of the command bar, in the order they are shown (F7 requirement 3).</summary>
public enum CommandBarSection { OpenTabs, Pinned, Archive, Actions, Open }

public enum CommandBarResultKind { Tab, Item, ArchiveEntry, Action, OpenAddress, SearchWeb }

/// <summary>One row of the command bar.</summary>
/// <param name="Title">The first line.</param>
/// <param name="Subtitle">The second line: an address, a Space name, a shortcut.</param>
/// <param name="Score">The match score; rows of one section are ordered by it, best first.</param>
/// <param name="Tab">The tab, for <see cref="CommandBarResultKind.Tab"/>.</param>
/// <param name="ItemId">The favorite or pinned item, for <see cref="CommandBarResultKind.Item"/>.</param>
/// <param name="ArchiveEntryId">The entry, for <see cref="CommandBarResultKind.ArchiveEntry"/>.</param>
/// <param name="Action">The command, for <see cref="CommandBarResultKind.Action"/>.</param>
/// <param name="Url">The address a row opens: the tab's, the item's, the entry's, the typed address or the search.</param>
/// <param name="SpaceName">The Space the row belongs to, when it has one.</param>
public sealed record CommandBarResult(
    CommandBarResultKind Kind, CommandBarSection Section, string Title, string Subtitle, int Score, TabRef? Tab = null, string? ItemId = null,
    string? ArchiveEntryId = null, CommandAction? Action = null, string? Url = null, string? SpaceName = null);

/// <summary>
/// The search behind the command bar (F7). <see cref="Query"/> is a pure read that answers within
/// 50 ms with 500 open tabs and 10,000 archive entries; <see cref="ExecuteAsync"/> carries out the
/// chosen row. Closing the panel with Escape calls neither, so it has no side effects.
/// </summary>
public sealed class CommandBarEngine(LifeboatSession session, CommandRegistry registry)
{
    public const int DefaultTabLimit = 50;
    public const int DefaultItemLimit = 20;
    public const int DefaultArchiveLimit = 20;
    public const int DefaultActionLimit = 12;

    private readonly Lock _lock = new();
    private long _archiveVersion = -1;
    private Candidate[] _archive = [];

    private readonly record struct Candidate(string TitleLower, string UrlLower, int Index);

    public int TabLimit { get; init; } = DefaultTabLimit;
    public int ItemLimit { get; init; } = DefaultItemLimit;
    public int ArchiveLimit { get; init; } = DefaultArchiveLimit;
    public int ActionLimit { get; init; } = DefaultActionLimit;

    /// <summary>
    /// The rows for what has been typed, in order: open tabs in every Space and browser, favorites and
    /// pinned items, archive entries, actions, then "Open address" or "Search the web". With nothing
    /// typed: the open tabs most recently used first, then the actions.
    /// </summary>
    public IReadOnlyList<CommandBarResult> Query(string text)
    {
        var settings = session.Document.Settings;
        if (!settings.IsModuleEnabled(Modules.CommandBar)) return [];
        var document = session.Document;
        var words = Fuzzy.Words(text);
        var phrase = string.Join(' ', words);
        var results = new List<CommandBarResult>();
        var spaceNames = document.Spaces.ToDictionary(s => s.Id, s => s.Name, StringComparer.Ordinal);
        string? SpaceName(string? id) => id is not null && spaceNames.TryGetValue(id, out var name) ? name : null;

        var tabs = session.Tabs;
        if (words.Length == 0)
        {
            // Most recently viewed first; among tabs seen at the same moment, the ones showing come first.
            results.AddRange(tabs.Where(t => !t.IsMiniWindow).OrderByDescending(t => t.LastViewed)
                .ThenByDescending(t => t.IsActive && t.InFrontmostWindow).ThenByDescending(t => t.IsActive).Take(TabLimit)
                .Select(t => TabRow(t, 0, SpaceName(t.SpaceId))));
            results.AddRange(registry.Actions().Take(ActionLimit).Select(a => ActionRow(a, 0)));
            return results;
        }

        // 1. Open tabs.
        results.AddRange(tabs.Where(t => !t.IsMiniWindow)
            .Select(t => (Tab: t, Score: Fuzzy.Score(words, phrase, t.Title.ToLowerInvariant(), t.Url.ToLowerInvariant())))
            .Where(m => m.Score > 0)
            .OrderByDescending(m => m.Score).ThenByDescending(m => m.Tab.LastViewed)
            .Take(TabLimit)
            .Select(m => TabRow(m.Tab, m.Score, SpaceName(m.Tab.SpaceId))));

        // 2. Favorites and pinned items. An item that is open is offered as the item: Return jumps to its tab.
        results.AddRange(document.Items.Where(i => i.Kind != ItemKind.Folder && i.Url is not null)
            .Select(i => (Item: i, Score: Fuzzy.Score(words, phrase, i.DisplayTitle.ToLowerInvariant(), i.Url!.ToLowerInvariant())))
            .Where(m => m.Score > 0)
            .OrderByDescending(m => m.Score).ThenBy(m => m.Item.Order)
            .Take(ItemLimit)
            .Select(m => new CommandBarResult(CommandBarResultKind.Item, CommandBarSection.Pinned, m.Item.DisplayTitle, m.Item.Url!, m.Score,
                ItemId: m.Item.Id, Url: m.Item.Url, SpaceName: m.Item.Kind == ItemKind.Favorite ? "Favorites" : SpaceName(m.Item.SpaceId))));

        // 3. Archive entries.
        if (settings.IsModuleEnabled(Modules.AutoArchive))
        {
            var entries = session.Archive.All();
            var candidates = ArchiveCandidates(entries);
            var best = new PriorityQueue<int, (int Score, int Recency)>(ArchiveLimit + 1);
            foreach (var candidate in candidates)
            {
                var score = Fuzzy.Score(words, phrase, candidate.TitleLower, candidate.UrlLower);
                if (score <= 0) continue;
                // The queue keeps the weakest on top; entries are newest first, so a later index is older.
                best.Enqueue(candidate.Index, (score, -candidate.Index));
                if (best.Count > ArchiveLimit) best.Dequeue();
            }
            var picked = new List<(int Index, int Score)>(best.Count);
            while (best.TryDequeue(out var index, out var priority)) picked.Add((index, priority.Score));
            picked.Reverse();
            results.AddRange(picked.Where(p => p.Index < entries.Count).Select(p =>
            {
                var entry = entries[p.Index];
                return new CommandBarResult(CommandBarResultKind.ArchiveEntry, CommandBarSection.Archive, entry.Title, entry.Url, p.Score,
                    ArchiveEntryId: entry.Id, Url: entry.Url, SpaceName: SpaceName(entry.SpaceId) ?? entry.SpaceName);
            }));
        }

        // 4. Actions.
        results.AddRange(registry.Actions()
            .Select(a => (Action: a, Score: Fuzzy.Score(words, phrase, a.Title.ToLowerInvariant(), a.Command.Keywords)))
            .Where(m => m.Score > 0)
            .OrderByDescending(m => m.Score)
            .Take(ActionLimit)
            .Select(m => ActionRow(m.Action, m.Score)));

        // 5. Open address, or search the web.
        var input = ResolveInput(text, settings.SearchEngine);
        if (input is not null)
            results.Add(input.Value.IsAddress
                ? new CommandBarResult(CommandBarResultKind.OpenAddress, CommandBarSection.Open, $"Open {text.Trim()}", input.Value.Url, 0, Url: input.Value.Url)
                : new CommandBarResult(CommandBarResultKind.SearchWeb, CommandBarSection.Open, $"Search the web for “{text.Trim()}”", input.Value.Url, 0, Url: input.Value.Url));
        return results;
    }

    private static CommandBarResult TabRow(LiveTab tab, int score, string? spaceName) =>
        new(CommandBarResultKind.Tab, CommandBarSection.OpenTabs, tab.Title.Length > 0 ? tab.Title : tab.Url, tab.Url, score, Tab: tab.Ref,
            ItemId: tab.ItemId, Url: tab.Url, SpaceName: spaceName);

    private static CommandBarResult ActionRow(CommandAction action, int score) =>
        new(CommandBarResultKind.Action, CommandBarSection.Actions, action.Title, action.Shortcut?.DisplayText ?? "", score, Action: action);

    private Candidate[] ArchiveCandidates(IReadOnlyList<ArchiveEntry> entries)
    {
        lock (_lock)
        {
            var version = session.Archive.Version;
            if (version == _archiveVersion && _archive.Length == entries.Count) return _archive;
            var built = new Candidate[entries.Count];
            for (var i = 0; i < built.Length; i++)
                built[i] = new Candidate(entries[i].Title.ToLowerInvariant(), entries[i].Url.ToLowerInvariant(), i);
            _archive = built;
            _archiveVersion = version;
            return built;
        }
    }

    /// <summary>
    /// Carry out a row (Return). An open tab: switch to it and to its Space. An item: open it or jump
    /// to its tab. An archive entry: restore it. An action: run it. An address or a search: a new tab
    /// in the current Space, or a mini window with <paramref name="alternate"/> (Alt+Return).
    /// </summary>
    /// <returns>False when the row could do nothing (its tab is gone, the action had nothing to act on).</returns>
    public async Task<bool> ExecuteAsync(CommandBarResult result, bool alternate = false, CancellationToken cancellationToken = default)
    {
        switch (result.Kind)
        {
            case CommandBarResultKind.Tab when result.Tab is { } tab:
                if (session.Tab(tab) is null) return false;
                await session.FocusTabAsync(tab, cancellationToken).ConfigureAwait(false);
                return true;

            case CommandBarResultKind.Item when result.ItemId is { } itemId:
                if (alternate && result.Url is { } itemUrl)
                {
                    await session.OpenAddressAsync(itemUrl, inMiniWindow: true, cancellationToken).ConfigureAwait(false);
                    return true;
                }
                await session.OpenItemAsync(itemId, cancellationToken).ConfigureAwait(false);
                return true;

            case CommandBarResultKind.ArchiveEntry when result.ArchiveEntryId is { } entryId:
                if (alternate && result.Url is { } entryUrl)
                {
                    await session.OpenAddressAsync(entryUrl, inMiniWindow: true, cancellationToken).ConfigureAwait(false);
                    return true;
                }
                if (session.Archive.Get(entryId) is null) return false;
                await session.RestoreFromArchiveAsync(entryId, cancellationToken).ConfigureAwait(false);
                return true;

            case CommandBarResultKind.Action when result.Action is { } action:
                return await registry.RunAsync(action.Id, action.Argument, cancellationToken).ConfigureAwait(false);

            case CommandBarResultKind.OpenAddress or CommandBarResultKind.SearchWeb when result.Url is { } url:
                await session.OpenAddressAsync(url, inMiniWindow: alternate, cancellationToken).ConfigureAwait(false);
                return true;

            default:
                return false;
        }
    }

    /// <summary>
    /// What typed text means: an address to open, or words to search the web for. Null for blank
    /// text. An address is text with a scheme, or one word that looks like a host ("example.com",
    /// "localhost:3000", "example.com/path"); anything else is a search with the user's engine.
    /// </summary>
    /// <param name="searchEngine">The URL template with %s.</param>
    public static (bool IsAddress, string Url)? ResolveInput(string text, string searchEngine)
    {
        var typed = text.Trim();
        if (typed.Length == 0) return null;
        if (!typed.Any(char.IsWhiteSpace))
        {
            if (typed.Contains("://", StringComparison.Ordinal))
            {
                if (Uri.TryCreate(typed, UriKind.Absolute, out var given) && given.Host.Length > 0 &&
                    (given.Scheme == Uri.UriSchemeHttp || given.Scheme == Uri.UriSchemeHttps))
                    return (true, given.AbsoluteUri);
            }
            else
            {
                var hostEnd = typed.IndexOfAny(['/', '?', '#']);
                var authority = hostEnd < 0 ? typed : typed[..hostEnd];
                var colon = authority.LastIndexOf(':');
                var host = colon > 0 && authority[(colon + 1)..].All(char.IsDigit) && colon < authority.Length - 1 ? authority[..colon] : authority;
                var looksLikeHost = host.Length > 0 && !host.StartsWith('.') && !host.EndsWith('.') &&
                                    host.All(c => char.IsLetterOrDigit(c) || c is '.' or '-') &&
                                    (host.Equals("localhost", StringComparison.OrdinalIgnoreCase) ||
                                     (host.Contains('.') && (IsIpv4(host) || char.IsLetter(host[^1]) && host[(host.LastIndexOf('.') + 1)..].Length >= 2)));
                if (looksLikeHost)
                {
                    var scheme = host.Equals("localhost", StringComparison.OrdinalIgnoreCase) || IsIpv4(host) ? "http" : "https";
                    if (Uri.TryCreate($"{scheme}://{typed}", UriKind.Absolute, out var guessed)) return (true, guessed.AbsoluteUri);
                }
            }
        }
        var template = searchEngine.Contains("%s", StringComparison.Ordinal) ? searchEngine : Settings.DefaultSearchEngine;
        return (false, template.Replace("%s", Uri.EscapeDataString(typed), StringComparison.Ordinal));
    }

    private static bool IsIpv4(string host)
    {
        var parts = host.Split('.');
        return parts.Length == 4 && parts.All(p => p.Length is > 0 and <= 3 && p.All(char.IsDigit) && int.Parse(p) <= 255);
    }
}
