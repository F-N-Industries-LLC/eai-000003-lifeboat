# Contributing to Lifeboat

Thank you for helping. Lifeboat is three products (a Mac app, a browser extension and a Windows app)
that implement one specification and read one data file. Most of the rules below exist to keep those
three in agreement.

## Before you start

Read these, in this order:

1. [`docs/build-document.md`](docs/build-document.md): the product. Sections 1 to 4 give the scope and
   the hard limits of each browser; sections 5 to 7 give every feature (F1 to F9, E1 to E6, W1,
   X1 to X9) with its requirements and acceptance scenarios; section 8 is the technical plan.
2. [`.specify/memory/constitution.md`](.specify/memory/constitution.md): sixteen principles that
   bind every change. Among them: Lifeboat never renders the web itself, never loses a tab, keeps
   all data on the device, reaches browsers only through drivers, degrades per browser in plain
   sight, and gives every action a rebindable command.
3. [`shared/schema/README.md`](shared/schema/README.md): the cross-product contract (backup file,
   merge rules, routing rules, fuzzy matching, the `lifeboat://` scheme), with
   [`backup.schema.json`](shared/schema/backup.schema.json),
   [`pairing-protocol.md`](shared/schema/pairing-protocol.md) and
   [`commands.json`](shared/schema/commands.json).
4. The README of the product you are changing: [`apple/`](apple/README.md),
   [`extension/`](extension/README.md) or [`windows/`](windows/README.md).

## Building and testing

| Product | Needs | Build | Test |
| --- | --- | --- | --- |
| Mac | macOS 14+, Xcode, XcodeGen, Node 22+ | `(cd extension && npm ci && npm run build:safari) && apple/scripts/build.sh` | `apple/scripts/test.sh` |
| Extension | Node 22+ | `cd extension && npm ci && npm run build` | `npm run lint && npm test && npm run e2e` |
| Windows | .NET 11 SDK (any OS) | `cd windows && dotnet build Lifeboat.sln` | `dotnet test Lifeboat.sln` |
| All three | all of the above | | `shared/integration/run.sh` |

Notes:

- The Mac scripts use `/Applications/Xcode.app` when `xcode-select` points at the Command Line
  Tools. `Lifeboat.xcodeproj` is generated from `apple/project.yml`; never edit the project file
  by hand.
- `npm run e2e` needs Chrome for Testing once: `npx puppeteer browsers install chrome`.
- The Windows build treats warnings as errors. The WPF app compiles anywhere but runs only on
  Windows.
- The default test runs start no real browser, send no Apple Event and make no network request.
  Tests against real browsers are opt-in with `LIFEBOAT_LIVE=1` and must act only on windows and
  tabs they open themselves, at `example.com`, `example.org`, `example.net` or `localhost`, and
  close them afterwards. Never write a real person's tab titles or addresses into a log, fixture or
  report.
- `apple/scripts/test.sh` measures the 50 ms keystroke budget and idle CPU alone, because a busy
  machine makes them noisy. If a timing test fails under load, run it alone before concluding.

A pull request should leave every suite it touches green, and say which suites you ran and their
pass and fail counts.

## The spec-kit flow

