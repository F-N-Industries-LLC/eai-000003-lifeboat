using Lifeboat.Core.Commands;
using Lifeboat.Core.Session;

namespace Lifeboat.App.Platform;

/// <summary>Between a stored shortcut ("Ctrl+Alt+K") and what Windows registers: MOD_* flags and a virtual-key code.</summary>
public static class VirtualKeys
{
    private static readonly (string Key, int Code)[] Named =
    [
        ("Space", 0x20), ("Return", 0x0D), ("Tab", 0x09), ("Escape", 0x1B), ("Delete", 0x08), ("ForwardDelete", 0x2E),
        ("Left", 0x25), ("Up", 0x26), ("Right", 0x27), ("Down", 0x28), ("Home", 0x24), ("End", 0x23), ("PageUp", 0x21), ("PageDown", 0x22),
        (";", 0xBA), ("=", 0xBB), (",", 0xBC), ("-", 0xBD), (".", 0xBE), ("/", 0xBF), ("`", 0xC0), ("[", 0xDB), ("\\", 0xDC), ("]", 0xDD), ("'", 0xDE),
        ("+", 0x6B), ("*", 0x6A),
    ];

    private static readonly Dictionary<string, int> ByKey = Named.ToDictionary(n => n.Key, n => n.Code, StringComparer.Ordinal);
    private static readonly Dictionary<int, string> ByCode = Named.ToDictionary(n => n.Code, n => n.Key);

    /// <summary>The virtual-key code of a shortcut's key, or null for a key Windows has no single code for.</summary>
    public static int? CodeOf(string key)
    {
        if (key.Length == 1)
        {
            var c = key[0];
            if (c is >= 'A' and <= 'Z' or >= '0' and <= '9') return c;
        }
        if (key.Length is 2 or 3 && key[0] == 'F' && int.TryParse(key.AsSpan(1), out var number) && number is >= 1 and <= 20) return 0x70 + number - 1;
        return ByKey.TryGetValue(key, out var code) ? code : null;
    }

    /// <summary>The shortcut key a virtual-key code stands for, or null for a key that cannot be part of a shortcut (a modifier, a dead key).</summary>
    public static string? KeyOf(int virtualKey)
    {
        if (virtualKey is >= 'A' and <= 'Z' or >= '0' and <= '9') return ((char)virtualKey).ToString();
        if (virtualKey is >= 0x60 and <= 0x69) return ((char)('0' + virtualKey - 0x60)).ToString(); // number pad
        if (virtualKey is >= 0x70 and <= 0x83) return $"F{virtualKey - 0x70 + 1}";
        return ByCode.GetValueOrDefault(virtualKey);
    }

    /// <summary>What to hand RegisterHotKey for a shortcut. Cmd is read as Ctrl. Null when the key has no code.</summary>
    public static KeyChord? ToChord(Shortcut shortcut)
    {
        var windows = shortcut.ForWindows();
        if (CodeOf(windows.Key) is not { } code) return null;
        var modifiers = HotkeyModifiers.None;
        if (windows.Modifiers.HasFlag(ShortcutModifiers.Ctrl)) modifiers |= HotkeyModifiers.Control;
        if (windows.Modifiers.HasFlag(ShortcutModifiers.Alt)) modifiers |= HotkeyModifiers.Alt;
        if (windows.Modifiers.HasFlag(ShortcutModifiers.Shift)) modifiers |= HotkeyModifiers.Shift;
        return new KeyChord(modifiers, code);
    }

    /// <summary>The shortcut a key press is, or null when the key alone is a modifier or has no name. The Windows key is not part of any Lifeboat shortcut.</summary>
    public static Shortcut? ToShortcut(KeyChord chord)
    {
        if (chord.Modifiers.HasFlag(HotkeyModifiers.Win) || KeyOf(chord.VirtualKey) is not { } key) return null;
        var modifiers = ShortcutModifiers.None;
        if (chord.Modifiers.HasFlag(HotkeyModifiers.Control)) modifiers |= ShortcutModifiers.Ctrl;
        if (chord.Modifiers.HasFlag(HotkeyModifiers.Alt)) modifiers |= ShortcutModifiers.Alt;
        if (chord.Modifiers.HasFlag(HotkeyModifiers.Shift)) modifiers |= ShortcutModifiers.Shift;
        return new Shortcut(modifiers, key);
    }
}

/// <summary>A shortcut Windows would not give Lifeboat.</summary>
/// <param name="CommandId">The command that therefore has no working key.</param>
public sealed record HotkeyFailure(string CommandId, Shortcut Shortcut, string Message);

/// <summary>
/// Keeps Windows' hotkey registrations equal to the shortcuts in settings (F7: a global shortcut,
/// rebindable). Call <see cref="Apply"/> at start and after every change to the document; it only
/// touches what differs.
/// </summary>
public sealed class HotkeyManager : IDisposable
{
    private readonly IHotkeyRegistrar _registrar;
    private readonly CommandRegistry _commands;
    private readonly ShortcutDispatcher _dispatcher;
    private readonly Action<Exception> _onError;
    private readonly Dictionary<int, (Shortcut Shortcut, string CommandId)> _registered = [];
    private readonly Dictionary<Shortcut, int> _ids = [];
    private int _nextId = 0x4C00;
    private string _signature = "\0";

