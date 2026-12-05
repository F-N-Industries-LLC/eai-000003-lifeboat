using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using Lifeboat.App.Interop;
using Lifeboat.App.Platform;
using Lifeboat.App.ViewModels;

namespace Lifeboat.App.Views;

// The code behind each screen's view. A view binds to its view model for everything it shows and
// does; what is here is only what WPF needs code for: where the keyboard starts, a double click,
// and reading a key press as a shortcut.

public partial class SetupView : UserControl
{
    public SetupView() => InitializeComponent();
}

public partial class SpaceEditorView : UserControl
{
    public SpaceEditorView() => InitializeComponent();
}

public partial class ArcImportView : UserControl
{
    public ArcImportView() => InitializeComponent();
}

public partial class BackupView : UserControl
{
    public BackupView() => InitializeComponent();
}

public partial class ConfirmView : UserControl
{
    public ConfirmView() => InitializeComponent();
}

public partial class PairingConfirmationView : UserControl
{
    public PairingConfirmationView() => InitializeComponent();
}

public partial class TextPromptView : UserControl
{
    public TextPromptView() => InitializeComponent();

    private void AnswerBox_Loaded(object sender, RoutedEventArgs e)
    {
        AnswerBox.Focus();
        AnswerBox.SelectAll();
    }
}

public partial class SpacePickerView : UserControl
{
    public SpacePickerView() => InitializeComponent();

    private void Choices_Loaded(object sender, RoutedEventArgs e) => ListFocus.OnSelected(Choices);

    private void Row_MouseDoubleClick(object sender, MouseButtonEventArgs e)
    {
        if (DataContext is SpacePickerViewModel model && sender is ListBoxItem { DataContext: SpaceChoice choice }) model.PickCommand.Execute(choice);
    }
}

public partial class TabPickerView : UserControl
{
    public TabPickerView() => InitializeComponent();

    private void Choices_Loaded(object sender, RoutedEventArgs e) => ListFocus.OnSelected(Choices);

    private void Row_MouseDoubleClick(object sender, MouseButtonEventArgs e)
    {
        if (DataContext is TabPickerViewModel model && sender is ListBoxItem { DataContext: TabChoice choice }) model.PickCommand.Execute(choice);
    }
}

public partial class ChoicePickerView : UserControl
{
    public ChoicePickerView() => InitializeComponent();

    private void Choices_Loaded(object sender, RoutedEventArgs e) => ListFocus.OnSelected(Choices);

    private void Row_MouseDoubleClick(object sender, MouseButtonEventArgs e)
    {
        if (DataContext is ChoicePickerViewModel model && sender is ListBoxItem { DataContext: Choice choice }) model.PickCommand.Execute(choice);
    }
}

public partial class RecentTabsView : UserControl
{
    public RecentTabsView() => InitializeComponent();

    private void Choices_Loaded(object sender, RoutedEventArgs e) => ListFocus.OnSelected(Choices);

    /// <summary>One click switches: the picker is a list to choose from, not one to select in.</summary>
    private void Row_Click(object sender, MouseButtonEventArgs e)
    {
        if (DataContext is RecentTabsViewModel model && sender is ListBoxItem { DataContext: TabChoice choice }) model.PickCommand.Execute(choice);
    }
}

public partial class FileImportView : UserControl
{
    public FileImportView() => InitializeComponent();
}

public partial class ArchiveView : UserControl
{
    public ArchiveView() => InitializeComponent();

    private void Row_MouseDoubleClick(object sender, MouseButtonEventArgs e)
    {
        if (DataContext is ArchiveViewModel model && sender is ListBoxItem { DataContext: ArchiveRowViewModel row }) model.RestoreCommand.Execute(row);
    }

    private void EntryList_KeyDown(object sender, KeyEventArgs e)
    {
        if (DataContext is not ArchiveViewModel model || Keyboard.FocusedElement is not ListBoxItem { DataContext: ArchiveRowViewModel row }) return;
        if (e.Key == Key.Enter && Keyboard.Modifiers == ModifierKeys.None) model.RestoreCommand.Execute(row);
        // Alt+Enter arrives as a system key: the choices of where else to open the page (X3).
        else if (e.Key == Key.System && e.SystemKey == Key.Enter && Keyboard.Modifiers == ModifierKeys.Alt) model.OpenWithCommand.Execute(row);
        else if (e.Key == Key.C && Keyboard.Modifiers == ModifierKeys.Control) model.CopyAddressCommand.Execute(row);
        else return;
        e.Handled = true;
    }
}

