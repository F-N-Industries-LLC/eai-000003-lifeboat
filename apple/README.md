# Lifeboat for Mac

The native Mac app: Swift 6, SwiftUI in AppKit windows and panels, macOS 14 and later. It sits
beside the browsers you already use and never shows a web page itself.

| Folder | What it is |
| --- | --- |
| `App/` | The app target (`main.swift`, and the Shortcuts actions in `ShortcutsIntents.swift`), the `lifeboat-host` native messaging host (`App/NativeHost`), and the tests of the built app. |
| `Packages/LifeboatCore/` | Everything Lifeboat knows and does: the model, storage, Arc and other imports, backup, routing, the archive, the command bar, pairing, `lifeboat://` links. No AppKit. |
| `Packages/BrowserDrivers/` | The browser drivers (Chromium family and Safari, through Apple Events) and the fake driver the tests use. |
| `Packages/LifeboatUI/` | Every window and panel: sidebar (with compact mode, folder preview, Space drawer, guide), command bar (with Open With), recent-tab picker, archive, setup, settings, the import windows, the mini window's bar, menus, hot keys, the ⌘T event tap, edge reveal, the update check, demo mode and the snapshot harness. |
| `SafariExtension/` | The Safari web extension's native wrapper (an app extension inside Lifeboat.app). |
| `project.yml` | The Xcode project, for XcodeGen. `Lifeboat.xcodeproj` is generated from it; never edit the project by hand. |
| `scripts/` | `build.sh`, `test.sh`, `package.sh` and `live-smoke.sh`. |

## Build

Needs Xcode (the scripts use `/Applications/Xcode.app` when `xcode-select` points at the Command
Line Tools), XcodeGen (`brew install xcodegen`) and the Safari build of the extension:

```sh
(cd extension && npm ci && npm run build:safari)
apple/scripts/build.sh            # apple/build/Build/Products/Debug/Lifeboat.app
CONFIGURATION=Release CODE_SIGN_IDENTITY="Developer ID Application: …" DEVELOPMENT_TEAM=… apple/scripts/build.sh
LIFEBOAT_UPDATE_FEED_URL=https://api.github.com/repos/<owner>/<repo>/releases/latest apple/scripts/build.sh
```

The update check's feed is the Info.plist key `LifeboatUpdateFeedURL`. The value kept in
`project.yml` is the placeholder `https://api.github.com/repos/OWNER/REPOSITORY/releases/latest`,
with which the app makes no request at all; a release build passes the real feed as above.

## Package

```sh
apple/scripts/package.sh          # Release build, ad-hoc signature, apple/build/dist/Lifeboat.dmg
CODE_SIGN_IDENTITY="Developer ID Application: <name> (<team>)" DEVELOPMENT_TEAM=<team> \
  NOTARY_KEYCHAIN_PROFILE=<profile> apple/scripts/package.sh   # signed and notarized
```

The image holds `Lifeboat.app` and a link to `/Applications`, and is made with `hdiutil` only.
Notarization runs only with a Developer ID identity and credentials (`NOTARY_KEYCHAIN_PROFILE`,
or `NOTARY_APPLE_ID`, `NOTARY_TEAM_ID` and `NOTARY_PASSWORD`); without them the script says what
to supply. Unless `--no-verify` is given, the script then mounts the image, checks the signature
of the app inside it, and starts that app in demo mode to draw one scene.

## Test

```sh
apple/scripts/test.sh             # swift test in every package; idle CPU and the 50 ms keystroke budget (LIFEBOAT_MEASURE_KEYSTROKE=1) measured alone; then the built app's own tests
apple/scripts/test.sh --packages
apple/scripts/test.sh --app
```

The default run starts no browser, sends no Apple Event, creates no event tap, registers no login
item and makes no network request. Tests against the real browsers are opt-in with
`LIFEBOAT_LIVE=1` (see `Packages/BrowserDrivers/Sources/BrowserDrivers/README.md`).

### The live smoke run