Features are specified and built with [GitHub Spec Kit](https://github.github.com/spec-kit/) 1.4.5,
whose files are in `.specify/` and whose Claude Code commands are in `.claude/skills/`. For a new
feature or a substantial change:

| Step | Command | What you give it |
| --- | --- | --- |
| Define | `/speckit-specify` | The feature's block from the build document: story, requirements, scenarios |
| Tighten | `/speckit-clarify` | Nothing; answer its questions from sections 3 and 4 |
| Design | `/speckit-plan` | Section 8 and the rows of section 3 that touch the feature |
| Check the spec | `/speckit-checklist` | Nothing, or a focus area |
| Break down | `/speckit-tasks` | Nothing |
| Check consistency | `/speckit-analyze` | Nothing; it only reads |
| Build | `/speckit-implement` | Nothing, or one phase at a time |
| Close gaps | `/speckit-converge` | Nothing; it appends missed work to the task list |

Specs land in `specs/<number>-<name>/` (see [`specs/001-browser-setup`](specs/001-browser-setup/spec.md)).
A feature is done when its convergence check is clean and every acceptance scenario has an automated
test (constitution principle 15).

The constitution changes only after `docs/build-document.md` is edited first.

## The shared fixtures rule

[`shared/`](shared) is the contract between the three products, and every product's test suite loads
it directly. Therefore:

- **A change in `shared/schema` or `shared/fixtures` is a change to all three products.** Make it in
  one pull request together with the matching change (and tests) in `apple/`, `extension/` and
  `windows/`, or open an issue first that says which products must follow.
- **Behaviour that crosses products is pinned by a fixture.** If you fix a routing, merge, import or
  matching rule, add a case to the relevant file in `shared/fixtures` with its expected result, so
  that all three suites check it. `shared/integration/run.sh` then runs the three implementations
  side by side.
- **Command ids come from `shared/schema/commands.json`.** A product registers only the commands it
  can carry out, under exactly those ids, and keeps stored shortcuts for ids it does not know.
- **Fixtures are invented.** Use only `example.com`, `example.org` and `example.net` addresses and
  made-up names. Never commit a real Arc sidebar file, backup or browsing data; describe its shape
  in an issue instead.
- Known differences between products that are not fixed yet are listed in
  `shared/integration/known-findings.json`. Remove an entry when the product that differs is fixed.

## Code and design rules

- **Never render the web.** Every page the user sees is a window or tab of a real browser.
- **Lean on the browser.** Drive its tab groups, profiles and Split View; do not re-implement them.
- **Browser-neutral core.** Logic reaches a browser through the driver interface (Mac and Windows) or
  the capability module (`extension/src/platform/capabilities.ts`). No feature tests a browser's
  name.
- **Never lose a tab.** Write the archive entry before closing a tab, and make destructive actions
  undoable.
- **Local-first.** No account, no telemetry, no network call of our own except the Mac app's
  optional update check.
- **Least access, at the moment of need.** Ask for a permission when the user turns on the feature
  that needs it, with one sentence saying why.
- **No security workarounds.** Never strip response headers, and never ask anyone to enable "Allow
  JavaScript from Apple Events".
- **Every feature is a module** that can be switched off in settings.
- **Accessible and keyboard first.** VoiceOver labels and tree roles, light and dark, reduced
  motion; every action is a command with a rebindable shortcut.
- **Native on each platform.** Swift with SwiftUI and AppKit on the Mac, WPF on Windows. No Electron
  or web wrapper.
- **Naming.** The product is Lifeboat. Do not use the Arc name or logo for Lifeboat itself; "Arc
  import" as a feature description is fine.

## Licences of other code

Lifeboat is MIT-licensed. Only add a dependency or adapt code whose licence is compatible with MIT,
and record it: the extension lists bundled packages in `extension/static/THIRD-PARTY-NOTICES.txt`,
and the Mac packages keep a `NOTICE` file. **Code from GPL projects, including PrismArc, must not be
copied or adapted**; reading them for ideas is fine, and the idea should be credited.

## Screenshots and marketing pictures

Every picture of the product must come from the real application: the Mac app's
`--demo --snapshot <folder>` run or the extension's `npm run capture`. Never draw, fake or edit the
product's pixels, and never use AI-generated images of it. See
[`marketing/README.md`](marketing/README.md).

## Reporting bugs

Open an issue with the product and version, the browser and its version, what you did, what you
expected and what happened. The diagnostics log (Settings, "Show the diagnostics log") holds no
addresses or titles and is safe to attach. Do not attach your Arc sidebar file, backup file or
archive: they contain your browsing.

Security problems: please do not open a public issue; contact the maintainers privately through the
repository's security advisory page.
