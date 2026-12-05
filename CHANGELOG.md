# Changelog

All notable changes to Lifeboat are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/). The Mac app, the browser extension and the Windows app
share one version number, because they share one data file.

## 1.0.0 - 2026-12-05

The first release: Arc's workflow on top of the browser you already use, as a Mac app, a browser
extension (Chromium and Safari builds) and a Windows app, all reading the same data file (backup
schema version 1).

### Mac app (macOS 14 and later)

- **Setup and browser connection (F1).** Finds Chrome, the other Chromium browsers and Safari, lists
  Chrome profiles by name, asks for each macOS permission with one sentence first, names the problem
  and the one fix when access is refused, reconnects when a browser quits or restarts, and never
  lists private or Incognito windows. Setup can finish with no browser.
- **Arc import (F2, X1).** Finds `StorableSidebar.json`, previews Spaces, folders, pins and
  favorites per Space with each Space's Arc profile, lets you choose a home browser per Space, opens
  nothing, never duplicates on a second import (items remember their Arc id), reads imperfect files
  by skipping and counting stray items, and changes nothing when a file is damaged. Import Anyway
  while Arc is running.
- **Spaces (F3).** Colour, icon, home browser, Chromium profile, per-Space archive period; switch by
  click, shortcut or swipe; delete with 10 seconds of Undo; tabs reopen only when you enter a Space.
- **Sidebar (F4, X5).** Favorites, pinned tabs, folders three deep, open tabs; drag to pin, unpin,
  reorder and file; rename; return to the pinned address; Clear with Undo. Floats, or docks and
  attaches to the browser window on every display. Compact icons-only mode, text size, folder
  previews, Space drawer, wrap-around, haptic ticks, screen-edge reveal. 500 tabs draw in under
  100 ms (18 ms measured).
- **Mini window (F5).** Links from other apps open in a chromeless Chrome window or a small Safari
  window; Open in Space; idle mini windows are archived after six hours.
- **Link routing (F6, X8).** Rules by address, host or regular expression and by source app, to a
  Space, browser, Chromium profile or the mini window; drag to reorder; a test field; host values
  normalised and compared in their ASCII form.
- **Command bar and quick keys (F7, X6).** Global shortcut, optional ⌘T takeover, fuzzy and
  typo-tolerant search across every Space and browser within 50 ms per keystroke, every command as
  an action, Open With on Option-Return; copy address, copy as Markdown link, previous tab.
- **Auto-archive (F8, X7).** Per-Space idle periods on wall-clock time, a searchable SQLite archive
  filtered by Space, restore through the routing rules, the entry written before any tab is closed.
- **Backup file (F9).** Export and import with Merge or Replace and a preview, daily automatic
  backups (last 7), newer files refused, older ones upgraded, Undo for imports.
- **Pairing with the extension (E6).** Native messaging host for Chromium browsers and the in-app
  handler for Safari; live tab events instead of polling; the sidebar gains tab groups, playing
  tabs, Peek, Split View and Boost switches.
- **Additions (X2 to X9).** Bookmarks HTML and Search `search-spaces` import; Open in another
  browser; `lifeboat://` links and Shortcuts actions (Open in Space, Switch Space); recent-tab
  picker; bookmarks and history in the command bar while paired; multi-select with one Undo; Clear
  that says what it will do; hand-off tab cleanup; next and previous tab in a Space; first-run
  guide; local diagnostics log with no addresses or titles; panels over full-screen windows.
- Demo mode (`--demo`) and a snapshot harness that drew every picture in `marketing/captures/mac`.
- An optional daily update check against GitHub releases, which can be turned off.

### Browser extension (Chromium 121 and later; Safari 18.4 and later inside the Mac app)

- **Core (E1).** Spaces as tab groups (or a window per Space), the sidebar in the side panel,
  favorites, pins and folders, the archive in IndexedDB, the command bar as an overlay or a small
  window, mini windows, routing by address, Arc and backup import through a file picker, every limit
  stated in settings.
- **Peek (E2).** Links from pinned tabs that leave the site, and Shift+click anywhere, open in a
  preview window over the page; expand, open beside, close; sites compared by registrable domain.
- **Split View (E3).** Drives Chrome's own Split View (Chrome 155 and later); pairs shown as one row
  and pinnable as one item.
- **Boosts (E4).** Tint, light or dark, font, text size, Zap, CSS before first paint, and JavaScript
  only through the browser's user scripts switch and only for code approved on this device.
- **Media controls (E5).** A row per playing tab with play, pause, mute, next, previous,
  picture-in-picture and jump to tab.
- **Pairing (E6)** with the Mac and Windows apps; section X additions as in the apps where an
  extension can carry them.
- No network requests of its own; site access asked one site at a time.

### Windows app (Windows 10 version 1809 and 11, x64 and ARM64)

- The same features F1 to F9 and the section X additions, with Chromium browsers. Links, profiles,
  routing and mini windows through launch options; tab awareness through the paired extension;
  Ctrl+Alt default shortcuts; optional Ctrl+T takeover; docking that follows the browser window;
  per-user Inno Setup installer with no administrator rights.
- Compiled and covered by 915 automated tests, but **not yet run on Windows**.

### Shared

- `shared/schema`: the backup file schema, the pairing protocol and the canonical command ids.
- `shared/fixtures`: Arc, backup, bookmarks, Search and routing samples with expected results, read
  by all three test suites.
- `shared/integration`: runs the three products against each other, including real pairing.

### Known limitations in 1.0.0

Not signed with a Developer ID or notarized; Windows binaries unsigned; not in the Chrome Web Store;
Arc import not yet tried on a real Arc file; Safari private-window detection and the Safari build of
the extension not yet checked in a real Safari; only Chrome and Safari tested live; the on-device
tidy features (A1) not built. See the README's "Known limitations".

