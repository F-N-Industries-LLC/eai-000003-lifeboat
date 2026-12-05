using System.ComponentModel;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Shell;
using Lifeboat.App.Interop;
using Lifeboat.App.Platform;
using Lifeboat.App.Theming;
using Lifeboat.App.ViewModels;
using Lifeboat.App.Views;
using Lifeboat.Core.Session;
using Lifeboat.Drivers;

namespace Lifeboat.App.Shell;

/// <summary>
/// The sidebar's window: a frameless tool window that either floats where the user left it, or sits
/// against the left or right edge of the browser window and follows it (F4 requirement 8). Where a
/// docked sidebar belongs is worked out by <see cref="DockFollower"/>; this window only goes there.
/// </summary>
internal sealed class SidebarWindow : Window
{
    private readonly AppController _controller;
    private readonly INativeWindows _nativeWindows;
    private readonly IWindowEvents _windowEvents;
    private readonly SidebarViewModel _model;
    private readonly SidebarView _view = new();
    private readonly SwipeAccumulator _swipe = new();
    private readonly WindowChrome _chrome;
    private bool _wasDocked;
    private bool _placedFloating;
    private bool _closing;
    private bool _syncQueued;

    public SidebarWindow(AppController controller, INativeWindows nativeWindows, IWindowEvents windowEvents, WindowManager windows)
    {
        _controller = controller;
        _nativeWindows = nativeWindows;
        _windowEvents = windowEvents;
        _model = controller.Sidebar;

        Title = "Lifeboat sidebar";
        AutomationProperties.SetName(this, "Lifeboat sidebar");
        DataContext = _model;
        Content = _view;
        ShowInTaskbar = false;
        ShowActivated = false;
        WindowStartupLocation = WindowStartupLocation.Manual;
        ResizeMode = ResizeMode.CanResize;
        MinWidth = ShellPreferences.MinSidebarWidth;
        MaxWidth = ShellPreferences.MaxSidebarWidth;
        MinHeight = 160;
        Width = controller.Preferences.SidebarWidth;
        Height = 720;
        UseLayoutRounding = true;
        TextOptions.SetTextFormattingMode(this, TextFormattingMode.Display);
        // The frame is removed and the client area covers the whole window; the material behind it is Windows' own.
        _chrome = new WindowChrome
        {
            CaptionHeight = 0,
            CornerRadius = default,
            GlassFrameThickness = new Thickness(-1),
            ResizeBorderThickness = new Thickness(6),
            UseAeroCaptionButtons = false,
        };
        WindowChrome.SetWindowChrome(this, _chrome);

        var handle = WindowInterop.EnsureHandle(this);
        windows.Adopt(handle);
        WindowInterop.SetToolWindow(this, true);
        WindowInterop.RemoveMaximizeAndMinimize(this);
        HwndSource.FromHwnd(handle)?.AddHook(OnMessage);
        ApplyLook();

        _view.DragHandle.MouseLeftButtonDown += OnHeaderPressed;
        _model.PropertyChanged += OnModelChanged;
        controller.Dock.FrameChanged += OnDockFrameChanged;
        controller.ShellPreferencesChanged += QueueSync;
        controller.Session.Changed += QueueSync;
        windowEvents.Changed += OnWindowEvent;
        ThemeResources.Changed += ApplyLook;
    }

    // ---- Where and whether ----

    private void QueueSync()
    {
        // Several changes arrive together (a Space switch changes the theme, the rows and the dock target); place the window once.
        if (_syncQueued || _closing) return;
        _syncQueued = true;
        Dispatcher.BeginInvoke(() =>
        {
            _syncQueued = false;
            Sync();
        });
    }

    private void OnDockFrameChanged(WindowFrame? frame) => QueueSync();

    private void OnModelChanged(object? sender, PropertyChangedEventArgs e)
    {
        switch (e.PropertyName)
        {
            case nameof(SidebarViewModel.IsVisible):
                Sync();
                // Shown because the user asked for it: the keyboard goes there, so that it can be worked without a mouse.
                if (IsVisible && _model.IsVisible) TakeKeyboard();
                break;
            case nameof(SidebarViewModel.Mode) or nameof(SidebarViewModel.IsDocked) or nameof(SidebarViewModel.IsModuleOn) or null or "":
                QueueSync();
                break;
            case nameof(SidebarViewModel.IsCompact):
                ApplyCompact();
                break;
        }
    }

