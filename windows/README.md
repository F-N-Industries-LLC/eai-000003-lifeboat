# Lifeboat for Windows

Spaces, a sidebar, a command bar, link routing and mini windows on top of the Chromium browsers
already installed on a PC (Chrome, Edge, Brave, Vivaldi, Chromium, Opera). Lifeboat never renders a
web page itself: it drives the browsers the user has.

**State of this build.** Everything here was written, built and tested on macOS. The class
libraries and view models are covered by 691 automated tests that run on any machine. The WPF app
(`Lifeboat.App`) and the installer **have been compiled but never executed**: there is no Windows
machine in this environment, and Wine could not be used (Homebrew has disabled its Wine packages
because they fail the macOS Gatekeeper check). The first real run is the smoke test at the end of
`.github/workflows/windows.yml`, and after that the manual checklist at the end of this file. Read
"Not verified on a Windows machine" before relying on anything visual.

## Layout

```
Lifeboat.sln
Directory.Build.props        net11.0, nullable, warnings are errors, version
src/
  Lifeboat.Drivers/          IBrowserDriver (the one way Lifeboat reaches a browser), value types,
                             IBrowserLauncher, IExtensionFeatures, FakeBrowserDriver
  Lifeboat.Core/             Model, document store, archive (SQLite + FTS5), Spaces, sidebar, Arc
                             import, backup, routing, search, command bar, shortcuts, settings, and
                             LifeboatSession, the facade everything above talks to
  Lifeboat.Launch/           Browser catalogue for Windows, where browsers are installed, the exact
                             command lines, profiles from "Local State", mini windows (finding and
                             sizing them, idle close), native host registration
  Lifeboat.Pairing/          App side of shared/schema/pairing-protocol.md: framing, PairingServer,
                             ExtensionBrowserDriver, named pipe transport, HostRelay
  Lifeboat.Host/             lifeboat-host.exe, the native messaging host a browser starts
  Lifeboat.App.ViewModels/   Platform-neutral (net11.0). A view model for every screen, AppController
                             (the whole app without a window), and Platform/: every Win32 need as an
                             interface with a fake, plus the logic around them (hotkeys, Ctrl+T
                             takeover, docking, single instance and link hand-off, registrations)
  Lifeboat.App/              The WPF app (net11.0-windows): Program.cs, LifeboatApplication,
                             Shell/ (sidebar window, command bar, tray icon, window manager),
                             Views/ (XAML bound to the view models), Theming/, Interop/ (the Win32
                             implementations of the Platform interfaces)
tests/
  Lifeboat.Core.Tests/       xUnit: shared fixtures, the acceptance scenarios of F1 to F9 and E6,
                             unit and performance tests
  Lifeboat.App.Tests/        xUnit: view models, AppController scenarios, platform logic against
                             fakes, a lint of every .xaml file, and the packaging files
installer/Lifeboat.iss       Inno Setup script (per user, no administrator rights)
publish/                     Output of dotnet publish (ignored by git)
```

`Lifeboat.Core` has no reference to Windows. `Lifeboat.App` holds no logic that can be tested
elsewhere: every decision is in `Lifeboat.App.ViewModels`, and the WPF project only shows it and
calls Win32.

## Build and test

Needs the .NET 11 SDK. On Windows nothing else. On macOS or Linux the same commands work
(`EnableWindowsTargeting` lets the WPF project compile there); the app itself runs only on Windows.

```
dotnet build Lifeboat.sln
dotnet test Lifeboat.sln
```

A warning fails the build. The tests need no browser, no network, no registry and no consent
prompt: browsers are fakes or a fake extension speaking the pairing protocol in memory, and Windows
is `FakeRegistry`, `FakeNativeWindows`, `FakeHotkeyRegistrar` and the like. They read the shared
fixtures from `../shared/fixtures` and the contracts in `../shared/schema`, so run them from a
checkout of the whole repository. One test starts the real `lifeboat-host` process and pairs
through it over a named pipe.

