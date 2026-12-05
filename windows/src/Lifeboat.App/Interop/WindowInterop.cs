using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using Lifeboat.App.Platform;
using Lifeboat.Drivers;
using static Lifeboat.App.Interop.NativeMethods;

namespace Lifeboat.App.Interop;

/// <summary>The material behind a window, where Windows offers one.</summary>
internal enum Backdrop
{
    /// <summary>Nothing behind the window's own background.</summary>
    None,
    /// <summary>Mica: the desktop wallpaper, softened. For windows that stay open.</summary>
    Mica,
    /// <summary>Acrylic: what is behind the window, blurred. For panels that come and go.</summary>
    Acrylic,
}

/// <summary>What Lifeboat does to its own windows through user32 and the Desktop Window Manager. All frames are physical pixels.</summary>
internal static class WindowInterop
{
    /// <summary>Windows 11 22H2 and later draw Mica and Acrylic behind a window on request.</summary>
    public static bool SupportsBackdrop { get; } = Environment.OSVersion.Version.Build >= 22621;

    /// <summary>Windows 11 rounds the corners of windows and lets an app say how.</summary>
    public static bool SupportsCornerPreference { get; } = Environment.OSVersion.Version.Build >= 22000;

    public static nint HandleOf(Window window) => new WindowInteropHelper(window).Handle;

    public static nint EnsureHandle(Window window) => new WindowInteropHelper(window).EnsureHandle();

