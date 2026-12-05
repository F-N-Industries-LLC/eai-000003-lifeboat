using System.Text;
using Lifeboat.Core.Backup;
using Lifeboat.Core.Model;

namespace Lifeboat.Core.Store;

public enum StoreLoadOutcome
{
    /// <summary>No file existed. A new, empty document was started.</summary>
    CreatedNew,
    /// <summary>The document was read.</summary>
    Loaded,
    /// <summary>The document was damaged and the last good copy was used instead.</summary>
    RecoveredFromLastGoodCopy,
    /// <summary>The document and its last good copy were both damaged. An empty document was started; the damaged files were set aside.</summary>
    StartedEmptyAfterDamage,
}

/// <param name="Outcome">How the document was obtained.</param>
/// <param name="SetAsidePaths">Damaged files that were renamed out of the way, never deleted.</param>
public sealed record StoreLoadResult(StoreLoadOutcome Outcome, IReadOnlyList<string> SetAsidePaths);

/// <summary>The store's file is from a newer Lifeboat. It is left untouched and nothing is loaded.</summary>
public sealed class StoreFromNewerVersionException() : Exception(BackupReader.NewerVersionMessage);

/// <summary>What an edit sees: a private copy of the document, the time, and the stamping rules.</summary>
public sealed class DocumentEditor
{
    internal DocumentEditor(LifeboatDocument document, DateTimeOffset now)
    {
        Document = document;
        Now = now;
    }

    public LifeboatDocument Document { get; }

    /// <summary>The time every change in this edit is stamped with.</summary>
    public DateTimeOffset Now { get; }

    public string NewId() => LifeboatJson.NewId();

    public void Touch(Space space) => space.UpdatedAt = Now;
    public void Touch(Item item) => item.UpdatedAt = Now;
    public void Touch(Rule rule) => rule.UpdatedAt = Now;
    public void Touch(Boost boost) => boost.UpdatedAt = Now;

    /// <summary>Record that an id was deleted, so a Merge or a paired sync does not bring it back.</summary>
    public void Tombstone(string id)
    {
        var tombstones = Document.Tombstones ??= [];
        tombstones.RemoveAll(t => t.Id == id);
        tombstones.Add(new Tombstone { Id = id, DeletedAt = Now });
    }

    /// <summary>Forget that an id was deleted, because it is back.</summary>
    public void Revive(string id) => Document.Tombstones?.RemoveAll(t => t.Id == id);
}

/// <summary>
/// The one JSON document that holds Spaces, items, rules, Boosts and settings (constitution
/// principle 9: storage is the only source of truth). Every edit is applied to a copy, written to
/// disk atomically, and only then becomes the current document, so a crash or a failed edit leaves
/// the last good state in place.
/// </summary>
public sealed class DocumentStore
{
    public const string FileName = "lifeboat.json";
    public static readonly TimeSpan TombstoneLifetime = TimeSpan.FromDays(90);

    private readonly Lock _lock = new();
    private readonly TimeProvider _clock;
    private LifeboatDocument _document;

    /// <param name="directory">Where the data lives. Null means <see cref="DefaultDirectory"/>.</param>
    /// <param name="clock">The clock. Null means the system clock.</param>
    public DocumentStore(string? directory = null, TimeProvider? clock = null)
    {
        Directory = directory ?? DefaultDirectory;
        _clock = clock ?? TimeProvider.System;
        System.IO.Directory.CreateDirectory(Directory);
        (_document, LoadResult) = Load();
    }

    /// <summary>%LOCALAPPDATA%\Lifeboat on Windows.</summary>
    public static string DefaultDirectory =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Lifeboat");

    public string Directory { get; }
    public string DocumentPath => Path.Combine(Directory, FileName);
    /// <summary>The last good copy: the document as it was before the most recent write.</summary>
    public string LastGoodPath => DocumentPath + ".bak";
    public StoreLoadResult LoadResult { get; }

    /// <summary>The current document. Treat it as read-only; change it through <see cref="Update"/>.</summary>
    public LifeboatDocument Document
    {
        get { lock (_lock) return _document; }
    }

