# BrowserDrivers

The real browser drivers for the Lifeboat Mac app: one for the Chromium family, one for Safari.
Both implement `BrowserDriver` from the `BrowserDriverKit` target next door and talk to the browser
through Apple Events, from inside the process (no `osascript`).

Tests live in `Tests/BrowserDriversTests`.

## Build and test

Full Xcode is needed (Swift 6, Swift Testing). `xcode-select` may point at the Command Line Tools,
so name Xcode explicitly:

```sh
cd apple/Packages/BrowserDrivers
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

The default test run starts no browser, sends no Apple Event to any application and can show no
consent prompt. Browsers are replaced by canned replies behind the `ScriptRunner` protocol.

Two groups of tests touch something real:

- **Compile only, always on.** Every script the drivers generate is compiled against the scripting
  dictionary of each supported browser that is installed (skipped for the ones that are not).
  Compiling reads the dictionary from the application bundle and sends nothing.
- **Live, off by default.** Read-only requests to the running Chrome and Safari:

  ```sh
  LIFEBOAT_LIVE=1 DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter LiveBrowserTests
  ```

  They never ask for Automation consent. If the process running the tests does not already have
  it, they fail saying so and send nothing. They print counts, never a title or an address.

`swift build` prints one warning, "found 1 file(s) which are unhandled", about this README.
Adding `exclude: ["README.md"]` to the `BrowserDrivers` target in `Package.swift` removes it.

## Use

There is nothing to run on its own: this is a library. The app creates one catalogue and keeps it.

```swift
import BrowserDrivers   // re-exports BrowserDriverKit

let catalog = BrowserCatalog()                      // every supported browser, the real system
let installed = catalog.installedBrowsers()         // [BrowserDescriptor], catalogue order
guard let chrome = catalog.driver(for: .chrome) else { return }

switch await chrome.accessStatus() {                // never shows a prompt
case .notDetermined: _ = await chrome.requestAccess()   // the only call that does
case .denied: open(SystemSettingsPane.automation.url)
default: break
}

let snapshot = try await chrome.snapshot()          // one script, whatever the number of tabs
for await event in chrome.events() { ... }          // polls only while somebody listens
try await chrome.open(OpenRequest(url: url, profile: "Profile 1", placement: .miniWindow(frame: nil)))
```

`catalog.driver(for:)` returns the same object every time. Keep using that one: it holds the
event stream, the remembered consent and what is known about windows.

For the docked sidebar, `AXWindowFollower` reports the frame of a browser window as it moves
(`FakeWindowFollower` in tests). It reports frames and owns no panel.

## What is where

| File | What |
| --- | --- |
| `BrowserCatalogEntry.swift` | The table of supported browsers, `DriverTiming`, `DriverEnvironment` |
| `BrowserCatalog.swift` | Installed browsers, one driver each, default browser, System Settings panes |
| `ChromiumDriver.swift`, `ChromiumScripts.swift`, `ChromiumSnapshotParser.swift`, `ChromiumProfiles.swift` | The Chromium family |
| `SafariDriver.swift`, `SafariScripts.swift`, `SafariSnapshotParser.swift`, `SafariPrivateWindowMarkers.swift` | Safari and Safari Technology Preview |
| `ScriptRunner.swift`, `AppleScriptRunner.swift` | The script runner protocol and the real one |
| `AutomationPermission.swift`, `DriverErrorMapping.swift` | Consent, and Apple Event errors as `DriverError` |
| `BrowserWorkspace.swift` | Everything asked of macOS apart from Apple Events, behind a protocol |
| `DriverCore.swift`, `PollingEventHub.swift`, `Locked.swift` | Shared by both drivers (internal) |
| `WindowFollower.swift`, `AXWindowFollower.swift` | The Accessibility window follower and its fake |

## Things to know before changing anything

- **A new Chromium-family browser is one row** in `BrowserCatalogEntry.all`. Claim `profiles` and
  `chromelessMiniWindow` only once `--profile-directory` and `--app` have been seen to work in it
  (Opera claims neither for that reason).
- **Nothing is sent to a browser without consent.** Every request checks consent first and only
  `requestAccess()` can bring up the system prompt. Keep it that way: a prompt that appears because
  a poll ran is a bug.
- **Private windows.** Chromium reports them (`mode` of a window) and the snapshot script asks for
  the content of ordinary windows only. Safari's dictionary does not report them at all. Safari
  private windows are recognised by the marker Safari puts in the window title, in every
  localisation Safari ships, inside the script before a window's tabs are read and again in Swift.
  This is a heuristic and has not been confirmed against a real private window.
- **Safari tabs have no id.** `SafariTabTracker` derives ids from position, address and title. Its
  documentation lists the cases it cannot tell apart. Every Safari script that acts on a tab first
  checks that the tab at that position still shows the expected address.
- **No JavaScript through Apple Events, ever** (constitution 12), and no reading of page content.
- **AppleScript and threads.** `AppleScriptRunner` gives each runner its own thread and its own
  AppleScript instance (`OSALanguageInstance`), with its own active procedure. `NSAppleScript`
  shares one instance per process and mixes up results across threads; the default active
  procedure waits on an event queue and can hang on a background thread. Both were measured.
- **Mini windows and profiles go through the browser's command line**, because Apple Events can do
  neither. The driver then looks for the new window in the next snapshots and remembers it
  (`appWindowIDs`, `profile(of:)`). What it remembers ends when the browser quits.
