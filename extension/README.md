# Lifeboat browser extension

Spaces, a sidebar of favorites, pinned tabs and folders, a searchable tab archive, link routing, a
command bar and mini windows, on top of the browser you already use. One TypeScript source tree,
Manifest V3, built for Chromium-family browsers (`dist/chrome`) and for Safari (`dist/safari`).

The extension makes no network requests of its own and collects nothing. Everything it stores stays in
the browser profile: the model in `storage.local`, the archive in IndexedDB.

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
| `npm run e2e` | Builds `dist/chrome`, loads it into Chrome for Testing and runs the acceptance scenarios. |
| `npm run lint` | TypeScript in strict mode, then ESLint. |
| `npm run package` | Makes a minified release build and `dist/lifeboat-chrome-<version>.zip` for the store. |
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

Safari: `dist/safari` is the input for Apple's converter
(`xcrun safari-web-extension-converter dist/safari`). The Safari app wrapper is not part of this
directory.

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

Optional, asked for at the moment of need with one sentence saying why
(`src/platform/permissions.ts`): `activeTab` + `scripting` (command bar on top of the page),
`favicon` (site icons from the browser's own store), `clipboardWrite` (copy without an extra key
press), `downloads`, `nativeMessaging`, `userScripts`, and site access. Without any of them the core
works: the command bar opens in a small window, rows show a letter instead of a site icon.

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
    archive-db.ts          the archive in IndexedDB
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

`npm run e2e` starts Chrome for Testing headless with `dist/chrome` loaded, and checks: the extension
id and the granted permissions; the first run; a backup made by the Mac app imported through the
panel; Spaces collapsing and expanding their tab groups; a pinned item reusing its tab; the
command-bar shortcut on `chrome://version` opening the small window; the mini window; the sidebar's
measured render time with 500 tabs in the real panel; and that the extension requested nothing from
the network. The test browser resolves no host name but `127.0.0.1`, where the harness serves its
pages.

Set `LIFEBOAT_SHOTS=/some/folder` to have the end-to-end run save screenshots of the panel there.
