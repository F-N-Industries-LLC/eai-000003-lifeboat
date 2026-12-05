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
| `Shell/` | The app itself: composition root, app delegate and entry point, main menu and menu bar item built from the command registry, the receiver for links from other apps. |
| `Demo/` | Demo mode (`DemoWorld`: the real model on pretend browsers with invented data) and the snapshot harness. |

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
Apple Event, register no real hot key and write only to temporary folders. Each acceptance
scenario of F3, F4, F7 and F8 has a test (`AcceptanceF3Tests.swift` and so on) that drives the
view state, the hot keys and the command bar's field, and then reads what the real window shows.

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
```

- `--demo` runs the real app on pretend browsers with invented data, in a temporary folder. It
  asks for no permission and touches nothing of yours. A window labelled as a stand-in plays the
  browser, so the docked sidebar has something to follow.
- `--demo --snapshot <directory>` drives the app through the scenes in
  `Demo/SnapshotScenes.swift`, writes each as `<scene>-light.png` and `<scene>-dark.png` at 2x,
  and quits. The pictures are drawn by the app's own windows; nothing is captured from the
  screen, so no Screen Recording permission is needed.

## Building on it

- **A new window** (settings, setup, import): register a presenter with the router, in the
  app's `onReady`. Nothing else in the shell changes.

  ```swift
  LifeboatApplication.main(onReady: { app in
      app.panels.register(.settings) { model, panel in
          PanelPresentation(title: "Settings", size: NSSize(width: 720, height: 520),
                            style: .window(resizable: true, frameKey: "settings")) {
              SettingsView(model: model)
          }
      }
  })
  ```

  A panel nobody registered is dismissed, so the model never waits on a window that does not exist.
- **A new command**: add it to the registry in LifeboatCore. It appears in the main menu, in the
  menu bar item's "All Commands", and its shortcut becomes a hot key, with no change here.
- **A new view**: wrap it in `ThemedRoot`, read colours from `@Environment(\.lbTheme)` and type
  from `@Environment(\.lbType)`, and use the components in `DesignSystem/Components.swift`.
- **A new snapshot scene**: add a `SnapshotScene` to `SnapshotScenes`.

Credits for ideas taken from other projects are in `NOTICE`.
