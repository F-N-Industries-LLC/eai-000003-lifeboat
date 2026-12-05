using Lifeboat.Drivers;

namespace Lifeboat.Launch;

/// <summary>
/// One browser, driven by launch options alone: is it installed, is it running, which profiles has
/// it, start it, open an address in it. This is everything Lifeboat can do with a browser on Windows
/// before its extension is paired, and it is what the paired driver falls back to.
/// </summary>
public sealed class WindowsBrowserLauncher(WindowsBrowser browser, BrowserLocator locator, IProcessRunner processes) : IBrowserLauncher
{
    public WindowsBrowser Browser { get; } = browser;
    public BrowserDescriptor Descriptor => Browser.Descriptor;

    /// <summary>The executable found on this PC, or null when the browser is not installed.</summary>
    public string? ExecutablePath => locator.FindExecutable(Browser);

    public Task<bool> IsInstalledAsync(CancellationToken cancellationToken = default) => Task.FromResult(ExecutablePath is not null);

    public Task<bool> IsRunningAsync(CancellationToken cancellationToken = default) =>
        Task.FromResult(ExecutablePath is { } path && processes.IsRunning(Browser.ExecutableName, path));

    public Task<IReadOnlyList<BrowserProfile>> GetProfilesAsync(CancellationToken cancellationToken = default) =>
        Task.FromResult(locator.Profiles(Browser));

    public Task LaunchAsync(CancellationToken cancellationToken = default)
    {
        var path = Require();
        if (!processes.IsRunning(Browser.ExecutableName, path)) Start(path, ChromiumCommandLine.Launch());
        return Task.CompletedTask;
    }

    /// <summary>Open an address. Starts the browser if it is not running: the same command line does both.</summary>
    public Task OpenAsync(OpenRequest request, CancellationToken cancellationToken = default)
    {
        var path = Require();
        IReadOnlyList<string> arguments;
        try
        {
            arguments = ChromiumCommandLine.For(request, Browser.SupportsProfiles);
        }
        catch (ArgumentException e)
        {
            throw new DriverException(DriverErrorKind.Failed, e.Message);
        }
        Start(path, arguments);
        return Task.CompletedTask;
    }

    /// <summary>The command line an open request turns into, for display in settings or a log.</summary>
    public string? DescribeOpen(OpenRequest request) =>
        ExecutablePath is { } path ? ChromiumCommandLine.CommandLine(path, ChromiumCommandLine.For(request, Browser.SupportsProfiles)) : null;

    private string Require() => ExecutablePath ?? throw new DriverException(DriverErrorKind.NotInstalled, Descriptor.DisplayName);

    private void Start(string path, IReadOnlyList<string> arguments)
    {
        try
        {
            processes.Start(path, arguments);
        }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or IOException or InvalidOperationException or UnauthorizedAccessException)
        {
            throw new DriverException(DriverErrorKind.Failed, $"{Descriptor.DisplayName} could not be started: {e.Message}");
        }
    }
}

/// <summary>Builds the launchers for this PC.</summary>
public static class WindowsBrowsers
{
    /// <summary>One launcher per browser in the catalogue, installed or not, in the order setup lists them.</summary>
    public static IReadOnlyList<WindowsBrowserLauncher> CreateLaunchers(IRegistry registry, IFileSystem files, IEnvironment environment, IProcessRunner processes)
    {
        var locator = new BrowserLocator(registry, files, environment);
        return WindowsBrowserCatalog.All.Select(b => new WindowsBrowserLauncher(b, locator, processes)).ToArray();
    }

    /// <summary>The launchers over the real registry, disk and processes.</summary>
    [System.Runtime.Versioning.SupportedOSPlatform("windows")]
    public static IReadOnlyList<WindowsBrowserLauncher> CreateLaunchers() =>
        CreateLaunchers(new WindowsRegistry(), new SystemFileSystem(), new SystemEnvironment(), new SystemProcessRunner());
}
