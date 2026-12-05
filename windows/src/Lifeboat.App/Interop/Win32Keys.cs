using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Windows.Interop;
using Lifeboat.App.Platform;
using static Lifeboat.App.Interop.NativeMethods;

namespace Lifeboat.App.Interop;

/// <summary>
/// System-wide hotkeys through RegisterHotKey, received by a window that exists only for messages.
/// Create it on the UI thread: the hotkeys belong to that thread and arrive through its message loop.
/// </summary>
internal sealed class Win32HotkeyRegistrar : IHotkeyRegistrar, IDisposable
{
    private readonly HwndSource _source;
    private readonly HashSet<int> _ids = [];

    public Win32HotkeyRegistrar()
    {
        _source = new HwndSource(new HwndSourceParameters("Lifeboat hotkeys") { ParentWindow = HWND_MESSAGE, WindowStyle = 0, Width = 0, Height = 0 });
        _source.AddHook(OnMessage);
    }

    public event Action<int>? Pressed;

    public bool Register(int id, KeyChord chord)
    {
        // The modifier flags of the platform layer are Windows' own values. No repeat: one press, one command.
        if (!RegisterHotKey(_source.Handle, id, (uint)chord.Modifiers | MOD_NOREPEAT, (uint)chord.VirtualKey)) return false;
        _ids.Add(id);
        return true;
    }

    public void Unregister(int id)
    {
        if (_ids.Remove(id)) UnregisterHotKey(_source.Handle, id);
    }

    private nint OnMessage(nint hwnd, int message, nint wParam, nint lParam, ref bool handled)
    {
        if (message != WM_HOTKEY) return 0;
        handled = true;
        Pressed?.Invoke((int)wParam);
        return 0;
    }

    public void Dispose()
    {
        foreach (var id in _ids) UnregisterHotKey(_source.Handle, id);
        _ids.Clear();
        _source.RemoveHook(OnMessage);
        _source.Dispose();
    }
}

/// <summary>
/// A low-level keyboard hook. It exists only while the user has the "replace new tab" option on
/// (constitution: the hook is opt-in), sees key presses before the app in front does, and can
/// swallow one. It reads no text and keeps nothing: each press is handed to one function that
/// answers "mine" or "not mine".
/// </summary>
internal sealed class Win32KeyboardHook : IKeyboardHook, IDisposable
{
    private LowLevelKeyboardProc? _callback; // Kept in a field: Windows holds only a raw pointer to it.
    private Func<KeyChord, bool>? _onKeyDown;
    private nint _hook;

    public bool IsInstalled => _hook != 0;

    public void Install(Func<KeyChord, bool> onKeyDown)
    {
        if (_hook != 0)
        {
            _onKeyDown = onKeyDown;
            return;
        }
        _onKeyDown = onKeyDown;
        _callback = OnKey;
        _hook = SetWindowsHookEx(WH_KEYBOARD_LL, _callback, GetModuleHandle(null), 0);
        if (_hook == 0)
        {
            // Refused (rare: a locked-down desktop). The key then simply reaches the browser as it always did.
            Trace.WriteLine($"Lifeboat: Windows did not allow the keyboard hook (error {Marshal.GetLastWin32Error()}).");
            _callback = null;
            _onKeyDown = null;
        }
    }

    public void Uninstall()
    {
        if (_hook == 0) return;
        UnhookWindowsHookEx(_hook);
        _hook = 0;
        _callback = null;
        _onKeyDown = null;
    }

    private nint OnKey(int code, nint wParam, nint lParam)
    {
        if (code >= 0 && (wParam == WM_KEYDOWN || wParam == WM_SYSKEYDOWN) && _onKeyDown is { } handler)
        {
            var key = (int)Marshal.PtrToStructure<KBDLLHOOKSTRUCT>(lParam).VirtualKey;
            if (!IsModifier(key))
            {
                try
                {
                    if (handler(new KeyChord(HeldModifiers(), key))) return 1; // Swallowed: the app in front never sees it.
                }
                catch (Exception e)
                {
                    // Whatever goes wrong here, the keyboard must keep working.
                    Trace.WriteLine("Lifeboat: the keyboard hook handler failed: " + e);
                }
            }
        }
        return CallNextHookEx(_hook, code, wParam, lParam);
    }

    private static bool IsModifier(int key) => key is VK_SHIFT or VK_CONTROL or VK_MENU or VK_LWIN or VK_RWIN or (>= 0xA0 and <= 0xA5);

    private static bool IsDown(int key) => (GetAsyncKeyState(key) & 0x8000) != 0;

    HotkeyModifiers IKeyboardHook.HeldModifiers => HeldModifiers();

    internal static HotkeyModifiers HeldModifiers()
    {
        var held = HotkeyModifiers.None;
        if (IsDown(VK_CONTROL)) held |= HotkeyModifiers.Control;
        if (IsDown(VK_MENU)) held |= HotkeyModifiers.Alt;
        if (IsDown(VK_SHIFT)) held |= HotkeyModifiers.Shift;
        if (IsDown(VK_LWIN) || IsDown(VK_RWIN)) held |= HotkeyModifiers.Win;
        return held;
    }

    public void Dispose() => Uninstall();
}
