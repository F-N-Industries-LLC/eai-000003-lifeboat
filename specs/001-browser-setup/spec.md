# Feature Specification: Setup and browser connection (F1)

**Feature Branch**: `001-browser-setup` (not created; this repository has no branch hook)

**Created**: 2026-11-30

**Status**: Draft

**Input**: User description: "Feature F1, Arc import, for the Mac app. Use the user story, requirements and acceptance scenarios in docs/build-document.md section 5 exactly as written. Treat section 3 as hard limits and the non-goals in section 1 as out of scope. Do not add requirements. List anything unclear as an open question instead of guessing."

**Feature resolved**: The description pairs the ID F1 with the name of F2. In `docs/build-document.md` section 5, F1 is "Setup and browser connection" and Arc import is F2. The user confirmed on 2026-11-30 that this spec covers F1, Setup and browser connection.

**Source**: `docs/build-document.md` section 5, block F1, for the Mac app. The user story, the eight requirements and the four acceptance scenarios below are copied from that block word for word. Nothing has been added to them. Points the source leaves unclear are either answered by the user under Clarifications or still listed under Open Questions. None is answered by assumption.

## Clarifications

### Session 2026-11-30

- Q: When F1 ships on its own, before the full sidebar (F4) is built, where does the user see the list of open tabs and the "access refused" message? → A: F1 ships a plain floating sidebar: one list of open tabs grouped by browser, plus the refusal message. F4 later adds favorites, pinned items, Spaces and docking to that same panel.
- Q: Should tabs in Safari Private windows and Chrome Incognito windows appear in Lifeboat's tab list? → A: Leave them out. Private and Incognito tabs are never listed and never stored. "Every open tab" in scenario 1 means every tab in ordinary windows.
- Q: Can Lifeboat run with no browser connected, either because the user chose none or refused access during setup, or because they later disconnected the last one in settings? → A: Yes. Setup can finish with no browser connected, and the last browser can be disconnected. The sidebar then says no browser is connected and offers one action to connect one.
- Q: When a browser the user wants connected is not running, may Lifeboat start it by itself, either in setup to ask for access or later to reconnect after the user quit it? → A: In setup only. Lifeboat starts a chosen browser so access can be asked for right then. After setup it never starts a browser just to connect or reconnect; it waits for the user to reopen it.
- Q: Five requirements have no acceptance scenario; should scenarios be written for them? → A: Yes, in the build document first. One scenario per uncovered requirement is added to section 5, block F1, and then copied into this spec word for word.
- Q: May Lifeboat read Chrome's own profile list, stored on this Mac, to learn the names of the user's Chrome profiles? → A: Yes, read only. Lifeboat reads Chrome's local profile list and never writes to it. A row saying so is added to section 3 of the build document first.
- Q: Where should this feature show the list of Chrome profiles, and can the user do anything with it there? → A: Shown for information in setup and in settings, under Chrome. Nothing to choose here. Choosing a profile starts with Spaces (F3).
- Q: When the user disconnects a browser in settings, what does Lifeboat keep and what does it stop doing? → A: Lifeboat keeps everything it has saved for that browser and only stops contacting it. Its tabs leave the sidebar. The macOS permission is left as it is, so connecting again needs no new prompt and brings everything back.
- Q: From which moment to which should "connect to my browsers in under two minutes" be measured? → A: From the first launch of Lifeboat until the sidebar lists the tabs of every browser the user chose. Time spent on macOS prompts counts. Measured with both Chrome and Safari chosen.
- Q: When Chrome is not installed, what is the one action Lifeboat offers to fix that? → A: A button opens Chrome's official download page in a browser the user already has. Setup still completes without Chrome.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Connect my browsers (Priority: P1)

As a new user, I want Lifeboat to connect to my browsers in under two minutes, so that everything else works without further setup.

**Why this priority**: This is the only user story in the source block. Every other Mac app feature reaches a browser through the connection made here, and section 9 of the build document places this feature first after the groundwork.

**Independent Test**: Run the four acceptance scenarios below on a Mac with Lifeboat newly installed. The feature delivers its value when section 9's gate for this step is met: a live tab list from both browsers.

**Acceptance Scenarios**:

1. **Given** Chrome and Safari are both running with open windows, **when** the user finishes setup and allows access to both, **then** the sidebar lists every open tab from both browsers within 2 seconds.
2. **Given** the user refused access to Chrome, **when** they open the sidebar, **then** one message explains the problem and a button opens the matching System Settings pane.
3. **Given** Lifeboat is running, **when** Safari quits and reopens, **then** the tab list is correct again within 5 seconds with no prompt.
4. **Given** only Safari is installed, **when** setup runs, **then** Chrome is shown as not installed and setup completes with Safari alone.

