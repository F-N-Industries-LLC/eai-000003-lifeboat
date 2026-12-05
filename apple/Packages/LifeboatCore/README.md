# LifeboatCore

The logic of the Lifeboat Mac app, with no AppKit and no SwiftUI: the data model, the document
store, undo, Spaces, the live-tab layer over the browser drivers, the sidebar, Arc import, backup
and transfer, link routing, the archive and auto-archive, the mini window, the command bar and the
command registry, quick keys, pairing with the browser extension, settings, feature switches,
shortcuts, and one facade the UI binds to.

Swift 6 with strict concurrency, macOS 14 or later. Depends on the `BrowserDriverKit` product of
`../BrowserDrivers`, on the system's `sqlite3`, and on nothing else.

Two library products:

- `LifeboatCore`: everything the app's windows bind to.
- `LifeboatHostKit`: the native-messaging host and the Safari bridge as library functions.
  Foundation only, so the host executable stays tiny and starts at once.

## Build and test

Full Xcode is needed (the Command Line Tools alone do not ship Swift Testing). On this machine
`xcode-select` points at the Command Line Tools, so name Xcode explicitly:

```sh
cd apple/Packages/LifeboatCore
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

`swift test` reports two runs, one per test target (`LifeboatHostKitTests` and
`LifeboatCoreTests`); both must pass.

One suite or one test:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter AcceptanceF8
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter "Safari bridge"
```

The tests run against `FakeBrowserDriver`, an in-process fake extension, and the files in
`shared/fixtures` and `shared/schema` (found by walking up from the test sources). They start no
browser, send no Apple Events, read nothing from other apps' folders and need no consent prompt.
Sockets are real Unix domain sockets, in folders of their own under the system temporary directory;
nothing touches `~/Library/Application Support/Lifeboat`. Each test removes what it made.

Every acceptance scenario of F1 to F9 and E6 has a test named after it, in
`Tests/LifeboatCoreTests/AcceptanceF1Tests.swift` ... `AcceptanceE6Tests.swift`. The two timing
requirements are tests as well: archive search over 10,000 entries (`ArchiveStoreTests`), and a
command bar keystroke with 500 tabs and 10,000 archive entries (`CommandBarEngineTests`).

## Run

This is a library; there is nothing to launch. The app creates one model and binds its views to it:

```swift
import BrowserDriverKit
import LifeboatCore

let environment = LifeboatEnvironment(
    pasteboard: appPasteboard,            // PasteboardWriter; the default writes through pbcopy
    defaultBrowser: appDefaultBrowser)    // DefaultBrowserProvider; the default answers "unknown"
let model = try LifeboatModel(drivers: realDrivers, environment: environment)
// ~/Library/Application Support/Lifeboat/: lifeboat.json, device.json, archive.sqlite, pairing.sock

await model.start()            // reads where the browsers stand, opens the pairing socket, starts
                               // housekeeping; starts no browser and shows no prompt
// views read model.sidebar, model.commandBar, model.archivePanel, model.pairing ... and call intents:
try await model.perform("archive.open")                 // any command, by its id
_ = await model.handleShortcut(shortcut)                 // a key press, looked up in the user's table
_ = try await model.linkArrived(url.absoluteString, from: sourceApp)   // every link another app hands over
await model.run { try await model.clearOpenTabs() }      // errors land in model.lastError
await model.shutDown()         // before quitting: closes the socket, waits until everything is on disk
```

For previews and tests, pass a folder and fakes:

```swift
let environment = LifeboatEnvironment(pasteboard: InMemoryPasteboard(), defaultBrowser: FakeDefaultBrowser(.isDefault),
                                      pairingSocket: .disabled, housekeepingInterval: nil)
let model = try LifeboatModel(directory: folder, drivers: [FakeBrowserDriver.chrome(), FakeBrowserDriver.safari()],
                              archive: InMemoryArchive(), environment: environment)
```

### The native-messaging host

The host is a separate small executable whose whole `main.swift` is:

```swift
import LifeboatHostKit
exit(NativeHost.main())
```

The app registers it with the browsers it finds (per user, no administrator rights):

```swift
NativeHostManifest.install(hostPath: hostExecutableURL.path)   // returns the files it wrote
```

### Safari

Safari has no stdio host. The Safari web extension handler in the app bundle hands each message to
`SafariBridge`, which talks to the same socket:

```swift
import LifeboatHostKit

final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let request = context.inputItems.first as? NSExtensionItem
        let message = request?.userInfo?[SFExtensionMessageKey] as? [String: Any] ?? [:]
        let reply = NSExtensionItem()
        reply.userInfo = [SFExtensionMessageKey: SafariBridge.shared.exchange(message)]
        context.completeRequest(returningItems: [reply])
    }
}
```

A sandboxed handler cannot reach `~/Library/Application Support/Lifeboat/pairing.sock`. The app
shell then puts the socket in a folder both can reach (an app group container) and passes the same
path to both sides: `LifeboatEnvironment(pairingSocket: .path(...))` and
`SafariBridge(configuration: .init(socketPath: ...))`.

