using Lifeboat.App.Interop;
using Lifeboat.App.Platform;
using Lifeboat.Core.Routing;
using Lifeboat.Launch;

namespace Lifeboat.App;

/// <summary>
/// Where Lifeboat.exe starts. Windows runs it in four ways: by hand, at sign-in
/// (<c>--background</c>), for a clicked link (<c>--link -- "https://…"</c>, because Lifeboat is
/// registered as a browser), and from the installer (<c>--register</c>, <c>--unregister</c>, <c>--quit</c>). Only
/// one Lifeboat stays running per user; any other start hands what it was given to that one and exits.
/// </summary>
public static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        var request = LaunchRequest.Parse(args);
        var executable = Environment.ProcessPath ?? Path.Combine(AppContext.BaseDirectory, "Lifeboat.exe");

        // The app in front at this moment is the best answer Windows has to "which app was this link clicked in".
        // Read it before anything else can come to the front. Limits: see SourceAppResolver.
        var source = request.Links.Count > 0
            ? SourceAppResolver.FromForeground(new Win32ForegroundProbe(new ProcessPaths()).Current(), executable)
            : null;

        using var instanceLock = new MutexInstanceLock();
        // No dispatcher exists yet, so waiting here blocks nothing.
        var action = Task.Run(() => Startup.DecideAsync(request, source, instanceLock, message => HandoffClient.SendAsync(message))).GetAwaiter().GetResult();
        switch (action)
        {
            case StartupAction.Register:
                return Registration(executable, register: true);
            case StartupAction.Unregister:
                return Registration(executable, register: false);
            case StartupAction.Quit:
                return Task.Run(() => Startup.QuitRunningAsync(instanceLock, message => HandoffClient.SendAsync(message))).GetAwaiter().GetResult() ? 0 : 1;
            case StartupAction.HandedOff:
                return 0;
            case StartupAction.OpenDirectly:
                // The running Lifeboat did not answer. The links must not be lost: give them to a browser as ordinary tabs.
                var opened = Task.Run(() => DirectLinkOpener.OpenAsync(request.Links, WindowsBrowsers.CreateLaunchers())).GetAwaiter().GetResult();
                return opened == request.Links.Count ? 0 : 1;
            default:
                var app = new LifeboatApplication(request, source, executable);
                return app.Run();
        }
    }

    private static int Registration(string executable, bool register)
    {
        try
        {
            var environment = new SystemEnvironment();
            var registration = new SystemRegistration(new WindowsRegistry(), new SystemFileSystem(), environment, executable);
            var ids = ExtensionIds.Load(null, environment.GetVariable(ExtensionIds.EnvironmentVariable));
            if (register) registration.Register(ids);
            else registration.Unregister(ids);
            return 0;
        }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException or System.Security.SecurityException)
        {
            // The installer reads the exit code. There is no window to say anything in.
            return 1;
        }
    }
}