public partial class SettingsView : UserControl
{
    public SettingsView() => InitializeComponent();

    /// <summary>While a shortcut row is recording, the next key press is the new shortcut and nothing else.</summary>
    private void OnPreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (DataContext is not SettingsViewModel { IsRecordingShortcut: true } model) return;
        e.Handled = true;
        var key = e.Key switch { Key.System => e.SystemKey, Key.ImeProcessed => e.ImeProcessedKey, Key.DeadCharProcessed => e.DeadCharProcessedKey, _ => e.Key };
        if (key == Key.Escape && Keyboard.Modifiers == ModifierKeys.None)
        {
            model.CancelRecording();
            return;
        }
        var chord = new KeyChord(WindowInterop.HeldModifiers(), KeyInterop.VirtualKeyFromKey(key));
        model.OfferKey(chord);
    }

    // ---- Routing rules: drag one onto another to give it that place (F6 requirement 4). The arrows on each rule do the same from the keyboard. ----

    private Point? _rulePress;

    private void RuleCard_PreviewMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        // A press on the rule's own controls (its switch, its buttons) is for them and never starts a drag.
        _rulePress = IsOnControl(e.OriginalSource as DependencyObject, (DependencyObject)sender) ? null : e.GetPosition(this);
    }

    private void RuleCard_PreviewMouseMove(object sender, MouseEventArgs e)
    {
        if (_rulePress is not { } press || sender is not FrameworkElement { DataContext: RuleRowViewModel row } card) return;
        if (e.LeftButton != MouseButtonState.Pressed)
        {
            _rulePress = null;
            return;
        }
        var at = e.GetPosition(this);
        if (Math.Abs(at.X - press.X) < SystemParameters.MinimumHorizontalDragDistance &&
            Math.Abs(at.Y - press.Y) < SystemParameters.MinimumVerticalDragDistance) return;
        _rulePress = null;
        DragDrop.DoDragDrop(card, new DataObject(typeof(RuleRowViewModel), row), DragDropEffects.Move);
    }

    private void RuleCard_DragOver(object sender, DragEventArgs e)
    {
        e.Effects = DraggedOnto(sender, e) is null ? DragDropEffects.None : DragDropEffects.Move;
        e.Handled = true;
    }

    private void RuleCard_Drop(object sender, DragEventArgs e)
    {
        e.Handled = true;
        if (DataContext is SettingsViewModel model && DraggedOnto(sender, e) is var (dragged, target)) model.Routing.Move(dragged, target.Number - 1);
    }

    /// <summary>The rule being dragged and the rule it is over, when both are rules and not the same one.</summary>
    private static (RuleRowViewModel Dragged, RuleRowViewModel Target)? DraggedOnto(object sender, DragEventArgs e) =>
        e.Data.GetData(typeof(RuleRowViewModel)) is RuleRowViewModel dragged && sender is FrameworkElement { DataContext: RuleRowViewModel target } && !ReferenceEquals(dragged, target)
            ? (dragged, target)
            : null;

    private static bool IsOnControl(DependencyObject? from, DependencyObject within)
    {
        for (var at = from; at is not null && !ReferenceEquals(at, within);
             at = at is System.Windows.Media.Visual ? System.Windows.Media.VisualTreeHelper.GetParent(at) : LogicalTreeHelper.GetParent(at))
        {
            if (at is System.Windows.Controls.Primitives.ButtonBase or System.Windows.Controls.Primitives.TextBoxBase) return true;
        }
        return false;
    }
}

/// <summary>Puts the keyboard on a list's selected row, so that the arrow keys work at once.</summary>
internal static class ListFocus
{
    public static void OnSelected(ListBox list)
    {
        if (list.Items.Count == 0) return;
        var index = Math.Max(0, list.SelectedIndex);
        list.ScrollIntoView(list.Items[index]);
        list.UpdateLayout();
        if (list.ItemContainerGenerator.ContainerFromIndex(index) is ListBoxItem row) row.Focus();
    }
}
