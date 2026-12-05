using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Text;
using FlaUI.Core.AutomationElements;
using FlaUI.Core.Definitions;
using FlaUI.Core.Input;
using FlaUI.Core.WindowsAPI;
using FlaUI.UIA3;

namespace Lifeboat.UiSmoke;

/// <summary>A step could not do what a person would have done: the message says what was missing.</summary>
internal sealed class StepFailed(string message) : Exception(message);

/// <summary>
/// Finding Lifeboat's windows and the controls in them by their UI Automation names, pressing them,
/// typing, and drawing the windows into PNGs. Every wait is bounded; a control that does not appear
/// is a <see cref="StepFailed"/> naming it.
/// </summary>
internal sealed class Driver(UIA3Automation automation, string outputDirectory) : IDisposable
{
    public static readonly TimeSpan Wait = TimeSpan.FromSeconds(15);

    private int _shot;

    public UIA3Automation Automation { get; } = automation;
    public string Output { get; } = outputDirectory;

    public static Process Lifeboat() =>
        Process.GetProcessesByName("Lifeboat").OrderBy(p => p.StartTime).FirstOrDefault()
        ?? throw new StepFailed("Lifeboat is not running.");

    /// <summary>Every top-level window of the running Lifeboat that UI Automation sees, popups included.</summary>
    public IReadOnlyList<AutomationElement> Windows()
    {
        var pid = Lifeboat().Id;
        return Automation.GetDesktop().FindAllChildren(cf => cf.ByProcessId(pid));
    }

    public Window? FindWindow(string title) =>
        Windows().FirstOrDefault(w => w.Name == title && !w.IsOffscreen)?.AsWindow();

    public Window WaitWindow(string title, TimeSpan? timeout = null) =>
        Until(() => FindWindow(title), timeout) ?? throw new StepFailed($"The window \"{title}\" did not appear. Open: {Describe(Windows())}.");

    public void WaitGone(string title, TimeSpan? timeout = null)
    {
        if (!Until(() => FindWindow(title) is null, timeout)) throw new StepFailed($"The window \"{title}\" is still open.");
    }

    public static string Describe(IEnumerable<AutomationElement> windows) =>
        string.Join(", ", windows.Select(w => $"\"{Safe(() => w.Name)}\" ({Safe(() => w.ControlType.ToString())})"));

    /// <summary>The first descendant with this name (and control type), waiting for it to appear.</summary>
    public AutomationElement Find(AutomationElement root, string name, ControlType? type = null, TimeSpan? timeout = null) =>
        TryFind(root, name, type, timeout) ?? throw new StepFailed($"\"{name}\"{(type is null ? "" : $" ({type})")} is not in \"{Safe(() => root.Name)}\". {Names(root)}");

    public AutomationElement? TryFind(AutomationElement root, string name, ControlType? type = null, TimeSpan? timeout = null) =>
        Until(() => root.FindFirstDescendant(cf => type is { } t ? cf.ByName(name).And(cf.ByControlType(t)) : cf.ByName(name)), timeout);

    /// <summary>The first descendant whose name passes the test.</summary>
    public AutomationElement Find(AutomationElement root, Func<string, bool> test, string what, ControlType? type = null, TimeSpan? timeout = null) =>
        Until(() => (type is { } t ? root.FindAllDescendants(cf => cf.ByControlType(t)) : root.FindAllDescendants())
                .FirstOrDefault(e => test(Safe(() => e.Name) ?? "")), timeout)
        ?? throw new StepFailed($"No {what} in \"{Safe(() => root.Name)}\". {Names(root)}");

    /// <summary>The names on screen in an element, to say what was there instead.</summary>
    public static string Names(AutomationElement root)
    {
        var names = Safe(() => root.FindAllDescendants().Select(e => Safe(() => e.Name)).Where(n => n.Length > 0).Distinct().Take(60).ToList()) ?? [];
        return "Seen: " + string.Join(" | ", names);
    }

    public static T? Until<T>(Func<T?> probe, TimeSpan? timeout = null) where T : class
    {
        var clock = Stopwatch.StartNew();
        while (true)
        {
            var found = Safe(probe);
            if (found is not null || clock.Elapsed > (timeout ?? Wait)) return found;
            Thread.Sleep(200);
        }
    }

    public static bool Until(Func<bool> probe, TimeSpan? timeout = null) =>
        Until(() => Safe(probe) ? "yes" : null, timeout) is not null;

