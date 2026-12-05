using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using Lifeboat.App.Theming;
using Lifeboat.App.ViewModels;
using Lifeboat.Drivers;

namespace Lifeboat.App.Views;

/// <summary>
/// The sidebar's content. Everything it shows and does is the view model's; this file is only the
/// gestures WPF has no binding for: click and drag on a row, the keys of a focused row, the context
/// menu of whatever was right-clicked, and the box a row is renamed in.
/// </summary>
public partial class SidebarView : UserControl
{
    private Point _pressedAt;
    private ListBoxItem? _pressedRow;
    private ListBoxItem? _markedRow;
    private bool _dragged;

    public SidebarView() => InitializeComponent();

    private SidebarViewModel? Model => DataContext as SidebarViewModel;

    /// <summary>The part of the sidebar a floating window is dragged by.</summary>
    internal FrameworkElement DragHandle => Header;

    /// <summary>Put the keyboard on the current tab's row, or on the first row there is.</summary>
    internal void FocusFirstRow()
    {
        foreach (var list in new[] { OpenList, PinnedList, FavoritesList, OverflowList, SpaceList })
        {
            if (!list.IsVisible || list.Items.Count == 0) continue;
            var index = 0;
            for (var i = 0; i < list.Items.Count; i++)
            {
                if (list.Items[i] is TabRowViewModel { IsCurrent: true } or ItemRowViewModel { IsCurrent: true })
                {
                    index = i;
                    break;
                }
            }
            list.ScrollIntoView(list.Items[index]);
            list.UpdateLayout();
            if (list.ItemContainerGenerator.ContainerFromIndex(index) is ListBoxItem row && row.Focus()) return;
        }
        Focus();
    }

    // ---- Layout ----

    private void Layout_SizeChanged(object sender, SizeChangedEventArgs e)
    {
        // Pinned takes what it needs, but never so much that the open tabs are pushed out of sight.
        PinnedList.MaxHeight = Math.Max(120, e.NewSize.Height * 0.45);
    }

    // ---- Finding what a gesture is about ----

    private static T? Ancestor<T>(DependencyObject? from) where T : DependencyObject
    {
        while (from is not null and not T)
            from = from is Visual or System.Windows.Media.Media3D.Visual3D ? VisualTreeHelper.GetParent(from) : LogicalTreeHelper.GetParent(from);
        return from as T;
    }

    private static ListBoxItem? RowOf(object? source) => Ancestor<ListBoxItem>(source as DependencyObject);

    /// <summary>True when the gesture began on a control inside a row that has a job of its own: a button, the rename box.</summary>
    private static bool IsOnInnerControl(object? source)
    {
        for (var at = source as DependencyObject; at is not null and not ListBoxItem;
             at = at is Visual ? VisualTreeHelper.GetParent(at) : LogicalTreeHelper.GetParent(at))
        {
            if (at is ButtonBase or TextBoxBase) return true;
        }
        return false;
    }

    private SidebarZone ZoneOf(object sender) =>
        ReferenceEquals(sender, FavoritesList) || ReferenceEquals(sender, OverflowList) ? SidebarZone.Favorites :
        ReferenceEquals(sender, PinnedList) ? SidebarZone.Pinned :
        ReferenceEquals(sender, SpaceList) ? SidebarZone.SpaceTile :
        SidebarZone.Open;

    // ---- Click and drag ----

