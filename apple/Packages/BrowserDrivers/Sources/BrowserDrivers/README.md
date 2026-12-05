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

Three groups of tests touch something real:

- **Compile only, always on.** Every script the drivers generate is compiled against the scripting
  dictionary of each supported browser that is installed (skipped for the ones that are not).
  Compiling reads the dictionary from the application bundle and sends nothing.
- **Live, off by default.** Drives the real Chrome and Safari on this Mac (about a minute and a half):

  ```sh
  LIFEBOAT_LIVE=1 DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter LiveBrowserTests
  ```

  The `chrome...` tests drive Chrome unless `LIFEBOAT_LIVE_CHROMIUM` names another Chromium-family
  catalogue id (`brave`, `edge`, `vivaldi`, `opera`, `chromium`...). Each browser's private window
  is opened with its own switch (`--incognito`, Edge `--inprivate`, Opera `--private`), and the
  mini-window and profile tests follow what the catalogue claims for that browser:

  ```sh
  LIFEBOAT_LIVE=1 LIFEBOAT_LIVE_CHROMIUM=brave DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
    swift test --filter LiveBrowserTests/chrome
  ```

  Apple Events go to a browser by bundle identifier. Do not run the live suite while another copy
  of the same browser runs on its own profile (the extension's `npm run e2e` with
  `LIFEBOAT_E2E_BROWSER`, for example): the events may reach that copy instead.

- **Live measurements, off by default.** Snapshot time, processor time per look and one minute of
  listening per browser (about four minutes):

  ```sh
  LIFEBOAT_LIVE=1 LIFEBOAT_LIVE_MEASURE=1 DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter LiveMeasurementTests
  ```

### What the live tests may and may not do

Those browsers hold their owner's windows and tabs. The live tests (`LiveBrowserTests.swift`,
helpers in `LiveSupport.swift`) keep to this:

- They never ask for Automation consent. Without it they fail saying so and send nothing. They
  never start a browser and never quit one.
- They act only on windows they opened themselves, at `example.com`, `example.org`, `example.net`
  and `127.0.0.1` addresses that carry a token unique to the run, and close every one of them,
  whatever happened in between.
- Each test ends by going through every script it sent and counting those that name a window or
  tab that was open before it started. The count must be 0 and is printed.
- Nothing about any other window is printed or put in an expectation: counts and timings only. A
  failed expectation prints the values it was made of, so expectations are written over the run's
  own windows only (`LiveSession.wait` and `look` return nothing else).