To stop a run that hangs instead of waiting for it:

```
dotnet test Lifeboat.sln --blame-hang-timeout 60s --blame-hang-dump-type none
```

Because the UI cannot run on the development machines, `XamlTests` reads every `.xaml` file and
checks what a first run would otherwise find: every binding path exists on the view model the
view is for, commands are commands, two-way bindings have setters, every resource key is defined
(once) before it is used, every interactive control has a UI Automation name, every screen has a
view. It is a substitute for running the UI, not an equal of it.

## Run (on Windows)

```
dotnet run --project src/Lifeboat.App
```

Lifeboat starts in the notification area. On first launch it shows setup; afterwards the sidebar.
A second launch hands over to the first and exits.

Command line of `Lifeboat.exe`:

| Arguments | What it does |
| --- | --- |
| (none) | Start, or bring the running Lifeboat's sidebar forward. |
| `--background` | Start with only the tray icon. This is what "Start Lifeboat when I sign in" runs. |
| `--link -- "<address>"` | Route a link. This is what Windows runs when Lifeboat is the default browser. After `--` nothing is read as a switch. Only absolute http and https addresses are taken. |
| `--register` | Write the per-user registrations (below) and exit. The installer runs it. Exit code 0 or 1. |
| `--unregister` | Remove every registration, including start at sign-in, and exit. The uninstaller runs it. |
| `--quit` | Ask the running Lifeboat to stop, wait until it has (15 seconds at most), exit 0; exit 1 if it did not stop. The installer runs it before replacing files. |

If Lifeboat is not running when a link arrives, that process becomes the running one and opens the
link. If a Lifeboat is running but does not answer (it is hung, or shutting down), the link is
opened directly in the first installed browser, so a click is never lost.