    /// <summary>Icons only (X5 item 1): a narrow window of a fixed width. The width chosen for the full sidebar is kept for when it comes back.</summary>
    private void ApplyCompact()
    {
        var compact = _model.IsCompact;
        if (compact == _wasCompact) return;
        _wasCompact = compact;
        MinWidth = compact ? SidebarViewModel.CompactWidth : ShellPreferences.MinSidebarWidth;
        MaxWidth = compact ? SidebarViewModel.CompactWidth : ShellPreferences.MaxSidebarWidth;
        Width = _controller.SidebarWidth;
        ResizeMode = compact ? ResizeMode.NoResize : ResizeMode.CanResize;
        _controller.Dock.Recompute();
        QueueSync();
    }

    private bool _wasCompact;

    private void OnWindowEvent(NativeWindowChange change, nint handle)
    {
        // The docked sidebar is covered and uncovered together with its browser window.
        if (change == NativeWindowChange.Foreground && IsVisible && _controller.Dock.Side is not null) ApplyLayer();
    }

    /// <summary>Show, hide and place the window to match the view model, the settings and the browser window.</summary>
    public void Sync()
    {
        if (_closing) return;
        var wanted = _model.IsVisible && _controller.Session.IsSetupCompleted;
        var docked = _controller.Dock.Side is not null;
        if (docked != _wasDocked)
        {
            _wasDocked = docked;
            _placedFloating = false;
            ApplyLook();
        }
        if (!wanted || (docked && _controller.Dock.Frame is null))
        {
            // Docked with no browser window to sit against: out of the way until there is one.
            if (IsVisible) Hide();
            return;
        }

        if (docked)
        {
            WindowInterop.SetBounds(this, _controller.Dock.Frame!.Value);
            if (!IsVisible) Show();
            ApplyLayer();
            return;
        }

        if (!_placedFloating)
        {
            WindowInterop.SetBounds(this, FloatingFrame());
            _placedFloating = true;
        }
        if (!IsVisible) Show();
        WindowInterop.SetTopmost(this, _controller.Preferences.FloatingSidebarOnTop);
    }

    private void ApplyLayer() =>
        WindowInterop.SetLayer(this, DockZOrder.Decide(_nativeWindows.ForegroundWindow, _controller.Dock.Target, handle => _controller.IsOwnWindow?.Invoke(handle) == true),
            _controller.Dock.Target);

    /// <summary>Where the floating sidebar goes: where it was left if that is still on a screen, else the right edge of the screen the pointer is on.</summary>
    private WindowFrame FloatingFrame()
    {
        if (_controller.Preferences.FloatingFrame is { } saved)
        {
            var area = _nativeWindows.WorkAreaOf(saved);
            var visibleWidth = Math.Min(saved.X + saved.Width, area.X + area.Width) - Math.Max(saved.X, area.X);
            var visibleHeight = Math.Min(saved.Y + saved.Height, area.Y + area.Height) - Math.Max(saved.Y, area.Y);
            if (visibleWidth >= 80 && visibleHeight >= 80) return saved;
        }
        var work = _nativeWindows.WorkAreaAtPointer();
        var scale = _nativeWindows.ScaleOf(work);
        var margin = Math.Round(16 * scale);
        var width = Math.Round(_controller.SidebarWidth * scale);
        var height = Math.Min(work.Height - 2 * margin, Math.Round(860 * scale));
        return new WindowFrame(work.X + work.Width - width - margin, work.Y + margin, width, Math.Max(height, Math.Round(MinHeight * scale)));
    }

    private void TakeKeyboard()
    {
        Activate();
        WindowInterop.BringToFront(this);
        _view.FocusFirstRow();
    }

    // ---- How it looks ----

