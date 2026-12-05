using System.Globalization;
using System.Text;
using Lifeboat.Drivers;

namespace Lifeboat.Core.Diagnostics;

/// <summary>What the diagnostics log can say happened. The list is closed: a line is one of these and a few facts.</summary>
public enum DiagnosticEvent
{
    AppStarted, AppStopped, CommandRan, MaintenanceRan, BrowserConnected, BrowserDisconnected, PairingChanged, ImportApplied, BackupImported,
    BackupExported, LinkOpened, LinkRefused, RecentTabsShown, SettingsChanged, DataFileRecovered, Failure,
}

/// <summary>
/// The facts a line may carry. There is deliberately no free text: a browser is one of the known
/// ids, a command is one of the known command ids, a code is an enum value, and the rest are
/// numbers and flags. An address or a title has no field to travel in (X9 item 8).
/// </summary>
/// <param name="Browser">Written only when it is a browser Lifeboat knows; otherwise "other".</param>
/// <param name="Command">Written only when it is a known command id; otherwise "other".</param>
/// <param name="Code">An enum value, written as its name: a pairing state, a refusal, an error kind.</param>
public readonly record struct DiagnosticFacts(
    BrowserId? Browser = null, string? Command = null, Enum? Code = null, int? Count = null, long? Milliseconds = null, bool? Ok = null);

/// <summary>
/// A small rotating log on this device (X9 item 8): what happened and when, for working out what
/// went wrong. It holds no address and no title, and it is never sent anywhere. When the file
/// passes <see cref="MaxBytes"/> it becomes <c>diagnostics.1.log</c>, the one before becomes
/// <c>diagnostics.2.log</c>, and the oldest is deleted. Writing never throws: the log is a
/// convenience and must not make anything worse.
/// </summary>
public sealed class DiagnosticsLog
{
    public const string FileName = "diagnostics.log";
    public const long DefaultMaxBytes = 256 * 1024;
    public const int DefaultKeep = 3;

    private readonly Lock _lock = new();
    private readonly TimeProvider _clock;
    private readonly HashSet<string> _commands;
    private readonly HashSet<string> _browsers;

    /// <param name="knownCommands">The command ids that may be written. Anything else is written as "other".</param>
    public DiagnosticsLog(string directory, TimeProvider? clock = null, IEnumerable<string>? knownCommands = null, long maxBytes = DefaultMaxBytes, int keep = DefaultKeep)
    {
        Directory = directory;
        _clock = clock ?? TimeProvider.System;
        _commands = new HashSet<string>(knownCommands ?? [], StringComparer.Ordinal);
        _browsers = new HashSet<string>(BrowserId.Known.Select(b => b.Value), StringComparer.Ordinal);
        MaxBytes = Math.Max(1024, maxBytes);
        Keep = Math.Max(1, keep);
    }

    public string Directory { get; }
    public long MaxBytes { get; }
    /// <summary>How many files are kept, the current one included.</summary>
    public int Keep { get; }
    public string Path => System.IO.Path.Combine(Directory, FileName);
    /// <summary>When false nothing is written. Follows the feature switch.</summary>
    public bool IsEnabled { get; set; } = true;

    /// <summary>Every file of the log, newest first.</summary>
    public IReadOnlyList<string> Files
    {
        get
        {
            var files = new List<string>();
            for (var i = 0; i < Keep; i++)
                if (File.Exists(FileAt(i))) files.Add(FileAt(i));
            return files;
        }
    }

    private string FileAt(int index) => index == 0 ? Path : System.IO.Path.Combine(Directory, $"diagnostics.{index}.log");

    public void Write(DiagnosticEvent what, DiagnosticFacts facts = default) => Append(Line(what, facts));

    /// <summary>
    /// Record a failure by what kind it is: the exception's type, its error kind where it has one,
    /// and where in Lifeboat's own code it happened. Never its message: messages quote addresses.
    /// </summary>
    public void WriteFailure(Exception failure, bool withStack = false)
    {
        var line = new StringBuilder(Line(DiagnosticEvent.Failure, new DiagnosticFacts(Code: KindOf(failure))));
        line.Append(" type=").Append(TypeChain(failure));
        if (withStack)
            foreach (var frame in Frames(failure)) line.Append("\n    at ").Append(frame);
        Append(line.ToString());
    }

    private static Enum? KindOf(Exception e) => e switch
    {
        DriverException driver => driver.Kind,
        Session.LifeboatException lifeboat => lifeboat.Error,
        Sidebar.EditException edit => edit.Error,
        _ => null,
    };

    private static string TypeChain(Exception e)
    {
        var names = new List<string>();
        for (var at = e; at is not null && names.Count < 5; at = at.InnerException) names.Add(at.GetType().Name);
        return string.Join('>', names);
    }

    /// <summary>The methods on the stack, by name only: no arguments' values, no file paths.</summary>
    private static IEnumerable<string> Frames(Exception e)
    {
        var trace = new System.Diagnostics.StackTrace(e, fNeedFileInfo: false);
        foreach (var frame in trace.GetFrames().Take(24))
        {
            if (frame.GetMethod() is not { } method) continue;
            yield return $"{method.DeclaringType?.FullName ?? "?"}.{method.Name}";
        }
    }

    private string Line(DiagnosticEvent what, DiagnosticFacts facts)
    {
        var line = new StringBuilder(96);
        line.Append(_clock.GetUtcNow().UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", CultureInfo.InvariantCulture)).Append(' ').Append(what);
        if (facts.Browser is { } browser) line.Append(" browser=").Append(_browsers.Contains(browser.Value) ? browser.Value : "other");
        if (facts.Command is { } command) line.Append(" command=").Append(_commands.Contains(command) ? command : "other");
        if (facts.Code is { } code) line.Append(" code=").Append(Enum.IsDefined(code.GetType(), code) ? code.ToString() : "other");
        if (facts.Count is { } count) line.Append(" count=").Append(count.ToString(CultureInfo.InvariantCulture));
        if (facts.Milliseconds is { } ms) line.Append(" ms=").Append(ms.ToString(CultureInfo.InvariantCulture));
        if (facts.Ok is { } ok) line.Append(ok ? " ok=true" : " ok=false");
        return line.ToString();
    }

    private void Append(string line)
    {
        if (!IsEnabled) return;
        lock (_lock)
        {
            try
            {
                System.IO.Directory.CreateDirectory(Directory);
                var bytes = Encoding.UTF8.GetByteCount(line) + 1;
                if (File.Exists(Path) && new FileInfo(Path).Length + bytes > MaxBytes) Rotate();
                File.AppendAllText(Path, line + "\n", new UTF8Encoding(false));
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or NotSupportedException)
            {
                // Nothing to do, and nowhere to say it.
            }
        }
    }

    private void Rotate()
    {
        for (var i = Keep - 1; i >= 1; i--)
        {
            var from = FileAt(i - 1);
            if (!File.Exists(from)) continue;
            File.Move(from, FileAt(i), overwrite: true);
        }
        // With only one file kept there is nowhere to move it: start again.
        if (Keep == 1 && File.Exists(Path)) File.Delete(Path);
    }
}
