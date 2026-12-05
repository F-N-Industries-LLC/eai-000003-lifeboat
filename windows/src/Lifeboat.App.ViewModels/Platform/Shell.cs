using Lifeboat.Drivers;
using Lifeboat.Launch;

namespace Lifeboat.App.Platform;

/// <summary>
/// Everything Lifeboat writes into Windows for the current user, as one step for the installer
/// (<c>Lifeboat.exe --register</c>) and one for the uninstaller (<c>--unregister</c>). All of it is
/// under HKEY_CURRENT_USER and beside the app's own files: no administrator rights.
/// </summary>
public sealed class SystemRegistration(IRegistry registry, IFileSystem files, IEnvironment environment, string executablePath)
{
    private string HostPath
    {
        get
        {
            // Cut by hand so that a Windows path means the same on every system the code is built and tested on.
            var slash = executablePath.LastIndexOfAny(['\\', '/']);
            return (slash < 0 ? "" : executablePath[..(slash + 1)]) + NativeHostInstaller.HostExecutableName;
        }
    }

    private NativeHostSetup Host(ExtensionIds ids) =>
        new(registry, files, new BrowserLocator(registry, files, environment), ids, HostPath);

    /// <summary>
    /// Make Lifeboat appear in Settings > Default apps and let the extension find the pairing host.
    /// It does not start Lifeboat at login and it cannot make Lifeboat the default browser: the first
    /// is offered once in setup, the second is the user's choice in Windows Settings.
    /// </summary>
    /// <returns>The registry keys of the pairing host that were written.</returns>
    public IReadOnlyList<string> Register(ExtensionIds ids)
    {
        new DefaultBrowserRegistration(registry, executablePath).Register();
        return Host(ids).EnsureInstalled();
    }

    /// <summary>Remove every registration, including start at login. The user's data in %LOCALAPPDATA%\Lifeboat is left alone.</summary>
    public void Unregister(ExtensionIds ids)
    {
        new DefaultBrowserRegistration(registry, executablePath).Unregister();
        new StartAtLogin(registry, executablePath).SetEnabled(false);
        Host(ids).Remove();
    }
}

/// <summary>
/// Opens links without the running app: what a second process does when the first holds the
/// instance lock but does not answer (it is hung, or shutting down). A link is never dropped, so it
/// goes to the first installed browser as an ordinary tab.
/// </summary>
public static class DirectLinkOpener
{
    /// <returns>How many links were handed to a browser.</returns>
    public static async Task<int> OpenAsync(IReadOnlyList<string> links, IReadOnlyList<IBrowserLauncher> launchers, CancellationToken cancellationToken = default)
    {
        IBrowserLauncher? browser = null;
        foreach (var launcher in launchers)
        {
            if (!await launcher.IsInstalledAsync(cancellationToken).ConfigureAwait(false)) continue;
            browser = launcher;
            break;
        }
        if (browser is null) return 0;
        var opened = 0;
        foreach (var link in links)
        {
            if (!LaunchRequest.IsLink(link)) continue;
            try
            {
                await browser.OpenAsync(new OpenRequest(new Uri(link), null, null), cancellationToken).ConfigureAwait(false);
                opened++;
            }
            catch (DriverException)
            {
                // That browser would not start. There is nothing further to fall back to from here.
            }
        }
        return opened;
    }
}

/// <summary>Where the docked sidebar sits among the windows on screen.</summary>
public enum DockLayer
{
    /// <summary>Above everything: the browser it is docked to, or Lifeboat itself, is the app in use.</summary>
    Topmost,
    /// <summary>Directly above the browser window it is docked to and below whatever covers that window.</summary>
    JustAboveTarget,
}

/// <summary>
/// The docked sidebar must look like part of the browser window: on top while the browser is in
/// use, and covered together with the browser when another app is brought in front of it.
/// </summary>
public static class DockZOrder
{
    /// <param name="foreground">The window in front.</param>
    /// <param name="target">The browser window the sidebar is docked to.</param>
    /// <param name="isOwnWindow">True for one of Lifeboat's own windows (the sidebar, the command bar, a dialog).</param>
    public static DockLayer Decide(nint foreground, nint target, Func<nint, bool> isOwnWindow) =>
        foreground != 0 && (foreground == target || isOwnWindow(foreground)) ? DockLayer.Topmost : DockLayer.JustAboveTarget;
}

/// <summary>
/// Turns a two-finger sideways swipe on the sidebar into "next Space" or "previous Space" (F3
/// requirement 5). A touchpad reports a swipe as many small horizontal wheel movements; one swipe
/// must switch exactly one Space, so movement is summed until it passes a threshold and then
/// ignored until the fingers have rested.
/// </summary>
public sealed class SwipeAccumulator(TimeProvider? clock = null)
{
    /// <summary>One notch of a mouse wheel is 120. A deliberate swipe travels well past two notches.</summary>
    public const int Threshold = 240;
    public static readonly TimeSpan Rest = TimeSpan.FromMilliseconds(350);
    public static readonly TimeSpan Forget = TimeSpan.FromMilliseconds(250);

    private readonly TimeProvider _clock = clock ?? TimeProvider.System;
    private int _sum;
    private DateTimeOffset _last = DateTimeOffset.MinValue;
    private DateTimeOffset _ignoreUntil = DateTimeOffset.MinValue;

    /// <param name="delta">Horizontal wheel movement: positive towards the right.</param>
    /// <returns>+1 for the next Space, -1 for the previous one, 0 while the swipe is not complete.</returns>
    public int Add(int delta)
    {
        var now = _clock.GetUtcNow();
        if (now < _ignoreUntil)
        {
            // The tail of a swipe already acted on. Each further movement keeps it at rest a little longer.
            _ignoreUntil = now + Rest;
            return 0;
        }
        if (now - _last > Forget || Math.Sign(delta) != Math.Sign(_sum)) _sum = 0;
        _last = now;
        _sum += delta;
        if (Math.Abs(_sum) < Threshold) return 0;
        var direction = Math.Sign(_sum);
        _sum = 0;
        _ignoreUntil = now + Rest;
        return direction;
    }
}
