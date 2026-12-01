<!--
Sync Impact Report (scratch material for review; remove before committing)

Version change: unversioned template → 1.0.0 (initial ratification)

Modified principles: none. This is the first adoption. The template's five placeholder
principles are replaced by the sixteen principles in docs/build-document.md section 2,
word for word and with their original numbers.

Added sections:
- Core Principles 1 to 16
- Governance (amendment rule, compliance check, versioning)

Removed sections:
- Template slot [SECTION_2_NAME] and template slot [SECTION_3_NAME]. Both are optional
  slots for extra constraints and workflow rules. The instruction was to add no principles,
  so they are left out and nothing was invented to fill them.

Not applied on purpose:
- No rationale lines were added under the principles, and no wording was changed to
  MUST/SHOULD form. The principles are verbatim from the source.
- The trailing full stop of each principle's bold name is dropped where the name becomes
  a heading. No word differs.

Follow-up TODOs: none. No placeholders are deferred.
-->

# Lifeboat Constitution

## Core Principles

### 1. Two products, one spec

The Mac app and the browser extension implement the same feature specs and read the same data file. Either one works without the other.

### 2. Browser-neutral core

All logic reaches a browser through one driver interface. Chrome and Safari drivers ship first. Adding a browser means adding a driver and never touching the core.

### 3. The user's browser stays the browser

We never render the web ourselves. Every page the user sees is a window or tab of a browser they already use.

### 4. Lean on the browser, never fight it

Where a browser already has the feature (vertical tabs, Split View, tab groups, profiles), drive it. Never re-implement it.

### 5. Degrade per browser, in plain sight

When one browser cannot do something, the feature is hidden or labelled for that browser. Never fake it.

### 6. Local-first data

All user data stays on the device. No account, no telemetry. The only network call of our own is the app's update check, which the user can turn off.

### 7. Least access, asked at the moment of need

Each permission is requested when the user turns on the feature that needs it, with one sentence explaining why.

### 8. Never lose a tab

A tab is written to the archive before it is closed. Every destructive action can be undone.

### 9. Crash-safe state

Storage is the only source of truth. The app survives any browser quitting or restarting. Extension handlers are idempotent across service-worker restarts.

### 10. Keyboard first

Every action is a command with a rebindable shortcut.

### 11. Fast

The sidebar renders in under 100 ms with 500 open tabs. The Mac app idles under 1% CPU.

### 12. No workaround that weakens security

No stripping of response headers. Never ask a user to enable "Allow JavaScript from Apple Events".

### 13. Every feature is a module

Each one can be switched off in settings and removed without breaking the others.

### 14. Accessible

VoiceOver labels in the app, tree roles in the extension sidebar, light and dark themes, reduced-motion support.

### 15. Tested by scenario, per browser

Every acceptance scenario runs against a fake driver on each commit and against each supported browser before a release.

### 16. Native on each platform

The Mac app is Swift with SwiftUI and AppKit, built in Xcode. No Electron, no web wrapper.

## Governance

The sixteen principles above are adopted word for word from section 2 of `docs/build-document.md`.

- **Amendment.** A principle changes only after `docs/build-document.md` is edited first.
- **Compliance.** Every later spec, plan and task is checked against these principles.
- **Versioning.** This constitution uses semantic versioning. MAJOR: a principle is removed or
  redefined. MINOR: a principle or section is added. PATCH: wording is corrected without a change
  in meaning.

**Version**: 1.0.0 | **Ratified**: 2026-11-30 | **Last Amended**: 2026-11-30
