using System.Diagnostics;
using System.Text;
using Lifeboat.App.Platform;
using Lifeboat.Drivers;
using static Lifeboat.App.Interop.NativeMethods;

namespace Lifeboat.App.Interop;

/// <summary>The path of the program behind a process id. Asked for constantly, so answers are kept for a short while.</summary>
internal sealed class ProcessPaths
{
    private static readonly long Lifetime = TimeSpan.FromSeconds(20).Ticks;
    private readonly Dictionary<uint, (string Path, long At)> _cache = [];
    private readonly Lock _lock = new();

    public string Of(uint processId)
    {
        if (processId == 0) return "";
        var now = Environment.TickCount64 * TimeSpan.TicksPerMillisecond;
        lock (_lock)
        {
            if (_cache.TryGetValue(processId, out var known) && now - known.At < Lifetime) return known.Path;
            if (_cache.Count > 1024) _cache.Clear();
        }
        var path = Query(processId);
        lock (_lock) _cache[processId] = (path, now);
        return path;
    }

    private static string Query(uint processId)
    {
        // Limited information is enough for the path and is granted for almost every process of the user.
        var process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, processId);
        if (process == 0) return "";
        try
        {
            var buffer = new StringBuilder(1024);
            var size = (uint)buffer.Capacity;
            return QueryFullProcessImageName(process, 0, buffer, ref size) ? buffer.ToString(0, (int)size) : "";
        }
        finally
        {
            CloseHandle(process);
        }
    }
}

/// <summary>Top-level windows of the desktop, read and moved with user32 and the Desktop Window Manager. All frames are physical pixels.</summary>
internal sealed class Win32NativeWindows(ProcessPaths paths) : INativeWindows, IPointerProbe
{
    public (int X, int Y)? Position => GetCursorPos(out var point) ? (point.X, point.Y) : null;

    public IReadOnlyList<NativeWindow> TopLevelWindows()
    {
        var found = new List<NativeWindow>(64);
        EnumWindows((hwnd, _) =>
        {
            // Hidden windows are of no use to anyone here, and there are hundreds of them.
            if (IsWindowVisible(hwnd) && Describe(hwnd) is { } window) found.Add(window);
            return true;
        }, 0);
        return found;
    }

    public NativeWindow? Get(nint handle) => handle != 0 && IsWindow(handle) ? Describe(handle) : null;

    public nint ForegroundWindow => GetForegroundWindow();

    private NativeWindow? Describe(nint hwnd)
    {
        if (!TryVisibleBounds(hwnd, out var bounds)) return null;
        GetWindowThreadProcessId(hwnd, out var processId);
        var className = new StringBuilder(256);
        GetClassName(hwnd, className, className.Capacity);
        var title = new StringBuilder(Math.Max(GetWindowTextLength(hwnd), 0) + 1);
        GetWindowText(hwnd, title, title.Capacity);
        // A cloaked window is "visible" but not shown: on another virtual desktop, or a suspended app.
        var cloaked = DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, out int value, sizeof(int)) == 0 && value != 0;
        return new NativeWindow(hwnd, (int)processId, paths.Of(processId), className.ToString(), title.ToString(), ToFrame(bounds),
            IsWindowVisible(hwnd) && !cloaked, IsIconic(hwnd));
    }

    /// <summary>What the user sees of a window. GetWindowRect includes an invisible border for resizing; the frame bounds of the window manager do not.</summary>
    private static bool TryVisibleBounds(nint hwnd, out RECT bounds)
    {
        if (DwmGetWindowAttribute(hwnd, DWMWA_EXTENDED_FRAME_BOUNDS, out bounds, 16) == 0 && bounds.Right > bounds.Left) return true;
        return GetWindowRect(hwnd, out bounds);
    }

    private static WindowFrame ToFrame(RECT r) => new(r.Left, r.Top, r.Right - r.Left, r.Bottom - r.Top);

    private static RECT ToRect(WindowFrame f) => new()
    {
        Left = (int)Math.Round(f.X), Top = (int)Math.Round(f.Y), Right = (int)Math.Round(f.X + f.Width), Bottom = (int)Math.Round(f.Y + f.Height),
    };

    public bool SetFrame(nint handle, WindowFrame frame)
    {
        if (handle == 0 || !IsWindow(handle)) return false;
        // Give the invisible border back, so that the visible bounds end up where they were asked to be.
        int left = 0, top = 0, right = 0, bottom = 0;
        if (GetWindowRect(handle, out var outer) && DwmGetWindowAttribute(handle, DWMWA_EXTENDED_FRAME_BOUNDS, out RECT visible, 16) == 0 &&
            visible.Right > visible.Left)
        {
            left = Math.Clamp(visible.Left - outer.Left, 0, 32);
            top = Math.Clamp(visible.Top - outer.Top, 0, 32);
            right = Math.Clamp(outer.Right - visible.Right, 0, 32);
            bottom = Math.Clamp(outer.Bottom - visible.Bottom, 0, 32);
        }
        var target = ToRect(frame);
        return SetWindowPos(handle, 0, target.Left - left, target.Top - top, target.Right - target.Left + left + right,
            target.Bottom - target.Top + top + bottom, SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOOWNERZORDER);
    }

    public bool Close(nint handle)
    {
        if (handle == 0 || !IsWindow(handle)) return false;
        // The same message the close button sends. A page may still refuse (an unsaved form), so look afterwards.
        SendMessageTimeout(handle, WM_CLOSE, 0, 0, SMTO_ABORTIFHUNG, 1500, out _);
        for (var waited = 0; waited < 500 && IsWindow(handle); waited += 25) Thread.Sleep(25);
        return !IsWindow(handle);
    }

    public WindowFrame WorkAreaOf(WindowFrame near)
    {
        var rect = ToRect(near);
        return WorkArea(MonitorFromRect(ref rect, MONITOR_DEFAULTTONEAREST));
    }

    public WindowFrame WorkAreaAtPointer() =>
        GetCursorPos(out var point) ? WorkArea(MonitorFromPoint(point, MONITOR_DEFAULTTONEAREST)) : WorkAreaOf(new WindowFrame(0, 0, 1, 1));

    private static WindowFrame WorkArea(nint monitor)
    {
        var info = new MONITORINFO { Size = System.Runtime.InteropServices.Marshal.SizeOf<MONITORINFO>() };
        return GetMonitorInfo(monitor, ref info) ? ToFrame(info.Work) : new WindowFrame(0, 0, 1920, 1040);
    }

    public double ScaleOf(WindowFrame near)
    {
        var rect = ToRect(near);
        var monitor = MonitorFromRect(ref rect, MONITOR_DEFAULTTONEAREST);
        return GetDpiForMonitor(monitor, 0, out var dpi, out _) == 0 && dpi > 0 ? dpi / 96.0 : 1.0;
    }
}

