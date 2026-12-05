# `search-spaces` fixtures (X2)

Samples of the `search-spaces` JSON file, each with the exact result a Lifeboat import must produce.
The Mac app, the extension and the Windows app all run every sample and compare with its expected
file.

`search-spaces` is the Spaces export of [Search](https://github.com/driceroland/Search), an
MIT-licensed browser with Arc-style Spaces (its File › Export Spaces…, "Search spaces file (JSON)").
Lifeboat imports it the way it imports an Arc sidebar (`shared/schema/README.md`, "Other imports"):
the pins every Space shows become favorites, each Space's pins and folders become its Pinned zone,
and open tabs are not imported. It goes through the same preview, creates no duplicates, and changes
nothing when it fails.

The format below was read from that project's `Sources/Search/SpacesExport.swift` and
`Sources/Search/Spaces.swift` on 2026-12-05. Every sample here is Lifeboat's own invention; none of
that project's test data was used. Every name, title and address is invented, and addresses use only
the reserved `example.com`, `example.org` and `example.net` domains.

This folder is part of the shared contract. Changing a file here changes what all three products
must do.

## How to use it

There is nothing to build. For each `<name>.json`:

1. Read the file as bytes and import it.
2. Compare the result with `<name>.expected.json`: every field except `description`.

A sample whose name starts with `damaged-` must be refused, and the refusal must name the part in
`error.part`. Every other sample must import, the `lenient-` ones included.

## The format

One JSON object. The exporter writes it pretty-printed with sorted keys (`"key" : value`), and
leaves out a key whose value is absent.

```text
{
  "format"   : "search-spaces",          what tells this file from any other JSON
  "version"  : 1,
  "exported" : "2026-12-04T22:10:00Z",   ISO 8601
  "profiles" : [ Profile, … ]            the first is the exporter's default profile
}

Profile  { "name" : string,
           "everySpace" : [ Pin, … ],    the pins every Space of this profile shows
           "spaces" : [ Space, … ] }

Space    { "name" : string,
           "colour" : integer,           an index into the palette below; 0 is "none"
           "icon" : string,              optional: an SF Symbol name
           "gradient" : Gradient,        optional
           "pins" : [ Pin, … ],
           "folders" : [ Folder, … ],
           "tabs" : [ Tab, … ],          open tabs
           "groups" : [ Group, … ] }     tab groups of the open tabs

Pin      { "title" : string, "url" : string,
           "listed" : boolean,           true: a row in the list. false: a square above it.
           "folder" : string }           optional: the id of the Folder a row is in

Folder   { "id" : string,                an upper-case UUID
           "name" : string,
           "parent" : string,            optional: the id of the Folder it is in
           "feed" : string,              optional: a live folder's feed address
           "items" : [ { "title", "url" }, … ] }   optional: a live folder's posts as last fetched

Tab      { "title" : string, "url" : string, "group" : string (optional: a Group id) }
Group    { "id" : string, "name" : string }
Gradient { "colours" : [ "#RRGGBB", … ], "angle" : number, "grain" : boolean }
```

The exporter always writes `everySpace`, `spaces`, `colour`, `pins`, `folders`, `tabs`, `groups` and
`listed`, and its own reader requires them. Lifeboat's reader is more forgiving: a missing list
counts as empty, and so on, as set out below. A profile with neither Spaces nor shared pins is not
written at all.

## How a file is read

### Refusals

Checked in this order. A refused import changes nothing and names the part.

| Part | When | Sample |
| --- | --- | --- |
| `size` | The file is longer than 67 108 864 bytes (64 MB). | None is kept: pad `simple.json` with spaces to 67 108 865 bytes (refused) and to exactly 67 108 864 (imported, equal to `simple.expected.json`). |
| `json` | The text is not JSON. A leading byte-order mark is passed over. | `damaged-truncated.json` |
| `format` | The root is not an object, or `format` is not exactly `search-spaces`. | `damaged-other-format.json` |
| `version` | `version` is a number greater than 1. Checked before the rest of the shape, so a newer file is called newer, not damaged. A missing `version` is read as 1. | `damaged-newer-version.json` |
| `format` | `profiles` is not an array. | `damaged-profiles-not-a-list.json` |
| `spaces` | No profile holds a Space. Favorites alone are not imported, as with an Arc sidebar that has no Spaces. | `damaged-no-spaces.json` |

Everything else is tolerated: an entry that is not an object where an object belongs is passed over
and not counted; unknown keys are ignored; `exported` is not read.

### Profiles and Spaces

- The profiles are the objects in `profiles`, in order. A profile's name is its `name` with
  surrounding white space removed, or `Profile N` (N counting the profile objects from 1) if that
  leaves nothing. It is reported on each of the profile's Spaces as `searchProfile`, for the
  preview. It does not choose a home browser or a browser profile: the user does.
- The Spaces are the objects in each profile's `spaces`, profile by profile, in order. That order
  is the order of the result, and a Space's *position* below counts from 0 across the whole file.
- **Name.** `name` with surrounding white space removed; if that leaves nothing, `Space N` (N is
  the position plus 1). A name equal to an earlier Space's, compared without regard to case, gets
  ` 2`, ` 3` and so on appended, as in Arc import.

### Colour

Take the first that applies:

1. **A usable gradient.** `gradient.colours` holds at least two strings of the exact form
   `#RRGGBB` (six hexadecimal digits, either case). Entries of any other form are passed over. The
   Space's colour is the first such string, in upper case.
2. **A palette index.** `colour` is a whole number from 1 to 5:

   | `colour` | Name in Search | Red, green, blue (0 to 1) in Search's source | Lifeboat colour |
   | --- | --- | --- | --- |
   | 0 | None | (0.45, 0.47, 0.52), never drawn | none: rule 3 |
   | 1 | Blue | (0.26, 0.52, 0.96) | `#4285F5` |
   | 2 | Green | (0.20, 0.66, 0.45) | `#33A873` |
   | 3 | Orange | (0.96, 0.62, 0.20) | `#F59E33` |
   | 4 | Red | (0.90, 0.33, 0.40) | `#E65466` |
   | 5 | Violet | (0.62, 0.40, 0.90) | `#9E66E6` |

   Each hex value is the component times 255, rounded to the nearest whole number with halves
   rounded up. Use the table, not a calculation: `0.90 × 255` is 229.5 exactly, and binary
   floating-point arithmetic lands just below it and gives `E5`.
3. **Otherwise** (index 0, an index outside 0 to 5, a `colour` that is missing or not a whole
   number): Lifeboat's fallback palette by position modulo 8, the same as Arc import:
   `#3B82F6, #EF4444, #F59E0B, #10B981, #8B5CF6, #EC4899, #14B8A6, #64748B`.

Search itself draws a gradient's colours pulled toward a band of lightness; Lifeboat takes the first
colour as written. The gradient's angle, grain and other colours are not imported.

### Icon

`icon` is the name of an Apple SF Symbol. If it is a string and is not empty after surrounding white
space is removed, the Space's icon is `symbol:` followed by that name, unchanged: `house` gives
`symbol:house`. Otherwise the icon is null. (Search shows a house or a briefcase when a Space has no
icon; Lifeboat does not invent one.)

This is the same `symbol:` form the backup schema defines and Arc import uses for Arc's built-in
icon names, so the names after `symbol:` come from more than one vocabulary. Each product maps the
names it knows to a glyph it has and shows a neutral glyph for the rest; the Mac app can draw an SF
Symbol name directly. The exporter offers these 24, but any name is passed through:

`briefcase`, `building.2`, `desktopcomputer`, `laptopcomputer`,
`chevron.left.forwardslash.chevron.right`, `terminal`, `sparkles`, `brain.head.profile`,
`lightbulb`, `gamecontroller`, `beach.umbrella`, `cup.and.saucer`, `music.note`, `film`,
`paintpalette`, `camera`, `house`, `book`, `graduationcap`, `cart`, `airplane`, `dumbbell`, `leaf`,
`heart`.

### Addresses and titles

The rules of Arc import (`../arc/FORMAT.md`, "Tabs"), applied to every pin:

- The address is `url` with surrounding white space removed. Only an address that begins with
  `http://` or `https://`, compared without regard to case, is imported. Any other pin, and one
  with no address, is **skipped and counted** under `other`.
- A user name and password inside the address are removed; nothing else about it changes.
- The title is `title` with surrounding white space removed, or the cleaned address if that leaves
  nothing. `customTitle` is always null: the export has one name for a pin.

### Favorites

The pins in `everySpace` are shown by every Space of their profile. They become Lifeboat favorites,
by the rules of Arc import's favorites:

1. Take them profile by profile, in file order (the first profile is the default one).
2. A favorite whose normalised address (`shared/schema/README.md`) equals an earlier one's, of any
   profile, is dropped and counted under `duplicates`.
3. The first 12 that remain are favorites.
4. Each one after that becomes a pinned tab at the end of the first imported Space of its own
   profile, at the top level; if its profile has no imported Space, at the end of the first imported
   Space of the file. It is dropped and counted under `duplicates` if that Space already pins the
   same normalised address.

`listed` and `folder` on an `everySpace` pin are not read.

### A Space's Pinned zone

In this order, from top to bottom:

1. **The squares.** Every pin of the Space whose `listed` is not exactly `true`, in the order of the
   `pins` list, at the top level. Search shows them as a grid above the list; Lifeboat has one
   favorites grid for all Spaces, so a Space's own squares become its first pinned tabs. `folder` on
   a square is not read.
2. **The folders and rows**, level by level. At each level, first the folders of that level in the
   order of the `folders` list, each followed at once by its contents; then the rows of that level
   (pins whose `listed` is `true`) in the order of the `pins` list. This is how Search draws them:
   folders first.

Which level something is on:

- The folders of a Space are the objects in `folders` that have a non-empty string `id`. If two
  share an id, the first counts and the other is passed over.
- A **live folder** (one whose `feed` is a non-empty string) is **skipped and counted** once under
  `other`. Its `items` are fetched posts, not pins, and are not imported. For everything below it
  is as if it were not in the file.
- A folder is inside the folder its `parent` names. If `parent` is absent or names no folder of the
  Space, it is at the top level. If following `parent` from a folder leads back to that same
  folder, it is at the top level too; folders under it stay under it.
- A row is inside the folder its `folder` names, or at the top level if that is absent or names no
  folder of the Space.
- A folder's name is `name` with surrounding white space removed, or `Untitled Folder`.
- **Empty folders are imported.**
- **Depth.** Lifeboat folders nest at most 3 deep. A folder that would be at level 4 or deeper is
  not created: its contents take its place, in order, inside its level-3 ancestor. There is no
  depth at which the file is refused, so a reader must not recurse once per level without a bound.
- **Duplicates.** Within one Space, a later pinned tab with the same normalised address as an
  earlier one, in the final order, is dropped and counted under `duplicates`.

### What is not imported

- `tabs`: every object in a Space's `tabs` list is **counted** under `openTabs`, whatever its
  address, and none is imported. `groups` are not imported and not counted.
- A Space's gradient beyond its first colour, and everything this page does not name.

### Importing again

The file has no stable id for a Space or a pin, so matching is by name and address, as in Arc
import without Arc ids: a Space by name (case ignored, trimmed); a pinned tab by Space and
normalised address, whatever folder it is in; a folder by Space, parent and name (case ignored); a
favorite by normalised address. What matches is left as it is; what does not is added after what is
there. Importing the same file twice adds nothing the second time.

## Samples

| Sample | What it proves |
| --- | --- |
| `simple.json` | The basic path: one profile, one Space with a palette colour and an icon, 2 shared pins that become favorites, 2 squares, a folder with a row in it, 2 loose rows, 2 open tabs counted. The `pins` list interleaves squares and rows; the result puts squares first, then the folder, then the rows. |
| `colours-and-icons.json` | Every palette index, index 0, an index from a newer version, a negative index; a gradient that wins, one too short to count, one with unreadable entries, one whose first entry is unreadable; icons from the exporter's list, one outside it, an empty one, none. |
| `two-profiles.json` | Favorites profile by profile; a duplicate across profiles; the limit of 12; extras going to the first Space of their own profile, one of them already pinned there; a profile with shared pins and no Space, whose extra goes to the first Space of the file; `searchProfile` on each Space. |
| `nested-folders.json` | Folders 5 deep flattened into the third; `folders` and `pins` in no tree order; folders before rows at every level; an empty folder; a folder with no name; a live folder skipped, with a row that names it; open tabs in a tab group. |
| `addresses.json` | Six pins that are not web addresses, counted under `other`; credentials removed; a title taken from the cleaned address; a duplicate inside a Space; a scheme in capitals; a padded address. |
| `lenient-loose-ends.json` | A hand-edited file: no `version`, an unknown key, entries that are not objects, a profile and a Space with no name, a repeated Space name, missing lists, a folder with a missing parent, two folders that are each other's parent, a repeated folder id, a folder with no id, a row in a missing folder, a `listed` that is not a boolean, a pin with no address, a `colour` that is a string, an `icon` that is a number, a profile with favorites and no Space. |
| `lenient-very-deep-folders.json` | 300 folders one inside the other, written innermost first, one row in each: 3 folders and 300 pinned tabs, the innermost row first. No depth limit, no stack overflow. |
| `damaged-truncated.json` | `simple.json` cut off mid-address. Refused, part `json`. |
| `damaged-other-format.json` | A Lifeboat backup picked by mistake. Refused, part `format`. |
| `damaged-profiles-not-a-list.json` | `profiles` is an object. Refused, part `format`. |
| `damaged-newer-version.json` | `version` 2 with an unknown layout. Refused, part `version`. |
| `damaged-no-spaces.json` | A favorite but no Space. Refused, part `spaces`. |

## The expected-result file

The shape of an Arc import result (`../arc/README.md`) without the Arc-only keys. All keys are
always present.

```json
{
  "description": "What the sample is. Not compared.",
  "counts": { "spaces": 1, "folders": 1, "pinnedTabs": 5, "favorites": 2 },
  "skipped": { "openTabs": 2, "duplicates": 0, "other": 0 },
  "spaces": [
    { "name": "Home", "color": "#33A873", "icon": "symbol:house", "searchProfile": "Personal" }
  ],
  "items": [
    { "space": null, "kind": "favorite", "title": "Example Mail", "customTitle": null,
      "url": "https://mail.example.com/", "folderPath": [] },
    { "space": "Home", "kind": "folder", "title": "Cooking", "customTitle": null,
      "url": null, "folderPath": [] },
    { "space": "Home", "kind": "pin", "title": "Weeknight dinners", "customTitle": null,
      "url": "https://recipes.example.net/collections/weeknight", "folderPath": ["Cooking"] }
  ]
}
```

| Field | Meaning |
| --- | --- |
| `description` | Prose for people. Never compared. |
| `counts` | What the preview shows, with every Space ticked: `spaces`, `folders`, `pinnedTabs`, `favorites`. Each equals the number of entries of that kind in `spaces` and `items`. |
| `skipped` | What the summary reports as not imported: `openTabs`; `duplicates` (favorites or pinned tabs dropped because the same address was already imported in the same place); `other` (pins with no `http` or `https` address, and live folders). |
| `spaces[].name` | A non-empty string, unique in the file. |
| `spaces[].color` | `#RRGGBB` in upper case. |
| `spaces[].icon` | `symbol:` followed by the SF Symbol name, or null. |
| `spaces[].searchProfile` | The name of the profile the Space is in, for the preview. |
| `items` | Every imported item: all favorites first, then each Space's pinned zone from top to bottom, each folder followed at once by its contents. |
| `items[].space` | The Space's `name`, or null for a favorite. |
| `items[].kind` | `favorite`, `pin` or `folder`. |
| `items[].title` | The pin's title or the folder's name. Never empty. |
| `items[].customTitle` | Always null. |
| `items[].url` | The address, trimmed and without credentials. Null for a folder. |
| `items[].folderPath` | The names of the folders the item is inside, outermost first. At most 3 names for a pin and 2 for a folder. |

A refusal, with `part` one of `size`, `json`, `format`, `version`, `spaces`:

```json
{ "description": "Why. Not compared.", "error": { "part": "version" } }
```

## Checking the fixtures themselves

The generator (`search_build.py`), a separately written reference reader (`search_ref.py`) and the
checker (`check_all.py`) are in [`../tools`](../tools/README.md). The checker also recomputes the
colour table from the red, green and blue values above. Change a sample by changing the generator,
then run the checker.
