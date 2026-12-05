using System.Globalization;
using System.Text.RegularExpressions;
using Lifeboat.Core.Model;
using Lifeboat.Core.Store;

namespace Lifeboat.Core.Backup;

/// <summary>Writes the backup and transfer file (F9).</summary>
public static class BackupExporter
{
    public const string Extension = ".lifeboat.json";

    /// <summary>Lifeboat-YYYY-MM-DD.lifeboat.json, for the given local date.</summary>
    public static string FileName(DateTimeOffset localTime) =>
        $"Lifeboat-{localTime.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture)}{Extension}";

    /// <summary>
    /// The document to write: Spaces, favorites, pinned items, folders, routing rules, Boosts and
    /// settings, and the archive only when the user asked for it.
    /// </summary>
    public static LifeboatDocument Build(LifeboatDocument current, DateTimeOffset now, IEnumerable<ArchiveEntry>? archive = null)
    {
        var export = current.Clone();
        export.Format = LifeboatDocument.FormatName;
        export.Version = LifeboatDocument.CurrentVersion;
        export.ExportedAt = LifeboatJson.Stamp(now);
        export.App = new AppInfo { Product = AppInfo.Windows, Version = AppInfo.CurrentVersion };
        export.Archive = archive?.Select(LifeboatJson.Clone).ToList();
        return export;
    }

    /// <summary>UTF-8 without a byte-order mark.</summary>
    public static byte[] ToBytes(LifeboatDocument export) => LifeboatJson.SerializeToUtf8(export, indented: true);

    public static void Write(string path, LifeboatDocument export) => AtomicFile.Write(path, ToBytes(export), null);
}

/// <summary>The automatic daily backup: one file a day, the last seven kept (F9 requirement 4).</summary>
public sealed partial class DailyBackups(string directory, TimeProvider clock)
{
    public const int Kept = 7;

    [GeneratedRegex(@"^Lifeboat-\d{4}-\d{2}-\d{2}\.lifeboat\.json$", RegexOptions.CultureInvariant)]
    private static partial Regex NamePattern();

    /// <summary>The folder the daily copies are written to.</summary>
    public string Directory { get; } = directory;

    /// <summary>The daily copies that exist, oldest first.</summary>
    public IReadOnlyList<string> Files() =>
        System.IO.Directory.Exists(Directory)
            ? System.IO.Directory.EnumerateFiles(Directory)
                .Where(path => NamePattern().IsMatch(Path.GetFileName(path)))
                .OrderBy(Path.GetFileName, StringComparer.Ordinal)
                .ToArray()
            : [];

    /// <summary>
    /// Write today's copy if there is none yet, then remove all but the newest seven. Returns the
    /// path written, or null when today's copy already existed. Only files named like a daily copy
    /// are ever removed.
    /// </summary>
    public string? RunIfDue(LifeboatDocument current)
    {
        var path = Path.Combine(Directory, BackupExporter.FileName(clock.GetLocalNow()));
        if (File.Exists(path)) return null;
        System.IO.Directory.CreateDirectory(Directory);
        BackupExporter.Write(path, BackupExporter.Build(current, clock.GetUtcNow()));
        var files = Files();
        foreach (var old in files.Take(Math.Max(0, files.Count - Kept))) File.Delete(old);
        return path;
    }
}
