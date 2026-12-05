# r/chrome

**Before posting:** check r/chrome's current rules on extensions and self-promotion (some browser
subreddits only allow extension posts in a weekly thread or with a specific flair). If the
extension is not yet in the Chrome Web Store, say so up front: loading an unpacked extension is a
bigger ask for most readers. Answer comments for the first few hours.

## Title

Free, open-source extension: Arc-style Spaces, sidebar, command bar and auto-archive in Chrome's side panel

## Images to attach (in this order)

1. `marketing/images/06-extension-chrome.png`
2. `docs/screenshots/ext-peek.png` (caption: "Peek. This picture places two real captures, the page
   and the Peek window, where the two windows are.")
3. `docs/screenshots/ext-boost-editor.png`

## Body

I built **Lifeboat**, an extension that brings Arc's way of organising tabs to Chrome (and other
Chromium browsers), using Chrome's own features instead of replacing them.

- **Spaces** are sets of Chrome tab groups in one window: switching Space collapses the others'
  groups. (Or one window per Space, if you prefer.)
- **Sidebar** in Chrome's side panel: favorites, pinned tabs with folders, open tabs. A pinned item
  reuses its tab instead of opening duplicates.
- **Command bar** (Ctrl+Shift+K, ⌘⇧K on a Mac): one search across open tabs, pins, the archive and
  commands, typo-tolerant.
- **Auto-archive**: tabs you haven't looked at for 12 hours (per Space, adjustable) close into a
  searchable archive.
- **Peek**: a link from a pinned tab that leads to another site opens in a small preview window
  over the page.
- **Split View**: drives Chrome's own Split View (Chrome 155+) from the sidebar and command bar.
- **Boosts**: per-site tint, font, text size, Zap an element, custom CSS before first paint.
  JavaScript only through Chrome's own "Allow User Scripts" switch, and only code you approved.
- **Media controls** for whatever is playing, in the sidebar.
- Imports an Arc sidebar file, a bookmarks HTML file, or a backup from the Lifeboat Mac/Windows app.

**Permissions:** nothing that reads pages at install. Site access is asked one site at a time, at
the click that needs it (the pinned site for Peek, the site you Boost). Optional permissions
(bookmarks, history, native messaging) are asked when you turn on the feature.

**Privacy:** the extension makes no network requests of its own (the build lints against `fetch`
and similar APIs) and collects nothing. Data stays in your browser profile.

**Current state:** free, MIT-licensed, not yet in the Chrome Web Store, so for now you build it
(`npm ci && npm run build`) and load `extension/dist/chrome` unpacked. Tested in Chrome for Testing
158; Edge, Brave and Vivaldi should work but haven't been tried.

https://github.com/F-N-Industries-LLC/eai-000003-lifeboat

## First comment (post right after, as the author)

- **Does it replace Chrome's tab strip or vertical tabs?** No. Chrome's own tab strip and vertical
  tabs stay your choice; the sidebar sits in the side panel next to them.
- **Why the side panel and not a floating sidebar?** An extension can't draw outside the browser.
  Chrome decides the side panel's side and width. The optional Mac and Windows apps can float or
  dock a sidebar.
- **Safari?** There's a Safari build that ships inside the Mac app; it hasn't been tried in Safari
  yet.
- **Windows/Linux/ChromeOS?** The extension is plain Chrome APIs. It was tested on macOS.
- **Privacy?** No account, no analytics, no network calls of its own.
- **Not affiliated with Google or The Browser Company.**
