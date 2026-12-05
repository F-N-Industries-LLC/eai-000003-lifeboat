# Shared contract

Everything in `shared/` is the contract between the three products: the Mac app (`apple/`), the browser extension (`extension/`) and the Windows app (`windows/`). Each product's test suite loads these files directly. A change here is a change to all three.

## Files

| File | What it fixes |
| --- | --- |
| `schema/backup.schema.json` | The backup and transfer file (build document F9), version 1 |
| `schema/pairing-protocol.md` | Messages between an app and the extension over native messaging (E6) |
| `fixtures/routing/routing-table.json` | Link routing: rules, cases and the expected destination of each |
| `fixtures/routing/rule-hosts.json` | Host rules: what a typed host is saved as, and which addresses a saved or older stored value matches |
| `fixtures/routing/regex-portability.json` | Regex rules that get the portability warning |
| `fixtures/arc/*.json` | Arc sidebar samples, each with an `*.expected.json` import result |
| `fixtures/backup/*.json` | Backup files: valid, older, newer and damaged |

## Backup file rules

- File name: `Lifeboat-YYYY-MM-DD.lifeboat.json`. UTF-8, no byte-order mark.
- `version` greater than the reader's: refuse, change nothing, and say "This file was made by a newer version of Lifeboat. Update Lifeboat and try again."
- `version` lower than the reader's: upgrade in memory, then import.
- Unknown properties are kept on round trip where the product can keep them, and never cause a refusal.
- Ids are lowercase UUIDs. Times are ISO 8601 in UTC with a trailing `Z` and no fractional seconds required (readers accept fractional seconds).
- The archive is written only when the user asks for it.

### Import: Replace

The file's Spaces, items, rules, fallback, Boosts and settings replace the device's. The device's archive is kept, and the file's archive entries (if any) are added to it, skipping ids already present. `settings.settingsUpdatedAt` is taken from the file as it is (and is absent when the file has none): an import stamps no setting and no record. With Merge, a setting taken from the file keeps the file's stamp.

### Import: Merge

Records are matched in this order, and a matched pair becomes one record:

1. Same `id`.
2. Space: same `name`, compared case-insensitively after trimming.
3. Item with an address (`favorite`, `pin`, `splitPair`): same `kind`, same matched Space, and same normalised `url` (and `secondUrl` for a split pair). A favorite matches a favorite by normalised `url` alone.
4. Folder: same matched Space, same matched parent, same `title` compared case-insensitively.
5. Rule: same `matchType`, `matchValue`, `sourceApp`, `destinationKind` and (after mapping Space ids) `destinationValue`.
6. Boost: same `site`.

For a matched pair, the record with the later `updatedAt` wins field by field as a whole record (a missing `updatedAt` counts as the oldest). The device's `id` is kept, and references in the file to the other id are rewritten. Unmatched records are added after the existing ones in their zone. Settings in the file win only for keys the device has never changed from the default. Nothing on the device is deleted by a Merge, except ids listed in `tombstones` whose `deletedAt` is later than the device record's `updatedAt`; the open tabs of a Space deleted this way are archived first.

### Address normalisation (used for matching only, never for storage)

Lowercase the scheme and host. Drop a leading `www.`. Drop the fragment. Drop a trailing `/` from the path. Keep the query as it is. `http` and `https` are different addresses.

## Routing rules (F6)

Input: an address string, an optional source app (identifier and/or display name), the ordered rules, the list of existing Space ids and the fallback. Output: the first matching rule's destination, or the fallback.

1. Sort rules by `order`, ascending. Skip rules with `enabled: false`.
2. Skip a rule whose destination is a Space that no longer exists.
3. If the rule has a `sourceApp`, it matches only when the link's source app is known and equals it, compared case-insensitively against both the source's identifier and its display name.
4. If `matchValue` is empty, the address part matches (this is only allowed together with a `sourceApp`; a rule with neither never matches).
5. Otherwise the address part is tested by `matchType`:
   - `contains`: the full address contains the value, case-insensitively.
   - `startsWith`: if the value contains `://`, the full address starts with it, case-insensitively. If not, the address with its scheme, `://` and a leading `www.` removed starts with the value (also with a leading `www.` removed), case-insensitively.
   - `hostIs`: the address's host equals the value, case-insensitively, ignoring a leading `www.` on both.
   - Hosts (for `hostIs` and `hostEndsWith`) are compared in the URL standard's ASCII serialization: lowercased, labels beyond ASCII converted with IDNA ToASCII (Punycode, so `café.example` is `xn--caf-dma.example`), IPv6 literals in brackets, never a port. The rule's value is put through the same conversion before comparing, whenever it was saved.
   - `hostEndsWith`: after removing a leading `.` from the value, the host equals the value or ends with `.` + value, case-insensitively. `notexample.com` does not end with `example.com`.
   - `regex`: the pattern, compiled case-insensitively, finds a match anywhere in the full address. A pattern that does not compile never matches and is flagged in settings. Stay within the syntax shared by ECMAScript, NSRegularExpression and .NET. `\w`, `\W`, `\d`, `\D`, `\b` and `\B` match only ASCII characters in the extension but Unicode characters on Mac and Windows; for portable rules use explicit ASCII classes such as `[A-Za-z0-9_]` and `[0-9]`. Every product shows a warning beside a regex rule that uses one of these six escapes; the warning never stops the rule from being saved or from matching (cases: `shared/fixtures/routing/regex-portability.json`). Special case foldings (`ſ`, the Kelvin sign) may also differ.
