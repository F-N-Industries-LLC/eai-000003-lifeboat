# Arc's sidebar file, and how Lifeboat imports it

Arc keeps its sidebar in one JSON file, `StorableSidebar.json`. Arc never documented it. This page
records what can be established from public sources, says which parts differ between Arc versions,
and fixes exactly what a Lifeboat importer does with each part: **import**, **skip and count**,
**ignore**, or **refuse**. The samples in this folder exercise every rule on this page, and all three
products (Mac app, extension, Windows app) must produce the same result from them.

Nothing here comes from Arc's own code or from anyone's real data. It was put together on
2026-12-04 from the public readers and notes listed under [Sources](#sources). Where they disagree
or are silent, this page picks one behaviour and says so. [What is not confirmed](#what-is-not-confirmed)
lists the open points plainly.

## Where the file is

| System | Path |
| --- | --- |
| macOS | `~/Library/Application Support/Arc/StorableSidebar.json` |
| Windows | `%LOCALAPPDATA%\Packages\TheBrowserCompany.Arc_*\LocalCache\Local\Arc\StorableSidebar.json` |

Arc also keeps dated copies beside it (`StorableSidebar.<yyyy-MM-dd-HH-mm-ss-SSS>.json`), archived
tabs in `StorableArchiveItems.json`, and other `Storable*.json` files. Only `StorableSidebar.json`
is a sidebar file. Arc rewrites it while running, which is why Lifeboat asks the user to quit Arc
first (F2 requirement 7).

## How Arc writes JSON

The file is what Swift's `JSONEncoder` produces, pretty-printed as `"key" : value`. Three habits
explain most of its shape:

1. **A dictionary keyed by an id becomes a flat array** that alternates key, value, key, value:
   `"spaces" : [ "<id>", { "id" : "<id>", … }, "<id>", { … } ]`. Each object repeats its own `id`,
   so a reader keeps the objects and passes over the strings between them.
2. **An enum value becomes an object with one key**, the case name. Attached values sit under `_0`:
   `{ "custom" : { "_0" : { "directoryBasename" : "Profile 1" } } }`. A case with nothing attached is
   written `{ "pinned" : {} }`, and in some places `{ "default" : true }`.
3. **Times** are seconds since 2001-01-01 00:00:00 UTC as a floating-point number (add 978307200 for
   Unix time). **Colours** are `{ "red", "green", "blue", "alpha", "colorSpace" : "extendedSRGB" }`
   with components that are normally 0…1 but may fall outside that range.

Ids are upper-case UUIDs, except the first Space Arc creates, which uses fixed strings:
`thebrowser.company.defaultPersonalSpaceID`, `…defaultPersonalSpacePinnedContainerID` and
`…defaultPersonalSpaceUnpinnedContainerID`.

## Top level

```text
{
  "version" : 1,
  "sidebar" : { "containers" : [ … ] },    what the user sees: the only part Lifeboat reads
  "sidebarSyncState" : { … },              Arc Sync (CloudKit) bookkeeping and copies of records
  "firebaseSyncState" : { … }              older sync bookkeeping
}
```

| Key | Importer |
| --- | --- |
| `version` | **Ignore.** Every public file description shows `1`. The reader goes by shape, not by this number. |
| `sidebar` | **Import** from it, as described below. Missing or of the wrong shape: **refuse**, part `sidebar`. |
| `sidebarSyncState` | **Ignore**, always. It holds copies that can be stale: Spaces since deleted, old names, removed items. Each record is wrapped as `{ "value" : { … }, "encodedCKRecordFields" : "<base64>" }` in `spaceModels` and `items`, with favorites under `container.value.topAppsContainerIDs`. May be `{}` or absent. Sample: `sync-state-variant.json`. |
| `firebaseSyncState` | **Ignore**, always. Same idea, older: `syncData.spaceModels`, `syncData.containerModels`, `syncData.items`, each record wrapped in `{ "value" : … }`. Sample: `older-layout.json`. |

A file that has sync state but no usable `sidebar` is refused. Lifeboat never rebuilds a sidebar
from the sync copies, because they are known to disagree with what the user last saw.

## `sidebar.containers`: finding the main sidebar

`containers` is a flat array of marker/data pairs:

```json
"containers" : [
  { "standalone" : { "_0" : "<window id>" } },
  { "spaces" : [], "items" : [ … ], "topAppsContainerIDs" : [] },
  { "global" : {} },
  { "spaces" : [ … ], "items" : [ … ], "topAppsContainerIDs" : [ … ] }
]
```

The main sidebar is **the element right after the first element that is an object with a `global`
key**. In most files that is `containers[1]`, but pairs for standalone windows and Little Arc
windows (`standalone`, `littleBrowser`) can come first, so the position must not be assumed.

| Part | Importer |
| --- | --- |
| The `global` marker and the object after it | **Import.** If there is no `global` marker, or the element after it is not an object holding two arrays named `spaces` and `items`: **refuse**, part `sidebar`. |
| Any other pair (`standalone`, `littleBrowser`, anything else) | **Ignore.** Their tabs are not part of the sidebar and are not counted. Sample: `extra-window-containers.json`. |

The main sidebar object has three keys:

| Key | Contents |
| --- | --- |
| `spaces` | alternating Space id, Space object |
| `items` | alternating item id, item object: every tab, folder and section of every Space, in no useful order |
| `topAppsContainerIDs` | alternating profile, item id: where each profile's favorites are |

In `spaces` and `items`, the importer takes every element that is an object and passes over
everything else. An item object without a string `id` cannot be referred to and is passed over. If
two item objects carry the same `id`, the first one is used. **File order** below means the order of
the objects in the `items` array.

## Spaces

| Field | Type | Meaning | Importer |
| --- | --- | --- | --- |
| `id` | string | UUID, or the fixed default id | Used only for the "Personal" rule below. |
| `title` | string, may be absent | The Space's name | **Import** as the name. See [Name](#name). |
| `containerIDs` | array | `[ "pinned", <item id>, "unpinned", <item id> ]`, in either order | Locates the two sections. See [Sections](#sections). |
| `newContainerIDs` | array | The same pairs with object markers: `{ "pinned" : {} }`, `{ "unpinned" : { "_0" : { "shared" : {} } } }` | Same. |
| `profile` | enum | `{ "default" : true }`, `{ "default" : {} }`, or `{ "custom" : { "_0" : { "directoryBasename" : "Profile 1", "machineID" : "…" } } }` | **Ignore.** It names a profile folder inside Arc's own data, which no other browser has. The user picks a home browser for each Space instead (F2 requirement 4). |
| `customInfo.iconType` | enum | `{ "emoji_v2" : "🏡" }`, `{ "emoji" : 127969 }` (a Unicode code point), `{ "icon" : "planet" }`; several keys can be present at once | **Import.** See [Icon](#icon). |
| `customInfo.windowTheme` | object | The Space's colours | **Import** one colour. See [Colour](#colour). |
| anything else | | | **Ignore.** |

If the `spaces` array holds no Space object at all: **refuse**, part `spaces` (`damaged-no-spaces.json`).
A Space with no pinned tabs is still imported.

### Name

1. `title` with leading and trailing white space removed, if that leaves anything.
2. Otherwise `Personal` if the Space's `id` is `thebrowser.company.defaultPersonalSpaceID`.
3. Otherwise `Space N`, where N is the Space's position in the file counting from 1 (the third
   Space object is `Space 3`).
4. Lifeboat matches Spaces by name, so names must differ. If the name equals an earlier Space's name
   (compared case-insensitively), append a space and the smallest number from 2 upward that makes it
   differ from every name already given: `Studio`, then ` studio ` becomes `studio 2`.

Samples: `space-appearance.json` (rules 1, 3, 4), `older-layout.json` (rules 2, 3).

### Sections

Each Space has a **pinned** section and an **unpinned** section (Arc's "Today" tabs). Each is
identified by an item id.

To find them, scan `containerIDs`, then `newContainerIDs`. In either array, an element is a marker
if it is the string `"pinned"` or `"unpinned"`, or an object with a key of that name. When a marker
is directly followed by a string, that string is the section's id. For each of the two labels, the
first id found wins, so `containerIDs` is preferred and `newContainerIDs` fills in what it lacks.
The two labels can come in either order.

| Case | Importer |
| --- | --- |
| A pinned section id is found | **Import** the section's contents. |
| No pinned section id in either array | **Refuse**, part `spaces`. Nothing says where the Space's pinned tabs are (`damaged-space-without-sections.json`). |
| No unpinned section id | Carry on. The Space contributes no unpinned tabs to the count. |

### Colour

A colour object is any object with numeric `red`, `green` and `blue`. Take the first of these that
is a colour object:

1. `customInfo.windowTheme.primaryColorPalette.midTone`
2. `customInfo.windowTheme.background.single._0.style.color._0.blendedSingleColor._0.color`
3. the first colour object in `customInfo.windowTheme.background.single._0.style.color._0.blendedGradient._0.baseColors`

Convert it like this, for each of red, green and blue:

```text
clamped = min(1, max(0, component))
byte    = floor(clamped × 255 + 0.5)
```

and write the three bytes as `#RRGGBB` in upper-case hexadecimal. `alpha` and `colorSpace` are
ignored. Examples: `(0.2, 0.4, 0.8)` is `#3366CC`; `(1.0931, −0.0412, 0.502)` is `#FF0080`;
`(0.501, 0.999, 0.0019)` is `#80FF00`.

If none of the three is present, the Space takes a colour from this fallback palette, chosen by the
Space's position in the file counting from 0, modulo 8:

| Position mod 8 | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Colour | `#3B82F6` | `#EF4444` | `#F59E0B` | `#10B981` | `#8B5CF6` | `#EC4899` | `#14B8A6` | `#64748B` |

The position counts every Space in the file, including ones that have a colour of their own and
ones the user later unticks, so a Space's fallback colour does not depend on the others.

`midTone` comes first because it is the accent Arc derives for the Space, and two public importers
use it as "the Space's colour". The background colour is a fallback, because Arc dims it with an
intensity setting, so the stored value is stronger than what the user saw. Sample:
`space-appearance.json`.

### Icon

Lifeboat's icon is one emoji, a symbol name prefixed with `symbol:`, or null. From
`customInfo.iconType`, take the first that applies:

1. `emoji_v2`, a non-empty string: that string, unchanged.
2. `emoji`, an integer that is a valid Unicode scalar value: the one-character string for that code
   point (`127793` is `🌱`).
3. `icon`, a non-empty string: `symbol:` followed by Arc's own name, unchanged (`flash` gives
   `symbol:flash`).
4. Otherwise null.

Arc's icon names are its own vocabulary. Each product maps the names it knows to a glyph it has and
shows a neutral glyph for the rest; the name is kept as it is so that no information is lost. Names
seen in public sources: `star`, `bookmark`, `heart`, `flag`, `flash`, `triangle`, `medical`,
`notifications`, `bulb`, `shapes`, `grid`, `apps`, `layers`, `server`, `albums`, `copy`, `folder`,
`fileTrayFull`, `calendar`, `mail`, `checkbox`, `document`, `book`, `chatBubbleEllipses`, `people`,
`terminal`, `construction`, `square`, `egg`, `ellipse`, `moon`, `sunny`, `planet`, `leaf`, `cloud`,
`paw`, `bag`, `gift`, `bed`, `restaurant`, `barbell`, `airplane`, `musicalNote`, `colorPallete`
(Arc's spelling), `video`, `bandage`, `code`, `baseball`, `cloudOutline`, `map`, `bonfire`, `pizza`,
`skull`, `receipt`, `thumbsUp`, `train`, `briefcase`, `envelope`, `file`, `cursor`, `disk`, `stop`,
`tools`, `pencil`, `message`, `users`, `github`, `anchored`, `circle`.

## Items

Every node of the sidebar is one object in `items`:

| Field | Type | Meaning | Importer |
| --- | --- | --- | --- |
| `id` | string | UUID | Identifies the item inside this file. Not kept. |
| `parentID` | string or null | The folder or section the item is in. Null for a section. | Decides where the item belongs. See [The tree](#the-tree). |
| `childrenIds` | array of strings | Children in display order. Can be out of date. | Decides order. See [The tree](#the-tree). |
| `title` | string or null | A name the user typed. Null or empty if never renamed. For a folder, its name. | **Import**: a folder's name, or a tab's custom title. |
| `data` | enum | What the item is: one key, below | Decides the kind. |
| `createdAt`, `isUnread`, `originatingDevice` | | Bookkeeping | **Ignore.** |

`data` has one key. If it ever has more than one, the first match in this table's order decides.

| `data` key | What it is | Contents | Importer |
| --- | --- | --- | --- |
| `tab` | A tab | `savedURL`, `savedTitle`, and bookkeeping: `timeLastActiveAt`, `savedMuteStatus`, `referrerID`, `activeTabBeforeCreationID`, `customInfo.iconType` | In a pinned section: **import** as a pinned tab. Under a favorites root: **import** as a favorite. In an unpinned section: **skip and count** under `unpinnedTabs`. See [Tabs](#tabs). |
| `list` | A folder | `{}` | In a pinned section: **import** as a folder and go on into its children. Elsewhere: not kept as a folder, but its children are still visited. See [Folders](#folders). |
| `list` with `automaticLiveFolderData` | A live folder (for example GitHub pull requests) | `{ "automaticLiveFolderData" : { "dataSource" : "github" } }` | **Skip and count** under `other`. Its children, if any, are not visited. |
| `splitView` | Two or more tabs side by side; its children are the tabs | `layoutOrientation`, `itemWidthFactors`, `focusItemID`, `customInfo`, `timeLastActiveAt` | **Skip and count** under `splitViews`: one per split view, wherever it is. Its tabs are not imported and not counted. |
| `easel` | An Easel | `easelID`, `title` | **Skip and count** under `easels`, wherever it is. |
| `arcDocument` | A note | `arcDocumentID` | **Skip and count** under `other`. |
| `itemContainer` | The root of a section | `containerType`: `{ "spaceItems" : { "_0" : <Space id> } }` for a Space's pinned or unpinned section, `{ "topApps" : { "_0" : <profile> } }` for a profile's favorites | The starting point of a walk. Met anywhere else: **skip and count** under `other`. |
| `welcomeToArc` | The onboarding card | `tabType`, `timeLastActiveAt` | **Skip and count** under `other`. |
| any other key, or no `data` | Unknown | | **Skip and count** under `other`. Its children are not visited. |

### Tabs

- **Address.** `data.tab.savedURL` with surrounding white space removed. A tab is importable only if
  the address begins with `http://` or `https://`, compared case-insensitively. A tab with no
  address, or with any other scheme (`arc://` pages, `file://`, `about:` and so on), is **skipped and
  counted** under `other`. The address is stored exactly as written; it is never normalised.
- **Title.** `data.tab.savedTitle` with surrounding white space removed. If that is empty or absent,
  the title is the address.
- **Custom title.** The item's own `title` with surrounding white space removed, if that leaves
  something *and* it differs from the title. Otherwise null. (A "rename" to the same text as the page
  title is not a rename.)
- `data.tab.customInfo.iconType` (an icon the user gave a tab) is **ignored**: F2 imports a pinned
  tab's title, address and order only.
- In an unpinned section every `tab` counts as one unpinned tab, whatever its address.

Sample: `custom-titles.json`.

### Folders

- **Name.** The item's `title` with surrounding white space removed, or `Untitled Folder` if that is
  empty or absent.
- An empty folder is imported.
- **Depth.** Lifeboat folders nest at most 3 levels deep. A folder that would be at level 4 or
  deeper is **not created**: its contents take its place, in order, inside its level-3 ancestor.
  This applies again to folders inside it, so everything below level 3 ends up as tabs of the
  level-3 folder, in the order a reader of Arc's sidebar would meet them from top to bottom.

```text
Arc                                  Lifeboat
Clients                              Clients
└─ Northwind                         └─ Northwind
   └─ Design                            └─ Design
      ├─ Design board                      ├─ Design board
      ├─ Archive 2025        (level 4)     ├─ Old logo drafts
      │  ├─ Old logo drafts                ├─ Rejected palette
      │  ├─ Rejected         (level 5)     ├─ Old moodboard
      │  │  └─ Rejected palette            └─ Design handoff
      │  └─ Old moodboard
      └─ Design handoff
```

Sample: `nested-folders.json`.

## The tree

The children of a parent P (a section or a folder), in order, are:

1. each id in P's `childrenIds` that names an existing item whose `parentID` is P, or whose
   `parentID` is null or absent; a repeated id counts once;
2. then every other item whose `parentID` is P, in file order.

So `parentID` decides *where* an item is and `childrenIds` decides *in what order*. This is the
reading that survives every inconsistency public readers report:

| What the file has | Importer |
| --- | --- |
| An id in `childrenIds` that names no item | Pass over it. Reported in real files; nothing is lost because there is nothing to import. |
| The same id twice in `childrenIds` | Count it once. |
| An item whose `parentID` is P but which P's `childrenIds` omits | It is P's child, placed after the listed ones. |
| An item listed by P's `childrenIds` whose `parentID` names another existing item | It belongs to that other item, not to P. |
| An item with no `parentID` that P's `childrenIds` lists | It is P's child. |
| P is not in `items` at all, or has no `childrenIds` (older files) | Rule 2 alone applies: P's children are the items whose `parentID` is P, in file order. |
| A `tab` or `list` item whose `parentID` names nothing: not an item, and not a section id from any Space's `containerIDs` or `newContainerIDs` or from `topAppsContainerIDs` | **Refuse**, part `items`. The file still holds a tab or folder that the import could not place, and importing would silently lose it (`damaged-missing-ids.json`). |
| An item whose `parentID` chain ends at a section that no Space and no favorites entry refers to | Ignore. It is not in the sidebar. |

An item is visited at most once. If a damaged file makes an item reachable twice, the first visit
counts and later ones are passed over. Sections are walked in this order: each favorites root in
`topAppsContainerIDs` order; then, for each Space in order, its pinned section and then its unpinned
section.

Samples: `stale-child-lists.json`, `older-layout.json`, `acceptance-3-spaces-40-pins.json` (whose
`items` array is shuffled, so only `childrenIds` gives the right order).

## Favorites

`topAppsContainerIDs` alternates a profile (`{ "default" : true }`, `{ "default" : {} }` or
`{ "custom" : { "_0" : { … } } }`) and the id of that profile's favorites root. Arc shows a profile's
favorites in every Space on that profile. Lifeboat has one favorites grid shared by all Spaces, with
room for 12 (F4 requirement 1).

1. Every string in `topAppsContainerIDs`, in order, is a favorites root; a repeated id counts once.
   If the key is absent there are no favorites. A root that names no item and has no children
   contributes nothing.
2. Walk each root. Each importable `tab` is a favorite, in order. A folder is not expected here; if
   one is found, its tabs are taken in order as if the folder were not there. Split views, Easels
   and everything else are skipped and counted as anywhere else.
3. **Duplicates.** A favorite whose normalised address equals an earlier favorite's is dropped and
   counted under `duplicates`. Normalisation is the one in `shared/schema/README.md` ("Address
   normalisation").
4. **The limit of 12.** The first 12 favorites that remain are imported as favorites. The rest
   become pinned tabs in the **first Space of the file**: at the top level of its pinned zone,
   after that Space's own items, in the same order, keeping title, custom title and address.
5. An extra favorite whose normalised address is already pinned anywhere in that Space is dropped
   and counted under `duplicates`.

A pinned tab and a favorite with the same address are different things and are both kept.

When the user unticks the first Space in the preview, the extra favorites go to the first Space
that is being imported. The samples assume every Space is ticked.

Sample: `favorites-overflow.json`.

## Pinned tabs: duplicates inside one Space

Lifeboat identifies a pinned tab by its Space and its normalised address (F2 requirement 6). Within
one Space, the first pinned tab with a given normalised address is imported, and any later one is
dropped and counted under `duplicates`. "First" is in the final order, after folders below level 3
have been flattened. The same address in two different Spaces is two pinned tabs.

## Boosts

No public source finds Boosts in `StorableSidebar.json`. Third-party tooling and a published Boost
export place each Boost in a folder of its own, laid out like an unpacked browser extension
(`boost.config.json`, `manifest.json`, and the CSS and JavaScript it injects), under a `boosts`
folder beside the sidebar file. That location is not confirmed.

So Boosts cannot be counted from the sidebar file. The import takes an optional second input, a
**Boosts folder**:

- `skipped.boosts` is the number of direct subfolders of the Boosts folder that contain a file named
  `boost.config.json` or `manifest.json`. Other subfolders and loose files are not counted.
- With no Boosts folder, `skipped.boosts` is 0.
- Nothing inside a Boost is read or imported.

The Mac and Windows apps can look for the folder beside the file they found. The extension is handed
one file by the user and passes no folder. Sample: `skipped-kinds.json` with
`skipped-kinds.boosts/`.

## The result

Putting it together, an import produces:

- **Spaces**, in file order, each with a name, a colour and an icon.
- **Items**, in this order: the favorites; then for each Space in order, its pinned zone from top to
  bottom, each folder followed at once by its contents.
- **Counts for the preview**: Spaces, folders, pinned tabs and favorites that will be imported.
  Pinned tabs include extra favorites that became pinned tabs.
- **Skipped counts**: `unpinnedTabs`, `easels`, `boosts`, `splitViews`, `duplicates`, `other`.

Import opens no tabs (F2 requirement 5). The exact shape of an expected-result file is in
[README.md](README.md).

## Refusals

A refused import changes nothing (F2 requirement 9) and names the part that failed. There are four
part names, checked in this order:

| Part | When | Sample |
| --- | --- | --- |
| `json` | The file is not JSON: truncated, empty, or not UTF-8. A leading byte-order mark is passed over. | `damaged-truncated.json` |
| `sidebar` | It is JSON, but there is no main sidebar: the root is not an object, `sidebar.containers` is not an array, there is no `global` marker, or the element after it lacks the `spaces` and `items` arrays. | `damaged-wrong-shape.json` |
| `spaces` | There is no Space object, or a Space has no pinned section id. | `damaged-no-spaces.json`, `damaged-space-without-sections.json` |
| `items` | A `tab` or `list` item's `parentID` names nothing in the file. | `damaged-missing-ids.json` |

Everything else on this page is tolerated, skipped or counted, never refused. The line is drawn at
"would the import silently lose or misplace something the user still has". Out-of-date
`childrenIds` lose nothing, so they are tolerated. A tab whose folder has vanished would be lost, so
the file is refused.

## Importing again

F2 requirement 6: importing twice creates no duplicates; items are matched by Space name and
address. Against what is already in Lifeboat:

- A Space matches by name, compared case-insensitively after trimming.
- A pinned tab matches a pinned tab in the matched Space with the same normalised address, whatever
  folder either is in.
- A folder matches a folder in the matched Space with the same matched parent and the same name,
  compared case-insensitively.
- A favorite matches a favorite with the same normalised address.

What matches is left as it is. What does not match is added after the existing items in its place.
`acceptance-3-spaces-40-pins.json` followed by `acceptance-3-spaces-40-pins-plus-2.json` must add
exactly the two pinned tabs listed in `acceptance-reimport.expected.json`.

## What differs between Arc versions

| Part | Variants seen in public sources | What the importer does |
| --- | --- | --- |
| Section ids on a Space | `containerIDs` with plain string markers; `newContainerIDs` with object markers. Current files have both. The oldest public reader (arc-export, 2023) reads only `newContainerIDs`; several newer ones read only `containerIDs`. | Reads both, `containerIDs` first. |
| Order of the two sections | `pinned` first or `unpinned` first | Goes by the marker, never by position. |
| Section roots | Current files have an `itemContainer` item for each section. The oldest reader never looks for one and finds children by `parentID` alone, and the older sync data keeps sections in a separate `containerModels` list, not among the items. | Works with or without the root item. |
| `childrenIds` | Present on current items. Not needed by the oldest reader. | Used for order when present; file order otherwise. |
| Space icon | `emoji_v2` (string, newer), `emoji` (code point, older), `icon` (built-in name). Newer files can carry `emoji` and `emoji_v2` together. | `emoji_v2`, then `emoji`, then `icon`. |
| Space colour | `primaryColorPalette.midTone`; a single background colour; a background gradient. A Space that was never themed has no `windowTheme`. | First of the three; else the fallback palette. |
| Space title | Can be absent, notably on the default first Space | `Personal` or `Space N`. |
| Profile | `{ "default" : true }` and `{ "default" : {} }` both occur | Ignored either way. |
| Position of the main sidebar | `containers[1]` usually; later when window pairs come first | Found by the `global` marker. |
| Sync state | `sidebarSyncState` (CloudKit), `firebaseSyncState` (older), either possibly empty or absent | Ignored. |
| Windows | Same file name under the package folder; the oldest reader uses the same code for both systems | Read the same way. |

## What is not confirmed

Stated plainly, so nobody mistakes a decision on this page for a fact about Arc:

- **No real file was examined.** Every sample is synthetic. The build document's gate for F2 ("three
  real Arc sidebar files import correctly") is still open and is the real test of this page.
- **Which Arc versions wrote which layout.** The "older layout" is inferred from what the oldest
  public reader needs. No source shows a dated older file. `older-layout.json` therefore proves how
  the importer behaves when section roots and `childrenIds` are missing, not that Arc ever wrote
  exactly that.
- **`parentID` against `childrenIds` when they disagree.** Public readers split: some trust
  `parentID`, one trusts `childrenIds`. This page trusts `parentID` for membership. Either way each
  item is imported once.
- **Orphans in healthy files.** The refusal for a `tab` or `list` whose parent is missing assumes
  that a file written by a healthy Arc has none. One source says Arc itself moves orphans into a
  "Recently recovered" folder when it starts, which supports that, but it has not been checked
  against real files. If real files turn out to contain harmless orphans, this rule is the one to
  relax (skip and count instead of refusing), and `damaged-missing-ids.json` with it.
- **Easels and notes.** `easel` (`easelID`, `title`) and `arcDocument` (`arcDocumentID`) come from
  one source. No public reader handles them by name.
- **Boosts.** Their location on disk and their folder layout come from third-party tooling and one
  published export, not from Arc. Whether any trace of a Boost exists in the sidebar file is unknown;
  none is described anywhere.
- **Window pairs.** The `standalone` marker's shape comes from one source. The `littleBrowser`
  marker's contents and what the data objects of these pairs hold are not described anywhere.
- **Which colour Arc shows.** `midTone` is used by two public importers; the background colour by
  others. Arc's own rule for a Space's accent colour is unknown. Colours in other colour
  spaces than extended sRGB have not been seen and are converted as if they were sRGB.
- **Folders among favorites, and split views or Easels among favorites.** Not known to occur. The
  rules above cover them so that the result is defined.
- **`data.tab.currentURL`.** One source mentions it as a fallback for a missing `savedURL`. No other
  source does, and the importer does not use it.
- **Arc for Windows.** Only the path and the fact that one reader uses the same code are known.
- **`version` other than 1.** Never seen.

## Sources

Read on 2026-12-04. Each is someone else's reverse engineering and can be wrong.

| Source | What it contributed |
| --- | --- |
| [ivnvxd/arc-export](https://github.com/ivnvxd/arc-export), `main.py` | The `global` marker, alternating arrays, `newContainerIDs` with object markers, `parentID` links, `title` over `savedTitle`, untitled Spaces, the Windows path |
| [monemone-org/ChromeSideBar](https://github.com/monemone-org/ChromeSideBar), `src/utils/arcImport.ts`, `docs/features/completed/029-import-arc-sidebar.md`, `029-arc-icon-mapping.md` | `sidebar` against `sidebarSyncState`, `containerIDs` in either order, `topAppsContainerIDs`, `emoji_v2` and `icon`, `midTone`, clamping, live folders, stale `childrenIds`, the icon vocabulary |
| [viraatdas/arc-oss](https://github.com/viraatdas/arc-oss), `docs/arc-sidebar-format.md` | The fullest description (Arc 1.164): encoding rules, the theme tree, item fields, `splitView` fields, `welcomeToArc`, `arc://` addresses, dangling `childrenIds` |
| [macfor knowledge base](https://kb.macfor.io/docs/browsers/arc/spaces), Spaces, Sidebar Items and Boosts pages | Marker/data pairs and the `standalone` pair, both profile forms, `easel` and `arcDocument`, how to resolve an item's section, the Boosts folder |
| [zen-browser/desktop](https://github.com/zen-browser/desktop), `src/zen/migration/ZenMigrationUtils.sys.mjs`, and issue 9180 | The default Space id and "Personal", `emoji` as a code point, single-colour and gradient backgrounds, split views with two children |
| [Icesource/arc-tab-organizer](https://github.com/Icesource/arc-tab-organizer), `DATA_MODEL.md` | Item fields, the wrapped sync records, "Recently recovered" |
| [rafcabezas/arc2zen](https://github.com/rafcabezas/arc2zen), `src/arc_pinned_tab_extractor.py` | `firebaseSyncState.syncData` with `containerModels`, profiles, favorites per profile |
| [plainspace/arcaeologist](https://github.com/plainspace/arcaeologist), `src/parser.js` | Mixed string and object markers, favorites keyed by profile |
| [Geek-1001/arcmark](https://github.com/Geek-1001/arcmark), `ArcImportService.swift` | The opposite reading of `childrenIds` against `parentID` |
| [paarths-collab/handoff](https://github.com/paarths-collab/handoff), `packages/core/src/parse.ts` | A reader that orders by `childrenIds` within `parentID` membership |
| [okooo5km/arc2safari](https://github.com/okooo5km/arc2safari), `arc2safari.py` | `newContainerIDs` before `containerIDs`, favorites per profile |
| [A public Zen-to-Arc writer](https://gist.github.com/moonexpr/ee693e762ebed68642ffad45c498e2ce) | What a file Arc accepts looks like: both id arrays on a Space, `list` folders, root items |
| [wuz/boosts](https://github.com/wuz/boosts) | The layout of one exported Boost |
