using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Shell;
using Lifeboat.App.Interop;
using Lifeboat.App.Platform;
using Lifeboat.App.Theming;
using Lifeboat.App.ViewModels;

namespace Lifeboat.App.Shell;

/// <summary>
/// The command bar (F7): a panel in the middle of the screen the pointer is on, above everything,
/// opened by its global shortcut. It is made once and shown and hidden, so that it opens at once.
/// </summary>
public partial class CommandBarWindow : Window
{
    private const int PageRows = 8;

    private readonly CommandBarViewModel _model;
    private readonly INativeWindows _nativeWindows;
    private readonly ISystemAppearance _appearance;
    private bool _dismissing;

    internal CommandBarWindow(CommandBarViewModel model, INativeWindows nativeWindows, ISystemAppearance appearance)
    {
        _model = model;
        _nativeWindows = nativeWindows;
        _appearance = appearance;
        InitializeComponent();
        DataContext = model;
        WindowChrome.SetWindowChrome(this, new WindowChrome
        {
            CaptionHeight = 0,
            CornerRadius = default,
            GlassFrameThickness = new Thickness(-1),
            ResizeBorderThickness = default,
            UseAeroCaptionButtons = false,
        });
        SourceInitialized += (_, _) =>
        {
            WindowInterop.SetToolWindow(this, true);
            WindowInterop.RemoveMaximizeAndMinimize(this);
            WindowInterop.SetRoundedCorners(this, true);
            ApplyLook();
        };
        ThemeResources.Changed += ApplyLook;
        Closed += (_, _) => ThemeResources.Changed -= ApplyLook;
    }

    /// <summary>Show the panel on the screen the pointer is on, with the keyboard in its search field.</summary>
    internal void Present()
    {
        _dismissing = false;
        var work = _nativeWindows.WorkAreaAtPointer();
        var scale = _nativeWindows.ScaleOf(work);
        var width = Width * scale;
        // A little above the middle, so that the list has room to grow downwards.
        WindowInterop.MoveTo(this, work.X + (work.Width - width) / 2, work.Y + work.Height * 0.2);

        // The content fades in over the panel's own background, unless Windows has animations switched off.
        Panel.BeginAnimation(OpacityProperty, null);
        if (!_appearance.ReduceMotion)
            Panel.BeginAnimation(OpacityProperty, new DoubleAnimation(0.35, 1, TimeSpan.FromMilliseconds(110)) { EasingFunction = new QuadraticEase() });
        if (!IsVisible) Show();
        Activate();
        WindowInterop.BringToFront(this);
        QueryBox.Focus();
        Keyboard.Focus(QueryBox);
        QueryBox.SelectAll();
        UpdatePlaceholder();
    }

    /// <summary>Hide the panel. The window underneath gets the keyboard back.</summary>
    internal void Dismiss()
    {
        if (!IsVisible || _dismissing) return;
        _dismissing = true;
        Panel.BeginAnimation(OpacityProperty, null);
        Hide();
    }

    private void ApplyLook()
    {
        var palette = ThemeResources.Current;
        var material = WindowInterop.ApplyBackdrop(this, palette.UseSystemColors ? Backdrop.None : Backdrop.Acrylic, palette.IsDark);
        Background = ThemeResources.WindowFill(material);
        // Where Windows rounds the window itself, the panel's own outline would double it.
        Panel.BorderThickness = WindowInterop.SupportsCornerPreference && !palette.UseSystemColors ? new Thickness(0) : new Thickness(1);
        Panel.CornerRadius = WindowInterop.SupportsCornerPreference ? new CornerRadius(8) : new CornerRadius(0);
    }

    private void OnDeactivated(object? sender, EventArgs e)
    {
        // Clicking anywhere else closes the panel having done nothing (F7 requirement 6).
        if (!IsVisible || _dismissing) return;
        Dispatcher.BeginInvoke(() =>
        {
            if (IsVisible && !IsActive && !_dismissing) _model.CloseCommand.Execute(null);
        });
    }

    private void OnPreviewKeyDown(object sender, KeyEventArgs e)
    {
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        var modifiers = Keyboard.Modifiers;
        switch (key)
        {
            case Key.Down:
                _model.SelectNextCommand.Execute(null);
                break;
            case Key.Up:
                _model.SelectPreviousCommand.Execute(null);
                break;
            case Key.Tab:
                // Tab has nowhere else to go in this panel: it walks the results, as Down and Up do.
                _model.MoveSelection(modifiers.HasFlag(ModifierKeys.Shift) ? -1 : +1);
                break;
            case Key.PageDown:
                MoveToRow(Math.Min(_model.Results.Count - 1, SelectedIndex + PageRows));
                break;
            case Key.PageUp:
                MoveToRow(Math.Max(0, SelectedIndex - PageRows));
                break;
            case Key.Enter:
                (modifiers.HasFlag(ModifierKeys.Alt) ? _model.ExecuteAlternateCommand : _model.ExecuteCommand).Execute(null);
                break;
            case Key.Escape:
                _model.CloseCommand.Execute(null);
                break;
            default:
                return;
        }
        e.Handled = true;
    }

    private int SelectedIndex => _model.Selected is { } selected ? _model.Results.IndexOf(selected) : -1;

    private void MoveToRow(int index)
    {
        if (index >= 0 && index < _model.Results.Count) _model.Selected = _model.Results[index];
    }

    private void QueryBox_TextChanged(object sender, TextChangedEventArgs e) => UpdatePlaceholder();

    private void UpdatePlaceholder() => PlaceholderText.Visibility = QueryBox.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;

    private void ResultList_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (ResultList.SelectedItem is { } selected) ResultList.ScrollIntoView(selected);
    }

    private void ResultList_PreviewMouseLeftButtonUp(object sender, MouseButtonEventArgs e)
    {
        for (var at = e.OriginalSource as DependencyObject; at is not null; at = at is Visual ? VisualTreeHelper.GetParent(at) : LogicalTreeHelper.GetParent(at))
        {
            if (at is not ListBoxItem { DataContext: CommandBarRowViewModel row }) continue;
            _model.ExecuteCommand.Execute(row);
            e.Handled = true;
            return;
        }
    }
}