**Scenarios still to come**: FR-002, FR-003, FR-004, FR-007 and FR-008 have no scenario yet, and neither does the "updates" case of FR-006. One scenario for each is to be added to section 5, block F1, of the build document first and then copied here word for word (clarified 2026-11-30). None has been written yet.

---

### Edge Cases

Cases the source settles:

- Access to a browser is refused: FR-005 and acceptance scenario 2.
- A supported browser is not installed: FR-005 and acceptance scenario 4.
- A browser quits, restarts or updates while Lifeboat is running: FR-006 and acceptance scenario 3.

Cases settled by clarification:

- Chrome is not installed: the one action offered (FR-005) is a button that opens Chrome's official download page in a browser the user already has. Setup still completes without Chrome (clarified 2026-11-30).
- Safari Private windows or Chrome Incognito windows are open: their tabs are never listed and never stored (clarified 2026-11-30).
- No browser ends up connected, because the user chose none in setup, refused access to every browser they chose, or disconnected the last one in settings: setup still finishes, Lifeboat keeps running, and the sidebar says no browser is connected and offers one action to connect one (clarified 2026-11-30).
- A browser chosen in setup is installed but not running: Lifeboat starts it, so that access can be asked for during setup (clarified 2026-11-30).
- A connected browser has quit: Lifeboat never starts it by itself to reconnect. It waits for the user to reopen it and then reconnects with no user action (FR-006, clarified 2026-11-30).
- A browser is disconnected in settings (FR-008): Lifeboat keeps everything it has saved for that browser and only stops contacting it. Its tabs leave the sidebar. The macOS permission is left as it is, so connecting again needs no new prompt and brings everything back (clarified 2026-11-30).
- A browser is connected later in settings (FR-008) while it is not running: this is after setup, so Lifeboat does not start it. It waits for the user to start it, and access is asked for then (follows from the answer on starting browsers, clarified 2026-11-30).

Cases the source does not settle. Each is an open question, not a decision:

- Several Chrome profiles have windows open (OQ-10).
- Another Chrome channel, or a second copy of Chrome, is installed (OQ-9).
- Access is allowed for one browser and refused for the other (OQ-1).

## Requirements *(mandatory)*

### Functional Requirements

FR-001 to FR-008 are requirements 1 to 8 of the source block, in the same order and wording.

- **FR-001**: On first launch, a setup flow lists the browsers it found (Chrome, Safari) and lets the user choose which to connect.
- **FR-002**: Before each macOS permission prompt, one sentence says what the permission is for.
- **FR-003**: For Chrome, Lifeboat lists the user's Chrome profiles by the names Chrome shows.
- **FR-004**: Lifeboat lives in the menu bar and the Dock. The Dock icon can be hidden. Starting at login is offered once.
- **FR-005**: If access is denied or a browser is missing, Lifeboat names the problem and offers the one action that fixes it.
- **FR-006**: Lifeboat keeps working when a browser quits, restarts or updates, and reconnects with no user action.
- **FR-007**: Optional access (docked sidebar, Cmd+T takeover, default browser) is requested only when the user turns that feature on.
- **FR-008**: A browser can be connected or disconnected later in settings without losing data.

### Key Entities

These are the things the requirements name. The data model in section 8 of the build document has a record for a live tab and none for a browser connection or a profile list, so their shape is left to planning.

- **Browser**: Chrome or Safari. It is found on this Mac or not installed, and chosen for connection or not. A chosen browser's access is allowed or refused, or not yet asked for when it was chosen in settings while not running.
- **Chrome profile**: one of the user's Chrome profiles, known by the name Chrome shows. In this feature the profiles are shown for information in setup and in settings, under Chrome, with nothing to choose (clarified 2026-11-30).
- **Open tab**: a tab open in an ordinary window of a connected browser, shown in the sidebar's tab list under its browser. Tabs in Private and Incognito windows are not open tabs in this sense.

## Success Criteria *(mandatory)*

### Measurable Outcomes

Each outcome is a measure the source states. None is new.

- **SC-001**: A new user connects their browsers in under two minutes (user story). The time runs from the first launch of Lifeboat until the sidebar lists the tabs of every browser the user chose, it includes time spent on macOS prompts, and it is measured with both Chrome and Safari chosen (clarified 2026-11-30).
- **SC-002**: After the user finishes setup and allows access to both browsers, every open tab from both is listed within 2 seconds (scenario 1). "Every open tab" means every tab in ordinary windows; tabs in Private and Incognito windows are left out.
- **SC-003**: After a browser quits and reopens, the tab list is correct again within 5 seconds, with no prompt and no user action (scenario 3, FR-006).
- **SC-004**: When access to a browser has been refused, the user sees one message that explains the problem and one button that opens the matching System Settings pane (scenario 2).
- **SC-005**: On a Mac where only Safari is installed, setup completes with Safari alone (scenario 4).
- **SC-006**: Section 9's gate for this step is met: a live tab list from both browsers.

