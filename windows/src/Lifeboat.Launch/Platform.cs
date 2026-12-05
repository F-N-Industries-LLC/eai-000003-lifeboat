using System.Diagnostics;
using System.Runtime.Versioning;

namespace Lifeboat.Launch;

public enum RegistryHive { CurrentUser, LocalMachine }

/// <summary>The little of the Windows registry Lifeboat touches. Tests use <see cref="FakeRegistry"/>.</summary>
public interface IRegistry
{
    /// <summary>A string value, or null when the key or the value is not there. A null value name is the key's default value.</summary>
    string? GetString(RegistryHive hive, string keyPath, string? valueName = null);
    /// <summary>Set a string value, creating the key if needed. Only ever called for the current user's hive.</summary>
    void SetString(RegistryHive hive, string keyPath, string? valueName, string value);
    /// <summary>Delete a key and everything under it. Nothing happens when it is not there.</summary>
    void DeleteKey(RegistryHive hive, string keyPath);
    /// <summary>Delete one value of a key, leaving the key and its other values. Nothing happens when it is not there.</summary>
    void DeleteValue(RegistryHive hive, string keyPath, string valueName);
}

public interface IFileSystem
{
    bool FileExists(string path);
    bool DirectoryExists(string path);
    /// <summary>The file's text, or null when it is not there or cannot be read.</summary>
    string? ReadAllText(string path);
    void WriteAllText(string path, string contents);
    void DeleteFile(string path);
}

/// <summary>Environment variables, so that tests can say where %LOCALAPPDATA% is.</summary>
public interface IEnvironment
{
    string? GetVariable(string name);
}

public interface IProcessRunner
{
    /// <summary>Start a program with these arguments, each one argument exactly as given.</summary>
    void Start(string fileName, IReadOnlyList<string> arguments);

    /// <summary>
    /// True when a process of this executable runs. When several browsers share an executable name
    /// (the Chrome channels are all chrome.exe), the full path tells them apart.
    /// </summary>
    bool IsRunning(string executableName, string? executablePath);
}

// ---- The real ones ----

[SupportedOSPlatform("windows")]
public sealed class WindowsRegistry : IRegistry
{
    private static Microsoft.Win32.RegistryKey Root(RegistryHive hive) =>
        hive == RegistryHive.CurrentUser ? Microsoft.Win32.Registry.CurrentUser : Microsoft.Win32.Registry.LocalMachine;

    public string? GetString(RegistryHive hive, string keyPath, string? valueName = null)
    {
        try
        {
            using var key = Root(hive).OpenSubKey(keyPath);
            return key?.GetValue(valueName) as string;
        }
        catch (Exception e) when (e is System.Security.SecurityException or UnauthorizedAccessException or IOException)
        {
            return null;
        }
    }

    public void SetString(RegistryHive hive, string keyPath, string? valueName, string value)
    {
        using var key = Root(hive).CreateSubKey(keyPath, writable: true);
        key.SetValue(valueName, value, Microsoft.Win32.RegistryValueKind.String);
    }

    public void DeleteKey(RegistryHive hive, string keyPath) => Root(hive).DeleteSubKeyTree(keyPath, throwOnMissingSubKey: false);

    public void DeleteValue(RegistryHive hive, string keyPath, string valueName)
    {
        using var key = Root(hive).OpenSubKey(keyPath, writable: true);
        key?.DeleteValue(valueName, throwOnMissingValue: false);
    }
}

public sealed class SystemFileSystem : IFileSystem
{
    public bool FileExists(string path) => File.Exists(path);
    public bool DirectoryExists(string path) => Directory.Exists(path);

    public string? ReadAllText(string path)
    {
        try
        {
            // The browser keeps Local State open; read it without asking for a lock it would refuse.
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var reader = new StreamReader(stream);
            return reader.ReadToEnd();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    public void WriteAllText(string path, string contents)
    {
        if (Path.GetDirectoryName(path) is { Length: > 0 } directory) Directory.CreateDirectory(directory);
        File.WriteAllText(path, contents);
    }

    public void DeleteFile(string path)
    {
        if (File.Exists(path)) File.Delete(path);
    }
}

public sealed class SystemEnvironment : IEnvironment
{
    public string? GetVariable(string name) => Environment.GetEnvironmentVariable(name);
}

public sealed class SystemProcessRunner : IProcessRunner
{
    public void Start(string fileName, IReadOnlyList<string> arguments)
    {
        var info = new ProcessStartInfo(fileName) { UseShellExecute = false };
        foreach (var argument in arguments) info.ArgumentList.Add(argument);
        using var process = Process.Start(info);
    }

    public bool IsRunning(string executableName, string? executablePath)
    {
        var name = Path.GetFileNameWithoutExtension(executableName);
        var processes = Process.GetProcessesByName(name);
        try
        {
            if (executablePath is null) return processes.Length > 0;
            foreach (var process in processes)
            {
                try
                {
                    if (string.Equals(process.MainModule?.FileName, executablePath, StringComparison.OrdinalIgnoreCase)) return true;
                }
                catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException or NotSupportedException)
                {
                    // A process we may not look into, or one that has just gone. It is not counted.
                }
            }
            return false;
        }
        finally
        {
            foreach (var process in processes) process.Dispose();
        }
    }
}

// ---- The fakes, shipped so that the shell's tests can use them too ----

public sealed class FakeRegistry : IRegistry
{
    private readonly Dictionary<(RegistryHive, string, string), string> _values = [];