    private void ApplyLook()
    {
        if (_closing) return;
        var palette = ThemeResources.Current;
        var docked = _controller.Dock.Side is not null;
        var material = WindowInterop.ApplyBackdrop(this, palette.UseSystemColors ? Backdrop.None : Backdrop.Acrylic, palette.IsDark);
        Background = ThemeResources.WindowFill(material);
        // Floating, it is a small window of its own with round corners; docked, it meets the browser's edge squarely.
        WindowInterop.SetRoundedCorners(this, !docked);
        // Docked, only the width can be changed, and only from the edge away from the browser.
        _chrome.ResizeBorderThickness = _controller.Dock.Side switch
        {
            DockSide.Left => new Thickness(6, 0, 0, 0),
            DockSide.Right => new Thickness(0, 0, 6, 0),
            _ => new Thickness(6),
        };
    }

    // ---- Moving, sizing, swiping ----

    private void OnHeaderPressed(object sender, MouseButtonEventArgs e)
    {
        if (_controller.Dock.Side is not null || e.ButtonState != MouseButtonState.Pressed) return;
        for (var at = e.OriginalSource as DependencyObject; at is not null && !ReferenceEquals(at, _view.DragHandle);
             at = at is Visual ? VisualTreeHelper.GetParent(at) : LogicalTreeHelper.GetParent(at))
        {
            if (at is ButtonBase) return;
        }
        DragMove();
    }

    private nint OnMessage(nint hwnd, int message, nint wParam, nint lParam, ref bool handled)
    {
        switch (message)
        {
            case NativeMethods.WM_EXITSIZEMOVE:
                RememberFrame();
                break;
            case NativeMethods.WM_MOUSEHWHEEL:
                // A two-finger sideways swipe switches Space (F3 requirement 5).
                var direction = _swipe.Add(WindowInterop.HorizontalWheelDelta(wParam));
                if (direction > 0) _model.NextSpaceCommand.Execute(null);
                else if (direction < 0) _model.PreviousSpaceCommand.Execute(null);
                handled = true;
                break;
        }
        return 0;
    }

    /// <summary>The user has finished moving or sizing the window: keep the width, and the place when it floats.</summary>
    private void RememberFrame()
    {
        if (WindowInterop.BoundsOf(this) is not { } bounds) return;
        var scale = _nativeWindows.ScaleOf(bounds);
        var preferences = _controller.Preferences;
        if (_model.IsCompact)
        {
            // The compact width is fixed: only the place is remembered.
            if (_controller.Dock.Side is null) preferences.FloatingFrame = bounds;
            return;
        }
        var width = Math.Clamp(Math.Round(bounds.Width / scale), ShellPreferences.MinSidebarWidth, ShellPreferences.MaxSidebarWidth);
        if (_controller.Dock.Side is null)
        {
            preferences.FloatingFrame = bounds;
            if (Math.Abs(preferences.SidebarWidth - width) >= 1) preferences.SidebarWidth = width;
            return;
        }
        if (Math.Abs(preferences.SidebarWidth - width) >= 1) preferences.SidebarWidth = width;
        _controller.Dock.Recompute();
        // Whatever the drag did to the height or the position, a docked sidebar belongs against the browser.
        if (_controller.Dock.Frame is { } frame) WindowInterop.SetBounds(this, frame);
    }

    protected override void OnClosing(CancelEventArgs e)
    {
        // Alt+F4 on the sidebar hides it; Lifeboat keeps running in the notification area.
        if (!_closing)
        {
            e.Cancel = true;
            _model.IsVisible = false;
        }
        base.OnClosing(e);
    }

    /// <summary>Close for good, when Lifeboat quits.</summary>
    public void Shutdown()
    {
        _closing = true;
        _view.DragHandle.MouseLeftButtonDown -= OnHeaderPressed;
        _model.PropertyChanged -= OnModelChanged;
        _controller.Dock.FrameChanged -= OnDockFrameChanged;
        _controller.ShellPreferencesChanged -= QueueSync;
        _controller.Session.Changed -= QueueSync;
        _windowEvents.Changed -= OnWindowEvent;
        ThemeResources.Changed -= ApplyLook;
        Close();
    }
}