For context, section 1 of the build document sets a product-level target that this feature's two minutes sit inside: an Arc user reaches a working sidebar with their imported Spaces in under 5 minutes from install.

## Assumptions

Nothing in this section is a guess. Each line restates the build document, or an answer recorded under Clarifications where it says "clarified".

**Scope**

- This spec covers the Mac app only, on macOS 14 or later. The extension's and the Windows app's versions of this feature are out of scope here.
- The supported browsers are Chrome and Safari. Section 1 lists one supported browser as what the app needs. Lifeboat still runs with none connected, in the state described under Edge Cases (clarified 2026-11-30).
- The non-goals for version 1 in section 1 are out of scope:
  - Not a browser. Every page the user sees is a window or tab of a browser they already use.
  - No account, no sync server, no telemetry.
  - No replacement for Chrome's own tab strip, vertical tabs or Split View.
  - No Mac App Store release.
  - No Easels, no AI chat, no mobile.
- "The sidebar" in this feature's scenarios is a plain floating sidebar that this feature ships: one list of open tabs grouped by browser, plus the refusal message. F4 later adds favorites, pinned items, Spaces and docking to that same panel (clarified 2026-11-30).
- This feature names things that other features define: the sidebar's favorites, pinned items, folders and docking (F4), Cmd+T takeover (F7), the default browser (F5), and choosing a Chrome profile for a Space (F3). Their behaviour is not specified here.

**Hard limits from section 3 (Mac app columns)**

- Tabs. The app can see, open, close and focus tabs in Chrome and in Safari after one macOS permission prompt for each browser. Neither browser sends it live events, so it learns of changes by checking at intervals.
- Tab groups. They are not visible to the app in either browser.
- Profiles. In Chrome the app can open a link in a named profile. Safari offers no public way to pick a profile.
- Chrome's profile list. For FR-003, Lifeboat reads Chrome's local profile list on this Mac and never writes to it (clarified 2026-11-30). Section 3 has no row for this yet. The row is to be added to the build document first.
- Page content. The app cannot read or change page content in either browser, and Lifeboat never asks the user to turn on "Allow JavaScript from Apple Events" (also constitution principle 12).
- Optional access named in FR-007. Docking the sidebar needs Accessibility permission. Taking over Cmd+T while the browser is frontmost needs Accessibility permission. Becoming the default browser brings up macOS's own consent prompt.

**Dependencies**

- The scenarios still to come (see User Story 1) have to be written in the build document before this spec is complete. The start-at-login part of the scenario for FR-004 also waits on OQ-12.
- A row allowing the Mac app to read Chrome's local profile list, read only, has to be added to section 3 of the build document. Whether macOS lets the app read that list without a further prompt is to be confirmed at planning.
- Section 9 step 1, the groundwork, comes before this feature. Its gate is that an empty app builds and its tests pass from the command line.
- Section 12 lists one open risk against this feature, "What Apple Events expose (F1)", and says it must be closed before the feature is planned. Leaving out Private and Incognito tabs depends on each browser reporting which of its windows are private, so that check now has to confirm this too.

## Open Questions

These are the points the source leaves unclear. None has been answered by assumption. They are ordered by how much the answer changes the feature: scope first, then privacy, then user experience. Numbers stay fixed. A question answered in full is removed from this list and recorded under Clarifications, so the numbering has gaps.

- **OQ-1. One browser allowed, the other refused.** The first part of this question, what "the sidebar" is in this feature, was answered on 2026-11-30 (see Clarifications). One part remains: in scenario 2, where Chrome is refused, does the sidebar still list Safari's tabs beside the message?
- **OQ-7. When scenario 1's 2 seconds start.** How "under two minutes" is measured was answered on 2026-11-30 (see Clarifications). One part remains: for "within 2 seconds" in scenario 1, from which moment is the time counted?
- **OQ-9. Which Chrome counts (FR-001).** Do Chrome Beta, Dev, Canary or Chromium count as Chrome? What happens when more than one copy is installed?
- **OQ-10. Several Chrome profiles.** When more than one Chrome profile has windows open, does scenario 1's "every open tab" cover all of them? Section 12 notes that nothing outside Chrome reports which window belongs to which profile, and files that risk under F3.
- **OQ-12. Starting at login (FR-004).** At what moment is it "offered once", and can the user change the choice later in settings?
- **OQ-13. Order of connected browsers.** F2 requirement 4 sets a default of "the first connected browser". This feature defines no order among connected browsers. What makes one of them first?
- **OQ-14. Constitution principle 13.** Every feature can be switched off in settings and removed without breaking the others. How does that apply to this feature, which every other Mac app feature depends on?
