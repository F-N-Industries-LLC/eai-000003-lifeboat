<p align="center">
  <img src="shared/brand/mark-128.png" width="96" height="96" alt="The Lifeboat mark, a ring buoy">
</p>

<h1 align="center">Lifeboat</h1>

<p align="center">
  <b>Arc's workflow on the browser you already use.</b><br>
  Spaces, a sidebar of favorites, pinned tabs and folders, a command bar, a mini window,
  link routing and auto-archive, for Chrome, the rest of the Chromium family and Safari.<br>
  Free and open source (MIT). No account. Nothing leaves your device.
</p>

<p align="center">
  <img src="docs/screenshots/hero.png" alt="The Lifeboat sidebar in the Work Space beside the command bar, searching open tabs across Spaces and browsers">
</p>

> **Lifeboat is not a browser.** It never renders a web page. Every page you see is a window or a
> tab of a browser you already have installed. Lifeboat organises them, the way Arc did.

## Contents

- [Why now](#why-now)
- [What you get](#what-you-get)
- [Three products, one data file](#three-products-one-data-file)
- [What works where](#what-works-where)
- [Install](#install)
- [First steps](#first-steps)
- [Keyboard shortcuts](#keyboard-shortcuts)
- [Importing from Arc](#importing-from-arc)
- [Privacy](#privacy)
- [Architecture](#architecture)
- [Repository layout](#repository-layout)
- [Building and testing](#building-and-testing)
- [Known limitations](#known-limitations)
- [Roadmap](#roadmap)
- [Credits](#credits)
- [Licence and notices](#licence-and-notices)

## Why now

Arc stops working on Mac and Windows on **December 22, 2026**. Accounts are deactivated, personal
data is deleted within 30 days, and Arc will not be open-sourced
([TechCrunch](https://techcrunch.com/2026/10/22/arc-browser-sunsets-december-22-as-the-browser-company-doubles-down-on-dia/)).
Many Arc users have a sidebar they have built up over years: Spaces, pinned tabs in nested folders,
favorites, and habits like a mini window for links from Slack and a command bar for everything else.

Lifeboat brings that workflow to the browser you move to. It reads Arc's sidebar file, rebuilds your
Spaces and pins, and opens nothing until you click. The goal is to be working the same way within
five minutes of installing it.

If you still use Arc, copy `~/Library/Application Support/Arc/StorableSidebar.json` somewhere safe
now. Whether Arc leaves that file on disk after the shutdown is not known.

## What you get

| | |
| --- | --- |
| **Spaces** | Named Spaces with their own colour, icon, home browser and (for Chromium browsers) profile. Switching shows only that Space's tabs and brings its window forward. Switch by click, shortcut, or two-finger swipe on the sidebar. Deleting a Space archives its tabs first and can be undone. |
| **Sidebar** | Favorites (shared by every Space), pinned tabs with folders three levels deep, and open tabs, in one list. A pinned item never opens two tabs and remembers its address. Floats, or docks to the browser window and moves with it. Compact icons-only mode, text size, folder previews, multi-select. |
| **Command bar** | One shortcut over any app: open tabs in every Space and browser, favorites and pins, the archive, every action, then "Open address" or "Search the web". Fuzzy, typo-tolerant, under 50 ms per keystroke with 500 tabs and 10,000 archived pages. |
| **Mini window** | Make Lifeboat the default browser and links from other apps open in a small temporary window. Keep the page by sending it to a Space, or leave it and it is archived after six hours. |
| **Link routing** | Rules by address or by the app a link came from, sending it to a Space, a browser, a Chromium profile or the mini window. First match wins; a test field shows which rule an address would hit. |
| **Auto-archive** | Tabs you have not looked at for a Space's period (12 hours by default) close themselves into a searchable archive. Pinned items, favorites and the active tab are never archived. A tab is written to the archive before it is closed. |
| **Quick keys** | Copy the current address, copy it as a Markdown link, jump to the previous tab, and a recent-tab picker across every browser and Space. |
| **Backup file** | Everything in one JSON file that the Mac app, the extension and the Windows app all read. Merge or Replace, with a preview first. Daily automatic backups in the apps. |
| **In the page** (extension) | Peek previews, Chrome's own Split View driven from the sidebar, Boosts (per-site tint, font, text size, Zap, CSS and approved JavaScript) and media controls. |

<p align="center">
  <img src="docs/screenshots/spaces-switching.gif" width="308" alt="Animation: the Mac sidebar switching from the Work Space to Personal, Side Project and Reading, each in its own colour">
</p>
<p align="center"><sub>Switching through four Spaces. Each frame is an unaltered capture of the Mac app in demo mode, scaled down.</sub></p>

### Gallery

Every picture below was drawn by the real application: the Mac app in its demo mode (pretend
browsers, invented pages) and the extension running in Chrome for Testing. Nothing is mocked up.

| | |
| --- | --- |
| <img src="docs/screenshots/mac-sidebar.png" width="260" alt="Mac sidebar in the Work Space with favorites, nested pinned folders and open tabs"><br><sub>**Mac sidebar.** Favorites, pinned tabs in nested folders, open tabs, and the Space bar at the bottom.</sub> | <img src="docs/screenshots/mac-space-drawer.png" width="260" alt="The Space drawer listing four Spaces with tab counts and shortcuts"><br><sub>**Space drawer.** Switch, reorder and add Spaces from the sidebar header.</sub> |
| <img src="docs/screenshots/mac-command-bar.png" alt="The command bar in dark mode searching open tabs across Spaces and browsers"><br><sub>**Command bar.** Results from every Space and browser, with Open With on Option-Return.</sub> | <img src="docs/screenshots/mac-command-bar-typo.png" alt="The command bar finding Sprint board from the misspelt query sprnit board"><br><sub>**Typos forgiven.** "sprnit board" still finds "Sprint board", ranked below exact matches.</sub> |
| <img src="docs/screenshots/mac-arc-import.png" alt="The Import from Arc window previewing 3 Spaces and 12 pinned tabs"><br><sub>**Arc import.** A preview per Space, a home browser for each, and a list of what will not come over.</sub> | <img src="docs/screenshots/mac-archive.png" alt="The archive window with search, Space filters and a Restore button"><br><sub>**Archive.** Search, filter by Space, restore in place.</sub> |
| <img src="docs/screenshots/mac-routing.png" alt="Link Routing settings with four rules, a fallback and a test field"><br><sub>**Link routing.** Rules by host, address or source app; the test field shows the result.</sub> | <img src="docs/screenshots/mac-recent-tabs.png" width="360" alt="The recent tabs picker listing tabs from Chrome and Safari across Spaces"><br><sub>**Recent tabs.** Hold the modifier and repeat the key to walk back; let go to switch.</sub> |
| <img src="docs/screenshots/mac-mini-window-open-in-space.png" alt="The mini window's Open in Space chooser listing four Spaces"><br><sub>**Mini window.** Send the page to a Space with one key.</sub> | <img src="docs/screenshots/mac-sidebar-docked.png" alt="The docked sidebar attached to the left of a window"><br><sub>**Docked sidebar.** The window on the right is the demo's labelled stand-in for a browser, not a real browser; docking to a real one needs Accessibility permission and was not captured.</sub> |
| <img src="docs/screenshots/ext-sidebar.png" width="260" alt="The extension's side panel in Chrome with pinned folders, open tabs and two media players"><br><sub>**Extension side panel** in Chrome, with media rows at the bottom.</sub> | <img src="docs/screenshots/ext-boost-editor.png" width="260" alt="The Boost editor with tint, font, text size, Zap, CSS and a JavaScript notice"><br><sub>**Boost editor.** JavaScript stays off until the browser's own user-scripts switch is on.</sub> |
| <img src="docs/screenshots/ext-command-bar.png" alt="The extension's command bar as an overlay on a page"><br><sub>**Extension command bar** over a page.</sub> | <img src="docs/screenshots/ext-peek.png" alt="A Peek preview of another site over a dimmed page"><br><sub>**Peek.** Peek is a small browser window over the page; a headless browser photographs pages, not windows, so this image places two real captures (the page and the Peek window) where the two windows are.</sub> |

More pictures, in light and dark, are in [`marketing/captures`](marketing/captures).

## Three products, one data file

| | Lifeboat for Mac | Lifeboat extension | Lifeboat for Windows |
| --- | --- | --- | --- |
| **What it is** | Native Swift app (SwiftUI and AppKit), in the menu bar and the Dock | One web extension source, built for Chromium browsers and for Safari | Native .NET 11 WPF app in the notification area |
| **Runs on** | macOS 14 or later | Chromium 121 or later (Split View needs 155); Safari 18.4 or later inside the Mac app | Windows 10 (version 1809) and 11, x64 and ARM64 |
| **Browsers** | Chrome (and Beta, Dev, Canary), Chromium, Brave, Edge, Vivaldi, Opera, Safari, Safari Technology Preview | The browser it is installed in | Chrome, Edge, Brave, Vivaldi, Chromium, Opera |
| **How it sees tabs** | Apple Events, after one macOS permission prompt per browser; live events from the extension when paired | The browser's own extension APIs | Only through the paired extension (Windows has no Apple Events) |
| **Best at** | Links from other apps, the mini window, routing across browsers and profiles, a global command bar, one-click Arc import | In-page features: Peek, Split View, Boosts, media controls; no app needed | The same as the Mac app, for PC users |

All three read and write the same document, defined by
[`shared/schema/backup.schema.json`](shared/schema/backup.schema.json). When an app and the
extension are both installed they pair after one confirmation
([`pairing-protocol.md`](shared/schema/pairing-protocol.md)): the app stops polling that browser,
receives tab changes as they happen, and its sidebar gains the extension's tab groups, playing
tabs, Peek, Split View and Boost switches. Either one keeps working with all data if the other is
removed.

## What works where

"Yes" means the feature's acceptance scenarios pass against that browser's driver or APIs in the
automated suites. The [known limitations](#known-limitations) say which of these have also been
seen working against a real browser.

| Feature | Mac app + Chrome / Chromium | Mac app + Safari | Extension alone (Chromium) | Extension, Safari build | Windows app |
| --- | --- | --- | --- | --- | --- |
| See, open, close, focus tabs | Yes, by Apple Events (polling: 1 s in front, 5 s behind) | Yes, by Apple Events | Yes, live events | Yes; cannot move tabs | Only with the extension paired in that browser |
| Spaces | A browser window, optionally tied to a profile | A Safari window, no profile | A set of tab groups in one window (or a window per Space) | Window per Space (no tab groups) | Like the Mac app |
| Sidebar: favorites, pins, folders | Own panel, floats or docks | Own panel, floats or docks | Chrome's side panel (the browser decides its side and width) | No side panel in Safari; the Mac app's sidebar is used | Own window, floats or docks |
| Docking to the browser window | Attaches and resizes the browser to share its room; needs Accessibility | Same | No: the browser places its side panel | No | Docks beside the window and follows it |
| Arc import | Finds the file itself | Finds the file itself | You pick the file | Through the Mac app | You pick the file |
| Bookmarks file, Search export import | Yes | Yes | Yes | Through the Mac app | Yes |
| Auto-archive and archive | Yes | Yes | Yes | Through the Mac app | Yes (needs the extension to see tabs) |
| Mini window | Chromeless (`--app`), signed in | A small ordinary window that keeps its toolbar | A popup-type window, by shortcut or right-click | Through the Mac app | Chromeless (`--app`) |
| Links from other apps, routing | By address and source app, to a Space, browser, profile or mini window | Same, no profile targets | By address only, after the tab opens; no browser destination | Through the Mac app | By address and the app in front when the link arrives |
| Command bar | Any global shortcut; optional ⌘T takeover (Accessibility) | Same | Own shortcut, as an overlay or a small window on browser pages | Through the Mac app | Global shortcut; optional Ctrl+T takeover |
| Recent tabs, copy address, Markdown link | Yes | Yes | Yes, own shortcuts | Through the Mac app | Yes |
| Open in another browser (X3) | Yes | Yes | Only while paired with an app | Through the Mac app | Yes |
| Tab groups | Shown when paired | — | Yes | — | Shown when paired |
| Peek | When paired | When the Safari build is on | Yes | Yes (built, not yet run in Safari) | When paired |
| Split View | When paired | — | Yes, Chrome 155+ | — | When paired |
| Boosts | When paired | Colours, fonts, Zap | Yes, including approved JavaScript | Colours, fonts, Zap; no user JavaScript | When paired |
| Media controls | When paired | When the Safari build is on | Yes | Yes | When paired |
| Bookmarks and history in the command bar | When paired, off by default | — | Yes, off by default | — | When paired, off by default |
| On-device tidy features (A1) | — | — | Not built | — | — |

Where a browser cannot do something, Lifeboat hides the feature or says so beside it in settings.
It never fakes it.

## Install

There is no Developer ID signature, notarization, App Store or Chrome Web Store listing yet. You
build each product from this repository, or download a build that the repository's maintainers
attach to a GitHub release or that the Windows workflow produces. Expect your operating system to
warn you the first time.

### Mac

Requirements: macOS 14 or later, Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`) and Node 22 or later (for the Safari build of the extension, which the app
carries inside it).

```sh
(cd extension && npm ci && npm run build:safari)
apple/scripts/package.sh            # Release build, ad-hoc signature, then apple/build/dist/Lifeboat.dmg
```

`package.sh` also mounts the image, checks the signature of the app inside it and starts that copy
in demo mode once (skip that with `--no-verify`). Open `apple/build/dist/Lifeboat.dmg` and drag
Lifeboat to Applications.

**Gatekeeper.** The app is signed ad hoc, not with a Developer ID, so macOS will not open it with a
double-click the first time. Control-click (or right-click) Lifeboat in Applications and choose
**Open**, then **Open** again. If no Open button appears (macOS 15 and later), go to
**System Settings > Privacy & Security** and click **Open Anyway** next to the message about
Lifeboat.

For a quick look without touching your real browsers or data:

```sh
apple/scripts/build.sh
apple/build/Build/Products/Debug/Lifeboat.app/Contents/MacOS/Lifeboat --demo
```

Signing and notarizing with your own Developer ID is supported by the same script; see
[`apple/README.md`](apple/README.md).

### Browser extension (Chrome, Edge, Brave, Vivaldi, other Chromium browsers)

Requirements: Node 22 or later.

```sh
cd extension
npm ci
npm run build          # writes extension/dist/chrome
```

Open `chrome://extensions` (or `edge://extensions`, `brave://extensions`), switch on
**Developer mode**, choose **Load unpacked** and pick `extension/dist/chrome`. The unpacked build
has a fixed id, `efcphpecpdebelncgmhnidioodogjocl`
([`shared/schema/extension-id.json`](shared/schema/extension-id.json)), which is the id the apps
trust for pairing.

`npm run package` makes the store zip, `extension/dist/lifeboat-chrome-1.0.0.zip`. That build has
no fixed key, so if you load it unpacked it gets another id and the apps will not pair with it
unless told its id (see [`windows/README.md`](windows/README.md), `LIFEBOAT_EXTENSION_IDS`).

The Safari build is not installed separately: it ships inside the Mac app. Enable it in
**Safari > Settings > Extensions** after installing Lifeboat for Mac; see
[`apple/SafariExtension/README.md`](apple/SafariExtension/README.md).

### Windows

The Windows app is built, tested, installed and started on Windows by the workflow below on every
change, but has not yet been used by hand on a Windows PC. Read [Known limitations](#known-limitations)
before relying on it.

![The Windows app's setup window, captured on GitHub's Windows runner](docs/screenshots/windows-setup.png)

- **From GitHub Actions.** The [Windows workflow](.github/workflows/windows.yml) builds, tests and
  publishes on `windows-latest` and uploads `lifeboat-windows-installers` (per-user Inno Setup
  installers for x64 and ARM64) and `lifeboat-windows-executables`. Open the workflow's latest run
  on the repository's Actions tab and download the artifact.
- **From source**, with the .NET 11 SDK (works from macOS or Linux too):

  ```sh
  cd windows
  dotnet publish src/Lifeboat.App -p:PublishProfile=win-x64     # or win-arm64
  ```

  This writes `Lifeboat.exe` and `lifeboat-host.exe` to `windows/publish/win-x64/`. Keep the two
  in the same folder and run `Lifeboat.exe`. The installer script is
  `windows/installer/Lifeboat.iss` (Inno Setup 6.3 or later).

**SmartScreen.** The executables and installer are not code-signed, so Windows SmartScreen will say
it protected your PC. Choose **More info**, then **Run anyway**. Installing needs no administrator
rights; uninstalling leaves your data in `%LOCALAPPDATA%\Lifeboat`.

## First steps

**Mac**

1. Open Lifeboat. Setup lists the browsers it found (with Chrome's profiles by name) and lets you
   choose which to connect. Private and Incognito windows are never listed or stored.
2. Allow access when macOS asks. One sentence before each prompt says what it is for. Setup can
   finish with no browser connected.
3. If you used Arc, choose **Import from Arc**. Lifeboat finds the sidebar file, shows a preview,
   and asks you to quit Arc first (or offers Import Anyway).
4. Open the sidebar from the life ring in the menu bar, or press `⌃⌘S`. Press `⌃⌥Space` for the
   command bar.
5. To catch links from other apps, choose **Make Default** in settings; macOS asks you to confirm.
   Docking, the ⌘T takeover and the screen-edge reveal ask for Accessibility only when you turn
   them on.

A short checklist in the sidebar (make a Space, pin a tab, open the command bar, import from Arc)
ticks itself off as you go.

**Extension**

1. Load it as above and click its toolbar button, or press `Alt+S`, to open the side panel.
2. Import an Arc sidebar file, a backup from the app, or a bookmarks file from the sidebar's menu.
3. Press `Ctrl+Shift+K` (`⌘⇧K` on a Mac) for the command bar.
4. To pair with the Mac or Windows app: **Settings > Lifeboat app > Pair with the Lifeboat app**,
   then confirm once in the app.

**Windows**

Start `Lifeboat.exe`. Setup lists the installed browsers. Lifeboat can open links, route them and
make mini windows straight away; to see a browser's tabs, install the extension in that browser and
pair it. To catch links from other apps, choose **Make default**, then pick Lifeboat in Windows'
Default apps page (Windows does not let an app make itself the default).

## Keyboard shortcuts

Every action is a command with a rebindable shortcut (constitution principle 10). The ids come from
[`shared/schema/commands.json`](shared/schema/commands.json) and are the keys of
`settings.shortcuts` in the backup file, so a shortcut you set travels between products. The keys
below are each product's defaults.

- `·` no default key: the command is in the command bar and menus, and you can give it a key in
  settings (in the extension, at `chrome://extensions/shortcuts`).
- `—` the command does not exist in that product.
- In the apps, extension-only commands (Peek, Split View, Boosts, media) work only while the
  extension is paired.
- A browser accepts four suggested keys per extension, which is why the extension has so few
  defaults.

| Command id | What it does | Mac | Windows | Extension |
| --- | --- | --- | --- | --- |
| `commandBar.open` | Open the command bar | `⌃⌥Space` | `Ctrl+Alt+Space` | `Ctrl+Shift+K` (`⌘⇧K` on a Mac) |
| `sidebar.toggle` | Show or hide the sidebar | `⌃⌘S` | `Ctrl+Alt+S` | `Alt+S` |
| `sidebar.clear` | Clear open tabs | `⌃⌘⌫` | `Ctrl+Alt+X` | · |
| `sidebar.newFolder` | New folder | · | · | · |
| `sidebar.dockLeft` | Dock the sidebar to the left | · | · | — |
| `sidebar.dockRight` | Dock the sidebar to the right | · | · | — |
| `sidebar.float` | Float the sidebar | · | · | — |
| `sidebar.toggleCompact` | Switch the sidebar between full and icons only | `⌃⌘B` | `Ctrl+Alt+I` | · |
| `sidebar.selectAll` | Select every open tab in the Space | `⌃⌘A` | · | · |
| `space.new` | New Space | · | · | · |
| `space.edit` | Edit the current Space | · | · | · |
| `space.delete` | Delete the current Space | · | · | · |
| `space.next` | Next Space | `⌃⌘]` | `Ctrl+Alt+]` | · |
| `space.previous` | Previous Space | `⌃⌘[` | `Ctrl+Alt+[` | · |
| `space.switch1` … `space.switch9` | Switch to Space 1 to 9 | `⌃1` … `⌃9` | `Ctrl+Alt+1` … `9` | · |
| `tab.pin` | Pin the current tab | `⌃⌘D` | `Ctrl+Alt+D` | · |
| `tab.unpin` | Unpin the current tab | `⌃⇧⌘D` | `Ctrl+Alt+Shift+D` | · |
| `tab.togglePin` | Pin or unpin the current tab | `⌃⌥D` | `Ctrl+Alt+T` | · |
| `tab.addToFavorites` | Add the current tab to Favorites | · | · | · |
| `tab.close` | Close the current tab | · | · | · |
| `tab.moveToSpace` | Move the current tab to another Space | · | · | · |
| `tab.returnToPinnedAddress` | Return the current tab to its pinned address | · | · | · |
| `tab.copyUrl` | Copy the current tab's address | `⇧⌘C` | `Ctrl+Alt+C` | `Alt+Shift+C` |
| `tab.copyMarkdownLink` | Copy the current tab as a Markdown link | `⌥⇧⌘C` | `Ctrl+Alt+Shift+C` | · |
| `tab.switchToPrevious` | Switch to the previously used tab | `⌃⌥Tab` | `Ctrl+Alt+P` | · |
| `tab.showRecent` | Choose from recently used tabs (hold the modifier, repeat, release) | `⌥Tab` | `Ctrl+Alt+R` | · |
| `tab.nextInSpace` | Next tab in this Space | `⌥⌘↓` | `Ctrl+Alt+.` | · |
| `tab.previousInSpace` | Previous tab in this Space | `⌥⌘↑` | `Ctrl+Alt+,` | · |
| `tab.openInBrowser` | Open the current tab in another browser | · | · | — |
| `miniWindow.new` | New mini window | `⌥⌘N` | `Ctrl+Alt+N` | `Alt+Shift+N` |
| `miniWindow.openInSpace` | Open the mini window's page in a Space | `⌃⌘O` | `Ctrl+Alt+O` | · |
| `archive.open` | Open the archive | `⌃⌘Y` | `Ctrl+Alt+Y` | · |
| `archive.runCheck` | Archive idle tabs now | · | · | · |
| `archive.clear` | Clear the archive | · | · | · |
| `edit.undo` | Undo | `⌃⌘Z` | `Ctrl+Alt+Z` | · |
| `routing.open` | Open link routing | · | · | · |
| `settings.open` | Open settings | · | · | · |
| `shortcuts.open` | Open shortcut settings | · | · | · |
| `browsers.open` | Open browser connections | · | · | — |
| `browser.makeDefault` | Make Lifeboat the default browser | · | · | — |
| `pairing.open` | Open pairing | · | · | · |
| `backup.export` | Export a backup file | · | · | · |
| `backup.import` | Import a backup file | · | · | · |
| `arcImport.start` | Import from Arc | · | · | · |
| `import.bookmarks` | Import a bookmarks file | · | · | · |
| `help.guide` | Show the getting-started guide | · | · | · |
| `help.revealLog` | Show the diagnostics log | · | · | — |
| `peek.expand` | Expand Peek to a tab | — | — | · |
| `peek.split` | Open Peek beside the page | — | — | · |
| `peek.close` | Close Peek | — | — | · |
| `split.with` | Split with a chosen tab | · | · | · |
| `split.withPrevious` | Split with the previously used tab | — | — | · |
| `split.openLink` | Open link in split | — | — | · |
| `split.remove` | Unsplit | · | · | · |
| `split.swap` | Swap sides | · | · | · |
| `split.pin` | Pin this split pair | — | — | · |
| `boosts.open` | Boost this site | — | — | · |
| `boosts.zap` | Zap an element | — | — | · |
| `boosts.restore` | Restore zapped elements | — | — | · |
| `boosts.disableAll` | Switch all Boosts off | · | · | · |
| `boosts.enableAll` | Switch all Boosts on | · | · | · |
| `media.playPause` | Play or pause | · | · | · |
| `media.next` | Next track | · | · | · |
| `media.previous` | Previous track | · | · | · |
| `media.mute` | Mute or unmute | · | · | · |
| `media.jump` | Jump to the playing tab | · | · | · |
| `media.pictureInPicture` | Picture in picture | · | · | · |

Inside the command bar: Return opens or switches, Option-Return (Alt+Enter on Windows) shows
**Open With** (mini window, each browser, each Chromium profile), Escape closes with no side effect.

## Importing from Arc

**Where the file is.** The Mac app reads `~/Library/Application Support/Arc/StorableSidebar.json`
itself; you can also choose a copy. The extension and the Windows app ask you to pick the file.
Reading never changes Arc's file. If Arc is running, Lifeboat asks you to quit it first, because
Arc may be writing the file, and also offers Import Anyway (the copy may be a few seconds old).

**What comes over**

- Spaces, with their name, colour and icon where Arc has them, and the Arc profile each belonged to
  (shown in the preview).
- Pinned tabs, with title, custom title, address and order, and folders nested as deep as Arc had
  them (deeper than three levels are flattened into the third).
- Favorites, profile by profile with the default profile first, up to 12. Extra favorites become
  pins in the first imported Space of their profile.
- You choose a home browser (and profile) for each Space. Nothing opens: imported items appear
  closed until you click them.
- Each item remembers its Arc id, so importing again adds only what is new, even after you have
  renamed things. Importing twice never makes duplicates.

**What does not come over**: unpinned tabs, Easels, notes, Boosts and split views. The summary
names how many of each were skipped. Only `http` and `https` addresses are taken, and a user name
or password inside an address is removed. Files over 64 MB are refused. A damaged file changes
nothing, and the message names the part that failed.

Lifeboat can also import a standard **bookmarks HTML file** (the format every browser exports) and
the **`search-spaces` export** of the Search browser, through the same preview.

> **How the importer was built.** Arc's sidebar format is undocumented. The importer was written
> from public descriptions of the file (the open-source readers
> [arc-export](https://github.com/ivnvxd/arc-export) and
> [ChromeSideBar](https://github.com/monemone-org/ChromeSideBar)) and tested against synthetic
> sample files in [`shared/fixtures/arc`](shared/fixtures/arc), described in
> [`FORMAT.md`](shared/fixtures/arc/FORMAT.md). It has **not yet been tested against a real Arc
> sidebar file.** It is deliberately lenient (a stray item is skipped and counted, never a reason to
> refuse the whole file), but if your import looks wrong, please open an issue describing the shape
> of the problem. Please do not attach your sidebar file: it contains your addresses.

## Privacy

- **Local-first.** Everything stays on your device: on a Mac in
  `~/Library/Application Support/Lifeboat/`, on Windows in `%LOCALAPPDATA%\Lifeboat`, and for the
  extension in the browser profile (`storage.local` and IndexedDB).
- **No account, no server, no sync service, no telemetry, no analytics.**
- **The one network request of our own** is the Mac app's optional update check. A release build
  asks GitHub's public releases API once a day for the latest version, with no cookies and no
  identifiers beyond a `User-Agent: Lifeboat` header, and shows a Download button in Settings when
  there is something newer; it never installs anything. You can turn it off in Settings > General.
  A build made from source without a feed address makes no request at all. The extension and the
  Windows app make no network requests of their own (the extension's lint forbids `fetch`,
  `XMLHttpRequest` and similar APIs).
- **The pages you visit** are loaded by your browser, as always. Lifeboat reads their titles and
  addresses to show them in the sidebar, and keeps archived pages locally.
- **Diagnostics log.** A small rotating log on your device with event names, command ids, browser
  ids and counts. It never contains an address or a title, and it is never sent anywhere; Settings
  can reveal it so you can attach it to a bug report yourself.
- **Permissions are asked at the moment of need**, with one sentence saying why: Automation for each
  browser on the Mac, Accessibility only for docking, the ⌘T takeover and the screen-edge reveal;
  in the extension, per-site access only for the site a Peek, Boost or media control needs.
- **Private and Incognito windows are never listed or stored.** See the limitation on Safari below.
- Boost JavaScript runs only when you approved its exact code in Lifeboat's own page on that
  device. Lifeboat never strips response headers and never asks you to enable "Allow JavaScript from
  Apple Events".

## Architecture

```mermaid
flowchart LR
  apps["Other apps<br/>Slack, Mail, Calendar"] -->|links| catcher
  subgraph mac["Lifeboat for Mac"]
    catcher["Link catcher and router"]
    core["LifeboatCore<br/>model, import, routing,<br/>archive, command bar"]
    ui["LifeboatUI<br/>sidebar, command bar, settings"]
    drivers["BrowserDrivers"]
    host["lifeboat-host<br/>native messaging"]
  end
  subgraph chromium["Chrome and Chromium browsers"]
    ctabs["Windows and tabs"]
    cext["Lifeboat extension<br/>side panel, Peek, Split View,<br/>Boosts, media"]
  end
  subgraph safari["Safari"]
    stabs["Windows and tabs"]
    sext["Safari build of the extension<br/>ships inside the app"]
  end
  subgraph win["Lifeboat for Windows"]
    wcore["Lifeboat.Core and view models"]
    wlaunch["Launch options<br/>--app, --profile-directory"]
    whost["lifeboat-host.exe"]
  end
  file[("Shared document<br/>backup.schema.json")]
  catcher --> core
  ui --> core
  core --> drivers
  drivers -->|Apple Events| ctabs
  drivers -->|Apple Events| stabs
  core <--> host
  host <-->|pairing protocol| cext
  core <-->|in-app handler| sext
  wcore --> wlaunch --> ctabs
  wcore <--> whost <-->|pairing protocol| cext
  core --- file
  cext --- file
  wcore --- file
```

- **Browser-neutral core.** All logic reaches a browser through one driver interface. Adding a
  browser means adding a driver, never touching the core (constitution principle 2).
- **The browser stays the browser.** Lifeboat drives the browser's own windows, tabs, tab groups,
  profiles and Split View; it never re-implements them.
- **Storage is the only source of truth.** The apps survive any browser quitting; the extension's
  service worker keeps no state in memory and every handler is safe to run twice.
- **Every feature is a module** that can be switched off in settings without breaking the others.

The full technical plan is in [`docs/build-document.md`](docs/build-document.md), section 8.

## Repository layout

```text
docs/build-document.md      the product: scope, browser limits, features F1-F9, E1-E6, W1, X1-X9, plan
docs/screenshots/           pictures used in this README (real captures)
.specify/                   Spec Kit files and the constitution (.specify/memory/constitution.md)
specs/                      feature specs written through Spec Kit
apple/                      Lifeboat for Mac
  App/                        app target, lifeboat-host, Shortcuts actions, app tests
  Packages/LifeboatCore/      model, storage, imports, routing, archive, command bar, pairing (no AppKit)
  Packages/BrowserDrivers/    Chromium-family and Safari drivers (Apple Events) and the fake driver
  Packages/LifeboatUI/        every window and panel, demo mode, the snapshot harness
  SafariExtension/            native wrapper of the Safari build of the extension
  scripts/                    build.sh, test.sh, package.sh, live-smoke.sh
extension/                  the browser extension (TypeScript, Manifest V3, Chromium and Safari targets)
windows/                    Lifeboat for Windows (.NET 11, WPF), tests, installer
shared/
  schema/                     the cross-product contract: backup schema, pairing protocol, command ids
  fixtures/                   Arc, backup, bookmarks, Search and routing samples with expected results
  integration/                runs the three products against each other
  brand/                      the Lifeboat mark, drawn by code
marketing/                  real captures, composites for posts, launch drafts
.github/workflows/          the Windows build, test and package workflow
```

Each product folder has its own README with the details: [`apple/README.md`](apple/README.md),
[`extension/README.md`](extension/README.md), [`windows/README.md`](windows/README.md).

## Building and testing

Every acceptance scenario in the build document has an automated test that runs against fake
drivers or a fake browser on every run (constitution principle 15). No default test run starts a
real browser, sends an Apple Event, or makes a network request.

| Suite | Command | Last full run |
| --- | --- | --- |
| Mac: every package, idle CPU and keystroke budget measured alone, the built app's tests | `apple/scripts/test.sh` | 977 test runs passed, 0 failed (December 5, 2026) |
| Extension: lint (TypeScript strict and ESLint) | `cd extension && npm run lint` | clean |
| Extension: unit tests (fake `chrome.*`, fake IndexedDB, happy-dom) | `cd extension && npm test` | 890 passed, 0 failed, 44 files |
| Extension: end to end in Chrome for Testing | `cd extension && npm run e2e` | 85 passed, 0 failed |
| Windows: libraries and view models | `cd windows && dotnet test Lifeboat.sln` | 1012 passed, 0 failed (715 core, 297 app), on macOS and on Windows in CI |
| All three together: routing and fuzzy-search parity, backup round trips, real pairing | `shared/integration/run.sh` | green |

Mac commands need full Xcode (the scripts use `/Applications/Xcode.app` when `xcode-select` points
at the Command Line Tools). The extension's end-to-end suite downloads Chrome for Testing once with
`npx puppeteer browsers install chrome`. The Windows suites run on macOS and Linux as well.

**The shared fixtures are the contract.** [`shared/fixtures`](shared/fixtures) holds anonymised
Arc sidebar files, backup files (valid, newer, damaged, merge cases), bookmarks files, Search
exports and a routing table, each with its expected result. The Swift, TypeScript and C# suites all
load these files directly and must produce the same answers; a change there is a change to all
three products. [`shared/integration`](shared/integration/README.md) goes further and runs the
three implementations side by side, including a real extension pairing with the real Mac and
Windows pairing code.

**Opt-in live suites.** Tests against real browsers never run by default:

- `LIFEBOAT_LIVE=1 swift test --filter LiveBrowserTests` in `apple/Packages/BrowserDrivers` drives
  real Chrome and Safari, only on windows and tabs it opens itself at `example.com`-style
  addresses, and closes them (see the
  [drivers README](apple/Packages/BrowserDrivers/Sources/BrowserDrivers/README.md)).
- `LIFEBOAT_LIVE=1 apple/scripts/live-smoke.sh` starts the real app on a temporary data folder for
  a person at the Mac to walk through setup and a set of `lifeboat://` links.

## Known limitations

Stated plainly, so you know what you are installing.

- **Windows: verified on GitHub's Windows runners, not yet on a person's PC.** Every push that
  touches `windows/` builds, runs all 1012 tests, publishes x64 and ARM64, compiles the installers,
  installs the x64 build, starts it, hands a second launch over to it, captures its window and
  uninstalls it, all on Windows Server 2025 ([screenshot](docs/screenshots/windows-setup.png)). That
  is a headless CI machine: docking beside a real browser window, global hotkeys, the Ctrl+T
  takeover, pairing with a real browser and the ARM64 build have not been tried by hand. Without the
  extension paired in a browser, the Windows app cannot see that browser's tabs.
- **No Developer ID signing or notarization yet** for the Mac app, and no code signing for the
  Windows app. Gatekeeper and SmartScreen warn; see [Install](#install). There is no Chrome Web
  Store listing yet.
- **Arc import has not been tested against a real Arc file.** Every sample is synthetic; see
  [Importing from Arc](#importing-from-arc).
- **Safari private windows.** Safari's scripting interface does not say whether a window is
  private. Lifeboat recognises one by the marker Safari puts in a private window's name and skips
  it, but this rule has not yet been checked against a real private window. Chrome's Incognito
  windows were checked live and are never listed.
- **Browser coverage, as tested on December 5, 2026.** Live on a Mac: Chrome 158 and Safari 27,
  plus Brave 158, Edge 158, Vivaldi 8.3 and Opera 141 through the Mac app's driver suite (all
  passed; private windows never listed) and the extension's end-to-end suite in a fresh profile:

  | Browser | Extension end to end | Notes |
  | --- | --- | --- |
  | Chrome for Testing 158 | 85 of 85 | the reference run |
  | Brave 158 | 60 passed, 25 skipped | pairing not verified: Brave reads native messaging hosts only from its real profile folder |
  | Edge 158 | 74 of 85 | 10 Boosts/media tests pass with a visible window but not headless; one pairing scenario (switching a Boost) hangs |
  | Vivaldi 8.3 | 74 of 85 | Vivaldi opens new tabs beside the active one and differs in Split View, the command bar closing, Boost scripts and Open in Space; causes not established |
  | Opera 141 | 54 passed, 31 skipped | no Split View API (hidden, as designed); pairing not verified, as for Brave |

  Not tried: Chrome Beta, Dev and Canary, and Chromium itself (Homebrew disables its unsigned
  build). Brave and Edge profile names could not be read in this test session. Opera cannot pair on
  Windows (no native messaging location is defined for it).
- **The Safari build of the extension has not yet been loaded in Safari.** It builds, Apple's
  converter accepts it, and its paths are unit-tested; Safari has no side panel, tab groups, Split
  View or user scripts, so those features are absent there by design.
- **Docking against a real browser window, the ⌘T takeover, the screen-edge reveal and becoming the
  default browser** need Accessibility or a system prompt that could not be answered in automated
  runs. Their logic is tested through fakes; they have not been exercised end to end.
- **Pairing with the real extension** was exercised by the integration harness in Chrome for
  Testing, not in a person's everyday browser profile.
- **Chromium brings a new window to the front** even when Lifeboat asks it not to.
- **Safari profiles cannot be targeted** (there is no public way), so Safari Spaces have no profile.
- **The on-device tidy features** (tidy tabs, tidy titles, hover summaries) are not built.

## Roadmap

- Developer ID signing and notarization for the Mac app; code signing for Windows.
- Chrome Web Store listing for the extension.
- First real runs on Windows, and fixing whatever they find.
- Testing Arc import against real sidebar files (shared with the owners' consent, never committed).
- Loading the Safari build in Safari, and checking Safari private windows.
- Live checks with Edge, Brave, Vivaldi and Opera.
- Signed automatic updates for the Mac app, and an update check on Windows.
- The on-device tidy features where the browser's built-in model is available.
- A Firefox driver and extension build.

## Credits

- **[SupaSidebar](https://supasidebar.com)** for showing that a Mac app beside the browser can carry
  Arc's sidebar, mini window and link routing, and for its feature list, which shaped part of the
  version 1 additions.
- **[Search](https://github.com/driceroland/Search)** (MIT), a WebKit browser with Arc-style Spaces,
  whose code and public notes informed design choices: Space-switching gesture thresholds, building
  only the visible sidebar rows, and resolving drops from the layout. No code from Search is
  included; the details are credited in [`apple/Packages/LifeboatUI/NOTICE`](apple/Packages/LifeboatUI/NOTICE).
- **[PrismArc](https://github.com/eladmoshe/prismarc-public)** (GPL-3.0) for ideas only: the
  recent-tab picker, bookmarks and history in the command bar, multi-select, a Clear that says what
  it will do, leftover hand-off tabs, a first-run guide, a local diagnostics log, and panels over
  full-screen windows. **No code from PrismArc was copied or adapted.**
- **[arc-export](https://github.com/ivnvxd/arc-export)** and
  **[ChromeSideBar](https://github.com/monemone-org/ChromeSideBar)** for their public readings of
  Arc's sidebar file.
- **Arc and The Browser Company**, for the workflow this project exists to keep alive. Lifeboat is an
  independent project. It is **not affiliated with, endorsed by or connected to The Browser Company**,
  and it uses neither the Arc name nor the Arc logo for itself. "Arc" appears here only to describe
  what Lifeboat imports from and replaces.

## Licence and notices

Lifeboat is released under the [MIT License](LICENSE), copyright 2026 F N Industries LLC.

### NOTICE

- **Bundled in the extension:** [Preact](https://preactjs.com) (MIT) and
  [tldts](https://github.com/remusao/tldts) (MIT), which carries the
  [Public Suffix List](https://publicsuffix.org) (MPL-2.0). Their licence texts ship in every build
  as [`extension/static/THIRD-PARTY-NOTICES.txt`](extension/static/THIRD-PARTY-NOTICES.txt).
- **Ideas credited, no code included:** Search (MIT) and PrismArc (GPL-3.0), as described in
  [`apple/Packages/LifeboatUI/NOTICE`](apple/Packages/LifeboatUI/NOTICE).
- **GPL check.** Before this release, the source of every product was compared with PrismArc's
  source: its distinctive identifiers and every line of 40 characters or more. The only matches were
  generic platform calls (for example `chrome.tabs.query({})` and `document.createElement('button')`)
  and generic names (`MAX_FOLDER_DEPTH`, `deleteSpace`); no PrismArc code is in this repository.
- **Trademarks.** Arc is a trademark of The Browser Company. Chrome, Safari, Edge, Brave, Vivaldi,
  Opera, macOS and Windows are trademarks of their owners. They are named only to say what Lifeboat
  works with.
- The Lifeboat mark is original artwork drawn by code ([`shared/brand/render-icon.swift`](shared/brand/render-icon.swift)).

See also [CHANGELOG.md](CHANGELOG.md) and [CONTRIBUTING.md](CONTRIBUTING.md).
