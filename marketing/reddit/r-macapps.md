# r/macapps

**Before posting:** r/macapps has specific rules for developers posting their own apps (a flair,
a pricing line, sometimes a required format or posting day, and limits on how often). Read the
current rules and the sidebar, choose the developer/self-promotion flair if there is one, and
follow any template they give over this one. Answer comments for the first few hours.

## Title

Lifeboat: a free, open-source Arc-style sidebar, command bar and link router for Chrome and Safari (macOS 14+)

## Images to attach (in this order)

1. `marketing/images/01-sidebar-spaces.png`
2. `marketing/images/03-command-bar.png`
3. `marketing/images/07-routing.png`
4. `marketing/images/05-archive.png`
5. `marketing/images/08-light-dark.png`

## Body

**Lifeboat** is a native Mac app that gives you Arc's workflow on top of the browser you already
use. It is not a browser: every page stays a normal Chrome or Safari tab.

**Price:** free. Open source under the MIT licence. No account, no subscription, no in-app purchases.

**Features**

- **Sidebar** that floats, or docks to the browser window and moves with it: favorites, pinned tabs
  with nested folders, open tabs. Compact icons-only mode and adjustable text size.
- **Spaces**, each with its own colour, icon, browser and Chrome profile. Switch by click, shortcut
  or two-finger swipe.
- **Command bar** on a global shortcut (⌃⌥Space by default, optional ⌘T takeover): fuzzy,
  typo-tolerant search across every open tab, pin and archived page in every Space and browser,
  plus every action.
- **Mini window**: set Lifeboat as the default browser and links from other apps open in a small
  window you can send to a Space with one key.
- **Link routing**: rules by site or by the app the link came from, to a Space, a browser, a Chrome
  profile or the mini window. A test field shows which rule wins.
- **Auto-archive**: idle tabs close into a searchable archive and come back with one click. Every
  closed tab is archived first.
- **Arc import** that finds Arc's sidebar file itself, previews it and opens nothing.
- **Quick keys**: copy the address, copy as a Markdown link, previous tab, recent-tab picker.
- **Backup file** shared with the free Chrome extension and the Windows app.
- Shortcuts actions (Open in Space, Switch Space) and `lifeboat://` links for automation.
- VoiceOver labels, keyboard navigation throughout, light and dark, Increase Contrast and Reduce
  Motion support. The sidebar draws 500 tabs in about 18 ms and idles near 0% CPU.

**Browsers:** Chrome and Safari are tested. Chrome Beta/Dev/Canary, Chromium, Brave, Edge, Vivaldi
and Opera use the same driver but haven't been tried yet.

**Requirements:** macOS 14 or later. Automation permission for each browser you connect;
Accessibility only if you turn on docking, the ⌘T takeover or the screen-edge reveal.

**Limitations:** not yet signed with a Developer ID or notarized (right-click > Open the first
time, or Open Anyway in Privacy & Security); you build the DMG with one script from the repository
until a release is attached. Arc import hasn't been tried on a real Arc file yet. In-page features
(Peek, Split View, Boosts, media controls) need the browser extension.

**Privacy:** everything stays on your Mac. No telemetry. The one network request is an optional
update check against GitHub releases, off with one switch.

Source and build instructions: https://github.com/F-N-Industries-LLC/eai-000003-lifeboat

## First comment (post right after, as the author)

Some quick answers:

- **Is it a browser?** No. It controls Chrome and Safari through Apple Events and never renders a
  page.
- **Why does it need Automation permission?** To list, open, focus and close tabs. macOS asks once
  per browser, and Lifeboat says what it's for before the prompt.
- **Safari?** Yes for Spaces, sidebar, command bar, routing, archive and the mini window (a small
  ordinary Safari window, since Safari's toolbar can't be removed). Safari profiles can't be
  targeted by any app.
- **Windows?** There's a Windows version too, but it hasn't been run on Windows yet, so I'm not
  promoting it here.
- **Privacy?** Local only, no account, no analytics. The diagnostics log has no addresses or titles.
- **Why not Dia?** Dia is a different browser. Lifeboat is for people who want to stay in Chrome or
  Safari with their own extensions and profiles. *(Recheck Dia's current features before posting.)*
- **Not affiliated with The Browser Company.**
