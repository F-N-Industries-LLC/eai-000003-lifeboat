# Backup fixtures (F9)

Backup and transfer files for testing export, import and Merge. The Mac app, the extension and the
Windows app all load these files and must agree on every result. The format is fixed by
`shared/schema/backup.schema.json`, and the rules by `shared/schema/README.md` ("Backup file rules").

Every name, title and address here is invented. Addresses use only the reserved `example.com`,
`example.org` and `example.net` domains.

This folder is part of the shared contract. Changing a file here changes what all three products
must do.

## How to use it

There is nothing to build.

- A backup file is a file whose name ends in `.lifeboat.json`. The two other JSON files,
  `expected-results.json` and `merge.expected.json`, are expectations, not backups, so do not treat
  every `*.json` in this folder as a backup.
- For each backup file, `expected-results.json` says whether a reader accepts or refuses it, and why.
- For Merge, put the contents of `merge-device.lifeboat.json` on an empty device (importing it with
  Replace does that), import `merge-incoming.lifeboat.json` with Merge, and compare the device with
  `merge.expected.json`.

## Files

| File | What it proves |
| --- | --- |
| `valid-v1.lifeboat.json` | A full version 1 file reads and writes back without loss. 4 Spaces across Chrome and Safari, one of them on a Chrome profile; 3 favorites; 13 pins; folders nested 3 deep; a split pair; a custom title, item icons, a collapsed folder and a pin with Peek turned off; 7 routing rules covering every match type and every destination kind, one rule that matches on the source app alone, and one turned off; the `miniWindow` fallback; 2 Boosts, one with JavaScript that is turned on in the file; every setting, with shortcuts and modules; one tombstone. Items and rules are deliberately not written in display order, and one `order` is `1.5`, so a reader has to sort by `order`. |
| `valid-v1-with-archive.lifeboat.json` | A file written with "include the archive". 6 archive entries covering every `reason`, an entry whose Space is not in the file (kept readable by `spaceName`), an entry with no Space, an entry with no browser, and a time with fractional seconds. No `boosts` and no `tombstones` key, which is allowed. A Space on Brave with a profile. The `activeSpace` fallback. `archiveRetentionDays` is null (forever). |
| `valid-v1-unknown-properties.lifeboat.json` | Unknown properties never cause a refusal: there is one at the top level, one each on a Space, an item, a rule, a Boost and a tombstone, and one each in `app`, `routingFallback`, `settings`, `shortcuts` and `modules`. The home browser `orion` is one no product knows; it is still a valid id. A product that can keep unknown properties writes them back. |
| `newer-version.lifeboat.json` | `version` 99, otherwise an ordinary file. Refused with the message in `expected-results.json`. Nothing on the device changes. |
| `newer-version-other-shape.lifeboat.json` | `version` 99 with a layout version 1 cannot read. The answer must still be "made by a newer version", not "damaged", so the version is checked before the shape. |
| `damaged-truncated.lifeboat.json` | `valid-v1.lifeboat.json` cut off mid-address. Not JSON. Refused. |
| `damaged-wrong-format.lifeboat.json` | Well-formed and complete, but `format` is `lifeboat-boost`. Refused: it is not a backup. |
| `damaged-wrong-shape.lifeboat.json` | The right `format` and `version`, but `spaces` is an object and `items` is missing. Refused. |
| `damaged-dangling-space.lifeboat.json` | Valid against the schema, but the pin "Lost pin" names a Space that is not in the file. The schema cannot express this, so a reader checks it itself. Refused; the two good items are not imported either. |
| `merge-device.lifeboat.json` | What the device holds before the Merge. |
| `merge-incoming.lifeboat.json` | The file imported with Merge. |
| `merge.expected.json` | What the device holds afterwards. |
| `paired-revive.json` | Paired sync (Merge matching by id) where one side deleted a Space and the other later changed something in it: six cases, both directions, with the ids that must exist and be tombstoned afterwards. Not a backup file: each case holds a `device` and an `incoming` document. |
| `expected-results.json` | The verdict for every backup file above. |

The schema's lowest version is 1, so there is no file from an older version here. The first product
to raise the version adds one, with the upgrade it expects.

## `expected-results.json`

