using System.Text;
using System.Text.Json;
using Lifeboat.Core.Model;
using Microsoft.Data.Sqlite;

namespace Lifeboat.Core.Archive;

/// <summary>
/// The archive of closed tabs (F8): one SQLite database with a full-text index over title and
/// address. Everything a tab was is written here before the tab is closed (constitution principle 8).
/// </summary>
public sealed class ArchiveStore : IDisposable
{
    public const string FileName = "archive.sqlite";

    private readonly Lock _lock = new();
    private readonly SqliteConnection _connection;
    private IReadOnlyList<ArchiveEntry>? _newestFirst;
    private long _version;

    /// <param name="path">The database file. Null keeps the archive in memory, for tests and previews.</param>
    public ArchiveStore(string? path = null)
    {
        var builder = new SqliteConnectionStringBuilder
        {
            DataSource = path ?? ":memory:",
            Mode = path is null ? SqliteOpenMode.Memory : SqliteOpenMode.ReadWriteCreate,
            Pooling = false,
        };
        _connection = new SqliteConnection(builder.ConnectionString);
        _connection.Open();
        if (path is not null) Execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL;");
        Execute("""
            CREATE TABLE IF NOT EXISTS archive(
                rowid INTEGER PRIMARY KEY AUTOINCREMENT,
                id TEXT NOT NULL UNIQUE,
                title TEXT NOT NULL,
                url TEXT NOT NULL,
                space_id TEXT,
                space_name TEXT,
                browser TEXT,
                closed_at INTEGER NOT NULL,
                reason TEXT NOT NULL,
                extra TEXT);
            CREATE INDEX IF NOT EXISTS archive_closed_at ON archive(closed_at DESC, rowid DESC);
            CREATE INDEX IF NOT EXISTS archive_space ON archive(space_id);
            CREATE VIRTUAL TABLE IF NOT EXISTS archive_fts USING fts5(
                title, url, content='archive', content_rowid='rowid', tokenize='unicode61 remove_diacritics 2');
            CREATE TRIGGER IF NOT EXISTS archive_after_insert AFTER INSERT ON archive BEGIN
                INSERT INTO archive_fts(rowid, title, url) VALUES (new.rowid, new.title, new.url);
            END;
            CREATE TRIGGER IF NOT EXISTS archive_after_delete AFTER DELETE ON archive BEGIN
                INSERT INTO archive_fts(archive_fts, rowid, title, url) VALUES ('delete', old.rowid, old.title, old.url);
            END;
            """);
    }

    /// <summary>Raised after the archive's contents change. May be raised on any thread.</summary>
    public event Action? Changed;

    /// <summary>Goes up by one with every change, so a cache built from the archive knows when it is stale.</summary>
    public long Version => Interlocked.Read(ref _version);

    /// <summary>Write one entry. False when an entry with the same id is already there.</summary>
    public bool Add(ArchiveEntry entry) => AddRange([entry]) == 1;

    /// <summary>Write entries, skipping ids already present. Returns how many were written.</summary>
    public int AddRange(IEnumerable<ArchiveEntry> entries)
    {
        var inserted = new List<ArchiveEntry>();
        lock (_lock)
        {
            using var transaction = _connection.BeginTransaction();
            using var command = _connection.CreateCommand();
            command.Transaction = transaction;
            command.CommandText = """
                INSERT OR IGNORE INTO archive(id, title, url, space_id, space_name, browser, closed_at, reason, extra)
                VALUES ($id, $title, $url, $space, $spaceName, $browser, $closedAt, $reason, $extra)
                """;
            var id = command.Parameters.Add("$id", SqliteType.Text);
            var title = command.Parameters.Add("$title", SqliteType.Text);
            var url = command.Parameters.Add("$url", SqliteType.Text);
            var space = command.Parameters.Add("$space", SqliteType.Text);
            var spaceName = command.Parameters.Add("$spaceName", SqliteType.Text);
            var browser = command.Parameters.Add("$browser", SqliteType.Text);
            var closedAt = command.Parameters.Add("$closedAt", SqliteType.Integer);
            var reason = command.Parameters.Add("$reason", SqliteType.Text);
            var extra = command.Parameters.Add("$extra", SqliteType.Text);
            foreach (var entry in entries)
            {
                id.Value = entry.Id;
                title.Value = entry.Title;
                url.Value = entry.Url;
                space.Value = (object?)entry.SpaceId ?? DBNull.Value;
                spaceName.Value = (object?)entry.SpaceName ?? DBNull.Value;
                browser.Value = (object?)entry.Browser ?? DBNull.Value;
                closedAt.Value = entry.ClosedAt.ToUnixTimeMilliseconds();
                reason.Value = ReasonText(entry.Reason);
                extra.Value = entry.Extra is { Count: > 0 } ? JsonSerializer.Serialize(entry.Extra, LifeboatJson.Options) : DBNull.Value;
                if (command.ExecuteNonQuery() == 1) inserted.Add(AsStored(entry));
            }
            transaction.Commit();
            if (inserted.Count > 0) Touch(_newestFirst is { } cached ? Merge(cached, inserted) : null);
        }
        if (inserted.Count > 0) Changed?.Invoke();
        return inserted.Count;
    }

