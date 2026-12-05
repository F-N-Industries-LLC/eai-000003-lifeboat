# LifeboatUI

Everything the Mac app shows, and the shell around it. Swift 6, SwiftUI views in AppKit panels,
macOS 14 and later.

Views hold no logic. They read `LifeboatModel` (the facade of the LifeboatCore package) and call
its intents; the only state kept here is what belongs to the screen (which row has the keyboard,
what is being dragged, where a window was).

## What is in it

| Folder | What it holds |
| --- | --- |
| `DesignSystem/` | Spacing, type scale, colours for light, dark and increased contrast, the Space tint (7% light, 11% dark, over an opaque base), letter tiles, rows, section headers, buttons, empty states, toasts with Undo. |
| `Sidebar/` | The sidebar: Favorites grid, Pinned with folders three deep, the divider with Clear, open tabs, drag and drop with a keyboard equivalent for every drag, the Space switcher (click, swipe, wheel) and the Space editor. The list is laid out by arithmetic and only the rows around the visible band are built. |
| `CommandBar/` | The command bar's view. |
| `Archive/` | The archive view. |
| `Panels/` | The AppKit layer: the sidebar's panel (floating, or docked to the browser window and following it), the command bar's panel, the router that shows the window `model.panel` asks for, and global hot keys. |
| `Shell/` | The app itself: composition root, app delegate and entry point, main menu and menu bar item built from the command registry, the receiver for links from other apps, `ManagedWindow` for ordinary titled windows. |
| `Setup/` | First-launch setup (F1): browsers found and missing, which to connect, the sentence before each macOS prompt, Chromium profiles for information, starting a browser during setup only, starting at login offered once, finishing with no browser, the Arc import offer. The shared wizard frame. |
| `Settings/` | The settings window: General, Browsers, Spaces, Sidebar, Mini Window, Link Routing (rules, editor, test field, fallback), Shortcuts (recorder, conflicts, reset, the ⌘T option), Archive, Backup, Extension Pairing, Features, About; and the one-time pairing question. |
| `Imports/` | The Arc import window, the bookmarks and search-spaces import window, backup import and export. |
| `MiniWindow/` | The bar on a live mini window: its page, Open in Space, Close. |
| `System/` | What reaches macOS: starting at login (SMAppService), the open and save panels, Accessibility trust, the ⌘T event tap, the native messaging host manifests, the update check. Each behind a protocol with a fake. |
| `Demo/` | Demo mode (`DemoWorld`: the real model on pretend browsers with invented data, an invented Arc sidebar) and the snapshot harness. |

## Build

```sh
apple/scripts/build.sh                       # debug build, signed to run on this Mac
CONFIGURATION=Release apple/scripts/build.sh
CODE_SIGN_IDENTITY="Developer ID Application: …" DEVELOPMENT_TEAM=… apple/scripts/build.sh
```

The script runs `xcodegen generate` (the project is generated from `apple/project.yml`, never
edited by hand) and then `xcodebuild` with everything under `apple/build`. It needs XcodeGen
(`brew install xcodegen`) and the built Safari web extension (`cd extension && npm ci && npm run
build:safari`). The app is `apple/build/Build/Products/Debug/Lifeboat.app`.

The package alone:

```sh
cd apple/Packages/LifeboatUI
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build
```

## Test