    public static T Safe<T>(Func<T> read)
    {
        try
        {
            return read();
        }
        catch (Exception e) when (e is COMException or InvalidOperationException or FlaUI.Core.Exceptions.PropertyNotSupportedException
                                       or FlaUI.Core.Exceptions.ElementNotAvailableException or TimeoutException or UnauthorizedAccessException)
        {
            return default!;
        }
    }

    // ---- Pressing and typing ----

    /// <summary>
    /// Press a control with the mouse, as a person would, when it is on screen and its window can be
    /// brought to the front; otherwise through its UI Automation pattern (Invoke, Toggle, Select).
    /// Returns how it was pressed.
    /// </summary>
    public string Press(AutomationElement element)
    {
        if (!Safe(() => element.IsEnabled)) throw new StepFailed($"\"{Safe(() => element.Name)}\" is disabled.");
        if (TryBringToFront(element) && Safe(() => !element.IsOffscreen) && Safe(() => element.TryGetClickablePoint(out _)))
        {
            element.Click(moveMouse: true);
            Thread.Sleep(250);
            return "mouse";
        }
        if (element.Patterns.Invoke.IsSupported) { element.Patterns.Invoke.Pattern.Invoke(); return "invoke"; }
        if (element.Patterns.Toggle.IsSupported) { element.Patterns.Toggle.Pattern.Toggle(); return "toggle"; }
        if (element.Patterns.SelectionItem.IsSupported) { element.Patterns.SelectionItem.Pattern.Select(); return "select"; }
        throw new StepFailed($"\"{Safe(() => element.Name)}\" cannot be pressed: it is not on screen and has no Invoke, Toggle or Select.");
    }

    /// <summary>Through UI Automation only: for a control that is scrolled out of sight or must not depend on the mouse.</summary>
    public static void Invoke(AutomationElement element)
    {
        if (element.Patterns.Invoke.IsSupported) element.Patterns.Invoke.Pattern.Invoke();
        else if (element.Patterns.Toggle.IsSupported) element.Patterns.Toggle.Pattern.Toggle();
        else if (element.Patterns.SelectionItem.IsSupported) element.Patterns.SelectionItem.Pattern.Select();
        else throw new StepFailed($"\"{Safe(() => element.Name)}\" has no Invoke, Toggle or Select pattern.");
    }

    public static void ScrollIntoView(AutomationElement element)
    {
        if (element.Patterns.ScrollItem.IsSupported) Safe(() => { element.Patterns.ScrollItem.Pattern.ScrollIntoView(); return true; });
        Thread.Sleep(200);
    }

    public bool TryBringToFront(AutomationElement element)
    {
        var window = TopLevel(element);
        if (window is null) return false;
        var handle = Safe(() => window.Properties.NativeWindowHandle.ValueOrDefault);
        if (handle == 0) return false;
        // A popup (the Space drawer, a menu) is never activated by a person: it is clicked where it is.
        if (TitleOf(handle).Length == 0) return true;
        if (GetForegroundWindow() == handle) return true;
        Safe(() => { window.AsWindow().SetForeground(); return true; });
        Thread.Sleep(150);
        return GetForegroundWindow() == handle || IsTopmost(handle);
    }

    private AutomationElement? TopLevel(AutomationElement element)
    {
        var desktop = Automation.GetDesktop();
        var walker = Automation.TreeWalkerFactory.GetControlViewWalker();
        var at = element;
        for (var i = 0; i < 64 && at is not null; i++)
        {
            var parent = Safe(() => walker.GetParent(at));
            if (parent is null || parent.Equals(desktop)) return at;
            at = parent;
        }
        return null;
    }

    public static nint Foreground() => GetForegroundWindow();

    public static bool IsVisible(nint handle) => IsWindowVisible(handle);

    private static bool IsTopmost(nint handle) => (GetWindowLongPtr(handle, -20) & 0x8) != 0; // GWL_EXSTYLE, WS_EX_TOPMOST

    public static void Type(string text)
    {
        Keyboard.Type(text);
        Thread.Sleep(300);
    }

    public static void Keys(params VirtualKeyShort[] keys)
    {
        Keyboard.TypeSimultaneously(keys);
        Thread.Sleep(300);
    }

    // ---- What is on screen ----

