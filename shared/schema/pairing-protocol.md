# Pairing protocol, version 1

How a Lifeboat desktop app (Mac or Windows) and the Lifeboat browser extension act as one (build document E6). Either side works alone; pairing only adds to both.

## Transport

```text
extension service worker  <-- native messaging -->  lifeboat-host  <-- local socket -->  Lifeboat app
```

- **Native messaging host name:** `com.lifeboat.host`.
- **Host manifest** (written by the app, per browser, per user):
  - macOS: `~/Library/Application Support/<browser dir>/NativeMessagingHosts/com.lifeboat.host.json`, where `<browser dir>` is `Google/Chrome`, `Google/Chrome Beta`, `Google/Chrome Dev`, `Google/Chrome Canary`, `Chromium`, `BraveSoftware/Brave-Browser`, `Microsoft Edge`, `Vivaldi`.
  - Windows: a `.json` file beside the host binary, pointed to by the default value of `HKCU\Software\<vendor key>\NativeMessagingHosts\com.lifeboat.host`, where `<vendor key>` is `Google\Chrome`, `Chromium`, `BraveSoftware\Brave-Browser`, `Microsoft\Edge`, `Vivaldi`.
  - Contents: `{"name":"com.lifeboat.host","description":"Lifeboat pairing host","path":"<absolute path to lifeboat-host>","type":"stdio","allowed_origins":["chrome-extension://<extension id>/"]}`. The extension ids are listed in `shared/schema/extension-id.json`.
- **Extension to host:** the browser's native messaging framing: a 32-bit length in native byte order, then that many bytes of UTF-8 JSON. One message is at most 1 MB towards the extension and 64 MiB from it; senders keep every message under 900 kB and split larger payloads (see `data.chunk`).
- **Host to app:** the same framing (32-bit little-endian length, UTF-8 JSON) over:
  - macOS: Unix domain socket `~/Library/Application Support/Lifeboat/pairing.sock`, mode 0600.
  - Windows: named pipe `\\.\pipe\lifeboat-pairing-<user name>`, accessible to the current user only.
- The host is a dumb relay. On start it connects to the app's socket and first sends one line of its own: `{"v":1,"type":"host.hello","payload":{"browser":"<browserId>","origin":"<argv[1]>"}}`. The browser is derived from the calling extension origin or the parent process; `"chrome"` if unknown. If the app is not running, the host sends the extension `{"v":1,"type":"host.appNotRunning"}` and keeps retrying the socket every 2 seconds. When either end closes, the host exits.
- **Safari** has no stdio host. The Safari build calls `browser.runtime.sendNativeMessage`, which arrives at `SafariWebExtensionHandler` inside the app bundle; the handler forwards over the same socket with the same messages, and returns queued app-to-extension messages as the reply. The Safari build polls with `{"type":"poll"}` every second while its side panel or a content feature is active.

## Envelope

```json
{ "v": 1, "type": "tabs.snapshot", "id": "optional uuid", "replyTo": "optional uuid", "payload": {} }
```

Unknown `type` values are ignored. A message with an `id` expects a `result` with `replyTo` set to it. Handlers on both sides are idempotent: every state message carries full state, so a lost or repeated message does no harm (constitution principle 9).

## Handshake

1. Extension sends `hello`:
   `{"extensionVersion":"1.0.0","browser":"chrome","capabilities":{"sidePanel":true,"tabGroups":true,"splitView":true,"userScripts":false,"tabsMove":true},"token":"<stored token or null>","profileHint":"<profile email or name if known, else null>"}`
   The pair's browser is `host.hello.browser` when the host named one other than its fallback `"chrome"`; otherwise it is `hello.browser`, and `"chrome"` if neither names one. The origin, not the browser id, is what authorises a connection. A token the app stored for the same pair under another browser id is still accepted. A `data.chunk` frame is read only after the connection's `hello`; an app keeps at most 4 unfinished transfers per connection (a new one drops the oldest) and drops what would take the units held over one message's maximum.
