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

It was revised on 2026-12-05 for build document X1, "Arc import reads imperfect files". The rule of
that revision: **a real sidebar is never refused over one stray item.** What changed is listed under
[What changed on 2026-12-05](#what-changed-on-2026-12-05).

## Where the file is

| System | Path |
| --- | --- |
| macOS | `~/Library/Application Support/Arc/StorableSidebar.json` |
| Windows | `%LOCALAPPDATA%\Packages\TheBrowserCompany.Arc_*\LocalCache\Local\Arc\StorableSidebar.json` |

Arc also keeps dated copies beside it (`StorableSidebar.<yyyy-MM-dd-HH-mm-ss-SSS>.json`), archived
tabs in `StorableArchiveItems.json`, and other `Storable*.json` files. Only `StorableSidebar.json`
is a sidebar file. Arc rewrites it while running, which is why Lifeboat asks the user to quit Arc
first (F2 requirement 7). It also offers **Import Anyway**, with a note that the copy may be a few
seconds old (X1 item 10). Reading never changes Arc's file: an importer opens it read-only and never
writes beside it.

**Size.** A file longer than 64 MB (67 108 864 bytes) is refused before it is parsed, part `size`. A
file of exactly that length is read. No real sidebar comes near it.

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
| `sidebar` | **Import** from it, as described below. Missing, or with no container object in it that could be a sidebar: **refuse**, part `sidebar`. |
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

A **container object** is an element of `containers` that is an object holding two arrays named
`spaces` and `items`. The main sidebar is found like this:

1. Take the first element that is an object with a `global` key. If the element right after it is a
   container object, that is the main sidebar. In most files it is `containers[1]`, but pairs for
   standalone windows and Little Arc windows (`standalone`, `littleBrowser`) can come first, so the
   position must not be assumed.
2. Otherwise (no `global` marker, or nothing usable after it) the main sidebar is the container
   object that holds the most Space objects. If two hold the same number, the earlier one.
3. If `containers` is not an array or holds no container object at all: **refuse**, part `sidebar`.

| Part | Importer |
| --- | --- |
| The `global` marker and the object after it | **Import.** Sample: `extra-window-containers.json`, where it is `containers[3]`. |
| No `global` marker | **Import** from the container object with the most Spaces. Sample: `no-global-marker.json`, where that is the last of three and not the first one with a `spaces` key. |
| Every other container object and marker (`standalone`, `littleBrowser`, anything else) | **Ignore.** Their tabs are not part of the sidebar and are not counted. |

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
| `id` | string | UUID, or the fixed default id | **Kept** as the Space's Arc id (`arcId`), so a later import finds the same Space again. Also used for the "Personal" rule below. |
| `title` | string, may be absent | The Space's name | **Import** as the name. See [Name](#name). |
| `newContainerIDs` | array | `[ { "pinned" : {} }, <item id>, { "unpinned" : { "_0" : { "shared" : {} } } }, <item id> ]`, in either order | Locates the two sections. Read first. See [Sections](#sections). |
| `containerIDs` | array | The same pairs, usually with plain string labels: `[ "pinned", <item id>, "unpinned", <item id> ]` | Same. Read second, for whatever `newContainerIDs` lacks. |
| `profile` | enum | `{ "default" : true }`, `{ "default" : {} }`, or `{ "custom" : { "_0" : { "directoryBasename" : "Profile 1", "machineID" : "…" } } }` | **Read** as the Space's Arc profile and shown in the preview. See [Profile](#profile). It does not choose the Space's home browser: the user does (F2 requirement 4). |
| `customInfo.iconType` | enum | `{ "emoji_v2" : "🏡" }`, `{ "emoji" : 127969 }` (a Unicode code point), `{ "icon" : "planet" }`; several keys can be present at once | **Import.** See [Icon](#icon). |
| `customInfo.windowTheme` | object | The Space's colours | **Import** one colour. See [Colour](#colour). |
| anything else | | | **Ignore.** |

If the `spaces` array holds no Space object at all: **refuse**, part `spaces` (`damaged-no-spaces.json`).
A Space with no pinned tabs is still imported. So is a Space whose pinned section cannot be found:
see [Sections](#sections).

### Profile

Arc keeps each Space on one of its own browser profiles. The profile's name, as Lifeboat reports it:

| `profile` | Name |
| --- | --- |
| absent, `{ "default" : true }`, `{ "default" : {} }`, or anything unreadable | `Default` |
| `{ "custom" : { "_0" : { "directoryBasename" : "Profile 1", … } } }` | `Profile 1` |
| `{ "custom" : { "directoryBasename" : "Profile 1", … } }` (no `_0` wrapper) | `Profile 1` |
| a `custom` whose `directoryBasename` is missing, empty or not a string | `Default` |

The name is the profile's folder inside Arc's data, taken as written. It is reported in the expected
file as `arcProfile`, shown beside the Space in the preview, and decides where a profile's extra
favorites go ([Favorites](#favorites)). It is not stored in Lifeboat's `profile` field, which names
a profile of the Space's home browser.

Sample: `favorites-two-profiles.json` (all four forms).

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

To find them, scan `newContainerIDs`, then `containerIDs`. In either array, an element is a label
if it is the string `"pinned"` or `"unpinned"`, or an object with a key of that name. When a label
is directly followed by a string, that string is the section's id. For each of the two labels, the
first id found wins, so `newContainerIDs` is preferred and `containerIDs` fills in only what it
lacks, label by label. The two labels can come in either order, and either array can use either
kind of label.

| Case | Importer |
| --- | --- |
| A pinned section id is found | **Import** the section's contents. |
| The two arrays name different sections for a label | The one from `newContainerIDs` is used. Whatever sits in the other section is neither imported nor counted (`container-lists-disagree.json`). |
| No pinned section id in either array | **Import the Space empty**, and tell the user in the preview: the expected file carries `"note": "noPinnedSection"` on that Space (`lenient-space-without-sections.json`). Nothing says where its pinned tabs are, so none are imported for it. |
| No unpinned section id | Carry on. The Space contributes no unpinned tabs to the count. |

A Space whose pinned section is found and simply holds nothing is an ordinary empty Space and has no
note.

Samples: `section-labels-strings.json` (plain string labels, in either array),
`section-labels-objects.json` (object labels, in either array, and both kinds in one array),
`container-lists-disagree.json`, `older-layout.json`.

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

1. `emoji_v2`, a non-empty string: that string, as Arc wrote it.
2. `emoji`, an integer that is a valid Unicode scalar value: the one-character string for that code
   point (`127793` is `🌱`).
3. `icon`, a non-empty string: `symbol:` followed by Arc's own name, unchanged (`flash` gives
   `symbol:flash`).
4. Otherwise null.

**An emoji and a name together.** `iconType` can carry `emoji_v2` and `icon` at once. Lifeboat then
uses the emoji (the order above). Which of the two Arc itself shows is not known, and one public
importer looks at `icon` first. Sample: the Space `Both` in `space-appearance.json`.

**The variation selector.** Arc writes some emoji with U+FE0F (VARIATION SELECTOR-16) after a
character and some without: `❤` can be U+2764 alone or U+2764 U+FE0F. They are the same emoji.
So **emoji are compared with every U+FE0F removed**, on both sides, wherever two icons are compared:
in a product (matching, merging, looking an emoji up in a table) and in the tests that read these
fixtures. A product stores the emoji as Arc wrote it, selector included, because without the
selector some systems draw the black-and-white text form. The expected files list every icon with
U+FE0F already removed. Samples: the Spaces `Heart`, `Old heart` and `Flag` in
`space-appearance.json`, and the Space in `custom-titles.json`.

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
| `id` | string | UUID | Identifies the item inside this file. **Kept** on what is imported from it, as the item's Arc id (`arcId`), unchanged and in Arc's upper case. See [Importing again](#importing-again). |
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
  address, or with any other scheme (`arc://` pages, `file:`, `about:`, `javascript:`, `data:`,
  `ftp:`, `mailto:`, `blob:`, `chrome:`, `view-source:` and so on, or no scheme at all), is
  **skipped and counted** under `other`.
- **Credentials.** A user name and password inside the address are removed before it is stored,
  because Lifeboat hands these addresses to other browsers and writes them to a file. The rule is
  textual, so that every product produces the same string: find the end of `://`; the authority
  runs from there to the first `/`, `?` or `#`, or to the end; if the authority contains `@`,
  delete everything from its start up to and including its **last** `@`. Nothing else changes: the
  scheme's case, the host, the port, the path, the query and the fragment stay exactly as written,
  and an `@` in the path or the query is not touched. Apart from this the address is stored as
  written; it is never normalised. `https://sam:hunter2@intranet.example.com/wiki` becomes
  `https://intranet.example.com/wiki`.
- **Title.** `data.tab.savedTitle` with surrounding white space removed. If that is empty or absent,
  the title is the address, after its credentials were removed.
- **Custom title.** The item's own `title` with surrounding white space removed, if that leaves
  something *and* it differs from the title. Otherwise null. (A "rename" to the same text as the page
  title is not a rename.)
- `data.tab.customInfo.iconType` (an icon the user gave a tab) is **ignored**: F2 imports a pinned
  tab's title, address and order only.
- In an unpinned section every `tab` counts as one unpinned tab, whatever its address.

Samples: `custom-titles.json`, `addresses.json`.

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

- **How far down the reader goes.** Folders are followed down to level 64, counting a section's own
  items as level 1. A folder met at level 65 or deeper is not entered: it is **skipped and counted**
  once under `other`, and nothing inside it is imported or counted. Tabs at level 65 (inside a
  level-64 folder) are still imported. This bounds the recursion; together with "an item is visited
  at most once" below, no file can make the reader loop or run out of stack.

Samples: `nested-folders.json`, `lenient-very-deep-folders.json`.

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
| A `tab` or `list` item whose `parentID` names nothing: not an item, and not a section id | An **orphan**: **skip and count** under `orphans`, one per such item. Never a reason to refuse (`lenient-missing-parent.json`). |
| An item whose `parentID` chain ends at a section that no Space uses (the Space names another, or no Space names it) | Ignore. It is not in the sidebar, and it is not an orphan. |

**Orphans, exactly.** For this test a *section id* is any string that directly follows a `pinned` or
`unpinned` label in the `newContainerIDs` or `containerIDs` of any Space (all of them, not only the
ones that won), and any string in `topAppsContainerIDs`. An item counts as an orphan when its `data`
has the key `tab` or `list`, its `parentID` is a string, and that string is neither the `id` of an
item nor a section id. The count is made over the whole `items` list, once, before the walk, so it
does not depend on what the walk reaches. Three things are deliberately not counted:

- an id in a `childrenIds` list that names no item (first row of the table): there is no item to
  lose, and public readers report such ids in healthy files;
- whatever is inside an orphaned folder: those items' own parent exists, so they are simply
  unreachable;
- an orphaned item of any other kind (an Easel, a split view, a note): it could not have been
  imported anyway.

An item is visited at most once. If a damaged file makes an item reachable twice, the first visit
counts and later ones are passed over. Sections are walked in this order: the favorites roots,
profile by profile as described under [Favorites](#favorites); then, for each Space in order, its
pinned section (if it has one) and then its unpinned section.

Samples: `stale-child-lists.json`, `older-layout.json`, `acceptance-3-spaces-40-pins.json` (whose
`items` array is shuffled, so only `childrenIds` gives the right order).

## Favorites

`topAppsContainerIDs` alternates a profile (`{ "default" : true }`, `{ "default" : {} }` or
`{ "custom" : { "_0" : { … } } }`) and the id of that profile's favorites root. Arc shows a profile's
favorites in every Space on that profile. Lifeboat has one favorites grid shared by all Spaces, with
room for 12 (F4 requirement 1). Favorites therefore belong to a profile, and are taken profile by
profile.

1. **Roots.** Every string in `topAppsContainerIDs`, in order, is a favorites root; a repeated id
   counts once. A root's profile is read from the element directly before it, with the rules under
   [Profile](#profile); if that element is not an object (the root follows another string, or comes
   first), the root is on `Default`. If the key is absent there are no favorites. A root that names
   no item and has no children contributes nothing.
2. **Order of profiles.** `Default` first, then every other profile in the order its first root
   appears in `topAppsContainerIDs`. Within a profile, its roots in file order.
3. **Walk** each root in that order. Each importable `tab` is a favorite, in order. A folder is not
   expected here; if one is found, its tabs are taken in order as if the folder were not there.
   Split views, Easels and everything else are skipped and counted as anywhere else.
4. **Duplicates.** A favorite whose normalised address equals an earlier favorite's, of any profile,
   is dropped and counted under `duplicates`. Normalisation is the one in `shared/schema/README.md`
   ("Address normalisation"), applied after credentials were removed.
5. **The limit of 12.** The first 12 favorites that remain are imported as favorites.
6. **The extras.** Each remaining one becomes a pinned tab in **the first imported Space of its own
   profile**: the first Space, in file order, whose profile name equals the favorite's. It goes to
   the top level of that Space's pinned zone, after the Space's own items, in order, keeping its
   title, custom title, address and Arc id. If no imported Space is on that profile, it goes to the
   first imported Space of all, so that nothing is dropped only because of where it was.
7. An extra whose normalised address is already pinned anywhere in the Space it goes to is dropped
   and counted under `duplicates`.

A pinned tab and a favorite with the same address are different things and are both kept.

"Imported Space" means a Space the user left ticked in the preview. When the user unticks a Space,
the extras go to the first ticked Space of their profile, or failing that the first ticked Space.
The samples assume every Space is ticked.

Samples: `favorites-overflow.json` (three profiles, one of them with no Space),
`favorites-two-profiles.json` (the default profile comes first although the file lists it second; a
root with no profile written before it).

## Pinned tabs: duplicates inside one Space

Lifeboat identifies a pinned tab by its Space and its normalised address (F2 requirement 6). Within
one Space, the first pinned tab with a given normalised address is imported, and any later one is
dropped and counted under `duplicates`. "First" is in the final order, after folders below level 3
have been flattened, and addresses are compared after credentials were removed. The same address in
two different Spaces is two pinned tabs.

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

- **Spaces**, in file order, each with a name, a colour, an icon, its Arc profile, its Arc id, and
  a note when its pinned section could not be found.
- **Items**, in this order: the favorites; then for each Space in order, its pinned zone from top to
  bottom, each folder followed at once by its contents. Each carries its Arc id.
- **Counts for the preview**: Spaces, folders, pinned tabs and favorites that will be imported.
  Pinned tabs include extra favorites that became pinned tabs.
- **Skipped counts**: `unpinnedTabs`, `easels`, `boosts`, `splitViews`, `duplicates`, `orphans`,
  `other`.

Import opens no tabs (F2 requirement 5). The exact shape of an expected-result file is in
[README.md](README.md).

## Refusals

A refused import changes nothing (F2 requirement 9) and names the part that failed. Exactly four
things are refused, checked in this order:

| Part | When | Sample |
| --- | --- | --- |
| `size` | The file is longer than 67 108 864 bytes (64 MB). Checked before anything is parsed. | None is kept. `damaged-too-large.expected.json` says how a test makes one. |
| `json` | The text is not JSON: truncated, empty, or not UTF-8. A leading byte-order mark is passed over. | `damaged-truncated.json` |
| `sidebar` | It is JSON, but there is no sidebar in it: the root is not an object, `sidebar.containers` is not an array, or no element of it is an object holding the arrays `spaces` and `items`. | `damaged-wrong-shape.json` |
| `spaces` | The sidebar holds no Space object. | `damaged-no-spaces.json` |

Everything else on this page is tolerated, skipped or counted, never refused. The line used to be
drawn at "would the import silently lose something"; it is now drawn at "is there a sidebar with a
Space in it". A tab whose folder has vanished is counted as an orphan and reported, and the rest of
the sidebar is imported. The part name `items` is no longer used.

## Importing again

F2 requirement 6: importing twice creates no duplicates. X1 item 9: each imported item remembers its
Arc id, so a second import matches it exactly even after the user edits it.

**What is remembered.** Every Space and every item created by an Arc import keeps the `id` it had in
Arc's file, as a string property named `arcId` on its record, unchanged (Arc's upper-case UUIDs stay
upper-case). The backup schema allows extra properties on Spaces and items, so `arcId` travels in
the backup and transfer file and survives a round trip through any product. A favorite that became
a pinned tab keeps the id of the favorite.

**Matching.** Against what is already in Lifeboat, in this order, first hit wins:

1. A Space matches the Lifeboat Space with the same `arcId`.
2. Otherwise a Space matches by name, compared case-insensitively after trimming.
3. An item matches the Lifeboat item with the same `arcId`, **wherever it now is and whatever it is
   now called**: renamed, given a new address, moved to another folder or Space, or dragged between
   the pinned zone and the favorites.
4. Otherwise a pinned tab matches a pinned tab in the matched Space with the same normalised
   address, whatever folder either is in.
5. Otherwise a folder matches a folder in the matched Space with the same matched parent and the
   same name, compared case-insensitively.
6. Otherwise a favorite matches a favorite with the same normalised address.

What matches is left as it is: an import never undoes an edit made in Lifeboat. A record matched by
rule 2, 4, 5 or 6 that has no `arcId` yet takes the incoming one, and nothing else about it changes.
What does not match is added after the existing items in its place; the place of a new item is the
Lifeboat folder and Space that its Arc parent and Arc Space matched.

One Arc id is not unique: Arc gives its first Space the fixed id
`thebrowser.company.defaultPersonalSpaceID` on every Mac. Importing sidebars from two different Macs
therefore treats their two first Spaces as the same Space. Item ids are UUIDs and do not collide.

Two expectations cover this:

- `acceptance-reimport.expected.json`: `acceptance-3-spaces-40-pins.json` followed by
  `acceptance-3-spaces-40-pins-plus-2.json` adds exactly two pinned tabs. This pair gives the same
  answer with or without Arc ids.
- `reimport-after-edits.expected.json`: the same pair with edits made in Lifeboat in between (a
  Space renamed, a folder renamed, a pin given a new address, a pin renamed, a pin moved to another
  Space). Only matching by Arc id adds exactly the same two pinned tabs; matching by name and
  address would bring back a second Space and several second copies.

## What differs between Arc versions

| Part | Variants seen in public sources | What the importer does |
| --- | --- | --- |
| Section ids on a Space | `containerIDs` with plain string labels; `newContainerIDs` with object labels. Current files have both. The oldest public reader (arc-export, 2023) reads only `newContainerIDs`; several newer ones read only `containerIDs`; two read `newContainerIDs` first, and one of those notes that Arc "has written the label as a string and, lately, as an object keyed by it". | Reads both, `newContainerIDs` first, and accepts either kind of label in either. |
| Order of the two sections | `pinned` first or `unpinned` first | Goes by the marker, never by position. |
| Section roots | Current files have an `itemContainer` item for each section. The oldest reader never looks for one and finds children by `parentID` alone, and the older sync data keeps sections in a separate `containerModels` list, not among the items. | Works with or without the root item. |
| `childrenIds` | Present on current items. Not needed by the oldest reader. | Used for order when present; file order otherwise. |
| Space icon | `emoji_v2` (string, newer), `emoji` (code point, older), `icon` (built-in name). Newer files can carry `emoji` and `emoji_v2` together. Some emoji carry U+FE0F and some do not. | `emoji_v2`, then `emoji`, then `icon`. Compared with U+FE0F removed. |
| Space colour | `primaryColorPalette.midTone`; a single background colour; a background gradient. A Space that was never themed has no `windowTheme`. | First of the three; else the fallback palette. |
| Space title | Can be absent, notably on the default first Space | `Personal` or `Space N`. |
| Profile | `{ "default" : true }` and `{ "default" : {} }` both occur; the custom form with a `_0` wrapper, and one reader also accepts it without | All read: `Default`, or the directory name. |
| Position of the main sidebar | `containers[1]` usually; later when window pairs come first. One public reader takes the first container with a `spaces` key and needs no marker. | Found by the `global` marker; without one, the container object with the most Spaces. |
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
- **Orphans in healthy files.** Whether a file written by a healthy Arc ever holds a `tab` or
  `list` whose parent is missing is not known. One source says Arc itself moves orphans into a
  "Recently recovered" folder when it starts. Since the 2026-12-05 revision it no longer matters for
  safety: such items are skipped and counted, never a reason to refuse.
- **Which section list is right when they disagree.** `newContainerIDs` first is the choice of two
  public readers and fits the name. No real file with a disagreement has been seen.
- **Which icon Arc shows** when a Space has both `emoji_v2` and `icon`. Lifeboat uses the emoji.
- **Profiles.** That a favorites root belongs to the profile written just before it comes from
  three public readers. A profile's display name (as against its folder name) is kept in Arc's
  `User Data/Local State`, which the importer does not read; the preview shows the folder name.
- **Credentials in real sidebars.** How often a saved address carries a user name or password is
  unknown. They are removed whenever they occur.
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
| [driceroland/Search](https://github.com/driceroland/Search) (MIT), `Sources/Search/ImportArc.swift`, read on 2026-12-05 | A lenient reader: `newContainerIDs` before `containerIDs`, labels as strings or objects, the custom profile with or without `_0`, favorites per profile, credentials removed, a size cap and a depth bound, U+FE0F in emoji, `icon` checked before the emoji. Ideas only; its test data is synthetic too. |

## What changed on 2026-12-05

For build document X1. Each line names the rule as it was and as it is.

| Was | Is |
| --- | --- |
| A `tab` or `list` with a missing parent: refuse, part `items` | Skip and count under the new `orphans`. The part `items` is gone. |
| A Space with no pinned section id: refuse, part `spaces` | Import the Space empty, with the note `noPinnedSection`. |
| Section ids: `containerIDs` first | `newContainerIDs` first, label by label. |
| No `global` marker: refuse, part `sidebar` | Use the container object with the most Spaces. |
| A Space's `profile`: ignored | Read, reported as `arcProfile`. |
| Favorites of all profiles merged in file order; extras to the first Space | Profile by profile, `Default` first; extras to the first imported Space of their own profile. |
| Addresses stored exactly as written | Credentials removed first. |
| No size limit, unbounded folder depth | Refuse over 64 MB (part `size`); folders followed to level 64. |
| Emoji compared as written | Compared with U+FE0F removed. |
| Arc ids not kept | Every Space and item keeps its `arcId`; re-import matches by it first. |
| Arc must be quit | Quit is asked for, and Import Anyway is offered. |

The samples `damaged-missing-ids.json` and `damaged-space-without-sections.json` became
`lenient-missing-parent.json` and `lenient-space-without-sections.json`, with results instead of
refusals.