    /// <summary>Remove one entry (the tab could not be closed after all, or the page was restored).</summary>
    public bool Remove(string id) => RemoveRange([id]) == 1;

    public int RemoveRange(IEnumerable<string> ids)
    {
        var removed = 0;
        var gone = new HashSet<string>(StringComparer.Ordinal);
        lock (_lock)
        {
            using var transaction = _connection.BeginTransaction();
            using var command = _connection.CreateCommand();
            command.Transaction = transaction;
            command.CommandText = "DELETE FROM archive WHERE id = $id";
            var parameter = command.Parameters.Add("$id", SqliteType.Text);
            foreach (var id in ids)
            {
                parameter.Value = id;
                var deleted = command.ExecuteNonQuery();
                removed += deleted;
                if (deleted > 0) gone.Add(id);
            }
            transaction.Commit();
            if (removed > 0) Touch(_newestFirst?.Where(e => !gone.Contains(e.Id)).ToList());
        }
        if (removed > 0) Changed?.Invoke();
        return removed;
    }

    public ArchiveEntry? Get(string id)
    {
        lock (_lock)
        {
            using var command = _connection.CreateCommand();
            command.CommandText = Select + " WHERE id = $id";
            command.Parameters.AddWithValue("$id", id);
            return ReadAll(command).FirstOrDefault();
        }
    }

    public int Count(string? spaceId = null)
    {
        lock (_lock)
        {
            using var command = _connection.CreateCommand();
            command.CommandText = "SELECT COUNT(*) FROM archive" + (spaceId is null ? "" : " WHERE space_id = $space");
            if (spaceId is not null) command.Parameters.AddWithValue("$space", spaceId);
            return Convert.ToInt32(command.ExecuteScalar(), System.Globalization.CultureInfo.InvariantCulture);
        }
    }

    /// <summary>
    /// Entries, most recently closed first. With a query, only entries whose title or address holds
    /// every word of it (a word matches the start of any word in the entry). With a Space id, only
    /// that Space's entries.
    /// </summary>
    public IReadOnlyList<ArchiveEntry> Search(string? query = null, string? spaceId = null, int limit = 200, int offset = 0)
    {
        lock (_lock)
        {
            using var command = _connection.CreateCommand();
            var where = new List<string>();
            var text = query?.Trim() ?? "";
            if (text.Length > 0)
            {
                var match = FtsQuery(text);
                if (match is not null)
                {
                    where.Add("rowid IN (SELECT rowid FROM archive_fts WHERE archive_fts MATCH $match)");
                    command.Parameters.AddWithValue("$match", match);
                }
                else
                {
                    where.Add("(title LIKE $like ESCAPE '\\' OR url LIKE $like ESCAPE '\\')");
                    command.Parameters.AddWithValue("$like", "%" + text.Replace("\\", "\\\\").Replace("%", "\\%").Replace("_", "\\_") + "%");
                }
            }
            if (spaceId is not null)
            {
                where.Add("space_id = $space");
                command.Parameters.AddWithValue("$space", spaceId);
            }
            command.CommandText = Select + (where.Count > 0 ? " WHERE " + string.Join(" AND ", where) : "") +
                                  " ORDER BY closed_at DESC, rowid DESC LIMIT $limit OFFSET $offset";
            command.Parameters.AddWithValue("$limit", limit);
            command.Parameters.AddWithValue("$offset", offset);
            return ReadAll(command);
        }
    }

    /// <summary>Every entry, most recently closed first. Cached until the archive changes; used by the command bar and by export.</summary>
    public IReadOnlyList<ArchiveEntry> All()
    {
        lock (_lock)
        {
            if (_newestFirst is not null) return _newestFirst;
            using var command = _connection.CreateCommand();
            command.CommandText = Select + " ORDER BY closed_at DESC, rowid DESC";
            return _newestFirst = ReadAll(command);
        }
    }

    /// <summary>Remove entries older than the retention period. Null keeps them forever. Returns how many went.</summary>
    public int Prune(DateTimeOffset now, double? retentionDays)
    {
        if (retentionDays is not { } days) return 0;
        int removed;
        lock (_lock)
        {
            using var command = _connection.CreateCommand();
            var cutoff = (now - TimeSpan.FromDays(days)).ToUnixTimeMilliseconds();
            command.CommandText = "DELETE FROM archive WHERE closed_at < $cutoff";
            command.Parameters.AddWithValue("$cutoff", cutoff);
            removed = command.ExecuteNonQuery();
            if (removed > 0) Touch(_newestFirst?.Where(e => e.ClosedAt.ToUnixTimeMilliseconds() >= cutoff).ToList());
        }
        if (removed > 0) Changed?.Invoke();
        return removed;
    }