```json
{
  "description": "…",
  "newerVersionMessage": "This file was made by a newer version of Lifeboat. Update Lifeboat and try again.",
  "files": [
    { "file": "valid-v1.lifeboat.json", "schemaValid": true, "result": "ok", "reason": null,
      "counts": { "spaces": 4, "favorites": 3, "pins": 13, "folders": 4, "splitPairs": 1,
                  "rules": 7, "boosts": 2, "archive": 0, "tombstones": 1 },
      "javascriptTurnedOff": ["video.example.net"] },
    { "file": "newer-version.lifeboat.json", "schemaValid": true, "result": "refused",
      "reason": "newerVersion", "counts": null, "javascriptTurnedOff": null }
  ]
}
```

| Field | Meaning |
| --- | --- |
| `newerVersionMessage` | The exact words shown for a file from a newer version. |
| `files[].file` | The backup file's name. Every `.lifeboat.json` file in this folder is listed once. |
| `files[].schemaValid` | Whether the file validates against `backup.schema.json`. Null when it is not JSON. This is information for whoever maintains the fixtures; a reader's verdict is `result`. |
| `files[].result` | `ok`: the file can be previewed and imported. `refused`: the import stops and nothing on the device changes. |
| `files[].reason` | Null when `result` is `ok`. Otherwise one of the five names below. |
| `files[].counts` | For an `ok` file, the number of records of each kind in it: `spaces`, `favorites`, `pins`, `folders`, `splitPairs`, `rules`, `boosts`, `archive`, `tombstones`. Null for a refused file. |
| `files[].javascriptTurnedOff` | For an `ok` file, the `site` of each Boost stored with `javascriptEnabled: true`, in file order. After an import, each of these Boosts has `javascriptEnabled: false` (the schema: "Always false on a Boost that has just been imported"). The JavaScript text itself is kept. Null for a refused file. |

A reader tests in this order and stops at the first that applies:

| Reason | When |
| --- | --- |
| `notJson` | The bytes are not a JSON document. |
| `wrongFormat` | The document is not an object, or `format` is not `lifeboat-backup`. |
| `newerVersion` | `version` is a whole number greater than 1. Show `newerVersionMessage`. |
| `wrongShape` | Anything else the schema rejects: a missing required key, a value of the wrong type, an id that is not a lowercase UUID, and so on. |
| `danglingReference` | The file passes the schema, but an item's `spaceId` names no Space in the file, or an item's `parentId` names no folder of the same Space in the file. |

`danglingReference` covers items only. A rule whose destination is a Space that is not in the file
is not damage: `shared/schema/README.md` says such a rule is skipped when routing. An archive entry
may also name a Space that is gone.

## The Merge trio

The two files are small enough to check by hand. Times are all in November 2026, written below as
"the 10th" and so on; where a tombstone is involved the hour matters and is given.

`shared/schema/README.md` ("Import: Merge") gives the matching rules, numbered 1 to 6. Each line
below names the rule it exercises.

### Spaces

| Device | File | Rule | Result |
| --- | --- | --- | --- |
| Work, the 10th | "Work HQ", **same id**, the 18th, colour `#224499`, archive period `24h` | 1 | One Space. The file's copy is later, so it wins whole: Work HQ, `#224499`, `24h`. |
| Home, the 12th | "  home " (other id), the 5th, colour `#000000`, Chrome, no icon | 2 | One Space, matched by name after trimming and ignoring case. The device's copy is later, so nothing changes. The device's id is kept, and everything in the file that names the file's id now means the device's Home. |
| Reading List, the 1st | (absent) | | Kept. A Merge deletes nothing that the file merely lacks. |
| (absent) | Travel | | Added after the existing Spaces. |

Result: Work HQ, Home, Reading List, Travel.

### Favorites

| Device | File | Rule | Result |
| --- | --- | --- | --- |
| "Example Mail" `https://mail.example.com/`, the 10th | "Mail" `https://WWW.Mail.Example.com/#inbox`, the 4th | 3 | One favorite. Both addresses normalise to `https://mail.example.com`. The device's copy is later and wins. |
| "Team Calendar" | (absent) | | Kept. |
| (absent) | "Music" | | Added after the existing favorites. |

### Work HQ

