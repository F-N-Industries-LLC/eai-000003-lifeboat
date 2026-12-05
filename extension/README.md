# Lifeboat browser extension

Spaces, a sidebar of favorites, pinned tabs and folders, a searchable tab archive, link routing, a
command bar and mini windows, on top of the browser you already use; and inside the page: Peek
previews, the browser's own Split View, Boosts, media controls, and pairing with the Lifeboat app.
One TypeScript source tree, Manifest V3, built for Chromium-family browsers (`dist/chrome`) and for
Safari (`dist/safari`).

The extension makes no network requests of its own and collects nothing. Everything it stores stays in
the browser profile: the model in `storage.local`, the archive in IndexedDB, and the two things a web
page must never reach (the pairing token, and which Boost JavaScript you approved on this device) in a
separate IndexedDB database that content scripts cannot see. No content script reads storage.

## Requirements

- Node 22 or later (developed on Node 24) and npm.
- For the end-to-end tests only: Chrome for Testing, downloaded once into `.cache/` (ignored by git).

```sh
npm install
npx puppeteer browsers install chrome   # once, for `npm run e2e`
```

## Commands

| Command | What it does |
| --- | --- |
| `npm run build` | Builds `dist/chrome`, loadable unpacked. |
| `npm run build:safari` | Builds `dist/safari`: the same code, with the manifest adjusted for Safari. |
| `npm run watch` | Rebuilds `dist/chrome` on every change. |
| `npm test` | Unit tests, against a fake `chrome.*` and a fake IndexedDB. No browser needed. |
| `npm run e2e` | Builds `dist/chrome` and `dist/chrome-e2e`, loads them into Chrome for Testing and runs the acceptance scenarios. |
| `npm run lint` | TypeScript in strict mode, then ESLint. |
| `npm run package` | Makes a minified release build and `dist/lifeboat-chrome-<version>.zip` for the store. |
| `npm run capture` | Builds both targets, then takes the marketing screenshots from the real extension in Chrome for Testing into `../marketing/captures/extension/` (see "Marketing captures"). |
| `npm run icons` | Redraws `assets/icons/*.png` from `assets/icon.svg`. |
| `npm run keygen` | Makes the key pair that fixes the unpacked extension's id (see below). |

`npm run package` leaves a release build in `dist/chrome` (no `key`, so a different id). Run
`npm run build` again before loading it unpacked.

## Running it

1. `npm run build`
2. Open `chrome://extensions`, switch on Developer mode, choose "Load unpacked" and pick `dist/chrome`.
3. Click the Lifeboat toolbar button (or press Alt+S) to open the sidebar.