/// <summary>
/// Tells when a top-level window moves, shows, hides, is minimised or comes to the front, using
/// event hooks that run out of context: nothing is injected into other programs. The hooks belong
/// to the thread that creates this object and are delivered through its message loop, so it must be
/// created on the UI thread.
/// </summary>
internal sealed class Win32WindowEvents : IWindowEvents, IDisposable
{
    private readonly WinEventProc _callback; // Kept in a field: Windows holds only a raw pointer to it.
    private readonly nint _systemHook;
    private readonly nint _objectHook;

    public Win32WindowEvents()
    {
        _callback = OnEvent;
        _systemHook = SetWinEventHook(EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_MINIMIZEEND, 0, _callback, 0, 0, WINEVENT_OUTOFCONTEXT);
        _objectHook = SetWinEventHook(EVENT_OBJECT_DESTROY, EVENT_OBJECT_LOCATIONCHANGE, 0, _callback, 0, 0, WINEVENT_OUTOFCONTEXT);
    }

    public event Action<NativeWindowChange, nint>? Changed;

    private void OnEvent(nint hook, uint eventType, nint hwnd, int idObject, int idChild, uint thread, uint time)
    {
        // Only whole windows: not the caret, the pointer, or a control inside a window.
        if (hwnd == 0 || idObject != OBJID_WINDOW || idChild != 0) return;
        NativeWindowChange? change = eventType switch
        {
            EVENT_SYSTEM_FOREGROUND => NativeWindowChange.Foreground,
            EVENT_SYSTEM_MINIMIZESTART => NativeWindowChange.Minimized,
            EVENT_SYSTEM_MINIMIZEEND => NativeWindowChange.Restored,
            EVENT_OBJECT_LOCATIONCHANGE => NativeWindowChange.Moved,
            EVENT_OBJECT_SHOW => NativeWindowChange.Shown,
            EVENT_OBJECT_HIDE or EVENT_OBJECT_DESTROY => NativeWindowChange.Destroyed,
            _ => null,
        };
        if (change is null) return;
        // A destroyed window has no ancestor to ask about any more; everything else must be a top-level window.
        if (eventType != EVENT_OBJECT_DESTROY && GetAncestor(hwnd, GA_ROOT) != hwnd) return;
        try
        {
            Changed?.Invoke(change.Value, hwnd);
        }
        catch (Exception e)
        {
            // An exception must never travel back into Windows' event delivery.
            Trace.WriteLine("Lifeboat: a window event handler failed: " + e);
        }
    }

    public void Dispose()
    {
        if (_systemHook != 0) UnhookWinEvent(_systemHook);
        if (_objectHook != 0) UnhookWinEvent(_objectHook);
    }
}

/// <summary>The app whose window is in front right now.</summary>
internal sealed class Win32ForegroundProbe(ProcessPaths paths) : IForegroundProbe
{
    private readonly Dictionary<string, string?> _names = new(StringComparer.OrdinalIgnoreCase);

    public ForegroundApp? Current()
    {
        var hwnd = GetForegroundWindow();
        if (hwnd == 0) return null;
        GetWindowThreadProcessId(hwnd, out var processId);
        var path = paths.Of(processId);
        return path.Length == 0 ? null : new ForegroundApp(path, DisplayName(path), (int)processId);
    }

    /// <summary>The name a program gives itself in its version information ("Slack"), which is what a person would call it.</summary>
    private string? DisplayName(string path)
    {
        lock (_names)
        {
            if (_names.TryGetValue(path, out var known)) return known;
            string? name = null;
            try
            {
                var info = FileVersionInfo.GetVersionInfo(path);
                name = !string.IsNullOrWhiteSpace(info.FileDescription) ? info.FileDescription.Trim()
                    : !string.IsNullOrWhiteSpace(info.ProductName) ? info.ProductName.Trim()
                    : null;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException)
            {
                // No version information to read: the file name will do.
            }
            _names[path] = name;
            return name;
        }
    }
}