| Device | File | Rule | Result |
| --- | --- | --- | --- |
| pin "Issue tracker" `…/board`, the 10th | **same id**, the 19th, custom title "Board" | 1 | One pin, now with the custom title "Board". |
| pin "Handbook" `https://docs.example.com/handbook/`, the 8th | pin "Team handbook" `https://docs.example.com/handbook`, the 14th | 3 | One pin, matched by Space and normalised address (the trailing `/`). The file's copy is later and wins whole: the title is "Team handbook" and the stored address is the file's, without the `/`. The device's id is kept. |
| folder "Reading", the 15th | folder "READING", the 5th, collapsed | 4 | One folder, matched by title ignoring case. The device's copy wins: "Reading". |
| pin "Style guide" `…/style` in Reading, the 9th | pin "Style guide (draft)" `…/style#colours` in READING, the 1st | 3 | One pin: an item on both sides appears once. The fragment is dropped for matching. The device's copy wins. |
| folder "Papers" in Reading, the 2nd | folder "papers" in READING, the 16th | 4 | One folder. Its parents matched, so it can match. The file's copy is later and wins: the title becomes "papers". |
| pin "Paper A" `https://papers.example.org/a` in Papers | (absent) | | Kept. |
| (absent) | pin "Paper B" in papers | | Added in the matched folder, after "Paper A". |
| (absent) | pin "Paper A (plain http)" `http://papers.example.org/a` in papers | 3 | Added. `http` and `https` are different addresses, so it does not match "Paper A". |
| pin "Old wiki", the 3rd | tombstone for its id, the 21st at 12:00 | | Deleted. The tombstone is later than the device's copy. |
| pin "Build status", the 22nd at 08:00 | tombstone for its id, the 21st at 12:00 | | Kept. The device changed it after it was deleted elsewhere. |
| split pair "Spec" `https://docs.example.com/spec` + `https://tracker.example.com/board?view=list`, the 11th | split pair "Spec and board" `https://www.docs.example.com/spec/` + `…/board?view=list#top`, no `updatedAt` | 3 | One split pair: both addresses match once normalised. A missing `updatedAt` counts as the oldest, so the device's copy wins. |
| (absent) | pin "Roadmap" | | Added after the existing top-level items. |
| (absent) | pin "Board (list view)" `…/board?view=list` | 3 | Added. The query is kept when normalising, so it does not match the pin "Issue tracker" (`…/board`). It has the same address as the split pair's second half, but a pin never matches a split pair. |

The file also holds a tombstone for an id the device does not have. It has no effect.

Result, top to bottom: Issue tracker (Board), Team handbook, Reading [Style guide, papers [Paper A,
Paper B, Paper A (plain http)]], Build status, Spec, Roadmap, Board (list view).

### Home

| Device | File | Rule | Result |
| --- | --- | --- | --- |
| pin "Recipes" `https://recipes.example.net/`, the 10th | pin "Recipes" `https://recipes.example.net` in "  home ", the 1st | 2, 3 | One pin. The Spaces matched by name, so the pins are in the same matched Space. The device's copy wins. |
| folder "Reading", the 10th | folder "Reading", the 20th | 4 | One folder. It matches Home's folder, not the folder of the same name in Work HQ. |
| pin "Novel" in Reading | (absent) | | Kept. |
| (absent) | pin "Poetry" in Reading | | Added after "Novel". |
| (absent) | pin "Issue tracker" `…/board` | 3 | Added. The same address is pinned in Work HQ, but a pin matches only within its own Space. |

### Reading List and Travel

"Long read" in Reading List has no `updatedAt` and no counterpart; it is kept. Travel is new, so
everything in it is added: the folder "Reading" (a third folder of that name, in a third Space), the
pin "Lisbon guide" inside it, and the pin "Bookings".

### Rules

