# Arc features for Chrome: build document

Nov 30, 2026 · @Fady Faheem

## How to use this document

This document is written for [GitHub Spec Kit](https://github.github.com/spec-kit/reference/agentic-sdd.html). Section 11 maps it to OpenSpec in case that is the kit you meant.

**Decisions already made**

- The desktop app is a companion to the browser, not a browser of its own.
- The plan targets the macOS app first, built in Xcode. The browser extension comes second and the Windows app third.
- Chrome and Safari are the first supported browsers. Others are added as drivers.

**Steps**

1. The repository exists. Create the Xcode project by hand in its apple folder, following the layout in section 8. Coding agents are reliable with Swift files and unreliable with Xcode project files.
2. This document lives in the repository as `docs/build-document.md`, so every prompt can point at a section.
3. Spec Kit 1.4.5's files are in the repository, in the .specify folder. Claude Code's command files go in the .claude/skills folder, and section 10 has the one command that adds them.
4. Run `/speckit-constitution` once with section 2.
5. Take one feature at a time, in the order of section 9, through the loop in the table below. Finish and merge a feature before starting the next.

| Step | Command | What you give it |
| --- | --- | --- |
| Define | `/speckit-specify` | The feature's block from section 5, 6 or 7: user story, requirements, scenarios |
| Tighten | `/speckit-clarify` | Nothing. It asks up to five questions; answer from sections 3 and 4 |
| Design | `/speckit-plan` | Section 8, plus the limits in section 3 that touch this feature |
| Check the spec | `/speckit-checklist` | Nothing, or a focus area |
| Break down | `/speckit-tasks` | Nothing |
| Check consistency | `/speckit-analyze` | Nothing. It only reads |
| Build | `/speckit-implement` | Nothing, or one phase or user story at a time |
| Close gaps | `/speckit-converge` | Nothing. It appends missed work to the task list |

Only `/speckit-specify` is strictly required before `/speckit-plan`. Clarify, checklist and analyze are quality gates, and they are worth running for every feature here because the browser limits are easy to get wrong.

These are the Claude Code spellings, which this repository is set up for. Codex spells the commands `$speckit-*`, and agents with dotted commands use `/speckit.*`.

## 1. Product brief

We are building Arc's workflow for people who must leave Arc by December 22, 2026. It ships two ways: a native macOS app that sits beside the browser you already use, and a browser extension. Chrome and Safari are supported first, and the design lets more browsers be added.

**Why now.** Arc stops working entirely on Mac and Windows on December 22, 2026. Accounts are deactivated and personal data is deleted within 30 days ([TechCrunch](https://techcrunch.com/2026/10/22/arc-browser-sunsets-december-22-as-the-browser-company-doubles-down-on-dia/)). The Browser Company points users to Dia, where Spaces become Profiles and Folders become Pinned Tab Groups. Arc will not be open-sourced.

**Who it is for.** Arc users moving to Chrome or Safari who want their Spaces, pinned tabs and habits back within minutes. Second, Chrome users who never tried Arc but want workspaces and tabs that clean themselves up.

**The promise.** Import your Arc sidebar and be working the same way within five minutes.

**Working name.** Lifeboat, as a placeholder. The shipped name and listings must not use the Arc name or logo.

|  | Lifeboat for Mac (built first) | Lifeboat extension (built second) |
| --- | --- | --- |
| What it is | Native companion app built in Xcode. Your browser stays the browser. | One web extension with a Chrome build and a Safari build. |
| Browsers | Chrome and Safari first. Each further browser is one new driver. | Chrome build from the Chrome Web Store. Safari build packaged inside the Mac app, as Apple requires. |
| Best at | Links from other apps, the mini window, link routing across browsers and profiles, a global command bar, one-click Arc import | In-page features: Peek, Boosts, Split View, media controls |
| Runs on | macOS 14 or later | Chrome 155 or later, Safari 18.4 or later |
| Needs | One supported browser, plus macOS permission to control it | Chrome build: nothing else. Safari build: the Mac app. |

**Used together.** The app and the extension pair automatically. The app then gets live tab events instead of polling, and its sidebar gains the extension's in-page features. A Chrome user can run the extension alone. A Safari user always has the app, because a Safari extension cannot ship without one.

**Windows app.** Third in line, after the Mac app ships. Section 7 holds its outline.

**What already exists.** Chrome extensions such as [Side Bar for Arc Users](https://chromewebstore.google.com/detail/jmmgjadgeeicdbagekohgmaipoekgcbn) (open source, about 500 users), Tab Harbor and Arcsider rebuild the sidebar and Spaces and import Arc's sidebar file. [SupaSidebar](https://supasidebar.com/blog/which-browsers-have-arc-features) is a Mac app with a sidebar, mini window and link routing. [Little Chrome](https://www.raycast.com/tompenguin/little-chrome) is a Raycast add-on for the mini window alone. Our bet is the whole workflow, open source, in both forms.

**Non-goals for version 1**

- Not a browser. Every page the user sees is a window or tab of a browser they already use.
- No account, no sync server, no telemetry.
- No replacement for Chrome's own tab strip, vertical tabs or Split View.
- No Mac App Store release. The app needs Automation and Accessibility access that the App Store sandbox restricts.
- No Easels, no AI chat, no mobile.

**How we will know it works**

- An Arc user reaches a working sidebar with their imported Spaces in under 5 minutes from install.
- A link clicked in another app opens in the mini window in under 1 second.
- No tab is ever closed without an archive entry.

## 2. Constitution

These sixteen principles go into the kit's constitution step as written. Every later spec, plan and task is checked against them.

1. **Two products, one spec.** The Mac app and the browser extension implement the same feature specs and read the same data file. Either one works without the other.
2. **Browser-neutral core.** All logic reaches a browser through one driver interface. Chrome and Safari drivers ship first. Adding a browser means adding a driver and never touching the core.
3. **The user's browser stays the browser.** We never render the web ourselves. Every page the user sees is a window or tab of a browser they already use.
4. **Lean on the browser, never fight it.** Where a browser already has the feature (vertical tabs, Split View, tab groups, profiles), drive it. Never re-implement it.
5. **Degrade per browser, in plain sight.** When one browser cannot do something, the feature is hidden or labelled for that browser. Never fake it.
6. **Local-first data.** All user data stays on the device. No account, no telemetry. The only network call of our own is the app's update check, which the user can turn off.
7. **Least access, asked at the moment of need.** Each permission is requested when the user turns on the feature that needs it, with one sentence explaining why.
8. **Never lose a tab.** A tab is written to the archive before it is closed. Every destructive action can be undone.
9. **Crash-safe state.** Storage is the only source of truth. The app survives any browser quitting or restarting. Extension handlers are idempotent across service-worker restarts.
10. **Keyboard first.** Every action is a command with a rebindable shortcut.
11. **Fast.** The sidebar renders in under 100 ms with 500 open tabs. The Mac app idles under 1% CPU.
12. **No workaround that weakens security.** No stripping of response headers. Never ask a user to enable "Allow JavaScript from Apple Events".
13. **Every feature is a module.** Each one can be switched off in settings and removed without breaking the others.
14. **Accessible.** VoiceOver labels in the app, tree roles in the extension sidebar, light and dark themes, reduced-motion support.
15. **Tested by scenario, per browser.** Every acceptance scenario runs against a fake driver on each commit and against each supported browser before a release.
16. **Native on each platform.** The Mac app is Swift with SwiftUI and AppKit, built in Xcode. No Electron, no web wrapper.

## 3. What each browser and each product allows

The Mac app can handle links, windows and tabs in both browsers. Anything inside a page needs the extension. Every plan must respect this table.

| Capability | Mac app with Chrome | Mac app with Safari | Extension |
| --- | --- | --- | --- |
| See, open, close and focus tabs | Yes, through Apple Events after one macOS permission prompt. No live events, so the app polls. | Same. Tabs are elements of windows in Safari's scripting dictionary. | Yes, with live events. Safari cannot move tabs (`tabs.move`). |
| Tab groups | Not visible | Not visible | Chrome: yes. Safari: check the MDN table. |
| Profiles | Opens a link in a named profile with `--profile-directory`. | No public way to pick a profile. A link opens in the last active one ([Apple Community](https://discussions.apple.com/thread/256113888)). | Runs inside one profile. |
| Catch links clicked in other apps | Yes. The app registers for http and https and asks to be the default browser. macOS shows its own consent prompt ([Apple](<https://developer.apple.com/documentation/appkit/nsworkspace/setdefaultapplication(at:toopenurlswithscheme:completion:)>)). | Same | No |
| Mini window | Chromeless window opened with `--app=<url>`, signed in as the user. A running Chrome ignores `--window-size`, so the size is set through Apple Events ([Little Chrome](https://www.raycast.com/tompenguin/little-chrome)). | A small ordinary Safari window. Its toolbar cannot be removed. | Chrome: a popup-type window. |
| Sidebar | The app's own panel, floating or docked to the browser window. Docking needs Accessibility permission. | Same | Chrome: the side panel. The user picks its side in Chrome settings, `getLayout()` reads it, and `open()` needs a user action ([Chrome](https://developer.chrome.com/docs/extensions/reference/api/sidePanel)). Safari: assume none. |
| Replace the browser's tab strip | No | No | No. Chrome's own vertical tabs, stable since April 2026, stay the user's choice ([Google](https://blog.google/products-and-platforms/products/chrome/new-chrome-productivity-features/)). |
| Command bar shortcut | Any global shortcut. Taking over Cmd+T while the browser is frontmost needs Accessibility permission. | Same | Its own shortcut only. Reserved browser shortcuts cannot be overridden. |
| Read or change page content | No. It would need "Allow JavaScript from Apple Events", which is off by default. | No, for the same reason. | Yes, through content scripts. In Chrome, user-written JavaScript also needs the per-extension Allow User Scripts toggle ([Chrome](https://developer.chrome.com/docs/extensions/reference/api/userScripts)). |
| Split View | No | No | Chrome 155 and later: `tabs.createSplit`, `tabs.unsplit`, `splitWithTabId` ([Chrome](https://developer.chrome.com/blog/split-view-api-extensions)). Safari: none. |
| Read Arc's sidebar file | Reads `~/Library/Application Support/Arc/StorableSidebar.json` directly. | Same | The user picks the file. |
| On-device AI | No | No | Chrome only: Prompt and Summarizer APIs, with hardware limits ([Chrome](https://developer.chrome.com/docs/extensions/ai/prompt-api)). |

**How the app and the extension talk**

- Chrome uses native messaging. The app writes a host manifest to `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/`, with an absolute path to a small host binary and the exact extension origin. Chrome starts the host and exchanges length-prefixed JSON over stdin and stdout ([Chrome](https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging)).
- Safari does not use a stdio host. Messages arrive at a `SafariWebExtensionHandler` class inside the app bundle.

**How each piece is distributed**

- Mac app: signed with a Developer ID and notarized, outside the Mac App Store. The Hardened Runtime needs the Apple Events entitlement.
- Safari build of the extension: it must live inside a macOS app. Apple allows a Developer ID-signed, notarized app to carry it outside the App Store, and an Apple engineer puts that support at Safari 18.4 ([Apple](https://developer.apple.com/documentation/safariservices/distributing-your-safari-web-extension), [forum](https://developer.apple.com/forums/thread/782005)). Apple Developer Program membership is required.
- Chrome build of the extension: the Chrome Web Store.

**Safari extension gaps to plan around.** `storage.sync` does not sync, local storage is 5 MB unless `unlimitedStorage` is requested, and `panel` and `app` window types are unsupported ([Apple](https://developer.apple.com/documentation/safariservices/assessing-your-safari-web-extension-s-browser-compatibility)).

## 4. Feature map

Phase 1 covers the three things Arc users said they most wanted to keep (sidebar, Spaces, pinned tabs, per a poll cited on [Wikipedia](<https://en.wikipedia.org/wiki/Arc_(web_browser)>)) and the three that a [November 2026 comparison](https://supasidebar.com/blog/which-browsers-have-arc-features) found missing from both Chrome and Dia: Little Arc, Peek and Air Traffic Control. Peek waits for phase 2 because it needs the extension.

| Arc feature | Mac app with Chrome | Mac app with Safari | Chrome extension | Phase |
| --- | --- | --- | --- | --- |
| Arc import | Full. Finds the file itself | Full | Full. User picks the file | 1, 2 |
| Spaces | Full. A Space is a browser window, optionally tied to a Chrome profile | Full. A Space is a Safari window, with no profile link | Full. A Space is a set of tab groups in one window | 1, 2 |
| Sidebar: favorites, pinned tabs, folders | Full | Full | Full, in the side panel | 1, 2 |
| Space colour and icon | Full | Full | Full | 1, 2 |
| Auto-archive with a searchable archive | Full | Full | Full | 1, 2 |
| Little Arc (mini window) | Full. Chromeless and signed in | Partial. Small window that keeps its toolbar | Partial. Shortcut and right-click only | 1, 2 |
| Air Traffic Control (link routing) | Full. By URL and source app, to a Space, profile or browser | Full, except profile targets | Partial. By URL, after the tab opens | 1, 2 |
| Command bar | Full. Global shortcut, optional Cmd+T takeover | Full | Partial. Own shortcut, not on browser-internal pages | 1, 2 |
| Recent-tab switcher, Copy URL | Full | Full | Full, own shortcuts | 1, 2 |
| Peek | Needs the extension | Needs the Safari build | Full | 2 |
| Split View | Needs the extension | Not available | Full. Drives Chrome's own Split View | 2 |
| Boosts | Needs the extension | Colours, fonts and zap through the Safari build. User JavaScript to be verified | Full | 2 |
| Media controls in the sidebar | Needs the extension | Needs the Safari build | Full | 2 |
| Tidy tabs, tidy titles, hover summaries | No | No | Partial. Depends on the user's hardware | 3 |

"Full" means the behaviour in the feature's acceptance scenarios is met on that browser. "Partial" means the listed limit is shown to the user in settings.

Out of scope: Easels, notes, shared Spaces, cloud sync and mobile.

## 5. Phase 1 specs: the Mac app

Nine features make up version 1 of the Mac app. Each block is written to be given to the define step unchanged. It says what and why, never how.

### F1. Setup and browser connection

**User story.** As a new user, I want Lifeboat to connect to my browsers in under two minutes, so that everything else works without further setup.

**Requirements**

1. On first launch, a setup flow lists the browsers it found (Chrome, Safari) and lets the user choose which to connect.
2. Before each macOS permission prompt, one sentence says what the permission is for.
3. For Chrome, Lifeboat lists the user's Chrome profiles by the names Chrome shows.
4. Lifeboat lives in the menu bar and the Dock. The Dock icon can be hidden. Starting at login is offered once.
5. If access is denied or a browser is missing, Lifeboat names the problem and offers the one action that fixes it.
6. Lifeboat keeps working when a browser quits, restarts or updates, and reconnects with no user action.
7. Optional access (docked sidebar, Cmd+T takeover, default browser) is requested only when the user turns that feature on.
8. A browser can be connected or disconnected later in settings without losing data.

**Acceptance scenarios**

- Given Chrome and Safari are both running with open windows, when the user finishes setup and allows access to both, then the sidebar lists every open tab from both browsers within 2 seconds.
- Given the user refused access to Chrome, when they open the sidebar, then one message explains the problem and a button opens the matching System Settings pane.
- Given Lifeboat is running, when Safari quits and reopens, then the tab list is correct again within 5 seconds with no prompt.
- Given only Safari is installed, when setup runs, then Chrome is shown as not installed and setup completes with Safari alone.

### F2. Arc import

**User story.** As an Arc user, I want Lifeboat to find my Arc sidebar and rebuild it, so that I keep my Spaces, folders and pinned tabs.

**Requirements**

1. Lifeboat finds Arc's sidebar file on this Mac without the user searching for it. It also accepts a file the user chooses.
2. A preview shows the number of Spaces, folders, pinned tabs and favorites. The user can untick any Space.
3. Import brings in Spaces (name, plus colour and icon where present), nested folders, pinned tabs (title, address, order) and favorites.
4. The user chooses a home browser for each imported Space. The default is the first connected browser.
5. Import opens no tabs. Imported items appear closed until clicked.
6. Importing twice creates no duplicates. Items are matched by Space name and address.
7. If Arc is running, Lifeboat asks the user to quit it first, because Arc may be writing the file.
8. A summary names what could not be imported: unpinned tabs, Easels, Boosts and split views.
9. A failed import changes nothing.

**Acceptance scenarios**

- Given Arc is installed with 3 Spaces and 40 pinned tabs, when the user starts import, then the preview reads "3 Spaces, 40 pinned tabs", and after confirming, the sidebar shows the same Spaces, folder nesting and order.
- Given an earlier import, when the user imports again after adding 2 pins in Arc, then exactly 2 new items appear and nothing is duplicated.
- Given a damaged file, when import runs, then existing data is unchanged and the message names the part that failed.

### F3. Spaces

**User story.** As someone who separates work from personal browsing, I want named Spaces, so that I only see the tabs for what I am doing now.

**Requirements**

1. Create, rename, reorder, recolour, set an icon for, and delete Spaces. Delete can be undone for 10 seconds.
2. Each Space owns its pinned tabs, folders and open tabs. Favorites are shared by all Spaces.
3. Each Space has a home browser. For Chrome it may also name a Chrome profile.
4. Switching Space shows only that Space's tabs in the sidebar and brings that Space's browser window to the front.
5. Switch by click, by shortcut (next, previous, Space 1 to 9) or by two-finger swipe on the sidebar.
6. A tab opened while a Space is active belongs to that Space. A tab can be moved to another Space. If that Space uses a different browser, the page is reopened there.
7. Spaces survive quitting Lifeboat and the browser. A Space's tabs are reopened only when the user enters it.
8. Deleting a Space archives its open tabs first.

**Acceptance scenarios**

- Given Spaces "Work" (Chrome) and "Home" (Safari) with open tabs, when the user switches to Home, then Safari's Home window comes forward and the sidebar lists only Home's tabs.
- Given Work is tied to the Chrome profile "Company", when a pinned tab in Work is clicked, then it opens in a Chrome window signed in to "Company".
- Given a Space with 12 open tabs, when the user deletes it and chooses Undo within 10 seconds, then the Space and its 12 tabs are back.
- Given a Space whose home browser is Safari, when the user opens its settings, then no profile choice is offered and a note says Safari profiles cannot be targeted.

### F4. Sidebar: favorites, pinned tabs, folders, open tabs

**User story.** As a daily user, I want one vertical list holding my favorites, pinned tabs and open tabs, so that the things I use every day are always in the same place.

**Requirements**

1. Three zones from the top: Favorites (an icon grid shared by all Spaces, up to 12), Pinned (per Space, with folders) and Open (unpinned tabs). A divider with a Clear control separates Pinned from Open.
2. Clicking a favorite or pinned item opens it if closed, or jumps to its tab if open. An item never has two tabs.
3. A pinned item remembers its address. If its tab has moved away, a control returns it to the pinned address.
4. Closing a pinned item's tab keeps the item, shown as closed.
5. Drag to reorder. Drag an open tab above the divider to pin it, below to unpin it, or onto a folder to file it.
6. Folders can be created, renamed, nested 3 levels deep and collapsed.
7. Any item can be renamed. The custom name survives page title changes.
8. Clear archives every open tab in the Space except the active one.
9. The sidebar marks the active tab.
10. The sidebar can float as its own window, or dock to the left or right edge of the browser window and follow it. A shortcut shows and hides it.
11. The list stays responsive with 500 open tabs.

**Acceptance scenarios**

- Given a closed pinned item "Mail", when it is clicked, then one tab opens at its address in the Space's browser. When it is clicked again from another tab, then the browser switches to that same tab.
- Given an open tab, when it is dragged above the divider, then it is pinned and Clear no longer removes it.
- Given the docked sidebar, when the browser window is moved or resized, then the sidebar stays attached to the same edge.
- Given a pinned item whose tab has navigated to another site, when the user clicks the return control, then the tab loads the pinned address.

### F5. Mini window for links from other apps

**User story.** As someone who clicks links in Slack and Mail all day, I want each one in a small temporary window instead of my tab list, so that I can glance at it and keep it only if it matters.

**Requirements**

1. When Lifeboat is the default browser, a link clicked in another app opens in a mini window, unless a routing rule (F6) says otherwise.
2. The mini window belongs to the browser the user chose for mini windows, and is signed in to the same sites as that browser.
3. In Chrome the mini window has no tab strip or address bar. In Safari it is a small standard window, and settings say so.
4. With one click or one shortcut, the user sends the mini window's page to a Space of their choice. The mini window then closes.
5. A shortcut opens an empty mini window with a search field.
6. A mini window not used for 6 hours is archived and closed. The period can be changed.
7. The user can turn mini windows off. Outside links then open in the active Space.
8. If the target browser is not running, Lifeboat starts it and still opens the link.
9. If Lifeboat is not the default browser, settings explain that outside links cannot be caught and offer a Make Default button.

**Acceptance scenarios**

- Given Lifeboat is the default browser and no rule matches, when the user clicks a link in Slack, then a mini window shows the page within 1 second and no Space gains a tab.
- Given a mini window showing an article, when the user chooses Open in Space and picks Work, then the page appears as an open tab in Work and the mini window closes.
- Given a mini window left untouched for 6 hours, when the period ends, then it closes and its page is in the archive.

### F6. Link routing

**User story.** As someone with work and personal browsing, I want links from certain sites or apps to always open in the right place, so that work links land in my work Space, browser and profile.

**Requirements**

1. A rule has a match, an optional source app and a destination.
2. Match types: address contains, address starts with, host is, host ends with, and regular expression.
3. Destinations: a Space, a browser, a Chrome profile, or the mini window.
4. Rules are ordered and the first match wins. Drag to reorder. Each rule can be switched off.
5. A fallback at the bottom decides everything else: the mini window (default) or the active Space.
6. A test field shows which rule a pasted address would trigger.
7. Rules apply to links from other apps and to items restored from the archive.
8. A Safari profile is never offered as a destination.
9. Rules travel in the backup file (F9).

**Acceptance scenarios**

- Given the rule "host is zoom.us, open in Work", when a Zoom link is clicked in Calendar, then it opens as a tab in Work's window and no mini window appears.
- Given rule A "contains github.com/acme, open in Work" above rule B "host is github.com, open in Home", when a link to github.com/acme/app arrives, then it opens in Work.
- Given the rule "links from Slack open in Chrome profile Company", when a link is clicked in Slack while a Safari window is frontmost, then it opens in a Chrome window signed in to Company.
- Given the test field, when the user pastes an address that no rule matches, then it shows the fallback destination.

### F7. Command bar and quick keys

**User story.** As a keyboard user, I want one keystroke to find any tab, pin or archived page and to run any action, so that I rarely reach for the mouse.

**Requirements**

1. A global shortcut opens a centred search panel over any app.
2. As an option, the panel replaces Cmd+T while a connected browser is frontmost.
3. Results, in order: open tabs in every Space and browser, favorites and pinned items, archive entries, actions, then "Open address" or "Search the web".
4. Return on an open tab switches to it and to its Space. Return on an address or a search opens a tab in the current Space. Option+Return opens it in a mini window.
5. Every command in the app is an action here, including switch Space, new Space, pin, unpin, Clear, show or hide the sidebar, open the archive and open settings.
6. Matching is fuzzy on title and address. Results update within 50 ms per keystroke with 500 tabs and 10,000 archive entries.
7. Escape closes the panel with no side effects.
8. Three quick keys, all rebindable: copy the current tab's address, copy it as a Markdown link, and switch to the previously used tab.

**Acceptance scenarios**

- Given a tab titled "Q3 budget" open in another Space, when the user opens the command bar, types "q3 bud" and presses Return, then that Space becomes active and the tab is focused.
- Given the Cmd+T option is on and Chrome is frontmost, when the user presses Cmd+T, then the command bar opens and Chrome opens no new tab.
- Given Safari is frontmost on any page, when the user presses the copy-address key, then the clipboard holds that page's address.

### F8. Auto-archive

**User story.** As someone who never closes tabs, I want tabs I have stopped using to close themselves and stay findable, so that my tab list never grows without limit.

**Requirements**

1. An open tab not viewed for the Space's archive period is saved to the archive and closed.
2. The period is set per Space: 12 hours (default), 24 hours, 7 days, 30 days or never.
3. Never archived: favorites, pinned items and the active tab of each window.
4. The archive entry is written before the tab is closed. If the close fails, the entry is removed.
5. Tabs the user closes by hand, and tabs removed by Clear, also enter the archive.
6. An entry holds title, address, Space, browser and time closed.
7. The archive can be searched and filtered by Space. Entries are kept for 30 days by default. The user can choose longer, or forever.
8. Restoring an entry reopens it in its Space, subject to routing rules.
9. Clearing the archive asks for confirmation.

**Acceptance scenarios**

- Given a Space set to 12 hours and a tab last viewed 12 hours ago, when the archive check runs, then the tab is closed and appears at the top of the archive.
- Given the same Space, when the check runs, then pinned items and the active tab remain open.
- Given an archived page, when the user restores it, then it opens as an open tab in its original Space.

### F9. Backup and transfer file

**User story.** As a user of more than one device or product, I want all my Lifeboat data in one file, so that I can back it up, move to another Mac, or move between the app and the extension.

**Requirements**

1. Export writes Spaces, favorites, pinned items, folders, routing rules and settings to one file. The archive is included on request.
2. Import offers Merge or Replace and previews the result before applying it.
3. The same file opens in the app and in the extension.
4. The app keeps an automatic daily backup and the last 7 copies.
5. A file from a newer version is refused with a clear message. A file from an older version is upgraded.

**Acceptance scenarios**

- Given a Mac with 4 Spaces, when the user exports and then imports with Replace on a second Mac, then the second Mac shows the same 4 Spaces, items and rules.
- Given an import with Merge, when an item exists on both sides, then it appears once.
- Given the file is opened in the Chrome extension, when import completes, then the extension's sidebar shows the same Spaces and pinned items.

## 6. Phase 2 specs: the browser extension

Phase 2 adds what only an extension can do, and gives Chrome users a version that needs no app. One codebase produces a Chrome build and a Safari build.

### E1. Extension core: the app's features inside Chrome

**User story.** As a Chrome user on any operating system, I want Spaces, the sidebar, the archive and the command bar without installing an app, so that I can use Lifeboat anywhere Chrome runs.

**Requirements**

1. The Chrome build implements F2, F3, F4, F7, F8 and F9 with the same behaviour and acceptance scenarios, except where this list says otherwise.
2. The sidebar lives in the browser's side panel and opens from the toolbar button or a shortcut.
3. A Space is a set of tab groups in the current window. Entering a Space collapses the groups of the others. A setting gives each Space its own window instead.
4. Arc import and the backup file are opened through a file picker.
5. The command bar opens on the extension's own shortcut as an overlay on the page. Where an overlay is not allowed, it opens in a small window.
6. A mini window opens from a shortcut or from "Open link in mini window" in the right-click menu.
7. Routing rules (F6) apply by address to every newly opened tab. Source-app matches and browser destinations are not offered.
8. Each limit above is stated in settings beside its feature.
9. The core works with no access to page content. Features that need it ask per site or per feature.

**Acceptance scenarios**

- Given the Chrome build alone on Windows, when the user imports a backup file made by the Mac app, then the side panel shows the same Spaces and pinned items.
- Given Spaces Work and Home in one window, when the user switches to Home, then Work's tab groups collapse and Home's expand.
- Given the active page is one of the browser's own pages, when the command-bar shortcut is pressed, then the command bar opens in a small window.

### E2. Peek

**User story.** As a user of pinned tabs, I want links that lead elsewhere to open in a preview on top of the page, so that my pinned tab stays where it is.

**Requirements**

1. A link clicked inside a favorite or pinned tab that leads to a different site opens in a Peek preview over the page.
2. Shift+click on any link, in any tab, opens it in Peek.
3. Peek offers three actions: expand to a full tab in the current Space, open beside the page in Split View where the browser has one, and close.
4. Escape or a click outside closes Peek and leaves no tab behind.
5. Pages in Peek are signed in like any other tab.
6. Links to the same site behave normally. Peek can be turned off per pinned item.
7. Peek works in the Chrome build and the Safari build.

**Acceptance scenarios**

- Given a pinned mail tab, when the user clicks a link to another site in a message, then the page opens in Peek and the mail tab has not navigated.
- Given an open Peek, when the user chooses expand, then the page becomes an open tab in the current Space and Peek closes.
- Given an open Peek, when the user presses Escape, then Peek closes and the tab list is unchanged.

### E3. Split View

**User story.** As someone who compares pages, I want two pages side by side from the sidebar or the keyboard, so that I do not have to arrange windows by hand.

**Requirements**

1. Commands: Split with a chosen tab, Open link in split, Unsplit and Swap sides.
2. The sidebar shows a split pair as one row with two halves.
3. A split pair can be pinned as one item. Opening it restores both pages side by side.
4. The feature drives the browser's own Split View and is hidden where the browser has none.
5. When two tabs cannot be paired as they stand, Lifeboat first moves them next to each other in the same window and group.

**Acceptance scenarios**

- Given two open tabs in one Space in Chrome, when the user runs Split with and picks the second, then both pages show side by side and the sidebar shows one paired row.
- Given a pinned split pair that is closed, when it is clicked, then both pages open side by side.
- Given the Safari build, when the user opens the command bar, then no Split commands are listed.

### E4. Boosts

**User story.** As a daily visitor to the same sites, I want to restyle and declutter them, so that they look and read the way I prefer.

**Requirements**

1. A Boost belongs to one site and can be switched on or off.
2. Controls that need no code: colour tint, light or dark override, font, text size, and Zap, which hides any element the user clicks.
3. A style editor accepts custom CSS, applied before the page paints.
4. A script editor accepts custom JavaScript. It stays disabled until the user turns on the browser's own setting for user scripts, and Lifeboat explains the risk first.
5. The sidebar marks tabs on boosted sites. One command switches all Boosts off.
6. A Boost can be exported and imported as a file. An imported Boost that contains JavaScript arrives disabled.
7. Lifeboat asks for access to a site when the first Boost for it is created, and for no other site.
8. Boosts are part of the backup file.

**Acceptance scenarios**

- Given a news site, when the user starts Zap and clicks a banner, then the banner is hidden now and on every later visit.
- Given a Boost with a custom font, when the site loads, then no flash of the original styling is visible.
- Given an imported Boost with JavaScript, when import completes, then its script is off and a notice says why.

### E5. Media controls

**User story.** As someone who plays music or video in the background, I want to control whatever is playing from the sidebar, so that I do not have to hunt for its tab.

**Requirements**

1. When any tab plays audio or video, the sidebar shows a player with the title, play or pause, mute and jump to tab.
2. Next and previous appear when the page offers them.
3. A button puts a playing video into picture-in-picture.
4. When several tabs are playing, each gets its own row.
5. With the Mac app paired, the same player appears in the app's sidebar.

**Acceptance scenarios**

- Given music playing in a background tab, when the user presses pause in the sidebar, then playback stops and the tab stays in the background.
- Given two tabs playing, when the user mutes one, then only that tab is silent.

### E6. Pairing with the Mac app

**User story.** As a user of both products, I want them to act as one, so that I never manage two copies of my Spaces.

**Requirements**

1. When the app and the Chrome build are both installed, they pair after one confirmation. The Safari build needs none, because it ships inside the app.
2. Once paired, the app is the source of truth for data. The extension keeps a full copy.
3. The app receives tab changes as they happen and stops polling that browser.
4. The app's sidebar gains what only the extension can see or do: tab groups, playing tabs, Peek, Split View and Boost switches.
5. If either product is removed or stops, the other keeps working with all data.
6. When both changed the same item while apart, the later change wins, and nothing is deleted without an archive entry.

**Acceptance scenarios**

- Given both are installed and paired, when the user opens a tab in Chrome, then it appears in the app's sidebar within 200 ms.
- Given the pair, when the app is quit, then the extension's side panel still works with the same data.
- Given the extension is removed, when the app next checks that browser, then it returns to polling and loses no data.

## 7. Phase 3 and later

Phase 3 is the Windows app. Nothing in this section is ready to build. These outlines exist so that phases 1 and 2 leave room for them.

### W1. Windows app

- It implements the same specs, F1 to F9, and reads the same data file.
- First browsers: Chrome and Edge. Safari does not exist on Windows.
- Windows has no Apple Events. Tab awareness there comes from the extension over native messaging, which Chrome finds through a registry key under `HKEY_CURRENT_USER\Software\Google\Chrome\NativeMessagingHosts`.
- Link routing and the mini window work without the extension, through the browser's `--app` and `--profile-directory` launch options.
- Becoming the default browser, docking the sidebar and global shortcuts all use different Windows mechanisms. Each needs its own check before planning.
- The stack is decided after the Mac app ships. The shared test fixtures in section 8 keep a second implementation honest.
- The driver interface built in phase 1 must not assume Apple Events. That is constitution principle 2.

### A1. On-device tidy features (Chrome build)

- Tidy tabs groups open tabs into folders by topic, with undo.
- Tidy titles shortens long tab titles in the sidebar.
- Hover summary shows a short summary of a link while a modifier key is held.
- All three use the browser's built-in model. Nothing leaves the device.
- They are hidden when the device does not qualify. Chrome asks for 22 GB of free disk and either more than 4 GB of video memory or 16 GB of RAM with 4 cores ([Chrome](https://developer.chrome.com/docs/extensions/ai/prompt-api)).

### L1. Library

One panel for recent downloads, the archive and saved split pairs.

### More browsers

Each new browser is one driver for the app and one build target for the extension. Edge and Brave are the cheapest next steps because they share Chrome's foundations. Firefox needs a driver of its own.

### X. Additions adopted on December 5, 2026

These came from two sources: SupaSidebar's feature list, and the code and public roadmap of [Search](https://github.com/driceroland/Search), an MIT-licensed WebKit browser with Arc-style Spaces and an Arc importer. Each is in scope for version 1 of every product that can carry it out, and each obeys the constitution. Nothing here turns Lifeboat into a browser.

**X1. Arc import reads imperfect files.** A real sidebar must never be refused over one stray item.

1. An item whose parent or child id cannot be found is skipped and counted in the summary, not a reason to refuse.
2. A Space with no pinned section is imported empty, and the preview says so.
3. A Space's container list is read from `newContainerIDs` first and `containerIDs` second. A section label may be a plain string or an object keyed by the label.
4. With no `global` marker, the container object holding the most Spaces is the sidebar.
5. Each Space's Arc profile is read and shown in the preview. Favorites belong to a profile: favorites are taken profile by profile, the default profile first, up to 12, and the extras become pins in the first imported Space of their own profile.
6. Only http and https addresses are imported. A user name and password inside an address are removed before it is stored.
7. A file over 64 MB is refused, and folder recursion is bounded.
8. Emoji are compared with the variation selector U+FE0F removed.
9. Each imported item remembers its Arc id, so a second import matches it exactly even after the user edits it.
10. If Arc is running, Lifeboat asks the user to quit it first and also offers Import Anyway, with a note that the copy may be a few seconds old. Reading never changes Arc's file.
11. Still refused, with the part named: text that is not JSON, JSON with no sidebar in it, and a sidebar with no Spaces.

**X2. More ways in.** Import a standard bookmarks HTML file (the format every browser exports) into a chosen Space as folders and pins, and Search's `search-spaces` JSON export. Both go through the same preview, no-duplicates and nothing-changes-on-failure rules as Arc import.

**X3. Open in another browser.** Any open tab, favorite, pinned item or archive entry can be opened in any other connected browser, from its menu and from the command bar's Open With (Option+Return on Mac shows the choices: mini window, each browser, each Chromium profile). The extension offers this only while paired with an app.

**X4. Links and automation from other apps.** The apps register the `lifeboat://` scheme: `lifeboat://open?url=…&space=…&browser=…&profile=…&mini=1`, `lifeboat://space/<name or id>`, `lifeboat://command/<id>`. Because any web page can try to open such a link, only commands that destroy nothing are accepted this way: opening, switching, showing. Clear, delete, archive clearing, import and export are refused. The Mac app also offers Shortcuts actions for Open in Space and Switch Space.

**X5. Sidebar comforts.**

1. Compact mode: an icons-only sidebar, on a shortcut.
2. A text-size setting for the sidebar.
3. Resting the pointer on a collapsed folder previews its items in a small list that can be clicked.
4. Dock left, dock right and float buttons on the sidebar itself.
5. A Space drawer from the Space mark: switch, reorder by drag, add.
6. An option for swiping past the last Space to wrap round to the first.
7. A light trackpad tap when a swipe or a drag crosses the point where letting go changes something.
8. Showing the sidebar by resting the pointer on the screen edge, as an option. This needs Accessibility permission and asks for it when turned on.
9. A collapsed folder still shows the item whose tab is active.
10. Deleting a folder moves its contents up by default; "Delete folder and its items" is one action that one Undo restores.
11. Docking attaches. A docked sidebar moves and resizes the browser window through Accessibility so the two fill the room the browser had and read as one window; dragging either moves both; undocking gives the browser its room back. It follows smoothly during a drag and on every display. A setting turns the resizing off. (Owner request, December 5, 2026.)

**X6. Command bar.** Small typing mistakes still find a result (one wrong, missing or swapped letter in words of four letters or more), ranked below exact matches and inside the 50 ms budget. A command runs on Return only when the whole phrase matches it; otherwise it is only offered.

**X7. Auto-archive details.** The idle clock keeps running while Lifeboat and the browser are quit. A tab that is playing audio is never auto-archived where the product can tell (the extension, or an app paired with it). A split pair is archived together or not at all.

**X8. Routing details.** The fallback applies only to links arriving from other apps, never to tabs a page opens. A host typed into a rule is normalised: `https://www.Example.com/x`, `example.com` and `*.example.com` all mean `example.com` for the two host match types.

**X9. Additions drawn from PrismArc.** [PrismArc](https://github.com/eladmoshe/prismarc-public) is a GPL-3.0 Chrome extension (a fork of Arcify). Its licence means ideas only: no code from it enters this repository.

1. **Recent-tab picker.** Tapping the shortcut returns to the previous tab. Holding the modifier and repeating the key walks back through recently used tabs in a small picker; releasing the modifier switches. Tabs from every connected browser and Space are in one list.
2. **Bookmarks and history in the command bar.** Optional and off until turned on. The extension asks for the browser's bookmarks and history access at that moment and adds both as result groups after archive entries. An app offers this only for a browser whose extension is paired. Nothing is copied into Lifeboat's own storage.
3. **Selecting several tabs.** Command-click and Shift-click (Ctrl on Windows) select several open tabs, also ones that are not next to each other. Pin, move to a Space, close and drag then act on all of them, in order, and one Undo reverses the lot.
4. **Clear says what it will do.** Clear names how many tabs it will archive before it acts when there are more than a handful, and its Undo reopens every one of them in place.
5. **Leftover hand-off tabs.** A tab that only exists to launch another app (a Zoom join link of the form `zoom.us/j/<digits>`, plus patterns the user adds) is archived and closed 60 seconds after it opens. Optional, off by default.
6. **Moving within a Space.** Next tab and previous tab in the current Space are commands with shortcuts, and so is one toggle for pin and unpin.
7. **A first-run guide.** A short checklist in the sidebar (make a Space, pin a tab, open the command bar, import from Arc) that ticks itself off and can be dismissed or reopened from settings.
8. **A local diagnostics log.** A rotating log on the device with no addresses and no titles in it, revealed from settings. It is never sent anywhere.
9. **Who may ask the extension to act.** Privileged message handlers in the extension accept messages only from the extension's own pages. Content scripts run inside web pages and get a short allow-list of harmless requests.
10. **Full screen.** The command bar, the recent-tab picker and the sidebar show over a browser window that is in full screen.

Considered and left out: a calendar preview (it needs a Google account and network calls), element capture (not this product), and keeping Spaces as browser bookmarks so the browser's own sync carries them (attractive because it needs no server, but two-way syncing is where tab managers lose data; revisit after version 1).

## 8. Technical plan input

Give this section to the design step for every feature. It fixes the stack and the shape of the code, so that each feature's plan agrees with the last.

```mermaid
flowchart LR
  apps["Other apps<br/>Slack, Mail"] -->|links| catcher
  subgraph app["Lifeboat for Mac"]
    catcher["Link catcher and router"]
    core["Core data and logic"]
    ui["Sidebar and command bar"]
    imp["Arc import and backup"]
    drivers["Browser drivers"]
  end
  subgraph chrome["Google Chrome"]
    ctabs["Windows and tabs"]
    cext["Chrome extension<br/>events and page tools"]
  end
  subgraph safari["Safari"]
    stabs["Windows and tabs"]
    sext["Safari extension<br/>ships inside the app"]
  end
  catcher --> core
  ui --> core
  imp --> core
  core --> drivers
  drivers -->|Apple Events| ctabs
  drivers <-->|native messaging| cext
  drivers -->|Apple Events| stabs
  drivers <-->|in-app handler| sext
```

*Architecture: the Mac app, two browsers, two extension builds.*

The app reaches each browser's windows and tabs through Apple Events. Where the extension is installed, a second channel carries live events and the in-page features.

### Repository layout

```text
lifeboat/
  docs/build-document.md     this document
  .specify/                  Spec Kit's own files
  specs/                     one folder per feature, written by Spec Kit
  apple/
    Lifeboat.xcodeproj       created by hand in Xcode
    App/                     thin app target: windows, menus, settings
    Packages/
      LifeboatCore/          model, import, routing, archive, search (no AppKit)
      BrowserDrivers/        driver protocol, Chrome, Safari and fake drivers
      LifeboatUI/            sidebar, command bar, setup views
    NativeHost/              command-line target for Chrome native messaging
    SafariExtension/         Safari web extension target (phase 2)
  extension/                 shared web extension source in TypeScript (phase 2)
  shared/
    schema/                  JSON Schema for the backup file
    fixtures/                Arc sidebar samples, routing table, expected results
  windows/                   phase 3
```

### Mac app

- **Language and UI.** Swift 6. SwiftUI for views. AppKit for panels, the menu bar item and window handling. Minimum macOS 14.
- **Project.** One Xcode project created by hand, using folders that Xcode keeps in sync with the disk, so adding a file never means editing the project file. All logic lives in local Swift packages and the app target stays thin.
- **Build and test from the command line**, so the agent can check its own work: `xcodebuild -scheme Lifeboat -destination 'platform=macOS' build test`, and `swift test` inside each package.
- **Storage.** One JSON document for Spaces, items, rules and settings. SQLite with full-text search for the archive. Both under `~/Library/Application Support/Lifeboat/`.
- **Browser drivers.** One protocol: list windows and tabs, open an address (optionally in a profile, a new window or a mini window), close a tab, focus a tab, move and resize a window, and emit change events. The Chrome and Safari drivers use Apple Events and produce events by polling, every second while that browser is frontmost and every 5 seconds otherwise. A fake driver backs the tests. A paired extension replaces polling for its browser.
- **Opening links.** Launch the browser with arguments. For Chrome, `--profile-directory` selects the profile and `--app=<url>` makes the mini window, which is then sized and placed through Apple Events. For Safari, open the address and size the new window through Apple Events.
- **Catching links.** Declare http and https in Info.plist, receive them in the app delegate, read the sending app from the event where it is available, and hand the link to the router.
- **Docked sidebar.** An Accessibility observer on the browser's focused window (moved, resized, minimised, closed) repositions a borderless panel.
- **Shortcuts.** Global hotkeys for the command bar and quick keys. Cmd+T takeover is an event tap that acts only while a connected browser is frontmost.
- **Signing and distribution.** Not sandboxed. Hardened Runtime with the Apple Events entitlement and a usage description. Developer ID, notarized disk image, Sparkle for updates.
- **Tests.** Swift Testing for the packages. A UI test for each acceptance scenario against the fake driver. A short live suite against real Chrome and Safari before each release.

### Extension (phase 2)

- **One source tree, two targets.** TypeScript. The Chrome target is Manifest V3 with a minimum of Chrome 155. The Safari target is the `SafariExtension` Xcode target wrapping the same build output.
- **Shape.** The sidebar is a side-panel page. The service worker is event-driven and keeps no state in memory.
- **Storage.** `storage.local` for the model and IndexedDB for the archive. Request `unlimitedStorage`, because Safari's default limit is 5 MB.
- **Chrome permissions at install:** `sidePanel`, `tabs`, `tabGroups`, `storage`, `unlimitedStorage`, `alarms`, `commands`, `contextMenus`.
- **Chrome permissions asked on first use:** `scripting`, `userScripts`, `nativeMessaging`, `downloads`, and host access one site at a time.
- **Capability checks.** One module answers whether this browser has a side panel, tab groups, Split View and user scripts. No feature tests the browser's name.
- **Tests.** Unit tests for logic. End-to-end tests that load the built extension in a Chromium build made for testing.

### Shared contract

- `shared/schema/` defines the backup file from F9. Both products validate against it.
- `shared/fixtures/` holds anonymised Arc sidebar files with their expected import results, and a routing table of address, source app and expected destination. The Swift and TypeScript test suites both run every fixture.

### Data model

| Record | Fields |
| --- | --- |
| Space | id, name, colour, icon, home browser, Chrome profile (optional), archive period, order |
| Item | id, Space (none for a favorite), parent folder, kind (favorite, pin, folder, split pair), title, custom title, address, order |
| Live tab | browser, window, tab reference, Space, linked item, time last viewed |
| Archive entry | id, title, address, Space, browser, time closed, reason (auto, manual, Clear, Space deleted, mini window) |
| Routing rule | id, match type, match value, source app (optional), destination kind, destination value, enabled, order |
| Boost | id, site, enabled, tint, font, text size, hidden elements, CSS, JavaScript |

## 9. Build order

Build Arc import first and put it in users' hands before Dec 22, 2026, the day Arc stops opening. Everything else follows in the order below, and each step has a gate that must pass before the next begins.

1. **Groundwork.** Repository, Xcode project, Spec Kit, constitution, a first draft of the backup-file schema, and the driver protocol with its fake driver. Gate: an empty app builds and its tests pass from the command line.
2. **F1 Setup and browser connection.** Chrome driver first, then Safari. Gate: a live tab list from both browsers.
3. **F2 Arc import, then F9 Backup file.** Gate: three real Arc sidebar files import correctly. This is the first public beta.
4. **F3 Spaces, then F4 Sidebar.** Gate: one full working day of real use with no lost tab.
5. **F5 Mini window, then F6 Link routing.** Gate: Lifeboat runs as the default browser for a week.
6. **F7 Command bar, then F8 Auto-archive.** Gate: every phase 1 scenario passes on Chrome and on Safari. This is Mac version 1.0.
7. **E1 Extension core, then E6 Pairing.** Gate: a backup file makes the round trip between the app and the Chrome build.
8. **E2 Peek, E3 Split View, E5 Media controls, E4 Boosts.** The Safari build arrives with Peek. Gate: the scenario suite passes per browser.
9. **W1 Windows app.** Planning starts once step 6 has shipped.

**Working rules**

- One feature, one spec, one branch. Merge before starting the next.
- A feature is done when its convergence check is clean and every acceptance scenario has an automated test.
- Tell beta users now to copy `StorableSidebar.json` somewhere safe. Whether Arc leaves that file in place after the shutdown is not confirmed.

## 10. Prompts to paste

These are the commands and prompts in the order you run them. Run the setup commands once, then start at the constitution.

**Install and initialise** ([installation guide](https://github.github.com/spec-kit/installation.html))

```bash
# The repository holds Spec Kit 1.4.5's .specify files.
# Install the CLI, then run the init command below once in the repository root.
uv tool install specify-cli --from git+https://github.com/github/spec-kit.git@v1.4.5
specify version

# This adds Claude Code's command files in .claude/skills and refreshes the kit's files.
specify init --here --force --integration claude
```

**Constitution, once**

```text
/speckit-constitution Adopt the sixteen principles in docs/build-document.md section 2 as the project constitution, word for word and numbered as they are. Add no principles. Add one governance rule: a principle changes only after docs/build-document.md is edited first.
```

**Define a feature.** F2 is shown. Swap the ID, name and section for the others.

```text
/speckit-specify Feature F2, Arc import, for the Mac app. Use the user story, requirements and acceptance scenarios in docs/build-document.md section 5 exactly as written. Treat section 3 as hard limits and the non-goals in section 1 as out of scope. Do not add requirements. List anything unclear as an open question instead of guessing.
```

**Clarify.** Answer its questions from sections 3 and 4.

```text
/speckit-clarify
```

**Plan.** F2 is shown.

```text
/speckit-plan Follow docs/build-document.md section 8 for the stack, repository layout, storage and testing. Target: the Mac app. Put all logic in the LifeboatCore package and reach browsers only through the driver protocol. Arc's sidebar format is undocumented: study the open-source importers named in section 12, write the parser against the files in shared/fixtures, and refuse any structure it does not recognise. Give every acceptance scenario an automated test.
```

**Then, for every feature**

```text
/speckit-checklist
/speckit-tasks
/speckit-analyze
/speckit-implement
/speckit-converge
```

**What to name in each plan prompt**

| Feature | Target | Rows of section 3 to quote |
| --- | --- | --- |
| F1 Setup | Mac app | See, open, close and focus tabs |
| F3 Spaces | Mac app | Profiles; Tab groups |
| F4 Sidebar | Mac app | Sidebar; Replace the browser's tab strip |
| F5 Mini window | Mac app | Mini window; Catch links clicked in other apps |
| F6 Link routing | Mac app | Profiles; Catch links clicked in other apps |
| F7 Command bar | Mac app | Command bar shortcut |
| F8 Auto-archive | Mac app | See, open, close and focus tabs |
| F9 Backup file | Mac app | None. Quote the shared contract in section 8 |
| E1 Extension core | Chrome build | Sidebar; Tab groups; Command bar shortcut |
| E2 Peek | Chrome and Safari builds | Read or change page content |
| E3 Split View | Chrome build | Split View |
| E4 Boosts | Chrome and Safari builds | Read or change page content |
| E5 Media controls | Chrome and Safari builds | Read or change page content |
| E6 Pairing | Both products | How the app and the extension talk |

## 11. If you meant OpenSpec

OpenSpec covers the same ground with three commands per feature, and this document maps onto it directly.

- Install with `npm install -g @fission-ai/openspec@latest` (Node 20.19 or later) or `brew install openspec`, then run `openspec init` in the repository ([OpenSpec](https://github.com/Fission-AI/OpenSpec)).
- Per feature: `/opsx:propose <name>` writes a change folder with a proposal, specs, a design and tasks. `/opsx:apply` builds it. `/opsx:archive` folds the finished change into `openspec/specs/`.

| This document | Spec Kit | OpenSpec |
| --- | --- | --- |
| Section 2, constitution | `/speckit-constitution` | Project context in OpenSpec's config |
| One feature block from sections 5 to 7 | `/speckit-specify` | `/opsx:propose`, landing in `proposal.md` and `specs/` |
| Section 8, technical plan input | `/speckit-plan` | `design.md` of each change |
| Task list | `/speckit-tasks` | `tasks.md` |
| Build | `/speckit-implement` | `/opsx:apply` |
| Close out | `/speckit-converge` | `/opsx:archive` |

OpenSpec writes each requirement as `### Requirement: <name>` with SHALL wording, and each scenario as `#### Scenario: <name>` with WHEN and THEN bullets. The requirements and scenarios in this document convert one for one.

## 12. Risks and open questions

None of these blocks step 1 of the build order. Each must be closed before the feature named in it is planned.

- [ ] **Name and trademark.** Choose a name without "Arc" in it before the first public beta.
- [ ] **Arc's file format is undocumented (F2).** Read two open-source importers first: [arc-export](https://github.com/ivnvxd/arc-export) and [ChromeSideBar](https://github.com/monemone-org/ChromeSideBar). Collect sidebar files from several Arc versions as fixtures.
- [ ] **Arc's file after the shutdown (F2).** Whether Arc leaves `StorableSidebar.json` on disk after December 22 is not confirmed.
- [ ] **What Apple Events expose (F1).** Open each browser's scripting dictionary in Script Editor and confirm windows, tabs, the active tab, address, title, open and close.
- [ ] **Which Chrome window belongs to which profile (F3).** Nothing reports this from outside Chrome. The planned answer is that Lifeboat tracks the windows it opened per profile, and pairing removes the guesswork.
- [ ] **Chrome's mini window (F5).** Confirm that `--app` reaches a running Chrome and that the new window can be found and sized. Little Chrome reports both.
- [ ] **Cmd+T takeover (F7).** Prototype the event tap on current macOS and record which permission prompts appear.
- [ ] **Safari extension capabilities (E1 to E5).** Check the MDN compatibility tables for side panel, tab groups and user scripts in current Safari.
- [ ] **Safari 18.4 for distribution outside the App Store (E2).** The version comes from an Apple forum reply. Confirm it in Apple's documentation.
- [ ] **Apple Developer Program membership.** Needed for Developer ID signing and for the Safari build.
- [ ] **Chrome Web Store review time (E1).** Unknown. Submit early.
- [ ] **Dia.** Arc's maker says Arc's features are free in Dia. A third-party comparison dated November 6, 2026 lists Little Arc, Peek and Air Traffic Control as missing there. Recheck before writing launch copy.
- [ ] **Spec Kit changes quickly.** Pin a release tag, and recheck command names on the reference page after any upgrade.
- [ ] **Agent and Xcode.** Claude Code runs the kit. Confirm it can run `xcodebuild` on your Mac.
- [ ] **Windows stack (W1).** Left open on purpose.

## Sources

Pages consulted on November 30, 2026. The Apple Community thread was read from a search excerpt only.

- Spec Kit: [command reference](https://github.github.com/spec-kit/reference/agentic-sdd.html), [installation guide](https://github.github.com/spec-kit/installation.html)
- OpenSpec: [repository README](https://github.com/Fission-AI/OpenSpec)
- Arc: [TechCrunch on the shutdown](https://techcrunch.com/2026/10/22/arc-browser-sunsets-december-22-as-the-browser-company-doubles-down-on-dia/), [Wikipedia](<https://en.wikipedia.org/wiki/Arc_(web_browser)>), [SupaSidebar's browser comparison](https://supasidebar.com/blog/which-browsers-have-arc-features), [ContextBolt on exporting Arc](https://contextbolt.com/blog/export-arc-bookmarks/)
- Chrome: [side panel](https://developer.chrome.com/docs/extensions/reference/api/sidePanel), [user scripts](https://developer.chrome.com/docs/extensions/reference/api/userScripts), [Split View API](https://developer.chrome.com/blog/split-view-api-extensions), [Prompt API](https://developer.chrome.com/docs/extensions/ai/prompt-api), [native messaging](https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging), [vertical tabs announcement](https://blog.google/products-and-platforms/products/chrome/new-chrome-productivity-features/), [AppleScript note](https://chromium.org/developers/applescript)
- Apple: [setting the default app for a URL scheme](<https://developer.apple.com/documentation/appkit/nsworkspace/setdefaultapplication(at:toopenurlswithscheme:completion:)>), [distributing a Safari web extension](https://developer.apple.com/documentation/safariservices/distributing-your-safari-web-extension), [Safari extension compatibility](https://developer.apple.com/documentation/safariservices/assessing-your-safari-web-extension-s-browser-compatibility), [forum reply on Safari 18.4](https://developer.apple.com/forums/thread/782005), [Apple Community thread on Safari profiles](https://discussions.apple.com/thread/256113888)
- Existing products: [Side Bar for Arc Users](https://chromewebstore.google.com/detail/jmmgjadgeeicdbagekohgmaipoekgcbn), [Little Chrome](https://www.raycast.com/tompenguin/little-chrome)
