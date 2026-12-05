using System.ComponentModel;
using System.Windows;
using System.Windows.Threading;
using Lifeboat.App.Interop;
using Lifeboat.App.Platform;
using Lifeboat.App.Shell;
using Lifeboat.App.Theming;
using Lifeboat.App.ViewModels;
using Lifeboat.Core.Routing;
using Lifeboat.Core.Store;
using Lifeboat.Launch;

namespace Lifeboat.App;

/// <summary>
/// The running app: it fills <see cref="AppPlatform"/> with Win32, lets <see cref="AppController"/>
/// do everything that is logic, and owns what only a Windows process can: the windows, the tray
/// icon, the theme, and the pipe a second launch hands its links over on.
/// </summary>
public partial class LifeboatApplication : Application
{
    private readonly LaunchRequest _request;
    private readonly SourceApp? _source;
    private readonly string _executablePath;
    private readonly List<DateTime> _recentFailures = [];
    private Win32Appearance? _appearance;
    private Win32HotkeyRegistrar? _hotkeys;
    private Win32KeyboardHook? _keyboardHook;
    private Win32WindowEvents? _windowEvents;
    private WindowManager? _windows;
    private AppController? _controller;
    private SidebarWindow? _sidebar;
    private TrayIcon? _tray;
    private HandoffServer? _handoff;
    private bool _quitting;

    public LifeboatApplication(LaunchRequest request, SourceApp? source, string executablePath)
    {
        _request = request;
        _source = source;
        _executablePath = executablePath;
        InitializeComponent();
        // The Fluent look of Windows 11, following light and dark. Settings may fix it to one of the two.
        ThemeMode = ThemeMode.System;
        DispatcherUnhandledException += OnUnhandledException;
        // A failure off the UI thread ends the process; it is written down first, so that it can be found.
        AppDomain.CurrentDomain.UnhandledException += (_, e) => { if (e.ExceptionObject is Exception failure) WriteFailure(failure); };
    }

    protected override async void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        try
        {
            await StartAsync();
        }
        catch (StoreFromNewerVersionException newer)
        {
            // The data file is left exactly as it is (F9 requirement 5).
            MessageBox.Show(newer.Message, "Lifeboat", MessageBoxButton.OK, MessageBoxImage.Information);
            Shutdown(2);
        }
        catch (Exception failure) when (failure is IOException or UnauthorizedAccessException)
        {
            MessageBox.Show($"Lifeboat could not open its data folder. {failure.Message}", "Lifeboat", MessageBoxButton.OK, MessageBoxImage.Warning);
            Shutdown(1);
        }
    }

    private async Task StartAsync()
    {
        var paths = new ProcessPaths();
        _appearance = new Win32Appearance(Dispatcher);
        _hotkeys = new Win32HotkeyRegistrar();
        _keyboardHook = new Win32KeyboardHook();
        _windowEvents = new Win32WindowEvents();
        var nativeWindows = new Win32NativeWindows(paths);
        _windows = new WindowManager(nativeWindows, _appearance);

        var platform = new AppPlatform
        {
            Ui = new WpfDispatcher(Dispatcher),
            Clipboard = new Win32Clipboard(),
            Opener = new Win32ShellOpener(),
            Dialogs = new Win32FileDialogs(),
            Windows = _windows,
            Appearance = _appearance,
            Hotkeys = _hotkeys,
            KeyboardHook = _keyboardHook,
            NativeWindows = nativeWindows,
            Pointer = nativeWindows,
            WindowEvents = _windowEvents,
            Foreground = new Win32ForegroundProbe(paths),
            Registry = new WindowsRegistry(),
            Files = new SystemFileSystem(),
            ExecutablePath = _executablePath,
        };
        var parts = AppComposition.Create(platform, new SystemEnvironment(), new SystemProcessRunner());
        _controller = new AppController(platform, parts);
        _windows.Attach(_controller.Preferences);
        _controller.IsOwnWindow = _windows.Owns;
        _controller.QuitRequested += () => Dispatcher.BeginInvoke(() => _ = QuitAsync());

        // Appearance: light or dark from settings, the colours from the active Space.
        ApplyAppearance();
        _controller.Session.Changed += () => Dispatcher.BeginInvoke(ApplyAppearance);
        ThemeResources.Apply(_controller.Sidebar.Theme);
        _controller.Sidebar.PropertyChanged += OnSidebarChanged;

        _sidebar = new SidebarWindow(_controller, nativeWindows, _windowEvents, _windows);
        _tray = new TrayIcon(_controller, () => _sidebar.IsVisible);

        // A second launch (a clicked link, the Start menu) reaches this one here.
        _handoff = new HandoffServer();
        _handoff.Received += _controller.Receive;
        _handoff.Start();

        SessionEnding += (_, _) => _controller.Session.Flush();
        await _controller.StartAsync(_request, _source);
        _sidebar.Sync();
    }

    private void OnSidebarChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(SidebarViewModel.Theme) or "" or null && _controller is { } controller) ThemeResources.Apply(controller.Sidebar.Theme);
    }

    private void ApplyAppearance()
    {
        if (_controller is null || _appearance is null || _quitting) return;
        var preference = _controller.Session.Document.Settings.Appearance;
        if (_appearance.Preference != preference) _appearance.Preference = preference;
        var mode = preference switch { "light" => ThemeMode.Light, "dark" => ThemeMode.Dark, _ => ThemeMode.System };
        if (ThemeMode != mode) ThemeMode = mode;
    }

    /// <summary>Stop: write what is unsaved, take the tray icon away, and leave every browser exactly as it is.</summary>
    private async Task QuitAsync()
    {
        if (_quitting) return;
        _quitting = true;
        _tray?.Dispose();
        if (_handoff is not null) await _handoff.DisposeAsync();
        _sidebar?.Shutdown();
        _windows?.CloseAll();
        if (_controller is not null)
        {
            _controller.Sidebar.PropertyChanged -= OnSidebarChanged;
            await _controller.DisposeAsync();
        }
        _keyboardHook?.Dispose();
        _hotkeys?.Dispose();
        _windowEvents?.Dispose();
        _appearance?.Dispose();
        Shutdown(0);
    }

    /// <summary>
    /// Something went wrong in a view. Storage is the source of truth and every edit is already on
    /// disk, so Lifeboat says what happened, writes it to a file in its own data folder (nothing is
    /// sent anywhere) and carries on. A burst of failures means something is truly broken: then it stops.
    /// </summary>
    private void OnUnhandledException(object sender, DispatcherUnhandledExceptionEventArgs e)
    {
        var now = DateTime.UtcNow;
        _recentFailures.RemoveAll(t => now - t > TimeSpan.FromSeconds(10));
        _recentFailures.Add(now);
        WriteFailure(e.Exception);
        if (_recentFailures.Count > 5 || _controller is null) return; // Not handled: Windows closes the app.
        e.Handled = true;
        _controller.Notify($"Something went wrong and was stopped: {e.Exception.Message} Your data is saved.");
    }

    private void WriteFailure(Exception failure)
    {
        try
        {
            var folder = _controller?.Session.Store.Directory ??
                         Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Lifeboat");
            Directory.CreateDirectory(folder);
            var file = Path.Combine(folder, "errors.log");
            // Kept small: the last failures are the ones that matter.
            if (File.Exists(file) && new FileInfo(file).Length > 512 * 1024) File.Delete(file);
            File.AppendAllText(file, $"{DateTime.UtcNow:O} {failure}{Environment.NewLine}{Environment.NewLine}");
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // The log is a convenience. Failing to write it must not make matters worse.
        }
    }
}