| Device | File | Rule | Result |
| --- | --- | --- | --- |
| `hostIs tracker.example.com` to Work, on, the 10th | **same id**, off, the 1st | 1 | One rule. The device's copy wins: still on. |
| `contains recipes` to Home, on, the 10th | `contains recipes` to "  home " (the file's id), off, the 20th | 5 | One rule. The destination is compared after the file's Space id is mapped to the device's. The file's copy is later and wins: off. The device's rule id is kept and the destination is the device's Home. |
| `hostEndsWith example.org` to Safari, the 4th | tombstone for its id, the 21st | | Deleted. |
| (absent) | `startsWith https://stays.example.net/bookings` to Travel | | Added after the existing rules. Its destination is the Travel Space that this Merge added. |
| (absent) | from `com.tinyspeck.slackmacgap`, no address part, to profile `chrome:Profile 1` | | Added. |
| (absent) | `hostIs tracker.example.com` from `Mail` to Work | 5 | Added. It differs from the first rule in `sourceApp`, so it is another rule. |

### Boosts

| Device | File | Rule | Result |
| --- | --- | --- | --- |
| `news.example.org`, on, tint `#FFCC00`, the 10th | `news.example.org`, off, tint `#00CCFF`, the 19th | 6 | One Boost. The file's copy wins. |
| `video.example.net`, on, the 18th | `video.example.net`, off, the 1st | 6 | One Boost. The device's copy wins: still on. |
| (absent) | `forum.example.org` with JavaScript turned on | | Added, with `javascriptEnabled` false: a Boost that has just been imported never arrives with its JavaScript running. |

### Settings and fallback

"Settings in the file win only for keys the device has never changed from the default." In this
trio, a key present in the device file's `settings` is one the device has changed, and its value
differs from the default; a key absent from it has never been changed.

| Key | Device | File | Result |
| --- | --- | --- | --- |
| `appearance` | `dark` | `light` | `dark`. The device changed it. |
| `sidebarMode`, `connectedBrowsers`, `modules` | set | (absent) | Kept. |
| `compactSidebar` | (never changed) | `true` | `true` |
| `miniWindowIdleHours` | (never changed) | `12` | `12` |
| `shortcuts` | (never changed) | one shortcut | The file's. |

The fallback is `miniWindow` on both sides.

## `merge.expected.json`

Records are listed by content, in their final order. Ids made up during the Merge are not checked.

```json
{
  "description": "…",
  "spaces":  [ { "deviceId": "dddddddd-0001-4000-8000-000000000001", "name": "Work HQ", "color": "#224499",
                 "icon": "symbol:briefcase", "homeBrowser": "chrome", "profile": "Profile 1",
                 "profileName": "Company", "archivePeriod": "24h" } ],
  "items":   [ { "deviceId": null, "space": "Work HQ", "kind": "pin", "title": "Paper B",
                 "customTitle": null, "url": "https://papers.example.org/b", "secondUrl": null,
                 "folderPath": ["Reading", "papers"] } ],
  "rules":   [ { "deviceId": null, "matchType": "startsWith", "matchValue": "https://stays.example.net/bookings",
                 "sourceApp": null, "destinationKind": "space", "destinationSpace": "Travel",
                 "destinationValue": null, "enabled": true } ],
  "boosts":  [ { "deviceId": null, "site": "forum.example.org", "enabled": true, "tint": null,
                 "css": "", "javascriptEnabled": false } ],
  "routingFallback": { "kind": "miniWindow" },
  "settings": { "appearance": "dark" },
  "deletedDeviceIds": [ "dddddddd-0002-4000-8000-000000000016" ]
}
```

| Field | Meaning |
| --- | --- |
| `deviceId` (on every record) | The id the record must have: the id it had on the device before the Merge. Null for a record added from the file, whose id is not checked. |
| `spaces` | The Spaces sorted by `order`. |
| `items` | Every item: the favorites sorted by `order`; then, for each Space in order, its top-level items sorted by `order`, each folder followed at once by its contents. |
| `items[].space` | The Space's final `name`. Null for a favorite. |
| `items[].kind` | `favorite`, `pin`, `folder` or `splitPair`. |
| `items[].url`, `items[].secondUrl` | The stored addresses, exactly. `url` is null for a folder. `secondUrl` is null for everything but a split pair. |
| `items[].folderPath` | The final titles of the folders the item is inside, outermost first. `[]` at the top level. |
| `rules` | The rules sorted by `order`. |
| `rules[].destinationSpace` | For a `space` destination, the final `name` of the Space the rule's `destinationValue` names; `destinationValue` is then given as null because the id may be new. For any other destination, `destinationSpace` is null and `destinationValue` is the stored value (null for `miniWindow`). |
| `boosts` | The Boosts in stored order: the device's first, then the added ones. Only the fields shown are compared. |
| `settings` | The complete settings object after the Merge. |
| `deletedDeviceIds` | The device records that the Merge deleted, in the order of the file's tombstones. No other device record is gone. |

## What these fixtures leave out

`shared/schema/README.md` does not settle the following, and the trio is built so that no result
depends on them. Whoever settles one should add a fixture for it.

- Two copies of a matched record with the same `updatedAt`, or both without one.
- Whether the winner's `order` and parent move the record. Here every matched pair has the same
  place on both sides.
- A tombstone for a Space or for a folder, and what happens to what is inside it.
- A tombstone on the device for a record that the file still holds.
- Whether `shortcuts` and `modules` merge key by key or as a whole. Here each is on one side only.
- A different `routingFallback` on the two sides.
- The archive under Merge. Neither file has one.
- Two device records that both match one record in the file.