    public HotkeyManager(IHotkeyRegistrar registrar, CommandRegistry commands, ShortcutDispatcher dispatcher, Action<Exception>? onError = null)
    {
        _registrar = registrar;
        _commands = commands;
        _dispatcher = dispatcher;
        _onError = onError ?? (_ => { });
        _registrar.Pressed += OnPressed;
    }

    /// <summary>The shortcuts that could not be registered at the last <see cref="Apply"/>. Settings shows them.</summary>
    public IReadOnlyList<HotkeyFailure> Failures { get; private set; } = [];

    /// <summary>What is registered now, for display and for tests.</summary>
    public IReadOnlyList<(Shortcut Shortcut, string CommandId)> Registered => _registered.Values.ToArray();

    public event Action? FailuresChanged;

    /// <summary>
    /// True while nothing is registered on purpose: settings pauses the hotkeys while it waits for the
    /// user to press a new shortcut, so that the press reaches settings instead of running a command.
    /// </summary>
    public bool IsPaused { get; private set; }

    public void Pause()
    {
        if (IsPaused) return;
        IsPaused = true;
        foreach (var id in _registered.Keys.ToList()) _registrar.Unregister(id);
        _registered.Clear();
        _ids.Clear();
        _signature = "\0";
    }

    public void Resume()
    {
        if (!IsPaused) return;
        IsPaused = false;
        Apply();
    }

    /// <summary>Register what settings ask for now. Returns true when anything changed.</summary>
    public bool Apply()
    {
        if (IsPaused) return false;
        var wanted = _commands.Shortcuts.GlobalHotkeys().Where(h => _commands.IsAvailable(h.CommandId)).ToList();
        var signature = string.Join('|', wanted.Select(h => $"{h.Shortcut}>{h.CommandId}"));
        if (signature == _signature) return false;
        _signature = signature;

        var keep = wanted.Select(h => h.Shortcut.ForWindows()).ToHashSet();
        foreach (var (id, entry) in _registered.ToList())
        {
            if (keep.Contains(entry.Shortcut) && wanted.Any(w => w.Shortcut.ForWindows() == entry.Shortcut && w.CommandId == entry.CommandId)) continue;
            _registrar.Unregister(id);
            _registered.Remove(id);
            _ids.Remove(entry.Shortcut);
        }

        var failures = new List<HotkeyFailure>();
        foreach (var (shortcut, commandId) in wanted)
        {
            var pressed = shortcut.ForWindows();
            if (_ids.ContainsKey(pressed)) continue;
            if (VirtualKeys.ToChord(pressed) is not { } chord)
            {
                failures.Add(new HotkeyFailure(commandId, pressed, $"{pressed.DisplayText} cannot be a system-wide shortcut on Windows."));
                continue;
            }
            var id = _nextId++;
            if (!_registrar.Register(id, chord))
            {
                failures.Add(new HotkeyFailure(commandId, pressed, $"{pressed.DisplayText} is already taken by Windows or another app. Choose another shortcut."));
                continue;
            }
            _registered[id] = (pressed, commandId);
            _ids[pressed] = id;
        }
        var changed = !failures.SequenceEqual(Failures);
        Failures = failures;
        if (changed) FailuresChanged?.Invoke();
        return true;
    }

    private async void OnPressed(int id)
    {
        if (!_registered.TryGetValue(id, out var entry)) return;
        try
        {
            await _dispatcher.HandleAsync(entry.Shortcut).ConfigureAwait(false);
        }
        catch (Exception e) when (e is LifeboatException or Lifeboat.Drivers.DriverException or Lifeboat.Core.Sidebar.EditException or IOException)
        {
            _onError(e);
        }
    }

    public void Dispose()
    {
        _registrar.Pressed -= OnPressed;
        foreach (var id in _registered.Keys.ToList()) _registrar.Unregister(id);
        _registered.Clear();
        _ids.Clear();
    }
}

/// <summary>
/// The optional Ctrl+T takeover (F7 requirement 2). The keyboard hook exists only while the user
/// has the option on (constitution principle 7); with it on, Ctrl+T opens the command bar when a
/// connected browser is in front and reaches the browser otherwise.
/// </summary>
public sealed class NewTabTakeover(ShortcutDispatcher dispatcher, IKeyboardHook hook, Func<string?> foregroundExecutable) : IDisposable
{
    /// <summary>Install or remove the hook to match the setting. Call at start and after every change to settings.</summary>
    public void Sync()
    {
        var wanted = dispatcher.WantsNewTabTakeover;
        if (wanted && !hook.IsInstalled) hook.Install(OnKeyDown);
        else if (!wanted && hook.IsInstalled) hook.Uninstall();
    }

    public bool IsActive => hook.IsInstalled;

    private bool OnKeyDown(KeyChord chord)
    {
        // The cheap test first: the hook runs for every key press on the system.
        if (chord.VirtualKey != 'T' || chord.Modifiers != HotkeyModifiers.Control) return false;
        return VirtualKeys.ToShortcut(chord) is { } shortcut &&
               dispatcher.OnKeyDown(shortcut, foregroundExecutable()) == KeyDisposition.Swallow;
    }

    public void Dispose()
    {
        if (hook.IsInstalled) hook.Uninstall();
    }
}