2. App answers `welcome`: `{"appVersion":"1.0.0","product":"mac","paired":true|false,"needsConfirmation":true|false}`.
3. If `token` was null or unknown, the app asks the user once ("Pair Lifeboat with its extension in Google Chrome?"). On yes it sends `pair.confirmed` `{"token":"<random 32 bytes, base64url>"}`, which the extension stores in its own IndexedDB database `lifeboat-trusted` (object store `values`, key `pairingToken`), out of content scripts' reach; it never keeps the token in `storage.local`, and moves one an earlier version left there. On no it sends `pair.declined` and the extension stops trying until the user asks again from its settings. The Safari build is paired without a question.
4. Once paired, the extension sends `data.changed` with its whole document and the app answers `data.replace` with the merged result (see Data).

## Extension to app

| type | payload | when |
| --- | --- | --- |
| `hello` | see above | on connect |
| `tabs.snapshot` | `{"windows":[Window],"groups":[Group]}` | on connect, on `snapshot.request`, and within 50 ms (debounced) of any tab, window or group change |
| `media.state` | `{"players":[Player]}` | whenever a tab starts, stops or changes what it plays |
| `data.changed` | `{"document": <backup file object, no archive>}` | after pairing and after every local edit |
| `archive.added` | `{"entries":[archive entry]}` | when the extension archives a tab |
| `link.routed` | `{"url":"…","tabId":1,"destination":{"kind":"space","value":"<id>"}}` | when a routing rule moved a new tab |
| `result` | `{"ok":true,"data":{}}` or `{"ok":false,"error":"…"}` | reply to a `command` |
| `pong` | `{}` | reply to `ping` |

`Window`: `{"id":12,"focused":true,"type":"normal"|"popup"|"app","state":"normal"|"minimized"|"maximized"|"fullscreen","frame":{"x":0,"y":0,"width":1280,"height":800},"tabs":[Tab]}`. Incognito and private windows are never sent.

`Tab`: `{"id":34,"index":0,"title":"…","url":"…","active":true,"loading":false,"pinned":false,"audible":false,"muted":false,"groupId":-1,"splitWith":null,"spaceId":"<id or null>","itemId":"<linked favorite or pin id or null>","boosted":false,"lastViewed":"<time>"}`.

`Group`: `{"id":5,"windowId":12,"title":"Work","color":"blue","collapsed":false,"spaceId":"<id or null>"}`.

`Player`: `{"tabId":34,"title":"…","artist":"… or null","playing":true,"muted":false,"hasNext":false,"hasPrevious":false,"canPictureInPicture":true,"inPictureInPicture":false}`.

## App to extension

| type | payload | when |
| --- | --- | --- |
| `welcome`, `pair.confirmed`, `pair.declined` | see Handshake | |
| `data.replace` | `{"document": <backup file object, no archive>}` | after the app merged a `data.changed`, and after every edit made in the app |
| `command` | `{"name":"…","args":{}}` | see below; always carries an `id` |
| `snapshot.request` | `{}` | whenever the app wants a fresh `tabs.snapshot` |
| `ping` | `{}` | every 20 seconds, which also keeps the service worker alive while paired |

Commands:

