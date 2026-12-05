# LifeboatCore

The logic of the Lifeboat Mac app, with no AppKit and no SwiftUI: the data model, the document
store, undo, Spaces, the live-tab layer over the browser drivers, the sidebar, Arc import, backup
and transfer, link routing, settings, feature switches, shortcuts, and one facade the UI binds to.

Swift 6 with strict concurrency, macOS 14 or later. Depends on the `BrowserDriverKit` product of
`../BrowserDrivers` and on nothing else outside the system.

## Build and test

Full Xcode is needed (the Command Line Tools alone do not ship Swift Testing). On this machine
`xcode-select` points at the Command Line Tools, so name Xcode explicitly:

```sh
cd apple/Packages/LifeboatCore
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

One suite or one test:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter AcceptanceF4
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter "Link routing"
```

The tests run against `FakeBrowserDriver` and the files in `shared/fixtures` (found by walking up
from the test sources). They start no browser, send no Apple Events, read nothing from other apps'
folders and need no consent prompt. Each test works in its own folder under the system temporary
directory and removes it.

## Run

This is a library; there is nothing to launch. The app creates one model and binds its views to it:

```swift
import BrowserDriverKit
import LifeboatCore

let model = try LifeboatModel(drivers: realDrivers, archive: archiveStore)   // ~/Library/Application Support/Lifeboat/
await model.start()            // reads where the browsers stand; starts no browser, shows no prompt
// views read model.spaces, model.sidebar, model.connections ... and call intents:
try await model.activateSpace(model.spaces[0].id)
await model.run { try await model.clearOpenTabs() }   // errors land in model.lastError
await model.shutDown()         // before quitting: waits until everything is on disk
```

For previews and tests, pass a folder and fakes:

```swift
let model = try LifeboatModel(directory: folder, drivers: [FakeBrowserDriver.chrome(), FakeBrowserDriver.safari()])
```

## Layout

| Folder | What is in it |
| --- | --- |
| `Model/` | Records exactly as `shared/schema/backup.schema.json` describes them (`Space`, `Item`, `RoutingRule`, `Boost`, `Settings`, `ArchiveEntry`, `Tombstone`), each keeping the properties it does not know; `LifeboatDocument`; device-only state (`DeviceState`, `LiveTab`, `ParkedTab`, `TrackedWindow`). |
| `Storage/` | `DocumentStore`: one JSON document, atomic and crash-safe writes, `transact` as the only way to change it, `DocumentPatch`, `UndoStack`. |
| `Browsers/` | `BrowserSession`: owns the drivers, follows their events, maps windows to Spaces and tabs to items, reports hand-closed tabs to the archive. Connection state and problems. |
| `Sidebar/` | `SidebarBuilder` (the three-zone tree) and `SidebarDocking` (where a docked sidebar sits). |
| `ArcImport/` | `ArcSidebarParser` and `ArcImporter`. |
| `Backup/` | `BackupCodec` (validation, versions, migrations), `BackupImporter` (Merge and Replace with a preview), `BackupExporter` (export and the daily copies). |
| `Routing/` | `LinkRouter`, `RuleValidator`. |
| `Shortcuts/` | `Shortcut`, `CommandCatalog`, `ShortcutTable`. |
| `Archive/` | `ArchiveWriter`, the protocol the archive feature implements, and `InMemoryArchive`. |
| `Facade/` | `LifeboatModel`, the one `@MainActor @Observable` type the UI binds to, split by feature. |

## Files on disk

In the store's folder (default `~/Library/Application Support/Lifeboat/`):

- `lifeboat.json`: the document, in the backup file format. `lifeboat.previous.json` is the copy from before the last save.
- `device.json` and `device.previous.json`: state of this Mac only (open tabs and windows, the active Space, sidebar width, setup progress).
- `Backups/Lifeboat-YYYY-MM-DD.lifeboat.json`: the automatic daily copies, the newest seven.
- `lifeboat.damaged-<time>.json`: a data file that could not be read, kept aside when Lifeboat fell back to an older copy.

## Seams for the features still to come

- **Archive, auto-archive**: implement `ArchiveWriter` and pass it to `LifeboatModel`. The session already writes hand-closed tabs, Clear and Space deletion through it, archive first and close second. `BrowserSession.close(_:archiving:)`, `lastViewed(of:)`, `openTabs(in:)` and `Space.archivePeriod` are what auto-archive needs.
- **Mini window**: `BrowserSession.openMiniWindow(_:browser:frame:)`, `markAsMiniWindow(_:)`, and `LifeboatModel.miniWindowOpener`, which link routing calls for every link bound for the mini window.
- **Link handling**: call `LifeboatModel.openLink(_:from:)` with the address and the app it came from.
- **Command bar, new features**: register commands with `model.catalog.register(_:)`; shortcuts, conflicts and reset then work for them. Guard intents with the feature's `FeatureModule`.
- **Pairing**: `BackupCodec`, `BackupImporter.plan` and `DocumentStore.transact` are the same path a paired extension's data would take.