    /// <summary>Raised after every successful write, with the new document. May be raised on any thread.</summary>
    public event Action<LifeboatDocument>? Changed;

    /// <summary>
    /// Apply an edit. The edit works on a copy; if it throws, nothing changes. On success the copy is
    /// written to disk and becomes the current document.
    /// </summary>
    public void Update(Action<DocumentEditor> edit) => Update<object?>(editor =>
    {
        edit(editor);
        return null;
    });

    private bool _editing;

    public T Update<T>(Func<DocumentEditor, T> edit)
    {
        LifeboatDocument next;
        T result;
        lock (_lock)
        {
            // An edit that started another edit would have its own changes written over by the outer one.
            if (_editing) throw new InvalidOperationException("An edit cannot start another edit. Make both changes in one Update.");
            _editing = true;
            try
            {
                next = _document.Clone();
                var now = LifeboatJson.Stamp(_clock.GetUtcNow());
                result = edit(new DocumentEditor(next, now));
                // Each setting remembers when it last changed, so that a paired extension's copy merges key by key.
                foreach (var key in Settings.ChangedKeys(_document.Settings, next.Settings)) next.Settings.StampUpdated(key, now);
                Commit(next);
            }
            finally
            {
                _editing = false;
            }
        }
        Changed?.Invoke(next);
        return result;
    }

    /// <summary>Make a whole document current, as an import or a paired sync does.</summary>
    public void Replace(LifeboatDocument document)
    {
        LifeboatDocument next;
        lock (_lock)
        {
            next = document.Clone();
            Commit(next);
        }
        Changed?.Invoke(next);
    }

    private void Commit(LifeboatDocument next)
    {
        var now = LifeboatJson.Stamp(_clock.GetUtcNow());
        next.Format = LifeboatDocument.FormatName;
        next.Version = LifeboatDocument.CurrentVersion;
        next.ExportedAt = now;
        next.App = new AppInfo { Product = AppInfo.Windows, Version = AppInfo.CurrentVersion };
        next.Archive = null;
        next.Tombstones?.RemoveAll(t => now - t.DeletedAt > TombstoneLifetime);
        AtomicFile.Write(DocumentPath, LifeboatJson.SerializeToUtf8(next), LastGoodPath);
        _document = next;
    }

    private (LifeboatDocument, StoreLoadResult) Load()
    {
        var setAside = new List<string>();
        var mainExists = File.Exists(DocumentPath);
        var lastGoodExists = File.Exists(LastGoodPath);

        if (mainExists)
        {
            var read = BackupReader.Default.Read(File.ReadAllBytes(DocumentPath));
            if (read.IsOk) return (read.Document!, new StoreLoadResult(StoreLoadOutcome.Loaded, setAside));
            if (read.Reason == BackupRefusal.NewerVersion) throw new StoreFromNewerVersionException();
            setAside.Add(SetAside(DocumentPath));
        }

        if (lastGoodExists)
        {
            var read = BackupReader.Default.Read(File.ReadAllBytes(LastGoodPath));
            if (read.IsOk)
            {
                // Put the good copy back in place so the next write has something to keep as its last good copy.
                AtomicFile.Write(DocumentPath, File.ReadAllBytes(LastGoodPath), null);
                return (read.Document!, new StoreLoadResult(StoreLoadOutcome.RecoveredFromLastGoodCopy, setAside));
            }
            if (read.Reason == BackupRefusal.NewerVersion) throw new StoreFromNewerVersionException();
            setAside.Add(SetAside(LastGoodPath));
        }

        var empty = LifeboatDocument.Empty(LifeboatJson.Stamp(_clock.GetUtcNow()));
        var outcome = mainExists || lastGoodExists ? StoreLoadOutcome.StartedEmptyAfterDamage : StoreLoadOutcome.CreatedNew;
        return (empty, new StoreLoadResult(outcome, setAside));
    }

    private string SetAside(string path)
    {
        var stamp = _clock.GetUtcNow().UtcDateTime.ToString("yyyyMMdd-HHmmss", System.Globalization.CultureInfo.InvariantCulture);
        var target = Path.Combine(Directory, $"{Path.GetFileName(path)}.damaged-{stamp}");
        for (var n = 2; File.Exists(target); n++) target = Path.Combine(Directory, $"{Path.GetFileName(path)}.damaged-{stamp}-{n}");
        File.Move(path, target);
        return target;
    }
}