Shortcuts the browser binds at install: Alt+S (sidebar), Ctrl+Shift+K or Command+Shift+K (command
bar), Alt+Shift+C (copy this tab's address), Alt+Shift+N (mini window). A browser accepts four
suggested shortcuts per extension; every other command is listed at `chrome://extensions/shortcuts`
for the user to bind, and all of them are in the command bar.

Safari: `npm run build:safari` writes `dist/safari`, which the Lifeboat app carries as an app
extension. The native wrapper (Info.plist, entitlements, the handler that forwards pairing messages)
is in `../apple/SafariExtension`, and its README says how to build and switch it on in Safari.

### Loading it for a look around (or a screenshot session)

```sh
npm run build                      # dist/chrome, with the fixed id efcphpecpdebelncgmhnidioodogjocl
```

In Google Chrome 155 or later (Split View needs it; 158 was used here): `chrome://extensions` >
Developer mode > Load unpacked > `extension/dist/chrome`. Or start a separate, empty profile from a
terminal, which leaves your own Chrome alone:

```sh
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
  --user-data-dir=/tmp/lifeboat-profile --no-first-run --load-extension="$PWD/dist/chrome"
```

(Branded Chrome 137 and later ignores `--load-extension` unless it is also given
`--disable-features=DisableLoadExtensionCommandLineSwitch`; Chrome for Testing and Chromium do not
need that. `npx puppeteer browsers install chrome` puts Chrome for Testing under `.cache/`.)

Then, in order, to see every feature:

| To see | Do this |
| --- | --- |
| Sidebar, Spaces | Press Alt+S or the toolbar button. Make a second Space with the + in the Space switcher. |
| Pinned tabs, favorites, folders | Row menu of an open tab (right-click, or Shift+F10) > Pin, or Add to Favorites. |
| Peek | Pin `https://example.com` and open it from the sidebar. Settings > Peek lists the pinned site with an "Allow" button, which asks the browser for that one site. Then click the page's "Learn more" link (it goes to another site): it opens in a preview over the page. With "Peek on every site" on, Shift+click previews any link in any tab. Escape, or a click on the dimmed page, closes the preview; the buttons beside it and the bar at the top of the sidebar open it as a tab or beside the page. Without any site access, right-click a link > "Open link in Peek". |
| Split View | Row menu of an open tab > "Split with the current tab", or the command bar's "Split with" entries. The pair is one row with two halves; its menu has "Swap sides", "Unsplit" and "Pin this split pair". |
| Boosts | Sidebar's More menu > Boosts (or the command "Boost this site") on any http(s) page; creating the Boost asks for that one site. Pick a tint, a font, a text size; "Zap something on this page", then click something on the page to hide it; the CSS box takes rules. JavaScript stays disabled until `chrome://extensions` > Lifeboat > Details > "Allow User Scripts" is on. |
| Media controls | Play something with sound in a tab (any video site). A row appears at the bottom of the sidebar: play or pause, mute, go to tab; next and previous and picture-in-picture when the page offers them. |
| Command bar | Ctrl+Shift+K (Command+Shift+K on a Mac). Type "split", "boost", "peek", "media", "pair". |
| Archive, routing, backup, Arc import, shortcuts | Sidebar's More menu and Settings. |
| Pairing | Settings > "Lifeboat app" > "Pair with the Lifeboat app". Chrome asks to allow native messaging at that click. With no Lifeboat app installed it says so and everything else carries on. |

Useful pages to have open: `https://example.com` (its link leaves the site, for Peek),
`https://example.org`, `https://example.net`, and any page with a player.

## The extension's id

Chrome derives an unpacked extension's id from the `key` in its manifest. The public key is in
`src/manifest-key.json`; the id that follows from it is in `../shared/schema/extension-id.json`, where
the desktop apps read it for the native messaging host manifest. The private half is in `keys/`,
ignored by git, and is not needed to build or load the extension.

`npm run keygen` changes nothing while `src/manifest-key.json` exists. `npm run keygen -- --force`
makes a new key and a new id, which every paired app must then learn: do not do it casually. The store
package has no `key`, so the store assigns that build its own id.

## Permissions

At install: `sidePanel`, `tabs`, `tabGroups`, `storage`, `unlimitedStorage`, `alarms`,
`contextMenus`, and the `commands` manifest key. Nothing gives access to page content.

Third-party code in the bundles (Preact; tldts, which carries the Public Suffix List that Peek uses
to tell one site from another) is listed with its licences in `static/THIRD-PARTY-NOTICES.txt`, which
ships in every build.

Optional, asked for at the moment of need with one sentence saying why
(`src/platform/permissions.ts`): `activeTab` + `scripting` (command bar on top of the page),
`favicon` (site icons from the browser's own store), `clipboardWrite` (copy without an extra key
press), `bookmarks` and `history` (each asked when its command-bar source is switched on in
settings), `downloads`, `nativeMessaging` (asked when pairing is turned on), `userScripts` (asked when a
Boost's JavaScript is first switched on), and site access. Without any of them the core works: the
command bar opens in a small window, rows show a letter instead of a site icon.

Site access is asked for one site at a time, in the click that needs it: the pinned site whose links
Peek should catch, the site a Boost is for, the site whose player the media row should control. Peek
by Shift+click "on every site" is a separate, explicit switch in settings. Nothing is asked at install.

The Safari build has no `sidePanel`, `tabGroups`, `userScripts`, `downloads` or `favicon`, and holds
`nativeMessaging` from install (Safari only ever lets an extension talk to the app it ships in).

`dist/chrome-e2e` is the same code with every optional permission and `*://*/*` granted at install,
because an automated run cannot answer a permission prompt. It is built only by `npm run e2e` and is
never packaged.

## The in-page features

Each is a feature module (worker side in `src/background/features/`, sidebar side in
`src/ui/sidepanel/features/`), switched on or off under Settings > Features without touching the
others. Settings state each browser's limits beside the feature.

- **Peek** (`peek`). The preview is a small window of the browser's own, placed over the page, so
  the previewed site is a real top-level page: signed in like any tab, and no response header
  (`X-Frame-Options`, `Content-Security-Policy`) is touched. A frame inside the page could not do
  that without stripping headers, which the constitution forbids. The page script
  (`content/peek.js`, registered at `document_start` only for sites the user has given) dims the page
  and catches the click; without site access, a link that opens a new tab from a pinned tab is
  adopted as the preview, and "Open link in Peek" is in every link's right-click menu. Closing a
  preview leaves no tab and no archive entry. Off per pinned item from its row menu.
- **Split View** (`splitView`). Drives the browser's own Split View (`tabs.createSplit`,
  `tabs.unsplit`, `tab.splitViewId`; Chrome 155 and later). Tabs that are not next to each other are
  moved together first. A pair is one sidebar row and can be pinned as one item (`splitPair`, with
  `secondUrl`). Where the browser has no such API (Safari), the module, its rows, its menu entries,
  its command-bar entries and its manifest commands do not exist.
- **Boosts** (`boosts`). Per site: on or off, tint, light or dark, font, text size, hidden elements
  (Zap, with a selector that survives a reload, and Undo), custom CSS, custom JavaScript. The
  compiled CSS is stored per site and applied by one registered content script at `document_start`
  that holds the first paint until it is in, so the unboosted page never flashes. JavaScript runs
  only through `chrome.userScripts`, only after the permission is given and the browser's own
  "Allow User Scripts" switch is on, with the risk spelled out first; where the browser has no such
  API (Safari) the editor is replaced by a line saying so. An imported Boost's JavaScript arrives
  switched off. Boosts are in the backup file. Deleting one can be undone for 10 seconds.
- **Media controls** (`media`). One row per tab that plays. `tabs.audible` and mute need no access
  to the page; play, pause, next, previous and picture-in-picture ask for that site the first time.
  Next and previous appear only when the page has offered them through Media Session.
- **Pairing** (`pairing`). `shared/schema/pairing-protocol.md`, version 1, to the letter:
  `connectNative('com.lifeboat.host')`, `hello`, the token, `tabs.snapshot` within 50 ms of a change,
  `media.state`, `data.changed` and `data.replace` merged record by record with tombstones,
  settings merged key by key by the stamps in `settings.settingsUpdatedAt` (every local write of
  the document stamps the settings it changed, in `updateDocument`, except a backup import, which
  keeps the file's stamps), a Space deleted on one side brought back by an item changed after the
  deletion, `data.chunk` for anything
  over 900 kB, every command of the protocol's table, and a 30 second alarm that reconnects. A
  command that is not carried out is answered in the protocol's words: `unsupported`, `notFound`,
  `denied`, or `failed` with a `detail`; a message of an unknown type with an id gets `unknown`.
  `bookmarks.search` and `history.search` answer `unsupported`: the extension has no bookmarks or
  history source to turn on. Without the app, or with pairing off, nothing else changes. The Safari build
  uses `browser.runtime.sendNativeMessage` and asks the app for news once a second while one of its
  pages is open.

The on-device "tidy" features (A1 in the build document) are not built: see the note at the end.

## Commands and shortcuts

The command ids are the ones every Lifeboat product shares (`../shared/schema/commands.json`); they
are the keys of `settings.shortcuts` in the backup file, and `tests/platform/commands-contract.test.ts`
fails if the two lists drift apart. All of them are in the command bar when they apply to the current
tab, and all but the per-Space and per-tab rows can be given a key at `chrome://extensions/shortcuts`.

| Area | Commands |
| --- | --- |
| Sidebar and tabs | `sidebar.toggle` (Alt+S), `sidebar.clear`, `sidebar.newFolder`, `tab.pin`, `tab.unpin`, `tab.addToFavorites`, `tab.close`, `tab.moveToSpace`, `tab.returnToPinnedAddress`, `tab.copyUrl` (Alt+Shift+C), `tab.copyMarkdownLink`, `tab.switchToPrevious`, `edit.undo` |
| Spaces | `space.new`, `space.edit`, `space.delete`, `space.next`, `space.previous`, `space.switch1` to `space.switch9` |
| Command bar, mini window | `commandBar.open` (Ctrl+Shift+K, Command+Shift+K on a Mac), `miniWindow.new` (Alt+Shift+N), `miniWindow.openInSpace` |
| Archive, routing, data | `archive.open`, `archive.runCheck`, `archive.clear`, `routing.open`, `settings.open`, `shortcuts.open`, `backup.export`, `backup.import`, `arcImport.start`, `import.bookmarks` |
| Section X additions | `sidebar.toggleCompact`, `sidebar.selectAll`, `tab.togglePin`, `tab.nextInSpace`, `tab.previousInSpace`, `tab.showRecent`, `help.guide` |
| Peek | `peek.expand`, `peek.split`, `peek.close` |
| Split View | `split.with`, `split.withPrevious`, `split.openLink`, `split.remove`, `split.swap`, `split.pin` |
| Boosts | `boosts.open`, `boosts.zap`, `boosts.restore`, `boosts.disableAll`, `boosts.enableAll` |
| Media | `media.playPause`, `media.mute`, `media.next`, `media.previous`, `media.jump`, `media.pictureInPicture` |
| Pairing | `pairing.open` |

## Layout

```text
src/
  manifest.ts              the manifest for both targets, built from the command registry
  core/                    pure logic, no browser APIs: model, document edits, Arc import, backup,
                           routing, fuzzy matching, auto-archive policy, addresses, the command registry
  platform/
    capabilities.ts        the one place that answers "can this browser do X?"
    permissions.ts         optional permissions and the sentence shown before each is asked
    browser-id.ts          the only file allowed to read the user agent (for labels and pairing only)
  storage/
    keys.ts                every storage key
    store.ts               storage.local and storage.session, locks, the document
    archive-db.ts          the archive in IndexedDB (and, for Undo's 10 seconds, what a delete or clear took out)
    trusted-db.ts          the pairing token and approved Boost JavaScript, out of content scripts' reach
  bus/
    protocol.ts            every request and event, typed
    bus.ts                 request, handle, dispatch, emit, emitToTab, on
  background/
    service-worker.ts      the entry: installRuntime(FEATURES), nothing else
    runtime.ts             wires feature modules to the browser's events
    feature.ts             the FeatureModule contract
    features/              one file per feature module, listed in features/index.ts
    tracker.ts, reconcile.ts, layout.ts, items.ts, archive.ts, ...   shared worker machinery
  content/                 content scripts (injected on demand, never declared in the manifest)
  ui/
    shared/                theme, icons, menu, dialog, hooks
    sidepanel/             the sidebar: App, Sidebar (virtualised tree), views, slots.ts, features.ts
    commandbar/            the command bar page (overlay frame and small window)
    mini/, copy/           the mini window's start page and the copy helper window
static/                    the HTML shell of each page
tests/                     unit tests; tests/helpers/fake-chrome.ts is the fake browser
e2e/                       end-to-end tests and their harness
scripts/                   build, icons, keygen, package
```

Rules the code keeps, and tests enforce:

- The service worker holds no state. Every listener is added synchronously at start, reads storage,
  acts, and writes storage, and is safe to run twice (`tests/background/restart.test.ts`).
- No feature tests the browser's name. ESLint forbids reading the user agent outside
  `src/platform/browser-id.ts`, and `fetch`, `XMLHttpRequest`, `WebSocket`, `EventSource` and
  `sendBeacon` everywhere.
- Every feature is a module that can be switched off in settings and removed from the list without
  touching the others.

## Adding a feature

1. **Worker side.** Write `src/background/features/<name>.ts` exporting a `FeatureModule`
   (`src/background/feature.ts`) and add it to the list in `src/background/features/index.ts`. Its
   `id` is one of the `ModuleId` values in `src/core/model.ts` (`peek`, `splitView`, `boosts`,
   `media` and `pairing` are already there). Wrap browser listeners in `guard(id, fn)`.
2. **Messages.** In the same file, extend `Requests` and `Events` by declaration merging
   (`declare module '../../bus/protocol' { interface Requests { ... } }`) and answer them in the
   module's `handlers`.
3. **Commands.** Add entries to `COMMANDS` in `src/core/commands.ts` and their handlers to the
   module's `commands` map. They appear in the manifest, the command bar and the shortcut list.
4. **Storage.** Add a key named `lifeboat.<module>` to `src/storage/keys.ts` and use `readKey` and
   `updateKey`. Data that belongs in a backup goes in the document (`updateDocument`).
5. **Capabilities and permissions.** Name what the browser must have in the module's `requires`; ask
   for optional access with `requestAccess` from a user gesture.
6. **Sidebar UI.** Write `src/ui/sidepanel/features/<name>.tsx` that calls `contribute`,
   `contributeMenu`, `registerView` and `registerModuleInfo` from `src/ui/sidepanel/slots.ts`, and
   call it from `registerFeatures()` in `src/ui/sidepanel/features.ts`.
7. **Pages and content scripts.** Add the entry to `entries` in `scripts/build.mjs`; a new page also
   needs its HTML shell in `static/`.
8. **Tests.** Unit tests drive the module through the fake browser (`tests/helpers/worker.ts`); an
   acceptance scenario goes in `e2e/`.

## Tests

`npm test` runs everything under `tests/`. The shared fixtures in `../shared/fixtures` (Arc samples,
backup files, the routing table) are loaded directly, and every sample is compared with its expected
result. Sidebar and command bar components are rendered in happy-dom, including a first draw of the
sidebar with 500 open tabs that must stay under 100 ms.

`npm run e2e` starts Chrome for Testing headless, three files, one browser at a time:

- `e2e/extension.e2e.ts`, with `dist/chrome`: the extension id and the granted permissions; the first
  run; a backup made by the Mac app imported through the panel; Spaces collapsing and expanding their
  tab groups; a pinned item reusing its tab; the command-bar shortcut on `chrome://version` opening
  the small window; the mini window; the sidebar's measured render time with 500 tabs in the real
  panel; and that the extension requested nothing from the network.
- `e2e/features.e2e.ts`, with `dist/chrome-e2e`: every acceptance scenario of Peek, Split View,
  Boosts and media controls, on real pages of two local sites (`127.0.0.1` and `localhost`, each on
  its own port), with real windows, the browser's own Split View, registered content scripts, user
  scripts and sound.
- `e2e/pairing.e2e.ts`, with `dist/chrome-e2e`: pairing against `e2e/fake-app.mjs`, a Node script
  the harness registers in the test profile's `NativeMessagingHosts` as `com.lifeboat.host`, so the
  extension's real `connectNative` starts it. It plays the app by the protocol; the test plays the
  app's user through files. Among the checks: a tab opened in the browser is in a snapshot the app
  has read within 200 ms; every command of the protocol's table; chunked documents both ways; the
  app quit and the side panel still working; reconnection by the alarm (this one waits for the real
  half minute, twice); a service worker stopped by the browser connecting again when it wakes.

The test browser resolves no host name but `127.0.0.1` and `localhost`, where the harness serves its
pages.

- `e2e/additions.e2e.ts`, with `dist/chrome-e2e`: the section X additions (19 tests): a content
  script refused every privileged request (X9.9); the guide; icons only and text size; the closed
  folder's preview, the active item shown in a closed folder and folder delete; the Space drawer and
  wrap-around; selecting several tabs with one Undo; Clear's question and in-place Undo; next and
  previous tab in the Space and the pin toggle; typo tolerance and whole-phrase commands; bookmarks
  and history in the command bar; the recent-tab picker (tap, held walk over the page with the real
  modifier release, the small window on a browser page); the diagnostics log; hand-off tabs closed
  by the real one-minute alarm; Arc, bookmarks-file and Search-spaces imports through the real file
  inputs; and a second file, `X7`, that quits the browser for six seconds and checks the idle clock
  kept running.

The fake app is copied into the test profile before the browser starts it: a process the browser
starts may not be allowed to read the checkout (on an external volume macOS asks the user, and in an
automated run nobody answers, so the host would hang).

Set `LIFEBOAT_SHOTS=/some/folder` to have the end-to-end run save screenshots of the panel there.

### Against another Chromium-family browser

`LIFEBOAT_E2E_BROWSER` runs the same suite against another browser's executable, always in a fresh
temporary profile (never the browser's own):

```sh
npm run build && node scripts/build.mjs chrome --e2e
LIFEBOAT_E2E_BROWSER="/Applications/Brave Browser.app/Contents/MacOS/Brave Browser" \
  npx vitest run --config e2e/vitest.config.ts
```

The extension is loaded the same way everywhere, over the DevTools pipe (`Extensions.loadUnpacked`,
Puppeteer's `enableExtensions`): Brave 158, Edge 158, Vivaldi 8.3 and Opera 141 all accept it,
headless or not, without `--load-extension` (they accept that too, with
`--disable-features=DisableLoadExtensionCommandLineSwitch`). Two more switches:

- `LIFEBOAT_E2E_HEADFUL=1` runs with real windows, to tell a headless quirk from a real difference.
- `LIFEBOAT_E2E_PANEL=gesture` opens the side panel with `chrome.sidePanel.open()` from a real click
  in a page of the extension. Vivaldi 8.3 needs it: its browser process exits when the DevTools
  protocol presses an extension's toolbar button (`Extensions.triggerAction`), whatever the button
  does.

Scenarios follow what the browser has, as the capability module finds it: without Split View
(Opera 141) the Split View scenarios are skipped and Peek is checked to offer no "Open beside".
`e2e/pairing.e2e.ts` is skipped where the browser does not look for native messaging hosts in
`<user-data-dir>/NativeMessagingHosts` (Brave 158 and Opera 141), because the fake app may be
registered nowhere else.

### Per-browser notes

What each browser does differently, what the extension does about it, and what it says. Nothing
here tests the browser's name: each behaviour is found at run time or handled the same way for every
browser.

- **Where a new tab goes.** Chrome adds a tab the extension opens at the end of the window. Vivaldi
  8.3 opens every tab beside the active one, whatever `index` is asked for. Every tab the extension
  opens or reopens (a new tab in a Space, a pinned item, Undo) goes through `createTabAt` in
  `src/background/browser.ts`, which asks for the index and moves the tab there when the browser
  put it elsewhere. Tabs the user opens stay where the browser puts them.
- **Tab groups of one tab** (Vivaldi 8.3, Opera 141). `tabs.group` for a single tab answers with a
  group id and makes no group. Every new group is checked after it is made; when it was not made, the
  tab keeps its Space in Lifeboat's own record, leaves another Space's group if it was in one, and
  the Space's group forms with its second tab (the Space's loose tabs join a new group). Settings
  says so under Spaces once the browser has been seen to do it. Tab groups stay on. Opera 141 also
  puts the tab in a group for a moment and takes it out again; a report that a tab joined a group
  is acted on only if the tab is still in it, so the tab is not moved to the Space on show.
- **Tab groups rearranged by the browser** (Vivaldi 8.3, which turns groups into its own tab
  stacks). A group can get a new id and lose its name, with no tab-group event; it can also be
  dissolved. A group Lifeboat has no record of, whose tabs all belong to one Space, is taken as that
  Space's group and given its name back. Only a tab Lifeboat knew as pinned is regrouped when a
  change report says it is not pinned, so a report for any other tab moves nothing. And `tabs.group` on a tab already in that group moves it to the group's end in Vivaldi (Chrome
  leaves it), so only tabs not yet in the group are grouped. A tab can still show outside its
  Space's group for a moment in Vivaldi; the sidebar, Space switching and Clear go by Lifeboat's own
  record. This is the browser's behaviour, not something the extension can stop.
- **The side panel as a tab** (Vivaldi 8.3). The page in Vivaldi's side panel is reported as a tab
  of the window (it has an id and an index) that `tabs.query` does not list. The extension does not
  count it among the user's tabs.
- **Escape in the command bar** (Vivaldi 8.3). Escape takes the focus out of the search field, so the
  second Escape would land outside the bar. The bar handles keys that land anywhere on its page, and
  puts the focus back in the field after clearing it.
- **User scripts** (Vivaldi 8.3). Vivaldi keeps Chromium's per-extension "Allow User Scripts"
  switch (the harness turns it on the way the extensions page does, `developerPrivate`; whether
  Vivaldi's own extensions page shows it was not checked here) but, unlike Chrome, lets `userScripts.getScripts()` succeed
  while it is off and refuses only a registration ("No changes to loaded scripts would result from
  this operation."). The extension checks by registering and removing a script for an address that
  cannot exist, so the editor waits for the switch and says so, as in Chrome.
- **Sleeping tabs** (Edge 158). Edge freezes background tabs (`tab.frozen`); a script injected into
  a frozen tab, or a message sent to it, gets no answer until the tab is shown. Lifeboat waits at
  most two seconds for any one tab, so a frozen tab never holds up a Boost or media control in the
  others (it once held the Boosts lock for good, and every later Boost change with it).
- **Keyboard in the side panel** (Vivaldi 8.3, test harness only). Vivaldi delivers the DevTools
  protocol's key presses only to the part of the window that has focus, and a tab brought forward
  takes it; the tests click into the panel first, as a person does (`focusPanel` in
  `e2e/harness.ts`).
- **The archive database in tests** (test harness only). The tests read the archive from the
  worker's context. Opening it without a version creates an empty version 1 when it does not exist
  yet, and a connection left open then holds up the extension's own opening of version 2: in Vivaldi
  8.3 every tab event waited behind it for about half a minute, long enough to break the Split View
  scenarios. The helpers never create the database and close it after reading.
- **Stopping the service worker** (test harness only). Where the Stop button of
  `chrome://serviceworker-internals` does not take (Vivaldi 8.3, now and then), the harness stops the
  worker with the DevTools protocol's `ServiceWorker.stopAllWorkers`.

## The section X additions

Each is a feature module that can be switched off in Settings > Features, and each is feature-detected
through `src/platform/capabilities.ts`, never by browser name.

| Addition | Where | What the browser decides instead, or does not allow |
| --- | --- | --- |
| X1 Arc import reads imperfect files | `src/core/arc-import.ts`, `src/core/import-plan.ts` | The extension is handed one file and cannot see whether Arc is running, so the pick step asks the user to quit Arc and says importing anyway may give a copy a few seconds old. Every Space and item keeps its `arcId`. |
| X2 Bookmarks file, Search spaces file | `src/core/bookmarks-import.ts`, `src/core/search-spaces-import.ts`, `src/ui/sidepanel/OtherImportsView.tsx` | — |
| X3 Open in another browser | `src/core/open-elsewhere.ts`, `src/background/features/open-elsewhere.ts`, `src/ui/shared/open-elsewhere.ts` | Only while paired. An extension cannot start another browser and the pairing protocol has no request for it, so the extension hands the app's own `lifeboat://open?url=…&browser=…&profile=…` link (X4) to the operating system; the browser asks once before passing it to the app. The choices are the app's connected browsers (all schema browser ids if it has named none) and the profiles the document knows. Row menus (tabs, pinned tabs, favorites), the archive (globe button, or Shift+F10 on a row) and Alt+Return in the command bar (Open With, with the mini window first). |
| X5 Sidebar comforts | `Sidebar.tsx`, `Spaces.tsx` | The browser decides the panel's side and width and sets a smallest width; no floating, edge reveal or trackpad tap. Settings says so. |
| X6 Command bar | `src/core/fuzzy.ts`, `src/ui/commandbar/results.ts` | — |
| X7 Auto-archive details | `src/core/archive-policy.ts`, `src/background/archive.ts` | — |
| X8 Routing details | `src/core/routing.ts` | There are no links from other apps inside a browser, so the fallback is never used here: a tab no rule matches stays where it opened. |
| X9.1 Recent-tab picker | `src/background/recent.ts`, `src/ui/recent/`, `src/content/recent-overlay.ts` | The browser reports a shortcut being pressed, never released, and an extension gets no key events while a web page has the keyboard. So a tap switches at once; a second press while the modifier is held opens the picker (over the page where the overlay access is given, otherwise a small window), whose own page then sees the release. No default key: the four suggested-key slots are taken. |
| X9.2 Bookmarks and history sources | `src/platform/browser-sources.ts` | Off until switched on; the permission is asked at that moment. Not in Safari (no API). |
| X9.3 to X9.8 | `src/background/multi.ts`, `src/background/features/handoff.ts`, `src/background/guide.ts`, `src/background/diagnostics.ts` | On a Mac, Control-click is the context menu, so Command-click selects. |
| X9.9 Who may ask | `src/bus/bus.ts`, `src/storage/trusted-db.ts`, `src/ui/commandbar/ticket.ts` | Content scripts get an allow-list of 13 harmless requests; every refusal is logged by request type only. No content script reads storage (the Boost page script asks for its own site's Boost), the worker asks the browser to keep `storage.local` to trusted contexts where it agrees, and a Boost's JavaScript runs only when its exact code was approved in Lifeboat's own page on this device. The command bar and recent-tab picker pages work only for the worker's one-time tickets: a frame's ticket is spent by the first frame, and a window carries a one-time nonce instead of its tab and window. |

## Marketing captures

`npm run capture` builds both targets, starts Chrome for Testing headless at device scale 2, and
loads `dist/chrome-e2e` (the code of `dist/chrome` with its optional permissions granted at install,
since nobody can answer the browser's prompts). It brings in the invented data set
`e2e/fixtures/demo.lifeboat.json` through the extension's own backup import, opens invented pages at
`*.example.com/org/net` addresses that a local server answers as the browser's proxy (nothing leaves
the machine, and HTTPS is refused), and saves the sidebar, the command bar, the archive, settings,
Peek over a page, a Boost being edited and the boosted page, the media rows and the recent-tab
picker, each in light and dark, into `../marketing/captures/extension/` with a `manifest.json`.
Peek is a small browser window over the page; a headless browser photographs pages, not windows,
so that one image places the two real captures where the two windows are, and the manifest says so.
The two demo players play a very quiet tone for about a minute.

## Not built: on-device tidy features (A1)

Tidy tabs, tidy titles and the hover summary would use the browser's built-in model. In Chrome 158
the `Summarizer` and `LanguageModel` interfaces exist in extension pages and in the service worker,
so their presence can be detected at run time; on the build machine both answer `availability()`
with `unavailable` (the model is several gigabytes and the test browser has no network), so nothing
written against them could be run even once. Rather than ship three features nobody has seen work,
none is shipped. The place for them is a feature module of their own, shown only when
`availability()` is not `unavailable`.

