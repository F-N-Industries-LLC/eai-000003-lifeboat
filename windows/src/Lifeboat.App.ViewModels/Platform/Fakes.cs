using Lifeboat.Drivers;

namespace Lifeboat.App.Platform;

// In-memory stand-ins for everything in Interfaces.cs. They ship with the view models so that any
// test project can drive the whole app without Windows.

public sealed class FakeClipboard : IClipboard
{
    public string? Text { get; private set; }
    public void SetText(string text) => Text = text;
}

public sealed class FakeShellOpener : IShellOpener
{
    public List<string> Opened { get; } = [];
    public bool Succeeds { get; set; } = true;

    public bool Open(string target)
    {
        Opened.Add(target);
        return Succeeds;
    }
}

public sealed class FakeFileDialogs : IFileDialogs
{
    /// <summary>What the next "open" dialog answers. Null is Cancel.</summary>
    public string? OpenAnswer { get; set; }
    public string? SaveAnswer { get; set; }
    public List<string> Asked { get; } = [];

    public string? PickFileToOpen(string title, string filterName, string pattern)
    {
        Asked.Add("open:" + title);
        return OpenAnswer;
    }

    public string? PickFileToSave(string title, string suggestedName, string filterName, string pattern)
    {
        Asked.Add("save:" + suggestedName);
        return SaveAnswer;
    }
}

public sealed class FakeHotkeyRegistrar : IHotkeyRegistrar
{
    private readonly Dictionary<int, KeyChord> _registered = [];

    /// <summary>Combinations "another app" holds: registering one fails.</summary>
    public HashSet<KeyChord> Taken { get; } = [];
    public IReadOnlyDictionary<int, KeyChord> Registered => _registered;
    public int RegisterCalls { get; private set; }
    public int UnregisterCalls { get; private set; }

    public event Action<int>? Pressed;

    public bool Register(int id, KeyChord chord)
    {
        RegisterCalls++;
        if (Taken.Contains(chord) || _registered.ContainsValue(chord)) return false;
        _registered[id] = chord;
        return true;
    }

    public void Unregister(int id)
    {
        UnregisterCalls++;
        _registered.Remove(id);
    }

    /// <summary>Press a registered combination. False when nothing holds it.</summary>
    public bool Press(KeyChord chord)
    {
        foreach (var (id, registered) in _registered)
        {
            if (registered != chord) continue;
            Pressed?.Invoke(id);
            return true;
        }
        return false;
    }
}

public sealed class FakeKeyboardHook : IKeyboardHook
{
    private Func<KeyChord, bool>? _handler;
    public bool IsInstalled => _handler is not null;
    public int InstallCount { get; private set; }

    public void Install(Func<KeyChord, bool> onKeyDown)
    {
        _handler = onKeyDown;
        InstallCount++;
    }

    public void Uninstall() => _handler = null;

    /// <summary>What the user is holding down, as the test says.</summary>
    public HotkeyModifiers HeldModifiers { get; set; }

    /// <summary>A key press somewhere on the system. True when the hook swallowed it; false when it passed through or no hook is installed.</summary>
    public bool Press(KeyChord chord) => _handler?.Invoke(chord) ?? false;
}

public sealed class FakePointerProbe : IPointerProbe
{
    public (int X, int Y)? Position { get; set; }
}

public sealed class FakeNativeWindows : INativeWindows, IWindowEvents, IForegroundProbe
{
    private readonly List<NativeWindow> _windows = [];
    private nint _next = 0x1000;

    public WindowFrame WorkArea { get; set; } = new(0, 0, 1920, 1040);
    public double Scale { get; set; } = 1.0;
    public nint ForegroundWindow { get; private set; }
    /// <summary>Handles that refuse to close.</summary>
    public HashSet<nint> Stubborn { get; } = [];
    public List<(nint Handle, WindowFrame Frame)> FramesSet { get; } = [];
    public Dictionary<int, string> DisplayNames { get; } = [];

    public event Action<NativeWindowChange, nint>? Changed;