    /// <summary>
    /// Put a material behind the window and say whether its frame is dark. Returns true when the
    /// material is showing, in which case the window paints its own background partly see-through.
    /// </summary>
    public static bool ApplyBackdrop(Window window, Backdrop backdrop, bool dark)
    {
        var hwnd = HandleOf(window);
        if (hwnd == 0) return false;
        var darkValue = dark ? 1 : 0;
        DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, ref darkValue, sizeof(int));
        if (!SupportsBackdrop) return false;
        var type = backdrop switch { Backdrop.Mica => DWMSBT_MAINWINDOW, Backdrop.Acrylic => DWMSBT_TRANSIENTWINDOW, _ => DWMSBT_NONE };
        if (DwmSetWindowAttribute(hwnd, DWMWA_SYSTEMBACKDROP_TYPE, ref type, sizeof(int)) != 0) return false;
        if (backdrop == Backdrop.None) return false;
        // The material shows through only where the window itself draws nothing opaque.
        if (HwndSource.FromHwnd(hwnd) is { CompositionTarget: { } target }) target.BackgroundColor = Colors.Transparent;
        return true;
    }

    /// <summary>Round the window's corners, or keep them square so that a docked sidebar meets the browser's edge.</summary>
    public static void SetRoundedCorners(Window window, bool rounded)
    {
        var hwnd = HandleOf(window);
        if (hwnd == 0 || !SupportsCornerPreference) return;
        var value = rounded ? DWMWCP_ROUND : DWMWCP_DONOTROUND;
        DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, ref value, sizeof(int));
    }

    /// <summary>A tool window has no taskbar button and is left out of Alt+Tab.</summary>
    public static void SetToolWindow(Window window, bool toolWindow)
    {
        var hwnd = HandleOf(window);
        if (hwnd == 0) return;
        var style = (long)GetWindowLongPtr(hwnd, GWL_EXSTYLE);
        var wanted = toolWindow ? (style | WS_EX_TOOLWINDOW) & ~WS_EX_APPWINDOW : style & ~WS_EX_TOOLWINDOW;
        if (wanted != style) SetWindowLongPtr(hwnd, GWL_EXSTYLE, (nint)wanted);
    }

    /// <summary>A panel is never maximised or minimised, by the keyboard (Win+Up) or otherwise.</summary>
    /// <summary>
    /// No caption buttons on a frameless window. Without the system menu style too, DWM drew a small
    /// close button into the top right corner of the glass that WindowChrome extends over the whole
    /// window (seen on the first run on Windows, on the sidebar and the command bar). Alt+F4 still closes.
    /// </summary>
    public static void RemoveCaptionButtons(Window window)
    {
        var hwnd = HandleOf(window);
        if (hwnd == 0) return;
        var style = (long)GetWindowLongPtr(hwnd, GWL_STYLE);
        var wanted = style & ~(WS_MAXIMIZEBOX | WS_MINIMIZEBOX | WS_SYSMENU);
        if (wanted != style) SetWindowLongPtr(hwnd, GWL_STYLE, (nint)wanted);
    }

    public static WindowFrame? BoundsOf(Window window)
    {
        var hwnd = HandleOf(window);
        return hwnd != 0 && GetWindowRect(hwnd, out var r) ? new WindowFrame(r.Left, r.Top, r.Right - r.Left, r.Bottom - r.Top) : null;
    }

    /// <summary>Move and size the window without bringing it forward.</summary>
    public static void SetBounds(Window window, WindowFrame frame)
    {
        var hwnd = HandleOf(window);
        if (hwnd == 0) return;
        SetWindowPos(hwnd, 0, (int)Math.Round(frame.X), (int)Math.Round(frame.Y), (int)Math.Round(frame.Width), (int)Math.Round(frame.Height),
            SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOOWNERZORDER);
    }

    /// <summary>Move the window, keeping its size and its place among the windows.</summary>
    public static void MoveTo(Window window, double x, double y)
    {
        var hwnd = HandleOf(window);
        if (hwnd == 0) return;
        SetWindowPos(hwnd, 0, (int)Math.Round(x), (int)Math.Round(y), 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOOWNERZORDER);
    }

    public static void ShowWithoutActivating(Window window)
    {
        var hwnd = HandleOf(window);
        if (hwnd != 0) ShowWindow(hwnd, SW_SHOWNOACTIVATE);
    }

    public static void SetTopmost(Window window, bool topmost)
    {
        var hwnd = HandleOf(window);
        if (hwnd == 0) return;
        SetWindowPos(hwnd, topmost ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOOWNERZORDER);
    }

    /// <summary>Put the docked sidebar where it belongs among the windows (see <see cref="DockZOrder"/>).</summary>
    public static void SetLayer(Window window, DockLayer layer, nint target)
    {
        var hwnd = HandleOf(window);
        if (hwnd == 0) return;
        const uint flags = SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOOWNERZORDER;
        if (layer == DockLayer.Topmost)
        {
            SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0, flags);
            return;
        }
        SetWindowPos(hwnd, HWND_NOTOPMOST, 0, 0, 0, 0, flags);
        if (target == 0 || !IsWindow(target)) return;
        // "Insert after" the window just above the browser puts the sidebar directly above the browser.
        var above = GetWindow(target, GW_HWNDPREV);
        if (above == hwnd) return;
        SetWindowPos(hwnd, above == 0 ? HWND_TOP : above, 0, 0, 0, 0, flags);
    }

    /// <summary>
    /// Bring a window of Lifeboat's to the front and give it the keyboard. Windows refuses this to an
    /// app that is not in use, except straight after one of its hotkeys; borrowing the input state of
    /// the thread in front covers the other cases (the tray menu, the new-tab key).
    /// </summary>
    public static void BringToFront(Window window)
    {
        var hwnd = HandleOf(window);
        if (hwnd == 0) return;
        if (SetForegroundWindow(hwnd)) return;
        var foreground = GetForegroundWindow();
        var theirs = foreground == 0 ? 0 : GetWindowThreadProcessId(foreground, out _);
        var ours = GetCurrentThreadId();
        if (theirs == 0 || theirs == ours)
        {
            BringWindowToTop(hwnd);
            return;
        }
        AttachThreadInput(ours, theirs, true);
        try
        {
            BringWindowToTop(hwnd);
            SetForegroundWindow(hwnd);
        }
        finally
        {
            AttachThreadInput(ours, theirs, false);
        }
    }

    /// <summary>The horizontal movement in a WM_MOUSEHWHEEL message: positive towards the right.</summary>
    public static int HorizontalWheelDelta(nint wParam) => (short)((wParam.ToInt64() >> 16) & 0xFFFF);

    /// <summary>The modifier keys held right now, in the terms hotkeys use.</summary>
    public static HotkeyModifiers HeldModifiers() => Win32KeyboardHook.HeldModifiers();
}