| name | args |
| --- | --- |
| `tabs.open` | `{"url":"…","windowId":12 or null,"active":true,"spaceId":"<id or null>","itemId":"<id or null>","newWindow":false}`; result data `{"tabId":34,"windowId":12}` |
| `tabs.focus` | `{"tabId":34}` |
| `tabs.close` | `{"tabIds":[34,35]}` |
| `tabs.navigate` | `{"tabId":34,"url":"…"}` |
| `tabs.move` | `{"tabId":34,"windowId":12,"index":-1,"spaceId":"<id or null>"}` |
| `windows.focus` | `{"windowId":12}` |
| `windows.setFrame` | `{"windowId":12,"frame":{…}}` |
| `spaces.activate` | `{"spaceId":"<id>"}` |
| `media.control` | `{"tabId":34,"action":"play"|"pause"|"toggle"|"mute"|"unmute"|"next"|"previous"|"pictureInPicture"}` |
| `peek.open` | `{"tabId":34,"url":"…"}` |
| `split.create` | `{"tabId":34,"withTabId":35}` |
| `split.remove` | `{"tabId":34}` |
| `split.swap` | `{"tabId":34}` |
| `boosts.setEnabled` | `{"id":"<boost id>","enabled":true}` |
| `boosts.setAllEnabled` | `{"enabled":false}` |
| `bookmarks.search` | `{"query":"…","limit":20}`; result data `{"items":[{"title":"…","url":"…"}]}`. Answers `unsupported` until the user has turned the bookmarks source on in the extension (build document X9.2) |
| `history.search` | `{"query":"…","limit":20}`; result data `{"items":[{"title":"…","url":"…","lastVisited":"<time>"}]}`. Same condition |

A command the browser cannot carry out answers `{"ok":false,"error":"unsupported"}`; the app then hides or labels the control (constitution principle 5).

## Data

- Once paired, the app is the source of truth and the extension keeps a full copy in `storage.local`.
- Both sides stamp `updatedAt` on every record they change and add a tombstone for every record they delete.
- On `data.changed` the app merges record by record: the later `updatedAt` wins, ids are the only match key (both copies descend from the same document after first pairing; at first pairing the full Merge rules of `shared/schema/README.md` apply), and a tombstone later than the record's `updatedAt` deletes it. A Space's tombstone deletes only its items whose own `updatedAt` is not later than the tombstone, and tombstones them; if any item of the Space is later, the Space stays (its tombstone goes and its `updatedAt` becomes that item's), with that item and the folders holding it. The same holds when the tombstone is on the receiving side: an incoming item later than it brings its Space back. Cases: `shared/fixtures/backup/paired-revive.json`. A Space deleted this way has its open tabs archived first. Nothing is deleted without an archive entry.
- Undoing a change that kept other times than now (an import) is a new change: what it restores is stamped now and what it removes gets a tombstone now, so a paired copy that already holds the import cannot bring it back.
- `data.chunk` `{"transfer":"<uuid>","index":0,"count":3,"data":"<slice of the JSON text>"}` carries any message whose JSON exceeds 900 kB; the receiver concatenates the slices in order and handles the result as the original message.
- The archive is not mirrored wholesale. Each side keeps its own archive, and the extension reports new entries with `archive.added` so the app's archive is complete while paired.

## Loose ends, decided

- A message of an unknown `type` that carries an `id` is answered with `result` `{"ok":false,"error":"unknown"}`; without an `id` it is ignored.
- Error strings a receiver may rely on: `unsupported`, `unknown`, `version`, `notFound` (the tab, window, Space or Boost named does not exist), `denied` (the browser or the user refused), `failed` (anything else; a human-readable `detail` may accompany it).
- A `hello` with a null or unknown token on a connection that is already paired is treated as a fresh pairing request and asks the user again.
- Settings in `data.changed` and `data.replace` merge key by key, later change winning by the document's `settingsUpdatedAt` map (`{"<key>":"<time>"}`, an optional property of `settings`; a key missing from the map counts as oldest). `shortcuts` and `modules` merge per entry the same way, with map keys `shortcuts.<id>` and `modules.<id>`.
- Opera has no native-messaging location named here, so it does not pair; products say so beside Opera.

## Falling apart gracefully

- App quits: the host exits, the extension's port disconnects, the extension carries on alone with its full copy and retries `connectNative` every 30 seconds through an alarm.
- Extension removed or its browser quits: the socket closes, and the app goes back to polling that browser through its own driver, with all data intact.
- Either side on a newer protocol: `v` greater than the reader's is answered with `result` `{"ok":false,"error":"version"}` and the pair stays unpaired, each working alone.