    /// <summary>
    /// Draw every visible Lifeboat window into PNGs: each window by itself (PrintWindow, which also
    /// renders WPF), and the part of the screen they cover together, as a person sees it.
    /// </summary>
    public string Screenshot(string label, IEnumerable<nint>? extraWindows = null)
    {
        var index = ++_shot;
        var prefix = $"{index:00}-{label}";
        var handles = VisibleWindowsOf((uint)Lifeboat().Id).Concat(extraWindows ?? []).Distinct().ToList();
        var union = Rectangle.Empty;
        var part = 0;
        foreach (var handle in handles)
        {
            if (!GetWindowRect(handle, out var r)) continue;
            var rect = Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom);
            if (rect.Width <= 0 || rect.Height <= 0) continue;
            union = union.IsEmpty ? rect : Rectangle.Union(union, rect);
            using var bitmap = new Bitmap(rect.Width, rect.Height);
            using (var graphics = Graphics.FromImage(bitmap))
            {
                var hdc = graphics.GetHdc();
                PrintWindow(handle, hdc, 2); // PW_RENDERFULLCONTENT
                graphics.ReleaseHdc(hdc);
            }
            bitmap.Save(Path.Combine(Output, $"{prefix}-window{++part}-{Slug(TitleOf(handle))}.png"), ImageFormat.Png);
        }
        if (!union.IsEmpty)
        {
            var screen = System.Windows.Forms.SystemInformation.VirtualScreen;
            union.Intersect(screen);
            union.Inflate(8, 8);
            union.Intersect(screen);
            using var bitmap = new Bitmap(union.Width, union.Height);
            using (var graphics = Graphics.FromImage(bitmap)) graphics.CopyFromScreen(union.Location, Point.Empty, union.Size);
            bitmap.Save(Path.Combine(Output, $"{prefix}.png"), ImageFormat.Png);
        }
        Console.WriteLine($"    screenshot {prefix}: {handles.Count} window(s): {string.Join(", ", handles.Select(h => $"\"{TitleOf(h)}\""))}");
        return prefix;
    }

    /// <summary>The UI Automation tree of every Lifeboat window, written beside the screenshots.</summary>
    public void DumpTree(string label)
    {
        var text = new StringBuilder();
        foreach (var window in Windows())
        {
            Dump(window, 0, text);
            text.AppendLine();
        }
        File.WriteAllText(Path.Combine(Output, $"{_shot:00}-{label}-tree.txt"), text.ToString());
    }

    private static void Dump(AutomationElement element, int depth, StringBuilder text)
    {
        if (depth > 40) return;
        var rect = Safe(() => element.BoundingRectangle);
        text.Append(' ', depth * 2)
            .Append(Safe(() => element.ControlType.ToString())).Append(" \"").Append(Safe(() => element.Name)).Append('"')
            .Append(Safe(() => element.AutomationId) is { Length: > 0 } id ? $" id={id}" : "")
            .Append(Safe(() => element.IsOffscreen) ? " offscreen" : "")
            .Append(Safe(() => element.IsEnabled) ? "" : " disabled")
            .Append($" [{rect.X},{rect.Y} {rect.Width}x{rect.Height}]")
            .AppendLine();
        foreach (var child in Safe(() => element.FindAllChildren()) ?? []) Dump(child, depth + 1, text);
    }

    public static IEnumerable<nint> VisibleWindowsOf(uint pid)
    {
        var found = new List<nint>();
        EnumWindows((h, _) =>
        {
            GetWindowThreadProcessId(h, out var p);
            if (p == pid && IsWindowVisible(h)) found.Add(h);
            return true;
        }, 0);
        return found;
    }

    public static string TitleOf(nint handle)
    {
        var text = new StringBuilder(256);
        GetWindowText(handle, text, text.Capacity);
        return text.ToString();
    }

    public static Rectangle BoundsOf(nint handle) =>
        GetWindowRect(handle, out var r) ? Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom) : Rectangle.Empty;

    private static string Slug(string title)
    {
        var slug = new string(title.Select(c => char.IsLetterOrDigit(c) ? char.ToLowerInvariant(c) : '-').ToArray()).Trim('-');
        while (slug.Contains("--", StringComparison.Ordinal)) slug = slug.Replace("--", "-", StringComparison.Ordinal);
        return slug.Length == 0 ? "untitled" : slug[..Math.Min(slug.Length, 40)];
    }

    public void Dispose() => Automation.Dispose();

    // ---- Win32 ----

    private delegate bool EnumProc(nint handle, nint parameter);

    [StructLayout(LayoutKind.Sequential)]
    private struct Rect
    {
        public int Left, Top, Right, Bottom;
    }

    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumProc proc, nint parameter);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(nint handle, out uint pid);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(nint handle);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(nint handle, out Rect rect);
    [DllImport("user32.dll")] private static extern bool PrintWindow(nint handle, nint hdc, uint flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowText(nint handle, StringBuilder text, int max);
    [DllImport("user32.dll")] private static extern nint GetForegroundWindow();
    [DllImport("user32.dll")] private static extern nint GetWindowLongPtr(nint handle, int index);
}