    public nint Add(string executablePath, string title, WindowFrame frame, string className = "Chrome_WidgetWin_1", int processId = 100, bool foreground = false)
    {
        var handle = _next++;
        _windows.Insert(0, new NativeWindow(handle, processId, executablePath, className, title, frame, true, false));
        Changed?.Invoke(NativeWindowChange.Shown, handle);
        if (foreground) SetForeground(handle);
        return handle;
    }

    public void SetForeground(nint handle)
    {
        ForegroundWindow = handle;
        var index = _windows.FindIndex(w => w.Handle == handle);
        if (index > 0)
        {
            var window = _windows[index];
            _windows.RemoveAt(index);
            _windows.Insert(0, window);
        }
        Changed?.Invoke(NativeWindowChange.Foreground, handle);
    }

    public void Move(nint handle, WindowFrame frame)
    {
        Replace(handle, w => w with { Frame = frame });
        Changed?.Invoke(NativeWindowChange.Moved, handle);
    }

    public void Minimize(nint handle, bool minimized = true)
    {
        Replace(handle, w => w with { IsMinimized = minimized });
        Changed?.Invoke(minimized ? NativeWindowChange.Minimized : NativeWindowChange.Restored, handle);
    }

    public void Remove(nint handle)
    {
        _windows.RemoveAll(w => w.Handle == handle);
        if (ForegroundWindow == handle) ForegroundWindow = 0;
        Changed?.Invoke(NativeWindowChange.Destroyed, handle);
    }

    private void Replace(nint handle, Func<NativeWindow, NativeWindow> change)
    {
        var index = _windows.FindIndex(w => w.Handle == handle);
        if (index >= 0) _windows[index] = change(_windows[index]);
    }

    public IReadOnlyList<NativeWindow> TopLevelWindows() => _windows.ToArray();
    public NativeWindow? Get(nint handle) => _windows.FirstOrDefault(w => w.Handle == handle);

    public bool SetFrame(nint handle, WindowFrame frame)
    {
        if (Get(handle) is null) return false;
        FramesSet.Add((handle, frame));
        Replace(handle, w => w with { Frame = frame });
        return true;
    }

    public bool Close(nint handle)
    {
        if (Get(handle) is null || Stubborn.Contains(handle)) return false;
        Remove(handle);
        return true;
    }

    public WindowFrame WorkAreaOf(WindowFrame near) => WorkArea;
    public WindowFrame WorkAreaAtPointer() => WorkArea;
    public double ScaleOf(WindowFrame near) => Scale;

    public ForegroundApp? Current() =>
        Get(ForegroundWindow) is { } window ? new ForegroundApp(window.ExecutablePath, DisplayNames.GetValueOrDefault(window.ProcessId), window.ProcessId) : null;
}

public sealed class FakeSystemAppearance : ISystemAppearance
{
    public bool IsDark { get; private set; }
    public bool IsHighContrast { get; private set; }
    public bool ReduceMotion { get; private set; }
    public event Action? Changed;

    public void Set(bool? dark = null, bool? highContrast = null, bool? reduceMotion = null)
    {
        IsDark = dark ?? IsDark;
        IsHighContrast = highContrast ?? IsHighContrast;
        ReduceMotion = reduceMotion ?? ReduceMotion;
        Changed?.Invoke();
    }
}

public sealed class FakeWindowManager : IWindowManager
{
    public List<ScreenViewModel> Open { get; } = [];
    public List<string> Log { get; } = [];

    public void Show(ScreenViewModel screen)
    {
        Log.Add("show:" + screen.GetType().Name);
        if (Open.Contains(screen)) return;
        Open.Add(screen);
        screen.CloseRequested += () => Close(screen);
    }

    public void Close(ScreenViewModel screen)
    {
        if (!Open.Remove(screen)) return;
        Log.Add("close:" + screen.GetType().Name);
        screen.NotifyClosed();
    }

    public T? Showing<T>() where T : ScreenViewModel => Open.OfType<T>().LastOrDefault();
}

public sealed class FakeInstanceLock(bool free = true) : IInstanceLock
{
    public bool Free { get; set; } = free;
    public bool Held { get; private set; }

    public bool TryAcquire()
    {
        if (Held) return true;
        if (!Free) return false;
        Held = true;
        return true;
    }

    public void Dispose() => Held = false;
}