## Layout

`Sources/LifeboatCore/`:

| Folder | What is in it |
| --- | --- |
| `Model/` | Records exactly as `shared/schema/backup.schema.json` describes them (`Space`, `Item`, `RoutingRule`, `Boost`, `Settings`, `ArchiveEntry`, `Tombstone`), each keeping the properties it does not know; `LifeboatDocument`; device-only state (`DeviceState`, `LiveTab`, `ParkedTab`, `TrackedWindow`). |
| `Storage/` | `DocumentStore`: one JSON document, atomic and crash-safe writes, `transact` as the only way to change it, `DocumentPatch`, `UndoStack`. |
| `Browsers/` | `BrowserSession`: owns the drivers, follows their events, maps windows to Spaces and tabs to items, writes the archive entry before it closes a tab. Connection state and problems. |
| `Sidebar/` | `SidebarBuilder` (the three-zone tree) and `SidebarDocking` (where a docked sidebar sits). |
| `ArcImport/` | `ArcSidebarParser` and `ArcImporter`. |
| `Backup/` | `BackupCodec` (validation, versions, migrations), `BackupImporter` (Merge and Replace with a preview), `BackupExporter` (export and the daily copies). |
| `Routing/` | `LinkRouter`, `RuleValidator`. |
| `Shortcuts/` | `Shortcut`, `CommandCatalog` (every command id, title and default shortcut; the ids are those of `shared/schema/commands.json`), `ShortcutTable`. |
| `Archive/` | `ArchiveWriter` and `ArchiveStore` (the protocols), `SQLiteArchive` (SQLite with FTS5), `InMemoryArchive` (tests and previews), `AutoArchivePlanner` (which tabs are due, and when the next one is). |
| `CommandBar/` | `FuzzyMatcher` (the matching rules of `shared/schema/README.md`), `CommandBarEngine` and `CommandBarIndex` (results and their order), `CommandRegistry` (each command once: id, title, default shortcut, handler). |
| `Pairing/` | `PairingProtocol` (messages, framing, chunking), `PairingSocket` (the Unix domain socket server and connection), `PairingService` (handshake, token, data merge, commands), `ExtensionBrowserDriver` (a `BrowserDriver` backed by a paired extension), `NativeHostManifest`. |
| `Facade/` | `LifeboatModel`, the one `@MainActor @Observable` type the UI binds to, split by feature (`LifeboatModel+Archive.swift`, `+MiniWindow`, `+Links`, `+CommandBar`, `+Commands`, `+QuickKeys`, `+Pairing`, ...), and `Services.swift`: the protocols the app shell implements (`PasteboardWriter`, `DefaultBrowserProvider`) with their fakes. |

`Sources/LifeboatHostKit/`: `NativeHost` (the stdio relay between a browser's port and the app's
socket), `SafariBridge` (the same relay for Safari's one-message-at-a-time handler) and `HostIO`
(the blocking socket calls both use).

## Files on disk

In the store's folder (default `~/Library/Application Support/Lifeboat/`):

- `lifeboat.json`: the document, in the backup file format. `lifeboat.previous.json` is the copy from before the last save.
- `device.json` and `device.previous.json`: state of this Mac only (open tabs and windows, the active Space, sidebar width, setup progress, and the paired extensions, of whose tokens only a SHA-256 is kept).
- `archive.sqlite` (with `-wal` and `-shm` beside it while open): the archive. It is not part of a backup file.
- `archive.damaged-<time>.sqlite`: an archive that could not be read, kept aside when Lifeboat started a new one. An archive that is merely in use by another copy of Lifeboat is left alone and reported as busy.
- `pairing.sock`: the Unix domain socket the native host and the Safari bridge connect to, mode 0600, present while the app runs with pairing on.
- `Backups/Lifeboat-YYYY-MM-DD.lifeboat.json`: the automatic daily copies, the newest seven.
- `lifeboat.damaged-<time>.json`: a data file that could not be read, kept aside when Lifeboat fell back to an older copy.

Outside it, `NativeHostManifest.install` writes `com.lifeboat.host.json` into each installed
Chromium browser's `NativeMessagingHosts` folder under `~/Library/Application Support/`, and
`NativeHostManifest.uninstall()` removes them.

## What the app shell supplies

The package has no AppKit, so four things come from the app:

- real `BrowserDriver`s (the `BrowserDrivers` package);
- a `PasteboardWriter` over `NSPasteboard` (the default shells out to `pbcopy`);
- a `DefaultBrowserProvider` over Launch Services, for "is Lifeboat the default browser" and "make it so";
- delivery of incoming links: the app's URL handler calls `model.linkArrived(_:from:)` with the address and the app it came from.

Global shortcuts are the shell's to register; it reads them from `model.commandRows` and calls
`await model.handleShortcut(_:)` or `try await model.perform(_:)`.