```sh
apple/scripts/build.sh && LIFEBOAT_LIVE=1 apple/scripts/live-smoke.sh
```

For someone at the Mac, never part of `test.sh`. It starts the real app with a temporary data
folder of its own (`--data-directory`, so the user's Lifeboat data is never touched and nothing is
written outside that folder), waits while the person finishes setup with Chrome and Safari and
answers macOS's prompts, then drives it only through `lifeboat://` links: four links that must be
refused with nothing changed (`space.delete`, `sidebar.clear`, a `javascript:` address, an unknown
Space), three harmless commands (sidebar shown and hidden, the guide), and two pages at
example.com and example.org, each in a new mini window. It reads from the browsers only how many
windows show this run's marker, closes exactly those windows at the end whatever happened, keeps
every Apple Event under 5 s inside a 10 s process limit, and prints a PASS/FAIL report with
Lifeboat's own diagnostics log (which holds no addresses or titles).

## Run

```sh
open apple/build/Build/Products/Debug/Lifeboat.app                          # the real app
apple/build/Build/Products/Debug/Lifeboat.app/Contents/MacOS/Lifeboat --demo  # pretend browsers, invented data
apple/build/Build/Products/Debug/Lifeboat.app/Contents/MacOS/Lifeboat --data-directory /tmp/lifeboat-try  # real browsers, own data folder
apple/build/Build/Products/Debug/Lifeboat.app/Contents/MacOS/Lifeboat --demo --snapshot <folder> [--only setup-,settings-]
```

The first launch shows setup. Everything after it is in the menu bar's life ring and in Settings.

The marketing pictures are one snapshot run: `Lifeboat --demo --snapshot marketing/captures/mac`
writes every scene in light and dark at twice the point size, and `manifest.json` with one line
per picture. Docking is shown beside the demo's stand-in window, which says on itself that it
stands in for a browser.

### Links and Shortcuts (build document X4)

`lifeboat://open?url=…&space=…&browser=…&profile=…&mini=1`, `lifeboat://space/<name or id>` and
`lifeboat://command/<id>` are registered in Info.plist and handled by `model.urlArrived`. Only the
commands in `shared/schema/README.md` run this way; anything that could destroy something is
refused with no side effect. The Shortcuts actions **Open in Space** and **Switch Space** are App
Intents in `App/Sources/ShortcutsIntents.swift`; they call `LifeboatShortcutsActions`, which acts
only on the running app's own data (never the demo's).

## Accessibility and performance

- Every control has a VoiceOver label (rows read their title, Space, browser and state; icon
  buttons say what they do) and button or selected traits; rows offer named actions (Rename,
  Move up, Move down, Pin, Close tab, Delete folder). SwiftUI's accessibility tree cannot be read
  from inside a test without Accessibility consent, so the tests read the labels from the model's
  rows and the visible words through Vision text recognition.
- Keyboard: the sidebar list (arrows, Return, Option-arrows to move, ⌘E rename, ⌘⌫ close, Escape
  clears a selection or closes the Space drawer), the Space drawer (Tab, Return, Option-arrows),
  the command bar and Open With (arrows, Return, Option-Return, Escape), the recent-tab picker
  (the shortcut, arrows, Tab, Return, Escape), the pickers (digits), settings and setup (standard
  controls, reachable with Full Keyboard Access).
- Light and dark, Increase Contrast (outlines and stronger ink), Reduce Motion (fades instead of
  slides), and the sidebar's own text size (Small to Larger) that scales rows and type together.
- Measured on this Mac (`swift test --filter "PerformanceTests|fiveHundredTabs|noTypingLag"` in
  `Packages/LifeboatUI`, with `LIFEBOAT_MEASURE_IDLE=1` for idle CPU): the sidebar with 511 open
  tabs draws in 18 ms (best of 5; first draw 23 ms), the icons-only sidebar in 6 ms; the slowest
  command-bar keystroke with 511 tabs is under 1 ms on the main thread; idle in demo mode with the
  sidebar open, 0.02 % CPU over 10 s.