    /// <summary>Empty the archive. Returns what was in it, so that the caller can offer Undo.</summary>
    public IReadOnlyList<ArchiveEntry> Clear()
    {
        IReadOnlyList<ArchiveEntry> removed;
        lock (_lock)
        {
            removed = All();
            Execute("DELETE FROM archive;");
            Touch([]);
        }
        if (removed.Count > 0) Changed?.Invoke();
        return removed;
    }

    public void Dispose()
    {
        lock (_lock) _connection.Dispose();
    }

    private const string Select = "SELECT id, title, url, space_id, space_name, browser, closed_at, reason, extra FROM archive";

    /// <summary>
    /// The archive changed. <paramref name="newestFirst"/> is the cached list brought up to date, so that
    /// the first keystroke after a tab was archived does not read every entry again; null drops the cache.
    /// </summary>
    private void Touch(IReadOnlyList<ArchiveEntry>? newestFirst)
    {
        _newestFirst = newestFirst;
        Interlocked.Increment(ref _version);
    }

    /// <summary>An entry exactly as reading it back from the database would give it, and not shared with the caller.</summary>
    private static ArchiveEntry AsStored(ArchiveEntry entry) => new()
    {
        Id = entry.Id,
        Title = entry.Title,
        Url = entry.Url,
        SpaceId = entry.SpaceId,
        SpaceName = entry.SpaceName,
        Browser = entry.Browser,
        ClosedAt = DateTimeOffset.FromUnixTimeMilliseconds(entry.ClosedAt.ToUnixTimeMilliseconds()),
        Reason = ParseReason(ReasonText(entry.Reason)),
        Extra = entry.Extra is { Count: > 0 } extra ? new Dictionary<string, JsonElement>(extra.Select(p => KeyValuePair.Create(p.Key, p.Value.Clone()))) : null,
    };

    /// <summary>
    /// New entries put into a newest-first list where the database's order (closed_at DESC, rowid DESC)
    /// puts them. A row written later has a larger rowid, so it goes before an older row closed at the same moment.
    /// </summary>
    private static List<ArchiveEntry> Merge(IReadOnlyList<ArchiveEntry> existing, List<ArchiveEntry> inserted)
    {
        var fresh = inserted.Select((entry, order) => (Entry: entry, Order: order))
            .OrderByDescending(x => x.Entry.ClosedAt).ThenByDescending(x => x.Order).Select(x => x.Entry).ToList();
        var merged = new List<ArchiveEntry>(existing.Count + fresh.Count);
        int a = 0, b = 0;
        while (a < existing.Count || b < fresh.Count)
        {
            if (b < fresh.Count && (a >= existing.Count || fresh[b].ClosedAt >= existing[a].ClosedAt)) merged.Add(fresh[b++]);
            else merged.Add(existing[a++]);
        }
        return merged;
    }

    private void Execute(string sql)
    {
        using var command = _connection.CreateCommand();
        command.CommandText = sql;
        command.ExecuteNonQuery();
    }

    private static List<ArchiveEntry> ReadAll(SqliteCommand command)
    {
        var entries = new List<ArchiveEntry>();
        using var reader = command.ExecuteReader();
        while (reader.Read())
        {
            entries.Add(new ArchiveEntry
            {
                Id = reader.GetString(0),
                Title = reader.GetString(1),
                Url = reader.GetString(2),
                SpaceId = reader.IsDBNull(3) ? null : reader.GetString(3),
                SpaceName = reader.IsDBNull(4) ? null : reader.GetString(4),
                Browser = reader.IsDBNull(5) ? null : reader.GetString(5),
                ClosedAt = DateTimeOffset.FromUnixTimeMilliseconds(reader.GetInt64(6)),
                Reason = ParseReason(reader.GetString(7)),
                Extra = reader.IsDBNull(8) ? null : JsonSerializer.Deserialize<Dictionary<string, JsonElement>>(reader.GetString(8), LifeboatJson.Options),
            });
        }
        return entries;
    }

    private static string ReasonText(ArchiveReason reason) => reason switch
    {
        ArchiveReason.Auto => "auto",
        ArchiveReason.Manual => "manual",
        ArchiveReason.Clear => "clear",
        ArchiveReason.SpaceDeleted => "spaceDeleted",
        _ => "miniWindow",
    };

    private static ArchiveReason ParseReason(string text) => text switch
    {
        "auto" => ArchiveReason.Auto,
        "clear" => ArchiveReason.Clear,
        "spaceDeleted" => ArchiveReason.SpaceDeleted,
        "miniWindow" => ArchiveReason.MiniWindow,
        _ => ArchiveReason.Manual,
    };

    /// <summary>Every run of letters and digits becomes a prefix term; all must match. Null when the text has none.</summary>
    internal static string? FtsQuery(string text)
    {
        var terms = new List<string>();
        var current = new StringBuilder();
        foreach (var c in text)
        {
            if (char.IsLetterOrDigit(c)) current.Append(c);
            else if (current.Length > 0)
            {
                terms.Add(current.ToString());
                current.Clear();
            }
        }
        if (current.Length > 0) terms.Add(current.ToString());
        return terms.Count == 0 ? null : string.Join(" AND ", terms.Select(t => $"\"{t}\"*"));
    }
}