    private static (RegistryHive, string, string) Key(RegistryHive hive, string keyPath, string? valueName) =>
        (hive, keyPath.Trim('\\').ToLowerInvariant(), (valueName ?? "").ToLowerInvariant());

    public string? GetString(RegistryHive hive, string keyPath, string? valueName = null) => _values.GetValueOrDefault(Key(hive, keyPath, valueName));

    public void SetString(RegistryHive hive, string keyPath, string? valueName, string value) => _values[Key(hive, keyPath, valueName)] = value;

    public void DeleteKey(RegistryHive hive, string keyPath)
    {
        var prefix = keyPath.Trim('\\').ToLowerInvariant();
        foreach (var key in _values.Keys.Where(k => k.Item1 == hive && (k.Item2 == prefix || k.Item2.StartsWith(prefix + "\\", StringComparison.Ordinal))).ToList())
            _values.Remove(key);
    }

    public void DeleteValue(RegistryHive hive, string keyPath, string valueName) => _values.Remove(Key(hive, keyPath, valueName));

    /// <summary>Every value set, as "HKCU\path@name" to value, for assertions.</summary>
    public IReadOnlyDictionary<string, string> Values =>
        _values.ToDictionary(p => $"{(p.Key.Item1 == RegistryHive.CurrentUser ? "HKCU" : "HKLM")}\\{p.Key.Item2}@{p.Key.Item3}", p => p.Value);
}

/// <summary>Files by path, compared without case as Windows does.</summary>
public sealed class FakeFileSystem : IFileSystem
{
    private readonly Dictionary<string, string> _files = new(StringComparer.OrdinalIgnoreCase);

    public FakeFileSystem AddFile(string path, string contents = "")
    {
        _files[path] = contents;
        return this;
    }

    public IReadOnlyDictionary<string, string> Files => _files;

    public bool FileExists(string path) => _files.ContainsKey(path);

    public bool DirectoryExists(string path)
    {
        var prefix = path.TrimEnd('\\', '/');
        return _files.Keys.Any(f => f.Length > prefix.Length && f.StartsWith(prefix, StringComparison.OrdinalIgnoreCase) && f[prefix.Length] is '\\' or '/');
    }

    public string? ReadAllText(string path) => _files.GetValueOrDefault(path);
    public void WriteAllText(string path, string contents) => _files[path] = contents;
    public void DeleteFile(string path) => _files.Remove(path);
}

public sealed class FakeEnvironment : IEnvironment
{
    private readonly Dictionary<string, string> _variables = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>The usual layout of a Windows PC for the user "sam".</summary>
    public static FakeEnvironment Typical() => new FakeEnvironment()
        .Set("ProgramFiles", @"C:\Program Files")
        .Set("ProgramFiles(x86)", @"C:\Program Files (x86)")
        .Set("LocalAppData", @"C:\Users\sam\AppData\Local")
        .Set("AppData", @"C:\Users\sam\AppData\Roaming");

    public FakeEnvironment Set(string name, string value)
    {
        _variables[name] = value;
        return this;
    }

    public string? GetVariable(string name) => _variables.GetValueOrDefault(name);
}

public sealed class FakeProcessRunner : IProcessRunner
{
    private readonly HashSet<string> _running = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>Every program started, with its arguments, in order.</summary>
    public List<(string FileName, IReadOnlyList<string> Arguments)> Started { get; } = [];

    /// <summary>When true (the default), starting a program makes it count as running.</summary>
    public bool StartingMakesItRun { get; set; } = true;

    public void SetRunning(string executablePath, bool running)
    {
        if (running) _running.Add(executablePath);
        else _running.Remove(executablePath);
    }

    public void Start(string fileName, IReadOnlyList<string> arguments)
    {
        Started.Add((fileName, arguments.ToArray()));
        if (StartingMakesItRun) _running.Add(fileName);
    }

    public bool IsRunning(string executableName, string? executablePath) =>
        executablePath is not null
            ? _running.Contains(executablePath)
            : _running.Any(p => p.EndsWith("\\" + executableName, StringComparison.OrdinalIgnoreCase) || string.Equals(p, executableName, StringComparison.OrdinalIgnoreCase));
}
