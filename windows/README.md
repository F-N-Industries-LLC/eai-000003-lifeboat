# Lifeboat for Windows

The Windows product's foundations: every rule and every piece of logic, in class libraries that
build and are tested on any machine with the .NET SDK. The WPF app is a thin shell over them and is
not in this directory yet.

## Layout

```
Lifeboat.sln
Directory.Build.props        net11.0, nullable, warnings are errors
src/
  Lifeboat.Drivers/          IBrowserDriver (the one way Lifeboat reaches a browser), its value
                             types, IBrowserLauncher, IExtensionFeatures, FakeBrowserDriver
  Lifeboat.Core/             Model, document store, archive (SQLite + FTS5), Spaces, sidebar,
                             Arc import, backup, routing, search, command bar, shortcuts,
                             settings, and LifeboatSession, the facade the shell talks to
  Lifeboat.Launch/           Browser catalogue for Windows, where browsers are installed, the exact
                             command lines, profiles from "Local State", native host registration
  Lifeboat.Pairing/          App side of shared/schema/pairing-protocol.md: framing, PairingServer,
                             ExtensionBrowserDriver, named pipe / Unix socket / in-memory transports,
                             HostRelay
  Lifeboat.Host/             lifeboat-host.exe, the native messaging host a browser starts
tests/
  Lifeboat.Core.Tests/       xUnit: every shared fixture, the acceptance scenarios of F1 to F9 and
                             E6 named after the scenarios, unit and performance tests
```

`Lifeboat.Core` has no reference to Windows. `Lifeboat.Launch` reaches the registry, the disk and
processes only through `IRegistry`, `IFileSystem`, `IEnvironment` and `IProcessRunner`; the real
implementations (`WindowsRegistry`, `SystemFileSystem`, `SystemEnvironment`, `SystemProcessRunner`)
are in `Platform.cs` beside the fakes the tests use.

## Build and test

Needs the .NET 11 SDK. From this directory:

```
dotnet build Lifeboat.sln
dotnet test Lifeboat.sln
```

The tests read the shared fixtures from `../shared/fixtures` (arc, backup, routing), so run them from
a checkout of the whole repository. They need no browser, no network and no consent prompt: browsers
are `FakeBrowserDriver` or a fake extension speaking the pairing protocol over an in-memory stream.
One test starts the real `lifeboat-host` process and pairs through it over a named pipe.

To stop a run that hangs instead of waiting for it:

```
dotnet test Lifeboat.sln --blame-hang-timeout 60s --blame-hang-dump-type none
```

## Run

There is nothing to launch yet except the native messaging host, which a browser starts, not a
person. To produce it for Windows:

```
dotnet publish src/Lifeboat.Host/Lifeboat.Host.csproj -c Release -r win-x64 --self-contained false -o <folder>
```

`NativeHostInstaller.Install(<folder>\lifeboat-host.exe, extensionIds)` then writes
`com.lifeboat.host.json` beside it and registers it for the current user under
`HKCU\Software\<vendor>\NativeMessagingHosts\com.lifeboat.host`.

The shell composes the libraries like this:

```csharp
var store = new DocumentStore();                                   // %LOCALAPPDATA%\Lifeboat\lifeboat.json
var archive = new ArchiveStore(Path.Combine(store.Directory, ArchiveStore.FileName));
var drivers = WindowsBrowsers.CreateLaunchers().Select(l => new ExtensionBrowserDriver(l)).ToList();
var session = new LifeboatSession(store, archive, drivers);
var commands = new CommandRegistry(session, shell);                // shell: ILifeboatShell
var commandBar = new CommandBarEngine(session, commands);
var keys = new ShortcutDispatcher(session, commands);
var pairing = new PairingServer(session, new NamedPipePairingListener(), confirmation,
    FilePairingTokenStore.In(store.Directory), drivers,
    new PairingOptions { AllowedOrigins = NativeHostInstaller.AllowedOrigins(extensionIds) });
await session.StartAsync();
pairing.Start();
```

## How Windows differs from the Mac

- There are no Apple Events. Lifeboat sees a browser's tabs only through the Lifeboat extension
  paired in that browser. Opening links, choosing a profile and the mini window work without it,
  through launch options (`ChromiumCommandLine`).
- Safari does not exist here. The catalogue does not list it; a Space whose home is Safari (from a
  Mac's backup) is shown as "Safari is not installed on this PC." with a control to pick another
  browser (`SpaceBrowserInfo.Fix`, `FixKind.PickAnotherBrowser`).
- Default shortcuts use Ctrl+Alt. Combinations Windows keeps for itself are refused as hotkeys.

## Not verified on a Windows machine

Everything here was built and tested on macOS. These depend on Windows itself and have only been
tested against fakes or cross-built:

- The registry keys and folders in `WindowsBrowserCatalog`, and the App Paths lookup.
- `--window-size` and `--window-position` on an `--app` window.
- `NamedPipePairingListener` on a real Windows pipe (its access rules), and `lifeboat-host.exe`
  finding its browser through the parent process (`ProcessAncestry`).
- Where Arc for Windows keeps `StorableSidebar.json` (`ArcSidebarLocator`); the user can always
  choose the file.