```sh
apple/scripts/test.sh              # swift test in every package, then the app's own tests
apple/scripts/test.sh --packages   # the packages only
apple/scripts/test.sh --app        # the app's tests only (they need the built app)

cd apple/Packages/LifeboatUI && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

The tests run the real windows and views on `DemoWorld`. They touch no real browser, send no
Apple Event, register no real hot key, create no event tap, change no login item, make no network
request and write only to temporary folders. Each acceptance scenario of F1, F2, F3, F4, F5, F6,
F7, F8 and F9 has a test (`AcceptanceF1Tests.swift` and so on) that drives the windows the way the
user does and then reads what the real window shows. The shared fixtures in `shared/fixtures` are
read from the repository.

How a window is read (`Tests/LifeboatUITests/Support.swift`): the window is drawn exactly as the
snapshot harness draws it and its words are recognised with Vision (`spokenText(in:)`,
`speaks(_:_:)`, `showsLine(_:_:)`). SwiftUI builds its accessibility tree only for an outside
assistive client, which a test process cannot be without Accessibility consent, so the tree is
not readable from a test. VoiceOver labels are tested through the `accessibilityLabel` of the
rows the views are built from. The very first Vision run on a Mac compiles its model and takes
about a minute; after that a read takes about 50 ms.

The app's own tests (`apple/App/Tests`) read the built `Lifeboat.app`; they are not hosted in it.
`test.sh` builds them with `xcodebuild build-for-testing` and runs them with `xcrun xctest`,
because `xcodebuild test` needs Developer Mode on this Mac to attach its runner and otherwise
waits forever.

## Run

```sh
open apple/build/Build/Products/Debug/Lifeboat.app                    # the app, on your browsers
apple/build/Build/Products/Debug/Lifeboat.app/Contents/MacOS/Lifeboat --demo
apple/build/Build/Products/Debug/Lifeboat.app/Contents/MacOS/Lifeboat --demo --snapshot /tmp/lifeboat-pictures
apple/build/Build/Products/Debug/Lifeboat.app/Contents/MacOS/Lifeboat --demo --snapshot /tmp/lifeboat-pictures --only setup-,settings-
```

- `--demo` runs the real app on pretend browsers with invented data, in a temporary folder. It
  asks for no permission and touches nothing of yours. A window labelled as a stand-in plays the
  browser, so the docked sidebar has something to follow.
- `--demo --snapshot <directory>` drives the app through the scenes in
  `Demo/SnapshotScenes*.swift`, writes each as `<scene>-light.png` and `<scene>-dark.png` at 2x,
  and quits. `--only <prefix>[,<prefix>…]` draws only the scenes whose names start so. The
  pictures are drawn by the app's own windows; nothing is captured from the screen, so no Screen
  Recording permission is needed. Windows are drawn as inactive windows (grey switches and
  buttons), because nothing may take focus from the person at the Mac.

## What touches the Mac, and how

- **Setup** appears while setup was never finished. It starts a chosen browser only during setup,
  so macOS can ask; after setup Lifeboat never starts a browser to connect it.
- **Starting at login** is `SMAppService.mainApp`, offered once at the end of setup and switchable
  in Settings, General.
- **⌘T** is taken over by a `CGEventTap` (`System/NewTabTakeover.swift`) that exists only while
  the option is on, and only after Accessibility access was given following one sentence of
  explanation. It runs on its own thread and looks at Cmd+T alone; for that key it asks the main
  thread whether the app in front is a connected browser and waits at most 0.25 s. If Lifeboat
  does not answer in time, or the system disables the tap, the key goes to the browser.
- **Pairing files** (`com.lifeboat.host.json`) are written at launch, while pairing is on, into
  `NativeMessagingHosts` of every Chromium browser that has been used on this Mac, pointing at the
  `lifeboat-host` inside the app and allowing the extension id of `shared/schema/extension-id.json`.
  Removing them in settings is remembered.
- **The update check** (`System/UpdateChecker.swift`) reads the Info.plist key
  `LifeboatUpdateFeedURL`: a GitHub "latest release" API address, or anything answering with the
  same JSON. It is on by default and switchable in Settings, General; checks a minute after launch
  and then once a day; sends a plain GET with only `Accept` and `User-Agent: Lifeboat`, no cookies,
  no cache; and fails silently. The value shipped in `apple/project.yml` is the placeholder
  `https://api.github.com/repos/OWNER/REPOSITORY/releases/latest`, which makes no request at all.
  A release build sets the real feed: `LIFEBOAT_UPDATE_FEED_URL=https://api.github.com/repos/<owner>/<repo>/releases/latest apple/scripts/build.sh`.
  Lifeboat downloads and installs nothing itself: a newer release is shown in settings with a
  button that opens its page.
- **Make Default** (Settings, Mini Window) calls `NSWorkspace.setDefaultApplication` through the
  drivers' catalog; macOS shows its own confirmation.

## Building on it

- **A new window for a `Panel`**: register a presenter with the router (`AppController.registerScreens`
  does so for `.arcImport`, `.backupImport`, `.backupExport` and `.settings`; from outside, use the
  app's `onReady`). A panel nobody registered is dismissed, so the model never waits on a window
  that does not exist.

  ```swift
  app.panels.register(.someKind) { model, panel in
      PanelPresentation(title: "…", size: NSSize(width: 600, height: 500),
                        style: .window(resizable: false, frameKey: nil)) { SomeView(model: model) }
  }
  ```
- **A window beside the panels** (one that stays open while others come and go): `ManagedWindow`.
- **A settings section**: add a case to `SettingsSection` and a pane view in `Settings/`.
- **A new command**: add it to the registry in LifeboatCore. It appears in the main menu, in the
  menu bar item's "All Commands", and its shortcut becomes a hot key, with no change here.
- **A new view**: wrap it in `ThemedRoot`, read colours from `@Environment(\.lbTheme)` and type
  from `@Environment(\.lbType)`, and use the components in `DesignSystem/Components.swift`.
- **A new snapshot scene**: add a `SnapshotScene` to `SnapshotScenes`.

Credits for ideas taken from other projects are in `NOTICE`.
