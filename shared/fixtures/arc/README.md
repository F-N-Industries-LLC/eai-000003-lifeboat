# Arc sidebar fixtures (F2, X1)

Synthetic samples of Arc's `StorableSidebar.json`, each with the exact result a Lifeboat import must
produce. The Mac app, the extension and the Windows app all run every sample and compare with its
expected file. The rules behind the results are in [FORMAT.md](FORMAT.md); read that first.

Every name, title and address here is invented. Addresses use only the reserved `example.com`,
`example.org` and `example.net` domains. No real sidebar was used.

This folder is part of the shared contract (`shared/schema/README.md`). Changing a file here changes
what all three products must do. It was revised on 2026-12-05 for build document X1 ("Arc import
reads imperfect files"); the last section lists what changed in the expected files.

## How to use it

There is nothing to build. For each `<name>.json`:

1. Read the file as bytes and import it. If `<name>.expected.json` has a non-null `boostsFolder`,
   also give the importer that folder (a sibling of the sample) as its Boosts folder.
2. Compare the result with `<name>.expected.json`: every field except `description`. Compare a
   Space's `icon` after removing every U+FE0F from the importer's value (the expected files give
   icons without it; see FORMAT.md, "The variation selector").

A sample whose name starts with `damaged-` must be refused, and the refusal must name the part in
`error.part`. A refused import changes nothing. Every other sample must import, the `lenient-` ones
included: they are files with something wrong in them that used to be refused.

Three expected files have no sample of their own:

- `acceptance-reimport.expected.json` and `reimport-after-edits.expected.json` describe importing
  two samples one after the other.
- `damaged-too-large.expected.json` describes a file that each test makes for itself, because a
  64 MB file does not belong in a repository.

## Samples

| Sample | What it proves |
| --- | --- |
| `simple.json` | The basic path: one Space with an emoji and a colour, 4 pinned tabs (one in a folder), 2 favorites, 1 unpinned tab skipped. Uses the fixed ids Arc gives its first Space. |
| `acceptance-3-spaces-40-pins.json` | **F2 acceptance scenario 1.** Exactly 3 Spaces and 40 pinned tabs, in 8 folders nested up to 3 deep; 5 unpinned tabs skipped. The preview reads "3 Spaces, 40 pinned tabs" and the sidebar shows the same Spaces, nesting and order. The `items` array is shuffled, so the order can only come from `childrenIds`. One Space lists `unpinned` before `pinned`. One Space is on the Arc profile `Profile 1`. |
| `acceptance-3-spaces-40-pins-plus-2.json` | The same file after 2 more tabs were pinned in Arc (42 pinned tabs). Every other item, id and order is unchanged. |
| `acceptance-reimport.expected.json` | **F2 acceptance scenario 2.** Importing the first acceptance file and then the second adds exactly the 2 pinned tabs listed, and nothing is duplicated. Importing the second again adds nothing. |
| `reimport-after-edits.expected.json` | **X1 item 9.** The same two files, with edits made in Lifeboat in between: a Space renamed, a folder renamed, a pin given a new address, a pin given a custom title, a pin moved to another Space. Because every Space and item remembers its Arc id, the second import still adds exactly the same 2 pinned tabs, and every edit survives. |
| `nested-folders.json` | Folder depth. A branch 5 levels deep: the level-4 and level-5 folders are not created and their tabs land in the level-3 folder, in order. A branch exactly 3 deep is untouched. Also an empty folder (kept), a folder with no name (`Untitled Folder`) and a live folder (skipped, counted under `other`). |
| `favorites-overflow.json` | **X1 item 5**, the limit of 12. 17 favorites on three Arc profiles, taken profile by profile with the default profile first. One repeats an earlier one and is dropped. The first 12 stay favorites. Each extra becomes a pinned tab in the first Space of its own profile: three go to `Work` (one is already pinned there and is dropped), and the one whose profile has no Space goes to the first Space of all. A pinned tab with the same address as a favorite is kept. |
| `favorites-two-profiles.json` | **X1 item 5**, profiles. Four Spaces showing every way a profile is written: `{"default": {}}`, absent, the custom form with `_0` and the custom form without it. The file lists the custom profile's favorites first, yet the default profile's are taken first. A favorites root with no profile written before it counts as the default profile. The custom profile's extras go to its first Space, which is the second Space of the file. |
| `space-appearance.json` | Space colour and icon in every stored form: `emoji_v2`, the older `emoji` code point, a built-in icon name, no icon; colour from `midTone`, from a single background colour, from a gradient, clamped from out-of-range components, rounded, and missing (fallback palette by position). Also a Space with no title (`Space 5`), two Spaces with the same name (`studio 2`) and a Space with no pinned tabs. **X1 item 8:** `Heart` and `Flag` are written with U+FE0F and expected without it; `Old heart` is the same emoji as a code point. `Both` has `emoji_v2` and `icon` at once: the emoji is used (Arc's own choice is unknown). |
| `custom-titles.json` | Title overrides: a renamed tab, one never renamed, a rename identical to the page title, values that need trimming, a missing page title (the address is used), blank values, a renamed tab inside a folder, a renamed favorite, and non-ASCII text. Its Space icon is written with U+FE0F. |
| `addresses.json` | **X1 item 6.** Only `http` and `https` addresses are imported (9 others are counted under `other`: ftp, javascript, data, mailto, chrome, about, blob, view-source, no scheme). A user name and password inside an address are removed; an `@` in the path or query is left alone; port and fragment are kept; the last `@` of the authority ends the credentials. A duplicate is found after the credentials are gone. A missing title falls back to the cleaned address. |
| `skipped-kinds.json` with `skipped-kinds.boosts/` | Everything that is skipped and counted: 6 unpinned tabs, 4 Easels, 2 Boosts, 3 split views and 7 others (a note, an `arc://` page, a tab with no address, a `file://` address, the welcome card, a live folder, an unknown kind). Split-view tabs are neither imported nor counted. A folder among the favorites gives up its tab. The Boosts are the two folders in `skipped-kinds.boosts/` that hold a `boost.config.json`; `not-a-boost/` is not counted. Without the folder the result is the same except `skipped.boosts` is 0. |
| `older-layout.json` | The layout the oldest public reader was written for: Spaces with only `newContainerIDs`, no section root items, no `childrenIds`, so `parentID` and file order decide everything. Untitled Spaces become `Personal` and `Space 2`. An emoji stored as a code point. No colours, so the fallback palette. `firebaseSyncState` holds stale copies that are ignored. |
| `sync-state-variant.json` | A file with Arc Sync on. `sidebarSyncState` comes first and holds wrapped, out-of-date copies: a deleted Space, an old Space name, a removed pin, a pin before its rename. None of it appears, because only `sidebar` is read. |
| `extra-window-containers.json` | The main sidebar is found by the `global` marker, not by position: a standalone window's pair comes first, so the main sidebar is `containers[3]`. The window's tabs are neither imported nor counted. |
| `no-global-marker.json` | **X1 item 4.** No `global` marker at all. The sidebar is the container object holding the most Spaces: the last of three (2 Spaces), not the first with a `spaces` key (none) and not the second (1 Space). |
| `container-lists-disagree.json` | **X1 item 3.** `newContainerIDs` is read before `containerIDs`, label by label. Four Spaces: the two lists name different pinned sections; `newContainerIDs` lacks the pinned pair, so `containerIDs` supplies it; `newContainerIDs` is empty; the winning section has no root item. What sits in a losing section is neither imported nor counted. |
| `section-labels-strings.json` | **X1 item 3.** Section labels as plain strings (`"pinned"`, `"unpinned"`): in `containerIDs` alone, and in `newContainerIDs` alone. |
| `section-labels-objects.json` | **X1 item 3.** Section labels as objects keyed by the label (`{"pinned": {}}`): in `newContainerIDs` alone, in `containerIDs` alone, and mixed with a string label in one list. |
| `stale-child-lists.json` | `childrenIds` that have drifted from the items are tolerated: ids that name nothing (not counted as orphans), repeated ids, items left out of the list, an item listed by one parent but belonging to another, an item with no `parentID`. |
| `lenient-missing-parent.json` | **X1 item 1.** Formerly `damaged-missing-ids.json`. A folder is gone but two pinned tabs still name it as their parent, and another folder names a parent that never existed. The three are skipped and counted under `orphans`; the rest is imported. |
| `lenient-space-without-sections.json` | **X1 item 2.** Formerly `damaged-space-without-sections.json`. One Space has neither section list and one lists only its unpinned section. Both are imported empty with `"note": "noPinnedSection"`; the healthy Spaces are imported as usual. A Space that is merely empty has no note. |
| `lenient-very-deep-folders.json` | **X1 item 7.** 70 folders one inside the other. Folders are followed to level 64; the one at level 65 is skipped whole and counted once under `other`. |
| `damaged-truncated.json` | `simple.json` cut off mid-address. Not JSON. Refused, part `json`. |
| `damaged-wrong-shape.json` | JSON with no sidebar in it (Arc's archive file, an easy one to pick by mistake). Refused, part `sidebar`. |
| `damaged-no-spaces.json` | A sidebar with no Spaces. Refused, part `spaces`. |
| `damaged-too-large.expected.json` | **X1 item 7.** A file over 64 MB. Refused, part `size`. No sample: see [The size limit](#the-size-limit). **F2 acceptance scenario 3** is covered by these four. |

## The expected-result file

One shape for every product. All keys are always present.

```json
{
  "description": "What the sample is. Not compared.",
  "boostsFolder": null,
  "counts": { "spaces": 1, "folders": 1, "pinnedTabs": 4, "favorites": 2 },
  "skipped": { "unpinnedTabs": 1, "easels": 0, "boosts": 0, "splitViews": 0, "duplicates": 0,
               "orphans": 0, "other": 0 },
  "spaces": [
    { "name": "Personal", "color": "#339966", "icon": "🏡", "arcProfile": "Default",
      "arcId": "thebrowser.company.defaultPersonalSpaceID", "note": null }
  ],
  "items": [
    { "space": null, "kind": "favorite", "title": "Example Chat", "customTitle": null,
      "url": "https://chat.example.com/", "folderPath": [],
      "arcId": "0A1B2C3D-0000-5000-8000-000000000001" },
    { "space": "Personal", "kind": "folder", "title": "Reading", "customTitle": null,
      "url": null, "folderPath": [],
      "arcId": "0A1B2C3D-0000-5000-8000-000000000002" },
    { "space": "Personal", "kind": "pin", "title": "Getting started – Example Docs", "customTitle": null,
      "url": "https://docs.example.org/start", "folderPath": ["Reading"],
      "arcId": "0A1B2C3D-0000-5000-8000-000000000003" }
  ]
}
```

| Field | Meaning |
| --- | --- |
| `description` | Prose for people. Never compared. |
| `boostsFolder` | Null, or the name of a folder beside the sample to pass to the importer as Arc's Boosts folder. |
| `counts` | What the preview shows (F2 requirement 2), with every Space ticked: `spaces`, `folders`, `pinnedTabs`, `favorites`. Each equals the number of entries of that kind in `spaces` and `items`. |
| `skipped` | What the summary reports as not imported (F2 requirement 8), seven whole numbers: `unpinnedTabs`, `easels`, `boosts`, `splitViews`, `duplicates` (favorites or pinned tabs dropped because the same address was already imported in the same place), `orphans` (tabs and folders whose parent is not in the file), `other` (notes, live folders, the welcome card, tabs with no `http` or `https` address, unknown kinds, a folder nested deeper than level 64). |
| `spaces` | The Spaces in sidebar order. |
| `spaces[].name` | A non-empty string, unique in the file. |
| `spaces[].color` | `#RRGGBB` in upper case. |
| `spaces[].icon` | One emoji (given without U+FE0F), or `symbol:` followed by Arc's icon name, or null. |
| `spaces[].arcProfile` | The Space's Arc profile, for the preview: `Default`, or the profile's directory name such as `Profile 1`. |
| `spaces[].arcId` | The Space's `id` in the Arc file, unchanged. The product keeps it on the Space. |
| `spaces[].note` | Null, or `noPinnedSection`: the file does not say where this Space's pinned tabs are, so it is imported empty and the preview says so. Each product words the message itself. |
| `items` | Every imported item in sidebar order: all favorites first, then each Space's pinned zone from top to bottom, with each folder followed at once by its contents. |
| `items[].space` | The Space's `name`, or null for a favorite. |
| `items[].kind` | `favorite`, `pin` or `folder`. |
| `items[].title` | The page title, or the folder's name. Never empty. |
| `items[].customTitle` | The name the user typed for a tab, or null. Always null for a folder. |
| `items[].url` | The address as stored in the sample with surrounding white space and any user name and password removed, and nothing else changed. Null for a folder. |
| `items[].folderPath` | The names of the folders the item is inside, outermost first. `[]` at the top level and for every favorite. At most 3 names for a tab and 2 for a folder. |
| `items[].arcId` | The item's `id` in the Arc file, unchanged. The product keeps it on the item. Unique within a file. |

An item's position among its siblings is its position in `items`. Lifeboat ids, `order` numbers,
home browsers and archive periods are the product's to choose and are not in the file.

**Where `arcId` is kept.** As a string property named `arcId` on the Space or item record, in the
product's own storage and in the backup and transfer file (the schema allows extra properties on
both). It is the key that makes a second import exact; see FORMAT.md, "Importing again".

A refusal looks like this, with `part` one of `size`, `json`, `sidebar`, `spaces`:

```json
{
  "description": "Why the sample is damaged. Not compared.",
  "error": { "part": "spaces" }
}
```

## Importing twice

`acceptance-reimport.expected.json`:

| Field | Meaning |
| --- | --- |
| `first`, `second` | The two samples, imported in that order into an empty Lifeboat. |
| `addedCounts` | What the second import adds, in the shape of `counts`. |
| `added` | The items the second import adds, in the shape of `items[]`. |
| `afterSecondImport` | The expected file that the sidebar equals after the second import. |

`reimport-after-edits.expected.json`:

| Field | Meaning |
| --- | --- |
| `first`, `second` | As above. |
| `edits` | Changes the test makes in Lifeboat after the first import and before the second, in order. Each names a record by the Arc id it was imported with. |
| `edits[].what` | `space` or `item`. |
| `edits[].arcId` | The Arc id of the Space or item to change. |
| `edits[].set` | Fields to change on it. For a Space: `name`. For an item: `title` (a folder's name), `url` (a pin's address) or `customTitle`. |
| `edits[].moveTo` | Instead of `set`: move the item to the top level or a folder of another Space, given as `{ "space": <Space name>, "folderPath": [...] }`, after its last item. |
| `addedCounts`, `added` | What the second import must add. `added` uses the Space and folder names as they are after the edits. |

After the second import every edit still holds: the import changes nothing that matched.

## The size limit

`damaged-too-large.expected.json` has the usual `error` (part `size`) and says how to make the file:

| Field | Meaning |
| --- | --- |
| `limitBytes` | 67108864. A file longer than this is refused before it is parsed. |
| `generate.from` | The sample to start from, `simple.json`. |
| `generate.padByte` | 32: append spaces, which JSON allows after the document. |
| `generate.refusedAtBytes` | Pad to this length (the limit plus one): the import must be refused with part `size`. |
| `generate.acceptedAtBytes`, `generate.acceptedExpected` | Pad to exactly the limit instead: the import must succeed and equal `simple.expected.json`. |

A product whose reader takes a file or a stream should apply the limit to the length it is given,
without first reading the whole file into memory.

## Checking the fixtures themselves

The generator (`arc_build.py`), a separately written reference reader (`arc_ref.py`) and the checker
(`check_all.py`) are in [`../tools`](../tools/README.md). The checker confirms that every expected
file is consistent with itself, that the reference reader produces it from the sample, and that the
two re-import expectations and the size limit hold. Change a sample by changing the generator, then
run the checker.

## What changed in the expected files on 2026-12-05

For anyone updating an importer written against the earlier fixtures:

| Change | Detail |
| --- | --- |
| New key in `skipped` | `orphans`, present in every expected file, zero except in `lenient-missing-parent.expected.json`. |
| New keys on each Space | `arcProfile`, `arcId`, `note`. |
| New key on each item | `arcId`. |
| `url` | No longer always the stored text: credentials are removed. |
| `icon` | Given, and compared, without U+FE0F. `custom-titles.expected.json` changed for this. |
| Part names | `size` is new. `items` is gone. `spaces` now means only "no Space at all". |
| `favorites-overflow` | Sample and result reworked: three profiles, extras go to a Space of their own profile. |
| `space-appearance` | Four Spaces added at the end; the first seven are unchanged. |
| Renamed, now imported | `damaged-missing-ids` is `lenient-missing-parent` (also gained an orphaned folder and an Easel); `damaged-space-without-sections` is `lenient-space-without-sections` (also gained two Spaces). |
| New samples | `favorites-two-profiles`, `addresses`, `no-global-marker`, `container-lists-disagree`, `section-labels-strings`, `section-labels-objects`, `lenient-very-deep-folders`. |
| New expected files without a sample | `reimport-after-edits.expected.json`, `damaged-too-large.expected.json`. |
| Unchanged sample files | Every other `*.json` sample is byte-for-byte what it was; only its expected file gained the new keys. |