6. An address whose host cannot be parsed never matches `hostIs` or `hostEndsWith`.
7. The first rule that matches wins. With no match the result is the fallback: `miniWindow` (default) or `activeSpace`.

8. The fallback applies only to links that arrive from other apps. A tab that a page opens inside the browser is routed only when a rule matches it; with no match it stays where it opened. An archive restore is routed by a matching rule; with no match it reopens in the entry's own Space, and if that Space no longer exists, or the entry had none, in the active Space (never by the fallback).
9. When a rule is saved, the value of a `hostIs` or `hostEndsWith` rule is normalised: a scheme, a path (with any query and fragment), user info (`name:password@`), a port (`:8443`; an IPv6 literal keeps its brackets, `[::1]:8080` becomes `[::1]`), a leading `*.` and a leading `www.` are removed and the rest is lowercased and written in the ASCII form of item 5, so `https://www.Example.com:8443/x`, `example.com` and `*.example.com` are all stored as `example.com`. Matching itself is unchanged. Cases: `shared/fixtures/routing/rule-hosts.json`.

Products that cannot honour a destination degrade in plain sight: the extension offers no `browser` destination and no `sourceApp` match, and applies a `profile` destination only when it is running in that profile; no product offers a Safari profile.

## Archive periods

`12h` = 43 200 s, `24h` = 86 400 s, `7d` = 604 800 s, `30d` = 2 592 000 s, `never` = no auto-archive. A tab is due when `now - lastViewed >= period`. Never archived: tabs linked to a favorite or pinned item, and the active tab of each window. The archive entry is written before the tab is closed; if the close fails the entry is removed.

Additions (build document X7): the idle clock is wall-clock time, so it keeps running while Lifeboat and the browser are quit; a tab known to be playing audio is not due; the two tabs of a split pair are due only when both are, and are archived together.

## Fuzzy matching (command bar, F7)

Products need not rank identically, but all must satisfy: every whitespace-separated word of the query must appear as a case-insensitive subsequence of the title or of the address; a query that is a subsequence in order ("q3 bud" in "Q3 budget") must rank that item above items that only match scattered letters; an exact substring ranks above a scattered subsequence; a match at a word start ranks above one mid-word.

Typing mistakes (build document X6): when a query word of four or more letters is not a subsequence of the title or address, it still matches if one edit (one letter wrong, missing, extra, or two neighbours swapped) makes it a substring of the title or address at a word start. Such a match ranks below every exact match. A command is run by Return only when the whole query equals its title or one of its aliases, ignoring case; a partial or misspelt match only offers it in the list.

## Other imports (build document X2)

- `fixtures/bookmarks-html/`: Netscape bookmarks files, the format every browser exports, each with an expected result. Folders become folders (flattened into the third level when deeper), links become pins, in file order, inside the Space the user chose. Only http and https links are taken; credentials inside an address are removed; a link already pinned in that Space (normalised address) is not added again.
- `fixtures/search-spaces/`: the `search-spaces` JSON export of the Search browser, each with an expected result. Its "every Space" pins become favorites, a Space's listed pins and folders become its Pinned zone, and its open tabs are not imported.

## The `lifeboat://` scheme (build document X4)

`lifeboat://open?url=<percent-encoded http or https address>&space=<name or id>&browser=<browserId>&profile=<directory>&mini=1`, `lifeboat://space/<name or id>`, `lifeboat://command/<command id>`. Every parameter but `url` is optional. Only these commands may be run this way: commandBar.open, sidebar.toggle, sidebar.toggleCompact, space.next, space.previous, space.switch1 to space.switch9, miniWindow.new, archive.open, settings.open, tab.showRecent, help.guide. Anything else, an address that is not http or https, or an unknown Space is refused without side effects. A link opened this way goes straight to the named destination and is not passed through the routing rules.
