using System.Windows;
using Lifeboat.App.Interop;
using Lifeboat.App.Platform;
using Lifeboat.App.ViewModels;

namespace Lifeboat.App.Shell;

/// <summary>How a screen's window is sized and behaves.</summary>
/// <param name="Height">Null lets the window take the height of its content.</param>
/// <param name="IsDialog">A small question that stays above other windows until it is answered.</param>
internal sealed record ScreenLayout(double Width, double? Height, double MinWidth, double MinHeight, bool CanResize, bool IsDialog)
{
    public static ScreenLayout For(ScreenViewModel screen) => screen switch
    {
        SetupViewModel => new(660, 640, 520, 480, true, false),
        SpaceEditorViewModel => new(500, 680, 440, 520, true, false),
        ArchiveViewModel => new(780, 620, 520, 400, true, false),
        SettingsViewModel => new(940, 700, 720, 500, true, false),
        ArcImportViewModel => new(660, 660, 520, 480, true, false),
        BackupViewModel => new(620, 640, 500, 460, true, false),
        FileImportViewModel => new(660, 660, 520, 480, true, false),
        SpacePickerViewModel or TabPickerViewModel or ChoicePickerViewModel => new(440, null, 440, 160, false, true),
        // Above everything, also a browser in full screen (X9 item 10): a dialog's window stays on top.
        RecentTabsViewModel => new(520, null, 520, 160, false, true),
        _ => new(440, null, 440, 120, false, true),
    };
}

/// <summary>
/// Shows each screen in a window of its own and closes it when the screen asks. One window per
/// screen: showing a screen that is already open brings its window forward.
/// </summary>
internal sealed class WindowManager(INativeWindows nativeWindows, ISystemAppearance appearance) : IWindowManager
{
    private readonly Dictionary<ScreenViewModel, Window> _open = [];
    private readonly HashSet<nint> _handles = [];
    private ShellPreferences? _preferences;
    private CommandBarWindow? _commandBar;

    public void Attach(ShellPreferences preferences)
    {
        _preferences = preferences;
        preferences.Changed += () => Application.Current?.Dispatcher.BeginInvoke(ApplyTaskbarPresence);
    }

    /// <summary>True for a window that is Lifeboat's own. The docked sidebar never attaches to one of these.</summary>
    public bool Owns(nint handle) => _handles.Contains(handle);

    /// <summary>Lets a window that is not a screen (the sidebar) count as Lifeboat's own.</summary>
    public void Adopt(nint handle)
    {
        if (handle != 0) _handles.Add(handle);
    }

    public void Show(ScreenViewModel screen)
    {
        if (screen is CommandBarViewModel commandBar)
        {
            ShowCommandBar(commandBar);
            return;
        }
        if (_open.TryGetValue(screen, out var existing))
        {
            Present(existing);
            return;
        }

        var window = new ScreenWindow(screen, ScreenLayout.For(screen), _preferences?.ShowInTaskbar ?? true);
        _open[screen] = window;
        void OnCloseRequested() => Close(screen);
        screen.CloseRequested += OnCloseRequested;
        nint handle = 0;
        window.SourceInitialized += (_, _) =>
        {
            handle = WindowInterop.HandleOf(window);
            _handles.Add(handle);
        };
        window.Closed += (_, _) =>
        {
            screen.CloseRequested -= OnCloseRequested;
            _open.Remove(screen);
            _handles.Remove(handle);
            screen.NotifyClosed();
        };
        window.Show();
        Present(window);
    }

    public void Close(ScreenViewModel screen)
    {
        if (screen is CommandBarViewModel)
        {
            if (_commandBar is { IsVisible: true } bar)
            {
                bar.Dismiss();
                screen.NotifyClosed();
            }
            return;
        }
        if (_open.TryGetValue(screen, out var window)) window.Close();
    }

    /// <summary>The command bar is opened many times a day: its window is made once and shown and hidden.</summary>
    private void ShowCommandBar(CommandBarViewModel screen)
    {
        if (_commandBar is null)
        {
            _commandBar = new CommandBarWindow(screen, nativeWindows, appearance);
            screen.CloseRequested += () => Close(screen);
            _handles.Add(WindowInterop.EnsureHandle(_commandBar));
        }
        _commandBar.Present();
    }

    private static void Present(Window window)
    {
        if (window.WindowState == WindowState.Minimized) window.WindowState = WindowState.Normal;
        window.Activate();
        WindowInterop.BringToFront(window);
    }

    private void ApplyTaskbarPresence()
    {
        var show = _preferences?.ShowInTaskbar ?? true;
        foreach (var window in _open.Values)
            if (window is ScreenWindow { IsDialog: false } && window.ShowInTaskbar != show) window.ShowInTaskbar = show;
    }

    public void CloseAll()
    {
        foreach (var window in _open.Values.ToList()) window.Close();
        _commandBar?.Close();
        _commandBar = null;
    }
}
