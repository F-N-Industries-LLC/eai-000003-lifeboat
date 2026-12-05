# r/ArcBrowser

**Before posting:** read the subreddit's current rules and pinned posts. Many browser subreddits
limit self-promotion or ask for a flair such as "Discussion" or "Alternatives"; if in doubt, message
the moderators first and link this draft. Post from an account that takes part in the subreddit,
and stay to answer comments for the first few hours.

## Title

I built a free, open-source way to keep Arc's sidebar, Spaces and Little Arc on Chrome or Safari before December 22

## Images to attach (in this order)

1. `marketing/images/02-arc-import.png` (Arc import preview)
2. `marketing/images/04-space-switching.png` (two Spaces side by side)
3. `marketing/images/03-command-bar.png` (command bar)
4. `marketing/images/06-extension-chrome.png` (the extension in Chrome's side panel)
5. `marketing/images/spaces-switching.gif` (if the post type allows a GIF in a gallery; otherwise
   leave it out)

## Body

Arc stops working on December 22. Like a lot of you, I had years of Spaces and pinned folders in it
and didn't want to rebuild them by hand, and I didn't want to switch browsers just to keep a
sidebar. So I built **Lifeboat**: Arc's workflow on top of the browser you already use.

**It is not a browser.** Every page is a normal Chrome (or Brave, Edge, Vivaldi...) or Safari tab.
Lifeboat organises them.

There are three pieces, and they all read the same data file:

- **Mac app** (macOS 14+): a sidebar that floats or docks to your browser window, Spaces (each with
  its own colour, icon, browser and Chrome profile), a global command bar, a mini window for links
  from Slack/Mail, link routing (Air Traffic Control style: by site or by the app the link came
  from), auto-archive of idle tabs, and the recent-tab switcher.
- **Browser extension** for Chrome and other Chromium browsers: the sidebar in Chrome's side panel,
  plus the things only an extension can do: Peek, Chrome's own Split View, Boosts (tint, font, Zap,
  CSS) and media controls. It works on its own, no app needed.
- **Windows app**: same features with Chromium browsers. Honest warning below.

**Arc import:** the Mac app finds your `StorableSidebar.json` itself (the extension lets you pick
the file). You get a preview per Space, pick which browser each Space lives in, and nothing opens
until you click it. Spaces, nested folders, pinned tabs, favorites and custom names come over.
Unpinned tabs, Easels, notes, Boosts and split views don't, and the summary says how many were
skipped. Importing again later only adds what's new.

**Even if you don't install anything today:** copy
`~/Library/Application Support/Arc/StorableSidebar.json` somewhere safe. Nobody knows yet whether
Arc leaves it on disk after the shutdown.

**What it doesn't do (yet), plainly:**

- The importer was built from public descriptions of Arc's file format and synthetic test files. It
  is lenient, but it **has not been tried on a real Arc file** yet. That's partly why I'm posting:
  if your import looks wrong, please open an issue describing what went wrong (please don't attach
  your file, it has your history in it).
- No Developer ID signature yet, so macOS will make you right-click > Open the first time.
- Not in the Chrome Web Store yet; you load the extension unpacked.
- The Windows app passes 1,000+ tests and is installed and started on Windows in CI on every
  change, but nobody has used it by hand on a real PC yet. Treat it as a preview.
- Safari can't do Peek-style page features without the Safari build of the extension, and Safari
  profiles can't be targeted.
- Only Chrome and Safari have been tested against the real browsers so far.

It's free and MIT-licensed. No account, no telemetry, everything stays on your machine. The only
network request of its own is an optional update check in the Mac app, which you can switch off.

Repository, build instructions and the full "what works where" table:
https://github.com/F-N-Industries-LLC/eai-000003-lifeboat

Not affiliated with The Browser Company. I'd really like to hear which Arc habits you rely on that
this doesn't cover.

## First comment (post right after, as the author)

A few answers up front:

**Is this a browser?** No. It never shows a web page itself. On a Mac it talks to Chrome and Safari
through Apple Events (macOS asks you once per browser), and in Chrome the extension uses Chrome's
own APIs.

**What about Safari?** The Mac app works with Safari for Spaces, the sidebar, the command bar,
routing, the mini window (a small normal Safari window, since its toolbar can't be removed) and the
archive. Page features (Peek, Boosts, media) need the Safari build of the extension, which ships
inside the Mac app; that build hasn't been tried in Safari yet. Safari has no Split View API and no
way to pick a profile from outside.

**Windows?** There's a native Windows app. It builds, passes its tests, installs and starts on
GitHub's Windows machines on every change, but it hasn't had real hands-on use yet. If you're on
Windows and comfortable with rough edges, try it; otherwise the Chrome extension alone is the safer
choice today.

**Privacy?** Local only. No account, no server, no analytics. Data lives in
`~/Library/Application Support/Lifeboat` on a Mac, `%LOCALAPPDATA%\Lifeboat` on Windows, or your
browser profile for the extension. The diagnostics log never contains addresses or titles.

**Why not just use Dia?** If Dia suits you, use it. Lifeboat is for people who want to stay in Chrome
or Safari (or a Chromium browser like Brave or Edge), keep their own extensions and profiles, and
keep things like Little Arc, Peek and Air Traffic Control, which a recent comparison listed as
missing in Dia. *(Recheck the current state of Dia before posting.)*

**Cost?** Free, MIT licence, source on GitHub.