    private void List_PreviewMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        _dragged = false;
        _pressedRow = IsOnInnerControl(e.OriginalSource) ? null : RowOf(e.OriginalSource);
        _pressedAt = e.GetPosition(this);
    }

    private void List_PreviewMouseMove(object sender, MouseEventArgs e)
    {
        if (e.LeftButton != MouseButtonState.Pressed || _pressedRow is not { } row || _dragged) return;
        var moved = e.GetPosition(this) - _pressedAt;
        if (Math.Abs(moved.X) < SystemParameters.MinimumHorizontalDragDistance && Math.Abs(moved.Y) < SystemParameters.MinimumVerticalDragDistance) return;
        var payload = row.DataContext switch
        {
            ItemRowViewModel { IsEditing: false } item => DragPayload.OfItem(item.Id),
            TabRowViewModel tab => DragPayload.OfTab(tab.Ref),
            _ => null,
        };
        if (payload is null) return;
        _dragged = true;
        // An empty Pinned section is a thin strip; give a dragged tab something to land on.
        var pinnedHeight = PinnedList.MinHeight;
        PinnedList.MinHeight = 40;
        try
        {
            DragDrop.DoDragDrop(row, new DataObject(typeof(DragPayload), payload), DragDropEffects.Move);
        }
        finally
        {
            PinnedList.MinHeight = pinnedHeight;
            Mark(null, DropMarkPosition.None);
            _pressedRow = null;
        }
    }

    private void List_PreviewMouseLeftButtonUp(object sender, MouseButtonEventArgs e)
    {
        var pressed = _pressedRow;
        _pressedRow = null;
        if (_dragged || IsOnInnerControl(e.OriginalSource)) return;
        var row = RowOf(e.OriginalSource);
        // The Space switcher takes no part in dragging, so nothing was recorded on the way down.
        if (row is null || (pressed is not null && !ReferenceEquals(pressed, row))) return;
        Activate(row.DataContext);
    }

    private void Activate(object? row)
    {
        if (Model is not { } model) return;
        switch (row)
        {
            case ItemRowViewModel { IsEditing: true }:
                break;
            case ItemRowViewModel or TabRowViewModel:
                model.ActivateRowCommand.Execute(row);
                break;
            case SpaceTileViewModel:
                model.ActivateSpaceCommand.Execute(row);
                break;
        }
    }

    // ---- Dropping ----

    private (DragPayload Payload, DropTarget Target, ListBoxItem? Row, DropMarkPosition Mark)? Resolve(object sender, DragEventArgs e)
    {
        if (e.Data.GetData(typeof(DragPayload)) is not DragPayload payload) return null;
        var zone = ZoneOf(sender);
        var row = zone == SidebarZone.Open ? null : RowOf(e.OriginalSource);
        switch (zone)
        {
            case SidebarZone.Open:
                return (payload, new DropTarget(SidebarZone.Open), null, DropMarkPosition.None);
            case SidebarZone.SpaceTile:
                return row?.DataContext is SpaceTileViewModel tile
                    ? (payload, new DropTarget(SidebarZone.SpaceTile, tile.Id, DropPosition.Into), row, DropMarkPosition.Into)
                    : null;
            default:
                if (row?.DataContext is not ItemRowViewModel over) return (payload, new DropTarget(zone), null, DropMarkPosition.None);
                var at = e.GetPosition(row);
                DropPosition position;
                if (ReferenceEquals(sender, FavoritesList)) position = at.X < row.ActualWidth / 2 ? DropPosition.Before : DropPosition.After;
                else if (over.IsFolder) position = at.Y < row.ActualHeight * 0.25 ? DropPosition.Before : at.Y > row.ActualHeight * 0.75 ? DropPosition.After : DropPosition.Into;
                else position = at.Y < row.ActualHeight / 2 ? DropPosition.Before : DropPosition.After;
                var mark = position switch { DropPosition.Before => DropMarkPosition.Before, DropPosition.Into => DropMarkPosition.Into, _ => DropMarkPosition.After };
                return (payload, new DropTarget(zone, over.Id, position), row, mark);
        }
    }

    private void Mark(ListBoxItem? row, DropMarkPosition position)
    {
        if (_markedRow is not null && !ReferenceEquals(_markedRow, row)) DropMark.SetPosition(_markedRow, DropMarkPosition.None);
        _markedRow = row;
        if (row is not null) DropMark.SetPosition(row, position);
    }

    private void Zone_DragOver(object sender, DragEventArgs e)
    {
        e.Handled = true;
        e.Effects = DragDropEffects.None;
        if (Model is not { } model || Resolve(sender, e) is not { } drop || !model.CanDrop(drop.Payload, drop.Target))
        {
            Mark(null, DropMarkPosition.None);
            return;
        }
        e.Effects = DragDropEffects.Move;
        Mark(drop.Row, drop.Mark);
    }

    private void Zone_DragLeave(object sender, DragEventArgs e) => Mark(null, DropMarkPosition.None);

    private async void Zone_Drop(object sender, DragEventArgs e)
    {
        e.Handled = true;
        Mark(null, DropMarkPosition.None);
        if (Model is not { } model || Resolve(sender, e) is not { } drop) return;
        try
        {
            await model.DropAsync(drop.Payload, drop.Target);
        }
        catch (Exception failure) when (failure is not OutOfMemoryException)
        {
            model.Notices.Report(failure);
        }
    }

    // ---- Keys ----

    private void OnPreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (Model is not { } model || Keyboard.FocusedElement is TextBoxBase) return;
        var modifiers = Keyboard.Modifiers;
        var key = e.Key == Key.System ? e.SystemKey : e.Key;

        // Space switching works wherever the keyboard is in the sidebar.
        if (key == Key.Tab && modifiers.HasFlag(ModifierKeys.Control))
        {
            (modifiers.HasFlag(ModifierKeys.Shift) ? model.PreviousSpaceCommand : model.NextSpaceCommand).Execute(null);
            e.Handled = true;
            return;
        }
        if (key == Key.Escape && modifiers == ModifierKeys.None && !model.IsDocked)
        {
            model.HideCommand.Execute(null);
            e.Handled = true;
            return;
        }

        if (Keyboard.FocusedElement is not ListBoxItem { DataContext: { } row }) return;
        var handled = true;
        switch (row)
        {
            case ItemRowViewModel item:
                if (key is Key.Enter or Key.Space && modifiers == ModifierKeys.None) model.ActivateRowCommand.Execute(item);
                else if (key == Key.F2) model.BeginRenameCommand.Execute(item);
                else if (key == Key.Delete && modifiers == ModifierKeys.None) model.DeleteItemCommand.Execute(item);
                else if (key == Key.W && modifiers == ModifierKeys.Control && item.IsOpen) model.CloseTabCommand.Execute(item);
                else if (key == Key.Up && modifiers == ModifierKeys.Alt) model.MoveUpCommand.Execute(item);
                else if (key == Key.Down && modifiers == ModifierKeys.Alt) model.MoveDownCommand.Execute(item);
                else if (key == Key.C && modifiers == ModifierKeys.Control && !item.IsFolder) model.CopyAddressCommand.Execute(item);
                else if (key == Key.R && modifiers == ModifierKeys.Control && item.HasMovedAway) model.ReturnToPinnedCommand.Execute(item);
                else if (key == Key.Right && modifiers == ModifierKeys.None && item is { IsFolder: true, IsCollapsed: true } && !item.IsFavorite) model.ToggleFolderCommand.Execute(item);
                else if (key == Key.Left && modifiers == ModifierKeys.None && item is { IsFolder: true, IsCollapsed: false }) model.ToggleFolderCommand.Execute(item);
                else handled = false;
                break;
            case TabRowViewModel tab:
                if (key is Key.Enter or Key.Space && modifiers == ModifierKeys.None) model.ActivateRowCommand.Execute(tab);
                else if ((key == Key.Delete && modifiers == ModifierKeys.None) || (key == Key.W && modifiers == ModifierKeys.Control)) model.CloseTabCommand.Execute(tab);
                else if (key == Key.C && modifiers == ModifierKeys.Control) model.CopyAddressCommand.Execute(tab);
                else if (key == Key.P && modifiers == ModifierKeys.Control) model.PinTabCommand.Execute(tab);
                else if (key == Key.D && modifiers == ModifierKeys.Control) model.FavoriteTabCommand.Execute(tab);
                else handled = false;
                break;
            case SpaceTileViewModel tile:
                if (key is Key.Enter or Key.Space && modifiers == ModifierKeys.None) model.ActivateSpaceCommand.Execute(tile);
                else if (key == Key.F2) model.EditSpaceCommand.Execute(tile);
                else handled = false;
                break;
            default:
                handled = false;
                break;
        }
        e.Handled = handled;
    }

    // ---- Renaming in place ----

    private void RenameBox_IsVisibleChanged(object sender, DependencyPropertyChangedEventArgs e)
    {
        if (sender is not TextBox { IsVisible: true } box) return;
        // The box has only just been laid out; focus it once that has happened.
        Dispatcher.BeginInvoke(() =>
        {
            box.Focus();
            box.SelectAll();
        }, System.Windows.Threading.DispatcherPriority.Input);
    }

    private void RenameBox_KeyDown(object sender, KeyEventArgs e)
    {
        if (Model is not { } model || sender is not TextBox { DataContext: ItemRowViewModel row } box) return;
        if (e.Key is not (Key.Enter or Key.Escape)) return;
        e.Handled = true;
        var container = RowOf(box);
        if (e.Key == Key.Enter) model.CommitRenameCommand.Execute(row);
        else model.CancelRenameCommand.Execute(row);
        container?.Focus();
    }

    private void RenameBox_LostKeyboardFocus(object sender, KeyboardFocusChangedEventArgs e)
    {
        // Clicking elsewhere keeps what was typed, as it does in File Explorer.
        if (Model is { } model && sender is TextBox { DataContext: ItemRowViewModel { IsEditing: true } row }) model.CommitRenameCommand.Execute(row);
    }

    // ---- Media ----

    private void MediaButton_Click(object sender, RoutedEventArgs e)
    {
        if (Model is not { } model || sender is not Button { DataContext: MediaRowViewModel row, Tag: string what }) return;
        var action = what switch
        {
            "Previous" => MediaAction.Previous,
            "Next" => MediaAction.Next,
            "PictureInPicture" => MediaAction.PictureInPicture,
            "MuteToggle" => row.IsMuted ? MediaAction.Unmute : MediaAction.Mute,
            _ => MediaAction.Toggle,
        };
        model.MediaCommand.Execute(new MediaRequest(row, action));
    }

    // ---- Context menus ----

    private void List_ContextMenuOpening(object sender, ContextMenuEventArgs e)
    {
        if (Model is not { } model || sender is not ListBox { ContextMenu: { } menu } list)
        {
            e.Handled = true;
            return;
        }
        // From the mouse: the row under it. From the keyboard (Shift+F10, the menu key): the focused row.
        var container = RowOf(e.OriginalSource) ?? Keyboard.FocusedElement as ListBoxItem;
        var row = container is not null && ReferenceEquals(ItemsControl.ItemsControlFromItemContainer(container), list) ? container.DataContext : null;
        menu.Items.Clear();
        switch (row)
        {
            case ItemRowViewModel item:
                FillItemMenu(menu, model, item);
                break;
            case TabRowViewModel tab:
                FillTabMenu(menu, model, tab);
                break;
            case SpaceTileViewModel tile:
                Add(menu, "Switch to this Space", model.ActivateSpaceCommand, tile);
                Add(menu, "Edit Space…", model.EditSpaceCommand, tile, "F2");
                menu.Items.Add(new Separator());
                Add(menu, "New Space…", model.NewSpaceCommand, null);
                break;
            default:
                FillZoneMenu(menu, model, list);
                break;
        }
        if (menu.Items.Count == 0)
        {
            e.Handled = true;
            return;
        }
        if (container is not null) menu.PlacementTarget = container;
    }

    private void FillZoneMenu(ContextMenu menu, SidebarViewModel model, ListBox list)
    {
        if (ReferenceEquals(list, PinnedList) && model.HasSpaces) Add(menu, "New folder…", model.NewFolderCommand, null);
        if (ReferenceEquals(list, OpenList) && model.CanClear) Add(menu, "Clear open tabs", model.ClearCommand, null);
        if (ReferenceEquals(list, SpaceList)) Add(menu, "New Space…", model.NewSpaceCommand, null);
    }

    private static void FillItemMenu(ContextMenu menu, SidebarViewModel model, ItemRowViewModel item)
    {
        if (item.IsFolder)
        {
            Add(menu, item.IsCollapsed ? "Expand" : "Collapse", model.ToggleFolderCommand, item, "Enter");
            Add(menu, "Rename", model.BeginRenameCommand, item, "F2");
        }
        else
        {
            Add(menu, item.IsOpen ? "Go to its tab" : "Open", model.ActivateRowCommand, item, "Enter");
            if (item.HasMovedAway) Add(menu, "Return to the pinned address", model.ReturnToPinnedCommand, item, "Ctrl+R");
            if (item.IsOpen) Add(menu, "Close its tab", model.CloseTabCommand, item, "Ctrl+W");
            menu.Items.Add(new Separator());
            Add(menu, "Rename", model.BeginRenameCommand, item, "F2");
            Add(menu, "Copy address", model.CopyAddressCommand, item, "Ctrl+C");
        }
        menu.Items.Add(new Separator());
        Add(menu, "Move up", model.MoveUpCommand, item, "Alt+Up");
        Add(menu, "Move down", model.MoveDownCommand, item, "Alt+Down");
        menu.Items.Add(new Separator());
        if (!item.IsFolder) Add(menu, item.IsFavorite ? "Remove from Favorites" : "Unpin", model.UnpinCommand, item);
        Add(menu, item.IsFolder ? "Delete folder" : "Delete", model.DeleteItemCommand, item, "Delete");
    }

    private static void FillTabMenu(ContextMenu menu, SidebarViewModel model, TabRowViewModel tab)
    {
        Add(menu, "Go to tab", model.ActivateRowCommand, tab, "Enter");
        menu.Items.Add(new Separator());
        if (model.HasSpaces) Add(menu, "Pin in this Space", model.PinTabCommand, tab, "Ctrl+P");
        Add(menu, "Add to Favorites", model.FavoriteTabCommand, tab, "Ctrl+D");
        if (model.Spaces.Count > 1) Add(menu, "Move to Space…", model.MoveTabToSpaceCommand, tab);
        // Split controls exist only where the browser's extension can do it (constitution principle 5).
        if (model.CanSplit(tab.Ref))
        {
            menu.Items.Add(new Separator());
            if (tab.IsSplit)
            {
                Add(menu, "Swap sides", model.SwapSplitCommand, tab);
                Add(menu, "Remove split", model.UnsplitCommand, tab);
            }
            else if (!tab.IsCurrent)
            {
                Add(menu, "Split with the current tab", model.SplitWithCurrentCommand, tab);
            }
        }
        menu.Items.Add(new Separator());
        Add(menu, "Copy address", model.CopyAddressCommand, tab, "Ctrl+C");
        Add(menu, "Close tab", model.CloseTabCommand, tab, "Ctrl+W");
    }

    private static void Add(ContextMenu menu, string header, ICommand command, object? parameter, string? gesture = null)
    {
        // A trailing separator pair reads as clutter: never start a group on top of another separator.
        if (menu.Items.Count > 0 && menu.Items[^1] is Separator && menu.Items.Count > 1 && menu.Items[^2] is Separator) menu.Items.RemoveAt(menu.Items.Count - 1);
        var item = new MenuItem { Header = header, Command = command, CommandParameter = parameter, InputGestureText = gesture ?? "" };
        System.Windows.Automation.AutomationProperties.SetName(item, header.TrimEnd('…'));
        menu.Items.Add(item);
    }
}