/// <summary>Writes a file so that a reader sees either the old contents or the new, never a mixture.</summary>
public static class AtomicFile
{
    /// <param name="path">The file to write.</param>
    /// <param name="contents">Its new contents.</param>
    /// <param name="keepPreviousAs">Where to keep the contents being replaced, or null to discard them.</param>
    public static void Write(string path, byte[] contents, string? keepPreviousAs)
    {
        var temporary = path + ".tmp";
        using (var stream = new FileStream(temporary, FileMode.Create, FileAccess.Write, FileShare.None))
        {
            stream.Write(contents);
            stream.Flush(flushToDisk: true);
        }
        if (File.Exists(path))
        {
            if (keepPreviousAs is not null) File.Replace(temporary, path, keepPreviousAs, ignoreMetadataErrors: true);
            else File.Move(temporary, path, overwrite: true);
        }
        else File.Move(temporary, path);
    }

    public static void WriteText(string path, string contents, string? keepPreviousAs = null) =>
        Write(path, new UTF8Encoding(encoderShouldEmitUTF8Identifier: false).GetBytes(contents), keepPreviousAs);
}

/// <summary>One action that can be undone.</summary>
public sealed class UndoEntry
{
    internal UndoEntry(string id, string label, DateTimeOffset createdAt, DateTimeOffset? expiresAt, Func<Task> undo)
    {
        Id = id;
        Label = label;
        CreatedAt = createdAt;
        ExpiresAt = expiresAt;
        Run = undo;
    }

    public string Id { get; }
    /// <summary>What the Undo control says, for example "Space “Work” deleted".</summary>
    public string Label { get; }
    public DateTimeOffset CreatedAt { get; }
    /// <summary>After this moment the entry is gone. Null means it stays until it is pushed out.</summary>
    public DateTimeOffset? ExpiresAt { get; }
    internal Func<Task> Run { get; }
}

/// <summary>
/// Destructive actions, most recent last, each with what puts it right again (constitution
/// principle 8). A Space delete stays for 10 seconds; the others until 20 newer ones push them out.
/// </summary>
public sealed class UndoStack(TimeProvider clock)
{
    public const int Capacity = 20;
    private readonly Lock _lock = new();
    private readonly List<UndoEntry> _entries = [];

    public event Action? Changed;

    public UndoEntry Push(string label, Func<Task> undo, TimeSpan? lifetime = null)
    {
        var now = clock.GetUtcNow();
        var entry = new UndoEntry(LifeboatJson.NewId(), label, now, lifetime is { } span ? now + span : null, undo);
        lock (_lock)
        {
            Prune(now);
            _entries.Add(entry);
            if (_entries.Count > Capacity) _entries.RemoveAt(0);
        }
        Changed?.Invoke();
        return entry;
    }

    /// <summary>The entries that can still be undone, oldest first.</summary>
    public IReadOnlyList<UndoEntry> Entries
    {
        get
        {
            lock (_lock)
            {
                Prune(clock.GetUtcNow());
                return _entries.ToArray();
            }
        }
    }

    /// <summary>The most recent entry that can still be undone.</summary>
    public UndoEntry? Latest => Entries.LastOrDefault();

    /// <summary>Undo one entry (the latest when <paramref name="id"/> is null). False when it has expired or is unknown.</summary>
    public async Task<bool> UndoAsync(string? id = null)
    {
        UndoEntry? entry;
        lock (_lock)
        {
            Prune(clock.GetUtcNow());
            entry = id is null ? _entries.LastOrDefault() : _entries.FirstOrDefault(e => e.Id == id);
            if (entry is null) return false;
            _entries.Remove(entry);
        }
        await entry.Run().ConfigureAwait(false);
        Changed?.Invoke();
        return true;
    }

    private void Prune(DateTimeOffset now) => _entries.RemoveAll(e => e.ExpiresAt is { } expires && now >= expires);
}
