using Lifeboat.Drivers;

namespace Lifeboat.App.Platform;

// Everything the app needs from Windows itself, as interfaces. Lifeboat.App implements each with
// Win32; Fakes.cs implements each in memory. All logic that uses them lives in this assembly, so it
// is tested on any machine (the docking, the hotkeys, the registry writes, the link hand-off).

public interface IClipboard
{
    void SetText(string text);
}

/// <summary>Hands an address, a settings page ("ms-settings:defaultapps") or a folder to Windows to open.</summary>
public interface IShellOpener
{
    /// <returns>False when Windows refused or nothing handles it.</returns>
    bool Open(string target);
}

public interface IFileDialogs
{
    /// <param name="pattern">For example "*.json".</param>
    /// <returns>The chosen path, or null when the user cancelled.</returns>
    string? PickFileToOpen(string title, string filterName, string pattern);
    string? PickFileToSave(string title, string suggestedName, string filterName, string pattern);
}

[Flags]
public enum HotkeyModifiers
{
    None = 0,
    Alt = 1,
    Control = 2,
    Shift = 4,
    Win = 8,
}

/// <summary>A key with its modifiers, in Windows' own terms: the MOD_* flags and a virtual-key code.</summary>
public readonly record struct KeyChord(HotkeyModifiers Modifiers, int VirtualKey);

/// <summary>System-wide hotkeys (RegisterHotKey).</summary>
public interface IHotkeyRegistrar
{
    /// <returns>False when Windows or another app already holds the combination.</returns>
    bool Register(int id, KeyChord chord);
    void Unregister(int id);
    /// <summary>Raised with the id of the hotkey pressed, on the UI thread.</summary>
    event Action<int>? Pressed;
}

/// <summary>
/// A low-level keyboard hook. Installed only while the user has turned the new-tab takeover on,
/// because a hook sees every key press on the system.
/// </summary>
public interface IKeyboardHook
{
    bool IsInstalled { get; }
    /// <param name="onKeyDown">Called for every key press with its modifiers. True swallows the key.</param>
    void Install(Func<KeyChord, bool> onKeyDown);
    void Uninstall();
    /// <summary>
    /// The modifier keys held down right now. A question about the keyboard's state, answered without
    /// the hook being installed: the recent-tab picker asks it to learn when the modifier is let go.
    /// </summary>
    HotkeyModifiers HeldModifiers { get; }
}

/// <summary>Where the pointer is, in physical pixels of the virtual screen. Asked only while "show the sidebar at the screen edge" is on.</summary>
public interface IPointerProbe
{
    /// <summary>Null when Windows will not say (a secure desktop).</summary>
    (int X, int Y)? Position { get; }
}

/// <summary>A top-level window of some app. Frames are in physical pixels of the virtual screen.</summary>
/// <param name="Frame">The visible bounds, without the invisible resize border.</param>
public sealed record NativeWindow(
    nint Handle, int ProcessId, string ExecutablePath, string ClassName, string Title, WindowFrame Frame, bool IsVisible, bool IsMinimized)
{
    public string ExecutableName
    {
        get
        {
            var slash = ExecutablePath.LastIndexOfAny(['\\', '/']);
            return slash < 0 ? ExecutablePath : ExecutablePath[(slash + 1)..];
        }
    }
}

public interface INativeWindows
{
    /// <summary>Every visible top-level window, front to back (EnumWindows order).</summary>
    IReadOnlyList<NativeWindow> TopLevelWindows();
    NativeWindow? Get(nint handle);
    nint ForegroundWindow { get; }
    /// <summary>Move and size a window so that its visible bounds are these. False when it is gone or refuses.</summary>
    bool SetFrame(nint handle, WindowFrame frame);
    /// <summary>Ask a window to close, as its close button does. False when it is gone.</summary>
    bool Close(nint handle);
    /// <summary>The work area (the screen without the taskbar) of the monitor a frame is mostly on.</summary>
    WindowFrame WorkAreaOf(WindowFrame near);
    /// <summary>The work area of the monitor the pointer is on.</summary>
    WindowFrame WorkAreaAtPointer();
    /// <summary>Physical pixels per device-independent pixel on the monitor a frame is mostly on: 1.0 at 100%, 1.5 at 150%.</summary>
    double ScaleOf(WindowFrame near);
}

public enum NativeWindowChange
{
    /// <summary>Moved or resized.</summary>
    Moved,
    Minimized,
    Restored,
    /// <summary>Became the foreground window.</summary>
    Foreground,
    Shown,
    Destroyed,
}

/// <summary>Changes to other apps' top-level windows (SetWinEventHook). Raised on the UI thread.</summary>
public interface IWindowEvents
{
    event Action<NativeWindowChange, nint>? Changed;
}

/// <summary>The app that owns the foreground window.</summary>
/// <param name="ExecutablePath">Full path when Windows gives it, else just the file name.</param>
/// <param name="DisplayName">The product name from the file's version information, when there is one.</param>
public sealed record ForegroundApp(string ExecutablePath, string? DisplayName, int ProcessId)
{
    public string ExecutableName
    {
        get
        {
            var slash = ExecutablePath.LastIndexOfAny(['\\', '/']);
            return slash < 0 ? ExecutablePath : ExecutablePath[(slash + 1)..];
        }
    }
}

public interface IForegroundProbe
{
    /// <summary>The app in front right now, or null when it cannot be determined (a secure desktop, an elevated app).</summary>
    ForegroundApp? Current();
}

/// <summary>What Windows says about how things should look.</summary>
public interface ISystemAppearance
{
    /// <summary>The "app mode" in Settings > Personalisation > Colours.</summary>
    bool IsDark { get; }
    bool IsHighContrast { get; }
    /// <summary>True when "Animation effects" is off.</summary>
    bool ReduceMotion { get; }
    event Action? Changed;
}

/// <summary>Shows a screen's window, or brings it forward when it is already showing.</summary>
public interface IWindowManager
{
    void Show(ScreenViewModel screen);
    void Close(ScreenViewModel screen);
}

/// <summary>Only one Lifeboat runs per user. The first to take the lock is the one that stays.</summary>
public interface IInstanceLock : IDisposable
{
    /// <returns>True when this process is now the running instance.</returns>
    bool TryAcquire();
}
