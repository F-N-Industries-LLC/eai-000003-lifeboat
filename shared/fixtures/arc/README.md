# Arc sidebar fixtures (F2)

Synthetic samples of Arc's `StorableSidebar.json`, each with the exact result a Lifeboat import must
produce. The Mac app, the extension and the Windows app all run every sample and compare with its
expected file. The rules behind the results are in [FORMAT.md](FORMAT.md); read that first.

Every name, title and address here is invented. Addresses use only the reserved `example.com`,
`example.org` and `example.net` domains. No real sidebar was used.

This folder is part of the shared contract (`shared/schema/README.md`). Changing a file here changes
what all three products must do.

## How to use it

There is nothing to build. For each `<name>.json`:

1. Read the file as bytes and import it. If `<name>.expected.json` has a non-null `boostsFolder`,
   also give the importer that folder (a sibling of the sample) as its Boosts folder.
2. Compare the result with `<name>.expected.json`: every field except `description`.

A sample whose name starts with `damaged-` must be refused, and the refusal must name the part in
`error.part`. A refused import changes nothing.

`acceptance-reimport.expected.json` has no sample of its own. It describes importing two samples one
after the other.

## Samples

| Sample | What it proves |
| --- | --- |
| `simple.json` | The basic path: one Space with an emoji and a colour, 4 pinned tabs (one in a folder), 2 favorites, 1 unpinned tab skipped. Uses the fixed ids Arc gives its first Space. |
| `acceptance-3-spaces-40-pins.json` | **F2 acceptance scenario 1.** Exactly 3 Spaces and 40 pinned tabs, in 8 folders nested up to 3 deep; 5 unpinned tabs skipped. The preview reads "3 Spaces, 40 pinned tabs" and the sidebar shows the same Spaces, nesting and order. The `items` array is shuffled, so the order can only come from `childrenIds`. One Space lists `unpinned` before `pinned`. |
| `acceptance-3-spaces-40-pins-plus-2.json` | The same file after 2 more tabs were pinned in Arc (42 pinned tabs). Every other item, id and order is unchanged. |
| `acceptance-reimport.expected.json` | **F2 acceptance scenario 2.** Importing the first acceptance file and then the second adds exactly the 2 pinned tabs listed, and nothing is duplicated. Importing the second again adds nothing. |
| `nested-folders.json` | Folder depth. A branch 5 levels deep: the level-4 and level-5 folders are not created and their tabs land in the level-3 folder, in order. A branch exactly 3 deep is untouched. Also an empty folder (kept), a folder with no name (`Untitled Folder`) and a live folder (skipped, counted under `other`). |
| `favorites-overflow.json` | Favorites. 16 across two Arc profiles; one repeats an earlier one once addresses are normalised; the first 12 stay favorites; the other 3 go to the first Space as pinned tabs, where one is already pinned and is dropped. A pinned tab with the same address as a favorite is kept. |
| `space-appearance.json` | Space colour and icon in every stored form: `emoji_v2`, the older `emoji` code point, a built-in icon name, no icon; colour from `midTone`, from a single background colour, from a gradient, clamped from out-of-range components, rounded, and missing (fallback palette by position). Also a Space with no title (`Space 5`), two Spaces with the same name (`studio 2`), a Space with no pinned tabs, and all three profile forms. |
| `custom-titles.json` | Title overrides: a renamed tab, one never renamed, a rename identical to the page title, values that need trimming, a missing page title (the address is used), blank values, a renamed tab inside a folder, a renamed favorite, and non-ASCII text. |
| `skipped-kinds.json` with `skipped-kinds.boosts/` | Everything that is skipped and counted: 6 unpinned tabs, 4 Easels, 2 Boosts, 3 split views and 7 others (a note, an `arc://` page, a tab with no address, a `file://` address, the welcome card, a live folder, an unknown kind). Split-view tabs are neither imported nor counted. A folder among the favorites gives up its tab. The Boosts are the two folders in `skipped-kinds.boosts/` that hold a `boost.config.json`; `not-a-boost/` is not counted. Without the folder the result is the same except `skipped.boosts` is 0. |
| `older-layout.json` | The layout the oldest public reader was written for: Spaces with only `newContainerIDs`, no section root items, no `childrenIds`, so `parentID` and file order decide everything. Untitled Spaces become `Personal` and `Space 2`. An emoji stored as a code point. No colours, so the fallback palette. `firebaseSyncState` holds stale copies that are ignored. |
| `sync-state-variant.json` | A file with Arc Sync on. `sidebarSyncState` comes first and holds wrapped, out-of-date copies: a deleted Space, an old Space name, a removed pin, a pin before its rename. None of it appears, because only `sidebar` is read. |
| `extra-window-containers.json` | The main sidebar is found by the `global` marker, not by position: a standalone window's pair comes first, so the main sidebar is `containers[3]`. The window's tabs are neither imported nor counted. |
| `stale-child-lists.json` | `childrenIds` that have drifted from the items are tolerated: ids that name nothing, repeated ids, items left out of the list, an item listed by one parent but belonging to another, an item with no `parentID`. |
| `damaged-truncated.json` | `simple.json` cut off mid-address. Refused, part `json`. |
| `damaged-wrong-shape.json` | Valid JSON of the wrong shape (Arc's archive file, an easy one to pick by mistake). Refused, part `sidebar`. |
| `damaged-no-spaces.json` | A well-formed sidebar with no Spaces. Refused, part `spaces`. |
| `damaged-space-without-sections.json` | One Space has neither `containerIDs` nor `newContainerIDs`. The whole import is refused, part `spaces`; the healthy Space is not imported either. |
| `damaged-missing-ids.json` | A folder is gone but two pinned tabs still name it as their parent. Refused, part `items`. **F2 acceptance scenario 3** is covered by all five damaged samples. |

## The expected-result file

One shape for every product. All keys are always present.

```json
{
  "description": "What the sample is. Not compared.",
  "boostsFolder": null,
  "counts": { "spaces": 1, "folders": 1, "pinnedTabs": 4, "favorites": 2 },
  "skipped": { "unpinnedTabs": 1, "easels": 0, "boosts": 0, "splitViews": 0, "duplicates": 0, "other": 0 },
  "spaces": [
    { "name": "Personal", "color": "#339966", "icon": "🏡" }
  ],
  "items": [
    { "space": null, "kind": "favorite", "title": "Example Chat", "customTitle": null,
      "url": "https://chat.example.com/", "folderPath": [] },
    { "space": "Personal", "kind": "folder", "title": "Reading", "customTitle": null,
      "url": null, "folderPath": [] },
    { "space": "Personal", "kind": "pin", "title": "Getting started – Example Docs", "customTitle": null,
      "url": "https://docs.example.org/start", "folderPath": ["Reading"] }
  ]
}
```

| Field | Meaning |
| --- | --- |
| `description` | Prose for people. Never compared. |
| `boostsFolder` | Null, or the name of a folder beside the sample to pass to the importer as Arc's Boosts folder. |
| `counts` | What the preview shows (F2 requirement 2), with every Space ticked: `spaces`, `folders`, `pinnedTabs`, `favorites`. Each equals the number of entries of that kind in `spaces` and `items`. |
| `skipped` | What the summary reports as not imported (F2 requirement 8), six whole numbers: `unpinnedTabs`, `easels`, `boosts`, `splitViews`, `duplicates` (favorites or pinned tabs dropped because the same address was already imported in the same place), `other` (notes, live folders, the welcome card, tabs with no `http` or `https` address, unknown kinds). |
| `spaces` | The Spaces in sidebar order. `name` is a non-empty string, unique in the file. `color` is `#RRGGBB` in upper case. `icon` is one emoji, or `symbol:` followed by Arc's icon name, or null. |
| `items` | Every imported item in sidebar order: all favorites first, then each Space's pinned zone from top to bottom, with each folder followed at once by its contents. |
| `items[].space` | The Space's `name`, or null for a favorite. |
| `items[].kind` | `favorite`, `pin` or `folder`. |
| `items[].title` | The page title, or the folder's name. Never empty. |
| `items[].customTitle` | The name the user typed for a tab, or null. Always null for a folder. |
| `items[].url` | The address exactly as stored in the sample. Null for a folder. |
| `items[].folderPath` | The names of the folders the item is inside, outermost first. `[]` at the top level and for every favorite. At most 3 names for a tab and 2 for a folder. |

An item's position among its siblings is its position in `items`. Ids, `order` numbers, home
browsers and archive periods are the product's to choose and are not in the file.

A refusal looks like this, with `part` one of `json`, `sidebar`, `spaces`, `items`:

```json
{
  "description": "Why the sample is damaged. Not compared.",
  "error": { "part": "items" }
}
```

`acceptance-reimport.expected.json` has its own shape:

| Field | Meaning |
| --- | --- |
| `first`, `second` | The two samples, imported in that order into an empty Lifeboat. |
| `addedCounts` | What the second import adds, in the shape of `counts`. |
| `added` | The items the second import adds, in the shape of `items[]`. |
| `afterSecondImport` | The expected file that the sidebar equals after the second import. |

## Checking the fixtures themselves

The samples were written by a throwaway generator and checked by a separate reader that sees only
the JSON. Neither is kept in the repository. Anyone changing a sample should check that the counts
in its expected file match the items listed, that every `folderPath` names folders listed earlier in
the same Space, and that all three products still agree on it.
