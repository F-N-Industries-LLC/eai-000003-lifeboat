using System.ComponentModel;
using System.Windows;
using Lifeboat.Core.Commands;
using Forms = System.Windows.Forms;

namespace Lifeboat.App.Shell;

/// <summary>
/// Lifeboat's icon in the notification area: the Windows counterpart of the Mac's menu bar item
/// (F1 requirement 4). It is always there while Lifeboat runs. A click shows or hides the sidebar;
/// the menu reaches the rest. A notice raised while the sidebar is out of sight is shown from here.
/// </summary>
internal sealed class TrayIcon : IDisposable
{
    private readonly AppController _controller;
    private readonly Func<bool> _sidebarShowing;
    private readonly Forms.NotifyIcon _icon;
    private readonly List<(Forms.ToolStripMenuItem Item, string CommandId)> _commandItems = [];

    public TrayIcon(AppController controller, Func<bool> sidebarShowing)
    {
        _controller = controller;
        _sidebarShowing = sidebarShowing;
        _icon = new Forms.NotifyIcon
        {
            Text = "Lifeboat",
            Icon = LoadIcon(),
            ContextMenuStrip = BuildMenu(),
            Visible = true,
        };
        _icon.MouseClick += (_, e) =>
        {
            if (e.Button == Forms.MouseButtons.Left) _controller.ToggleSidebar();
        };
        _controller.Notices.PropertyChanged += OnNoticeChanged;
    }

    private static System.Drawing.Icon LoadIcon()
    {
        var resource = Application.GetResourceStream(new Uri("pack://application:,,,/Assets/Lifeboat.ico"));
        if (resource is null) return System.Drawing.SystemIcons.Application;
        using var stream = resource.Stream;
        return new System.Drawing.Icon(stream, Forms.SystemInformation.SmallIconSize);
    }

    private Forms.ContextMenuStrip BuildMenu()
    {
        var menu = new Forms.ContextMenuStrip { AccessibleName = "Lifeboat" };
        menu.Items.Add(Command("Show or hide the sidebar", CommandIds.SidebarToggle));
        menu.Items.Add(Command("Open the command bar", CommandIds.CommandBarOpen));
        menu.Items.Add(Command("New mini window", CommandIds.MiniWindowNew));
        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add(Command("Archive", CommandIds.ArchiveOpen));
        menu.Items.Add(Command("Link routing", CommandIds.RoutingOpen));
        menu.Items.Add(Command("Settings", CommandIds.SettingsOpen));
        menu.Items.Add(new Forms.ToolStripSeparator());
        var quit = new Forms.ToolStripMenuItem("Quit Lifeboat") { AccessibleName = "Quit Lifeboat" };
        quit.Click += (_, _) => _controller.Quit();
        menu.Items.Add(quit);
        // A feature that is switched off has no command, and so no menu item (constitution principle 13).
        menu.Opening += (_, _) =>
        {
            foreach (var (item, id) in _commandItems)
            {
                item.Visible = _controller.Commands.IsAvailable(id);
                item.ShortcutKeyDisplayString = _controller.Commands.Shortcuts.For(id)?.DisplayText;
            }
        };
        return menu;
    }

    private Forms.ToolStripMenuItem Command(string text, string commandId)
    {
        var item = new Forms.ToolStripMenuItem(text) { AccessibleName = text };
        item.Click += (_, _) => _ = RunAsync(commandId);
        _commandItems.Add((item, commandId));
        return item;
    }

    private async Task RunAsync(string commandId)
    {
        try
        {
            await _controller.Commands.RunAsync(commandId);
        }
        catch (Exception e) when (e is not OutOfMemoryException)
        {
            _controller.Services.Report(e);
        }
    }

    private void OnNoticeChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName != nameof(ViewModels.NoticeCenter.Message)) return;
        if (_controller.Notices.Message is not { Length: > 0 } message || _sidebarShowing()) return;
        _icon.ShowBalloonTip(6000, "Lifeboat", message, Forms.ToolTipIcon.None);
    }

    public void Dispose()
    {
        _controller.Notices.PropertyChanged -= OnNoticeChanged;
        _icon.Visible = false;
        _icon.ContextMenuStrip?.Dispose();
        _icon.Dispose();
    }
}