- A test that needs something this session cannot have is skipped with the reason, not passed
  (`--profile-directory` needs the list of existing profiles, which needs Chrome's `Local State`).

Opening a window unavoidably shows it to whoever is at the Mac, and Chrome comes to the front when
it does (see below). The tests hand the keyboard back to the application that had it.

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
`startFollowing` delivers events on the main actor with no task hop, samples the window frame by
frame while it is dragged or resized (Accessibility's own notifications are coalesced during a
drag), and its handle can move and resize the browser's standard windows so the sidebar can make
room for itself. Idle, it costs nothing: no display link runs until the window moves or the left
button goes down on its title bar or an edge.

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
| `LiveWindowTracking.swift` | Sampling a moving window at the display's refresh rate (window server first, Accessibility as fallback), stopping once it is still |

## What the real browsers showed (Chrome 158, Safari 27.0.1, macOS 27)

Each of these is held by a unit test and, where it can be driven, by a live test.

- **One Apple Event costs about 14 ms** to either browser, so the number of events is what a
  snapshot costs. Chrome's snapshot is 12 events whatever is open (about 160 ms). Safari's read
  each window separately (about 110 ms per window); it now reads all windows at once, 8 events
  (about 100 ms), and goes window by window only when a private-looking window is open.
- **Checking names against the private-browsing markers** took about 9 ms of processor time per
  Safari window per look in AppleScript. The script now rules out an ordinary name in one
  operation (`SafariPrivateWindowMarkers.needles`); about 1.5 ms per window is left.
- **Safari keeps a closed window** in its list for a while, without tabs: `exists window id N`
  stays true. Every Safari script that names a window checks that it still has tabs
  (`SafariScripts.guardWindow`), so a closed window is reported as gone.
- **Only listed windows can be acted on.** Every Chromium script that names a window checks that
  it is an ordinary one (`ChromiumScripts.guardWindow`), so an Incognito window cannot be moved,
  focused, filled or closed even with its id in hand. The Safari driver refuses a window it does
  not list before sending anything.
- **A window that appears while a link is being opened** is only taken for the requested one if
  its address could be where that link led (`AddressMatch.couldBeRedirect`): a window the user
  opens at that moment is not adopted and resized as the mini window.
- **The system's list of running applications leaves Safari out for under a millisecond** now and
  then while its windows close, although Safari runs on. `ProcessPresence` asks the kernel before
  a browser that was running is called gone. For the same reason a consent check that answers
  "no such application" for a running browser is put once more.
- **Chrome brings itself forward for every new window** (about 8 ms after `make new window`),
  whatever `activate` says. Nothing in its dictionary makes a window without that. A new tab in
  an existing window, and everything in Safari, stays in the background when asked to.
- **`--app=<url>` reaches the running Chrome** when Chrome's own program is run with it. The
  window answers to `mode` "normal" like any other; only the driver's memory says it is an app
  window. Chrome moves a new app window itself shortly after showing it; the driver's frame holds.
- **Several displays.** `set index of window to 1` followed by `activate` does not always put a
  window in front of one that is on another display, in either browser. `focus(tab:)` and
  `focus(window:)` then show the tab and bring the browser forward, but another window of the
  browser may keep the keyboard. Not fixed: Apple Events offer nothing else, and Accessibility
  (`AXRaise`) could not be tried in the session that found it.

### Brave 158, Edge 158, Vivaldi 8.3 and Opera 141 (fresh installs, macOS 27)

- **The dictionaries are Chrome's.** Same classes, properties, types and codes, with two
  differences that change nothing here: Opera's tab class code is `OpTb` (not `CrTb`), and Opera
  has no `execute`. Every script compiles against all four. Private windows (`--incognito`, Edge
  `--inprivate`, Opera `--private`) answer `mode` "incognito" in all four and are never listed.
- **Opera's `make new window` makes the window but fails to hand it back** ("AppleEvent handler
  failed", -10000). `ChromiumScripts.openWindow` catches that one error and takes the front-most
  ordinary window that was not there just before. Everything else works on that window.
- **Opera asks "Close this window?"** when a window of several tabs is closed by script (its own
  setting, on by default), and the window stays until somebody answers. The driver leaves that
  question to the user's setting; `close(window:)` reports success and the next snapshot shows
  whether the window went. The live tests close the other tabs first.
- **Brave 158 crashed three times** in the session that tested it (SIGSEGV, a null pointer in a
  Cocoa notification observer inside Brave's framework): once in a test copy driven by the
  extension's e2e suite, twice in the copy on its own profile, around scripted window closes; the
  last right after `close window` on a window of two tabs. Once before that, `close` of a private
  window of several tabs answered without error and left the window open; closing its tabs first
  worked. Not a driver fault, and not worked around: the live suite's clean-up closes the other
  tabs first, which also suits Opera.
- **Local State.** Vivaldi's and Opera's were readable (one profile each); in the session that
  checked, macOS refused to let the test process read Brave's and Edge's ("Operation not
  permitted"), so `profiles()` is empty for them there. `--profile-directory` worked in Vivaldi.
  Opera's Local State lists `Default` twice in `profiles_order` and gives it no name.

### Still not verified against a real browser

- **Safari private windows.** No private window can be opened without a click or a keystroke
  (nothing in Safari's dictionary, its URL schemes, its services or its command line does it), so
  the marker Safari puts in a private window's title has still not been seen on a real one. What
  is verified: a window whose name starts with those words is left out of snapshots and events,
  the windows behind it are still read, and requests naming it are refused without being sent.
  A page whose own title starts with the marker is hidden too; that errs towards hiding.
- **`--profile-directory` and `profiles()`** against a real `Local State` in Chrome, Brave and Edge
  (verified in Vivaldi only), quit and relaunch, a cold start, Chromium itself, `--profile-directory`
  and `--app` in Opera (not claimed), and the Accessibility window follower.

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
  localisation Safari ships, inside the script before any tab is read and again in Swift.
  This is a heuristic and has not been confirmed against a real private window (see above).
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