Data is in `%LOCALAPPDATA%\Lifeboat`: `lifeboat.json` (the document, same format as the Mac app and
the backup file), `lifeboat.json.bak`, `archive.sqlite`, `shell.json` (this PC's window places),
`pairing.json`, `device.json`, `Backups\` (one copy a day, the last 7) and `errors.log` (written
only when something failed; nothing is ever sent anywhere).

## Publish

```
dotnet publish src/Lifeboat.App -p:PublishProfile=win-x64
dotnet publish src/Lifeboat.App -p:PublishProfile=win-arm64
```

Each writes exactly two self-contained single-file executables to `publish/win-x64/` or
`publish/win-arm64/`: `Lifeboat.exe` (about 74 MB) and `lifeboat-host.exe` (about 42 MB). No .NET
runtime is needed on the target PC. Both must stay in the same folder: the app looks for the host
beside itself and writes that path into the browsers' native messaging manifest. Publishing works
from macOS as well.

## Install

Build the installer on Windows with Inno Setup 6.3 or later, after publishing:

```
iscc /DAppVersion=1.0.0 /DArch=x64   installer\Lifeboat.iss
iscc /DAppVersion=1.0.0 /DArch=arm64 installer\Lifeboat.iss
```

The result is `installer\Output\Lifeboat-1.0.0-<arch>-setup.exe`. It installs for the current user
only into `%LOCALAPPDATA%\Programs\Lifeboat`, never asks for administrator rights, adds a Start
menu shortcut (a desktop shortcut on request) and runs `Lifeboat.exe --register`. An update first
runs `Lifeboat.exe --quit`. Uninstalling runs `--quit` and `--unregister` and leaves
`%LOCALAPPDATA%\Lifeboat` (the user's data) alone. The binaries are not code-signed: Windows
SmartScreen will warn until they are.

Without the installer: copy the two executables into one folder and run `Lifeboat.exe`. It writes
the pairing registration itself at each start, and the browser registration when "Make default"
is pressed.

What `--register` writes, all under `HKEY_CURRENT_USER` (`SystemRegistration`):

- `Software\Clients\StartMenuInternet\Lifeboat` with `Capabilities` (`URLAssociations` http and
  https → `LifeboatURL`), `Software\Classes\LifeboatURL` (open command
  `"…\Lifeboat.exe" --link -- "%1"`) and `Software\RegisteredApplications\Lifeboat`. This lists
  Lifeboat under Settings > Apps > Default apps. It does **not** make it the default.
- `com.lifeboat.host.json` beside `lifeboat-host.exe`, allowing the extension id from
  `shared/schema/extension-id.json`, and for every installed Chromium browser that has a native
  messaging key, `Software\<vendor>\NativeMessagingHosts\com.lifeboat.host` pointing at it
  (`Google\Chrome`, which Chrome's Beta, Dev and Canary channels read as well, `Microsoft\Edge`,
  `BraveSoftware\Brave-Browser`, `Vivaldi`, `Chromium`).

Start at sign-in is a separate switch in settings: `Software\Microsoft\Windows\CurrentVersion\Run`,
value `Lifeboat` = `"…\Lifeboat.exe" --background`.

An extension loaded unpacked from another key has another id. Add it with the environment variable
`LIFEBOAT_EXTENSION_IDS` (ids separated by commas) or an `"extensionIds"` list in `shell.json`,
then start Lifeboat again.

## Continuous integration

`../.github/workflows/windows.yml` runs on `windows-latest` for changes under `windows/` or
`shared/`: restore, build (Release, warnings are errors), test, publish x64 and ARM64, compile
both installers, then a smoke test of the real thing: silent per-user install, check the registry
entries and the host manifest, start `Lifeboat.exe --background`, start it a second time (it must
hand over and exit), `--quit`, check that no `errors.log` was written, silent uninstall, check the
registrations are gone and the data folder is not. It uploads the installers, the executables and
the test results. **This workflow has never run**; expect to fix it on its first run.

## How Windows differs from the Mac

- There are no Apple Events. Lifeboat sees a browser's tabs only through the Lifeboat extension
  paired in that browser (E6). Until then the sidebar says so for that browser and offers the one
  action that fixes it. Opening links, choosing a profile, routing and the mini window work without
  the extension, through launch options.
- Safari does not exist here. A Space whose home is Safari (from a Mac's backup) is shown as
  "Safari is not installed on this PC." with a control to pick another browser.
- Windows does not let an app make itself the default browser. "Make default" registers Lifeboat
  and opens `ms-settings:defaultapps`; the user chooses Lifeboat there. The settings say so.
- Windows does not say which app a link came from. Lifeboat takes the app in front at the moment
  the link arrives (its executable name, for example `slack.exe`). That is right for a link the
  user clicks and wrong for a link an app opens from the background. The routing page says so.
- Replacing Ctrl+T needs a system-wide low-level keyboard hook. It is installed only while that
  option is on and looks at nothing but Ctrl+T while a connected browser is in front.
- Default shortcuts use Ctrl+Alt (command bar Ctrl+Alt+Space, sidebar Ctrl+Alt+S, copy address
  Ctrl+Alt+C, Markdown link Ctrl+Alt+Shift+C, previous tab Ctrl+Alt+P, mini window Ctrl+Alt+N).
  Combinations Windows keeps for itself are refused, and a combination another app already holds
  is reported in settings beside the command.
- Opera has no native messaging key in the pairing protocol, so it cannot pair; links and mini
  windows still work there, and its profiles cannot be targeted.
- A docked sidebar is a separate window placed against the browser window (`SetWinEventHook`
  follows moves). It is hidden while no window of a connected browser is open; asking for it then
  shows a notice that says why.

## Not verified on a Windows machine

Nothing in `Lifeboat.App` has run. In particular, unknown until someone looks:

- How the Fluent theme (`ThemeMode`) draws the dialogs, and whether every view lays out as meant
  at 100 %, 150 % and 200 % scaling and in the four contrast themes.
- The acrylic backdrop of the sidebar and command bar together with `WindowChrome`, their rounded
  corners, and the fallback to a solid fill on Windows 10.
- The docked sidebar's z-order beside a real browser, on a second monitor with another scaling,
  and with a maximised browser window.
- `RegisterHotKey` conflicts with real apps, the Ctrl+T hook in real Chrome and Edge, and
  recording a shortcut in settings.
- Narrator: names are set on every control (a test checks it), but what Narrator actually reads,
  especially for the command bar's result list while focus stays in the text box, is unheard.
- Drag and drop in the sidebar, the two-finger swipe (`WM_MOUSEHWHEEL`), the tray icon's menu and
  balloon.
- The registry keys and folders in `WindowsBrowserCatalog`, `--window-size` and
  `--window-position` on an `--app` window, finding a mini window with `EnumWindows`.
- `NamedPipePairingListener` on a real Windows pipe, and `lifeboat-host.exe` started by a real
  browser.
- Where Arc for Windows keeps `StorableSidebar.json` (`ArcSidebarLocator`); the user can always
  choose the file.
- The Inno Setup script and the workflow have never been compiled or run.

## Manual smoke test on a real Windows machine

Use Windows 11 (and repeat sections 0, 4 and 7 on Windows 10 22H2). Install Chrome and Edge. Build
the extension (`npm run build` in `../extension`, then load `dist/chrome` unpacked in both
browsers; see `../extension/README.md`). Tick each line; anything that does not behave as written
is a bug.

### 0. Install and first look

- [ ] The installer runs without a UAC prompt and finishes with the note about the default browser.
- [ ] `%LOCALAPPDATA%\Programs\Lifeboat` holds `Lifeboat.exe`, `lifeboat-host.exe` and
      `com.lifeboat.host.json`.
- [ ] Lifeboat appears under Settings > Apps > Default apps.
- [ ] Starting Lifeboat shows a tray icon. Left click shows and hides the sidebar; right click
      shows the menu (sidebar, command bar, mini window, archive, link routing, settings, quit).
- [ ] Starting `Lifeboat.exe` a second time does not create a second tray icon; the sidebar comes
      forward.
- [ ] Windows in dark mode: every Lifeboat window is dark. Switch to light: they follow at once.
- [ ] Turn on a contrast theme: text, focus rectangles and the selected row are clearly visible,
      and no acrylic is drawn.
- [ ] Settings > Accessibility > Visual effects > Animation effects off: the command bar appears
      without a fade.
- [ ] With Narrator on, Tab through the sidebar and through every page of settings: every control
      is announced with a name.
- [ ] Every screen can be worked without the mouse (Tab, arrows, Enter, Space, Esc, F2, Delete,
      the Shift+F10 menu on sidebar rows).

### F1. Setup and browser connection

- [ ] First launch shows setup listing Chrome and Edge as found, with Chrome's and Edge's profiles
      by the names the browsers show, and browsers that are not installed as "not installed".
- [ ] "Start at sign-in" is offered once. With it on, sign out and in: only the tray icon appears.
- [ ] *Scenario 1.* Chrome and Edge both running with open windows and the extension installed in
      both: finish setup, confirm pairing once per browser. The sidebar lists every open tab from
      both browsers within 2 seconds.
- [ ] *Scenario 2.* Decline the pairing confirmation for Chrome (the Windows counterpart of
      refusing access), then open the sidebar: one message explains the problem and one button
      ("Pair again") fixes it. Remove the extension from Edge: the message for Edge says the
      extension is needed. (This build knows no store page for the extension and says so when the
      button is pressed.)
- [ ] *Scenario 3.* Quit Edge and open it again: its tab list is correct again within 5 seconds
      with no prompt.
- [ ] *Scenario 4.* On a PC with only Edge: Chrome is shown as not installed and setup completes
      with Edge alone.
- [ ] Settings > Browsers: disconnect Chrome and connect it again. No Space, pin or favorite is
      lost.
- [ ] Nothing asks for the keyboard hook, docking or the default browser until that feature is
      switched on.

### F2. Arc import

- [ ] Setup or Settings > Data > "Import from Arc…": if Arc for Windows is installed its sidebar
      file is found; otherwise "Choose a file…" accepts a real `StorableSidebar.json` or
      `..\shared\fixtures\arc\acceptance-3-spaces-40-pins.json`.
- [ ] If Arc is running, Lifeboat asks to quit it first.
- [ ] *Scenario 1.* The preview states the counts of Spaces, folders, pinned tabs and favorites
      (for a real Arc with 3 Spaces and 40 pins: "3 Spaces, 40 pinned tabs"). Untick one Space,
      choose a home browser for the others, Import. The sidebar shows the same Spaces, folder
      nesting and order. No tab was opened.
- [ ] The summary names what could not be imported (unpinned tabs, Easels, Boosts, split views).
- [ ] *Scenario 2.* Import the same file again: nothing is duplicated. Add 2 pins in Arc (or use
      `acceptance-3-spaces-40-pins-plus-2.json`), import again: exactly 2 new items.
- [ ] *Scenario 3.* Choose a damaged file (`damaged-truncated.json` and the other `damaged-*`
      fixtures): the message names the part that failed and the sidebar is unchanged.

### F3. Spaces

- [ ] Create, rename, recolour, set an icon for, reorder and delete Spaces from the sidebar's Space
      switcher and the Space editor. The sidebar's tint follows the Space's colour.
- [ ] *Scenario 1.* Spaces "Work" (Chrome) and "Home" (Edge) with open tabs: switch to Home. Edge's
      window comes forward and the sidebar lists only Home's tabs.
- [ ] *Scenario 2.* Tie Work to the Chrome profile "Company". Click a pinned tab in Work: it opens
      in a Chrome window of the profile "Company".
- [ ] *Scenario 3.* Delete a Space with 12 open tabs and choose Undo within 10 seconds: the Space
      and its 12 tabs are back. Delete again and wait: the tabs are in the archive.
- [ ] *Scenario 4.* Give a Space the home browser Opera (or import a Mac backup with a Safari
      Space): no profile choice is offered and a note says why.
- [ ] Switch Space by click, Ctrl+Alt+] and Ctrl+Alt+[, Ctrl+Alt+1 to 9, Ctrl+Tab in the sidebar,
      and a two-finger sideways swipe on the sidebar (one swipe, one Space).
- [ ] Quit Lifeboat and the browsers, start again: the Spaces are as they were, and a Space's tabs
      reopen only when it is entered.

### F4. Sidebar

- [ ] Three zones: Favorites (icon grid, at most 12, the same in every Space), Pinned (with
      folders), Open; a divider with Clear between Pinned and Open. The active tab is marked.
- [ ] *Scenario 1.* Click the closed pinned item "Mail": one tab opens at its address in the
      Space's browser. Go to another tab and click "Mail" again: the browser switches to that same
      tab; no second tab.
- [ ] *Scenario 2.* Drag an open tab above the divider: it is pinned, and Clear no longer removes
      it. Drag it back below: unpinned. Drag a tab onto a folder: filed.
- [ ] *Scenario 3.* Dock the sidebar right (command bar: "Dock the sidebar to the right"). Move,
      resize, maximise, restore and minimise the browser window, and drag it to a second monitor:
      the sidebar stays attached to the same edge, with the same height, and is covered together
      with the browser when another app comes in front. Repeat docked left. Float it again: it
      returns to where it was left.
- [ ] *Scenario 4.* Navigate a pinned item's tab to another site: a return control appears on its
      row; pressing it loads the pinned address.
- [ ] Close a pinned item's tab in the browser: the item stays, shown as closed.
- [ ] Create a folder, nest folders 3 deep (a 4th level is refused), collapse and expand with Left
      and Right, rename with F2; the custom name of a page survives its title changing.
- [ ] Clear archives every open tab of the Space except the active one. Undo brings them back.
- [ ] Ctrl+Alt+S shows and hides the sidebar from any app. Esc hides a floating sidebar.
- [ ] With the sidebar docked and every browser window closed, press Ctrl+Alt+S: a notice says
      why nothing appears.
- [ ] Open 500 tabs (a script, or a Space restored from a backup): scrolling and typing a rename
      stay responsive.

### F5. Mini window

- [ ] Settings > Mini window shows, while Lifeboat is not the default browser, that outside links
      cannot be caught, with "Make default". The text says that Windows does not allow an app to
      set this by itself. The button opens Settings > Default apps; choose Lifeboat for HTTP and
      HTTPS (or "Set default"). Back in Lifeboat the block is gone.
- [ ] *Scenario 1.* Lifeboat is the default browser and no rule matches: click a link in Slack,
      Teams or Outlook. A small Chrome/Edge window without tab strip and address bar shows the
      page within about a second, signed in as that browser is, and no Space gains a tab.
- [ ] The same with the mini-window browser not running: it is started and the link opens.
- [ ] *Scenario 2.* With a mini window showing an article, press Ctrl+Alt+O (or Settings > Mini
      window > "Open in a Space…") and pick Work: the page is an open tab in Work and the mini
      window closes.
- [ ] Ctrl+Alt+N opens the command bar in mini-window mode; an address or search typed there opens
      in a new mini window.
- [ ] *Scenario 3.* Set the idle period to "After 1 hour" (the default is 6 hours), leave a mini
      window untouched for that long (the check runs about once a minute): it closes and its page
      is at the top of the archive.
- [ ] Switch "Open links from other apps in a mini window" off: an outside link opens as a tab in
      the active Space.

### F6. Link routing

- [ ] Settings > Link routing: add rules of each match type (contains, starts with, host is, host
      ends with, regular expression), with and without a source app; reorder by dragging a rule
      onto another and with the arrow buttons; switch one off. An invalid regular expression is
      refused with a reason.
- [ ] Destinations offered: a Space, a browser, a Chrome/Edge profile, the mini window. No profile
      is offered for Opera.
- [ ] *Scenario 1.* Rule "host is zoom.us → Work": click a Zoom link in the Calendar app. It opens
      as a tab in Work's window and no mini window appears.
- [ ] *Scenario 2.* Rule A "contains github.com/acme → Work" above rule B "host is github.com →
      Home": a link to github.com/acme/app opens in Work. Swap the rules: it opens in Home.
- [ ] *Scenario 3.* Rule "links from slack.exe → Chrome profile Company": click a link in Slack
      while an Edge window was the last browser used. It opens in a Chrome window of "Company".
- [ ] *Scenario 4.* Paste an address no rule matches into the test field: it shows the fallback
      destination. Paste one that matches: it names the rule.
- [ ] The page states the limit: the source app is the app in front when the link arrives.
- [ ] Restore an archive entry whose address matches a rule: the rule decides where it opens.

### F7. Command bar and quick keys

- [ ] Ctrl+Alt+Space opens a centred panel over any app, on the monitor the pointer is on, with
      the keyboard in its text box. Esc closes it and the app that was in front has the keyboard
      again. Clicking elsewhere closes it.
- [ ] Results appear in this order: open tabs of every Space and browser, favorites and pinned
      items, archive entries, actions, then "Open address" or "Search the web". Typing stays
      instant with 500 tabs.
- [ ] *Scenario 1.* A tab titled "Q3 budget" is open in another Space: type "q3 bud", Enter. That
      Space becomes active and the tab is focused.
- [ ] Type an address, Enter: a tab opens in the current Space. Alt+Enter: it opens in a mini
      window.
- [ ] Every command is there: switch Space, new Space, pin, unpin, Clear, show or hide the sidebar,
      dock and float, open the archive, link routing, settings.
- [ ] *Scenario 2.* Settings > General: switch on "Open the command bar instead of a new tab
      (Ctrl+T) in connected browsers" and read the note about the keyboard hook. With
      Chrome in front press Ctrl+T: the command bar opens and Chrome opens no tab. With Notepad in
      front Ctrl+T does what Notepad does. Switch it off: Ctrl+T opens a tab in Chrome again.
- [ ] *Scenario 3.* With Edge in front on any page, press Ctrl+Alt+C: the clipboard holds that
      page's address. Ctrl+Alt+Shift+C: a Markdown link. Ctrl+Alt+P: the previously used tab.
- [ ] Settings > Shortcuts: press "Change" on a command and press a new combination; it works at
      once. Choose one another command has: the conflict is named and nothing changes. Choose
      Alt+F4: refused. Reset restores the default. A combination another app holds is reported.

### F8. Auto-archive

- [ ] Space editor: the archive period offers 12 hours (default), 24 hours, 7 days, 30 days, never.
- [ ] *Scenarios 1 and 2.* Set a Space to 12 hours and leave tabs unviewed for that long (or run
      "Archive idle tabs now" from the command bar after moving the clock forward): unviewed tabs
      are closed and appear at the top of the archive; pinned items, favorites and the active tab
      of each window stay open.
- [ ] Close a tab by hand in the browser, and use Clear: both enter the archive.
- [ ] Ctrl+Alt+Y opens the archive. Search finds entries by title and address; the Space filter
      narrows them. Each entry shows title, address, Space, browser and time.
- [ ] *Scenario 3.* Restore an entry: it opens as an open tab in its original Space.
- [ ] "Clear archive…" asks for confirmation; Cancel changes nothing.
- [ ] Settings > Data: archive entries are kept for 30 days (default), 90 days, a year or forever.

### F9. Backup and transfer file

- [ ] *Scenario 1.* With 4 Spaces, Settings > Data > "Export a backup file…" (once with and once
      without the archive). On a second PC (or after renaming `%LOCALAPPDATA%\Lifeboat`), import
      with Replace: the preview says what will change, and afterwards the same 4 Spaces, items and
      rules are there.
- [ ] *Scenario 2.* Import the same file with Merge: every item that exists on both sides appears
      once. Undo in the sidebar takes the whole import back.
- [ ] *Scenario 3.* Import the file in the Lifeboat extension (its settings): its side panel shows
      the same Spaces and pinned items. Import a file exported by the extension or by the Mac app
      here.
- [ ] `%LOCALAPPDATA%\Lifeboat\Backups` gains one file a day and never holds more than 7.
- [ ] A file from a newer version (`..\shared\fixtures\backup\newer-version.lifeboat.json`) is
      refused with a clear message and nothing changes.

### E6. Pairing

- [ ] With the extension installed, starting Lifeboat shows one confirmation per browser profile;
      after confirming, Settings > Pairing lists the browser as paired.
- [ ] *Scenario 1.* Open a tab in Chrome: it appears in the sidebar at once.
- [ ] The sidebar gains what only the extension sees: playing tabs with media controls, tab
      groups, Split View and Boost commands.
- [ ] *Scenario 2.* Quit Lifeboat: the extension's side panel still works with the same data.
      Start Lifeboat: it pairs again with no prompt.
- [ ] *Scenario 3.* Remove the extension: the sidebar says that Lifeboat cannot see that browser's
      tabs, offers getting the extension, and no Space, pin or archive entry is lost.
- [ ] "Unpair" in settings, then "Pair again": one confirmation, as the first time.

### Uninstall

- [ ] Uninstall from Settings > Apps while Lifeboat is running: it stops by itself, the program
      folder is gone, Lifeboat is no longer under Default apps, the `NativeMessagingHosts` keys and
      the Run value are gone, and `%LOCALAPPDATA%\Lifeboat` is still there.