## Acceptance scenarios and the tests that cover them (constitution 15)

Every scenario runs against the fake drivers on every `test.sh`. The UI tests drive the real
windows, controllers and model of the app (`Packages/LifeboatUI/Tests/LifeboatUITests`); the core
tests drive the model alone (`Packages/LifeboatCore/Tests/LifeboatCoreTests`). Test names are
the `@Test` titles.

| Scenario (build document) | UI test (LifeboatUITests) | Core test (LifeboatCoreTests) |
| --- | --- | --- |
| **F1.1** Chrome and Safari running; setup finished with access to both: every open tab listed within 2 s | AcceptanceF1Tests "finishing setup with both browsers lists every open tab from both within 2 seconds" | AcceptanceF1Tests "Given Chrome and Safari are both running…" |
| **F1.2** Access to Chrome refused: one message and a button that opens the System Settings pane | AcceptanceF1Tests "with access to Chrome refused, the sidebar explains it once and its button opens Automation settings" | AcceptanceF1Tests "Given the user refused access to Chrome…" |
| **F1.3** Safari quits and reopens: tab list correct again within 5 s, no prompt | AcceptanceF1Tests "when Safari quits and reopens, its tabs are listed again within 5 seconds with no prompt" | AcceptanceF1Tests "Given Lifeboat is running, when Safari quits and reopens…" |
| **F1.4** Only Safari installed: Chrome shown as not installed, setup completes with Safari | AcceptanceF1Tests "with only Safari installed, setup shows Chrome as not installed and completes with Safari" | AcceptanceF1Tests "Given only Safari is installed…" |
| **F2.1** Arc with 3 Spaces and 40 pins: preview reads "3 Spaces, 40 pinned tabs"; same Spaces, nesting and order after | AcceptanceF2Tests "the preview reads “3 Spaces, 40 pinned tabs” and the sidebar then shows the same Spaces, nesting and order" | AcceptanceF2Tests "Given Arc is installed with 3 Spaces and 40 pinned tabs…" |
| **F2.2** Importing again after 2 pins added in Arc: exactly 2 new items | AcceptanceF2Tests "importing again after 2 pins were added in Arc adds exactly those 2" | AcceptanceF2Tests "Given an earlier import…" |
| **F2.3** Damaged file: data unchanged, message names the failing part | AcceptanceF2Tests "a damaged file changes nothing and the message names the part that failed" | AcceptanceF2Tests "Given a damaged file…" (every damaged fixture) |
| **F3.1** Work (Chrome), Home (Safari): switching to Home brings Safari's Home window forward, lists only Home's tabs | AcceptanceF3Tests "switching to a Space brings its browser window forward and lists only its tabs" | AcceptanceF3Tests "Given Spaces "Work" (Chrome) and "Home" (Safari)…" |
| **F3.2** Work tied to Chrome profile "Company": a pinned tab opens in a Company window | AcceptanceF3Tests "a pinned tab of a Space tied to a Chrome profile opens in a window of that profile" | AcceptanceF3Tests "Given Work is tied to the Chrome profile "Company"…" |
| **F3.3** Space with 12 open tabs deleted, Undo within 10 s: Space and 12 tabs back | AcceptanceF3Tests "deleting a Space with 12 open tabs and choosing Undo within 10 seconds brings back the Space and its tabs" | AcceptanceF3Tests "Given a Space with 12 open tabs…" |
| **F3.4** Safari Space settings: no profile choice, note that Safari profiles cannot be targeted | AcceptanceF3Tests "the editor of a Safari Space offers no profile and says Safari profiles cannot be targeted" | AcceptanceF3Tests "Given a Space whose home browser is Safari…" |
| **F4.1** Closed pinned "Mail" clicked: one tab opens; clicked again from another tab: switches to it | AcceptanceF4Tests "clicking a closed pinned item opens one tab; clicking it again from another tab switches back to that tab" | AcceptanceF4Tests "Given a closed pinned item "Mail"…" |
| **F4.2** Open tab dragged above the divider: pinned, Clear no longer removes it | AcceptanceF4Tests "an open tab dragged above the divider is pinned, and Clear no longer removes it" | AcceptanceF4Tests "Given an open tab, when it is dragged above the divider…" |
| **F4.3** Docked sidebar stays on the same edge as the browser window moves and resizes | AcceptanceF4Tests "a docked sidebar stays on the same edge of the browser window as it moves and resizes" (left and right) | AcceptanceF4Tests "Given the docked sidebar…" |
| **F4.4** Pinned item's tab on another site: the return control loads the pinned address | AcceptanceF4Tests "the return control takes a pinned item's tab back to its pinned address" | AcceptanceF4Tests "Given a pinned item whose tab has navigated to another site…" |
| **F5.1** Default browser, no rule: a Slack link shows a mini window within 1 s, no Space gains a tab | AcceptanceF5Tests "a link from Slack opens in a mini window within 1 second and no Space gains a tab" | AcceptanceF5Tests "Given Lifeboat is the default browser and no rule matches…" |
| **F5.2** Open in Space, Work: the page is an open tab in Work, the mini window closes | AcceptanceF5Tests "Open in Space, Work: the page becomes an open tab in Work and the mini window closes" | AcceptanceF5Tests "Given a mini window showing an article…" |
| **F5.3** Mini window untouched for 6 hours: closes, page in the archive | AcceptanceF5Tests "a mini window untouched for 6 hours closes and its page is in the archive" | AcceptanceF5Tests "Given a mini window left untouched for 6 hours…" |
| **F6.1** "host is zoom.us, open in Work": a Zoom link from Calendar opens in Work's window, no mini window | AcceptanceF6Tests "“host is zoom.us, open in Work”: a Zoom link from Calendar opens in Work's window, no mini window" | AcceptanceF6Tests "Given the rule "host is zoom.us, open in Work"…" |
| **F6.2** Rule A above rule B: github.com/acme/app opens in Work | AcceptanceF6Tests "rule A above rule B: github.com/acme/app opens in Work, after reordering by drag" | AcceptanceF6Tests "Given rule A … above rule B…" |
| **F6.3** "links from Slack open in Chrome profile Company" with Safari frontmost | AcceptanceF6Tests "“links from Slack open in Chrome profile Company” works while Safari is in front" | AcceptanceF6Tests "Given the rule "links from Slack open in Chrome profile Company"…" |
| **F6.4** Test field with an address no rule matches: shows the fallback | AcceptanceF6Tests "the test field shows the fallback for an address no rule matches" | AcceptanceF6Tests "Given the test field…" |
| **F7.1** "q3 bud" + Return: that Space becomes active and the tab is focused | AcceptanceF7Tests "typing “q3 bud” and pressing Return switches to the tab's Space and focuses the tab" | AcceptanceF7Tests "Given a tab titled "Q3 budget" open in another Space…" |
| **F7.2** Cmd+T option on, Chrome frontmost: Cmd+T opens the command bar, Chrome opens no tab | AcceptanceF7Tests "with the Cmd+T option on and Chrome in front, Cmd+T opens the command bar and Chrome opens no tab"; SystemIntegrationTests (the fail-safe when Lifeboat hangs) | AcceptanceF7Tests "Given the Cmd+T option is on and Chrome is frontmost…" |
| **F7.3** Safari frontmost, copy-address key: clipboard holds the page's address | AcceptanceF7Tests "with Safari in front, the copy-address key puts the page's address on the clipboard" | AcceptanceF7Tests "Given Safari is frontmost on any page…" |
| **F8.1** Space at 12 hours, tab last viewed 12 hours ago: closed, at the top of the archive | AcceptanceF8Tests "a tab not viewed for the Space's 12 hours is closed by the check and is at the top of the archive" | AcceptanceF8Tests "Given a Space set to 12 hours…" |
| **F8.2** Same Space: pinned items and the active tab stay open | AcceptanceF8Tests "the check leaves pinned items and the active tab open" | AcceptanceF8Tests "Given the same Space, when the check runs…" |
| **F8.3** Restoring an archived page opens it in its original Space | AcceptanceF8Tests "restoring an archived page opens it as an open tab in its original Space" | AcceptanceF8Tests "Given an archived page, when the user restores it…" |
| **F9.1** 4 Spaces exported, imported with Replace on a second Mac: same Spaces, items, rules | AcceptanceF9Tests "exporting 4 Spaces and importing with Replace on a second Mac gives the same Spaces, items and rules" | AcceptanceF9Tests "Given a Mac with 4 Spaces…" |
| **F9.2** Merge with an item on both sides: it appears once | AcceptanceF9Tests "merging a file whose items are already here shows each of them once" | AcceptanceF9Tests "Given an import with Merge…" |
| **F9.3** The file opened in the Chrome extension shows the same Spaces and pins | App side: AcceptanceF9Tests "the shared valid backup previews and imports through the window" (the shared fixture both products read) | AcceptanceF9Tests "Given the file is opened in the Chrome extension…" (the app's file validates against the shared schema). The extension's own import is tested in `extension/`. |
| **E6.1** Paired: a tab opened in Chrome is in the app's sidebar within 200 ms | SettingsTests suite "Pairing question" (the one confirmation, over a real socket) | AcceptanceE6Tests "Given both are installed and paired, when the user opens a tab in Chrome…" |
| **E6.2** App quit: the extension's side panel still works with the same data | — (extension side) | AcceptanceE6Tests "Given the pair, when the app is quit…" (what the app leaves for the extension) |
| **E6.3** Extension removed: the app returns to polling and loses no data | — | AcceptanceE6Tests "Given the extension is removed…" |
| **E6 req. 4** Paired: the sidebar gains the browser's tab groups, Peek, Split View and Boost switches (playing tabs: media strip and audio badge) | ReviewUIFixesTests suite "E6 requirement 4…" (groups drawn and folded, Peek and Split reach a pretend extension over the real socket, a Boost switch toggles and is saved, Settings lists every Boost) | AcceptanceE6Tests "Requirement 4…" |

Section X has no acceptance scenarios of its own; each item's interface is tested in
`AdditionsXUITests` (UI) and its logic in `AdditionsX1Tests` … `AdditionsX9MoreTests` (core):

| Item | UI tests (AdditionsXUITests unless named) |
| --- | --- |
| X1 Arc import of imperfect files, Import Anyway | AcceptanceF2Tests "with Arc running, the window asks to quit it and offers Import Anyway with the stale-copy note" |
| X2 Bookmarks HTML and search-spaces imports | AcceptanceF9Tests suite "Bookmarks and search-spaces import windows" |
| X3 Open in another browser | "X3: a tab's menu opens a copy…", "X3: Option-Return in the command bar shows Open With…", "X3: the Open in Browser command shows the chooser…" |
| X4 lifeboat:// and Shortcuts | "X4: lifeboat://space switches Space; a command that destroys something is refused…", "X4: lifeboat://open goes straight to the named Space…", "X4: the Shortcuts actions…", "X4: before the app is ready…"; App: AppBundleTests `declaresTheLifeboatScheme`, `offersTheShortcutsActions` |
| X5 Sidebar comforts (items 1–10) | "X5.1" (two), "X5.2", "X5.3" (two), "X5.4", "X5.5", "X5.6", "X5.7", "X5.8", "X5.10"; item 9 (a collapsed folder shows its active item) in SidebarLayoutTests |
| X6 Command bar typos and whole-phrase commands | core AdditionsX6Tests; the typo scene `command-bar-typo` |
| X7, X8 Auto-archive and routing details | core AdditionsX7X8Tests |
| X9 items 1–8, 10 | "X9.1" (three), "X9.2", "X9.3" (two), "X9.4" (two), "X9.5", "X9.6", "X9.7", "X9.8", "X9.10" |

Each package's README says more.
