# Bookmarks file fixtures (X2)

Samples of the bookmarks HTML file that every browser exports (the "Netscape bookmark file"), each
with the exact result a Lifeboat import must produce. The Mac app, the extension and the Windows
app all run every sample and compare with its expected file.

The import puts the file's folders and links into **one Space the user chose**, as folders and
pinned tabs, in file order (`shared/schema/README.md`, "Other imports"). It goes through the same
preview as Arc import, creates no duplicates, and changes nothing when it fails.

Every name, title and address here is invented. Addresses use only the reserved `example.com`,
`example.org` and `example.net` domains. No real bookmarks were used.

This folder is part of the shared contract. Changing a file here changes what all three products
must do.

## How to use it

There is nothing to build. For each `<name>.html`:

1. Read the file as **bytes** (one sample is not UTF-8, one is empty, one has CRLF line ends; the
   `.gitattributes` file here stops git from rewriting them) and import it into an empty Space.
2. Compare the result with `<name>.expected.json`: every field except `description` and
   `exportedBy`.

A sample whose name starts with `damaged-` must be refused, and the refusal must name the part in
`error.part`. Every other sample must import, the `lenient-` ones included.

`into-existing-space.expected.json` has no sample of its own: it describes importing `chrome.html`
into a Space that already holds some pins.

## The format, and how three browsers write it

Nobody maintains a specification. The file is a fragment of 1990s HTML: a `<DL>` list per folder,
a `<DT><H3>` heading for a folder's name, a `<DT><A HREF>` for a link, closing tags mostly left out.

```html
<!DOCTYPE NETSCAPE-Bookmark-file-1>
<META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
<TITLE>Bookmarks</TITLE>
<H1>Bookmarks</H1>
<DL><p>
    <DT><H3 ADD_DATE="1717232500">Work</H3>
    <DL><p>
        <DT><A HREF="https://tracker.example.com/board" ADD_DATE="1717232501">Issue tracker</A>
    </DL><p>
</DL><p>
```

The three samples named after browsers copy each one's own shape. Chrome's and Firefox's were taken
from their public source on 2026-12-05 (Chromium `chrome/browser/bookmarks/bookmark_html_writer.cc`;
Firefox `toolkit/components/places/BookmarkHTMLUtils.sys.mjs`). Safari's writer is not public; its
shape is the one seen in files Safari exports and is the least certain of the three.

| | Chrome (also Edge, Brave, Vivaldi, Opera, Chromium) | Firefox | Safari |
| --- | --- | --- | --- |
| Line ends | CRLF on every system | LF | LF |
| Indent | 4 spaces a level | 4 spaces a level | tabs |
| Before the list | doctype, comment, `META`, `TITLE`, `<H1>Bookmarks</H1>` | the same, plus a second `<meta>` (a Content-Security-Policy, over two lines) and `<H1>Bookmarks Menu</H1>` | doctype, `<HTML>`, `META`, `<Title>` in mixed case, `<H1>Bookmarks</H1>` |
| Outer `<DL>` | yes | yes, closed with `</DL>` and no `<p>` | **none**: the top-level entries follow the `<H1>` directly |
| The toolbar | one folder, `PERSONAL_TOOLBAR_FOLDER="true"`, named "Bookmarks bar" | one folder, `PERSONAL_TOOLBAR_FOLDER="true"`, named "Bookmarks Toolbar" | a folder named "Favorites" with **no marker** |
| Other top-level groups | "Other bookmarks" and "Mobile bookmarks" are not folders in the file: their entries are written straight into the outer list, after the bar | the Bookmarks Menu's entries are straight in the outer list; unsorted bookmarks are a folder with `UNFILED_BOOKMARKS_FOLDER="true"` | "Bookmarks Menu" is a folder, written even when empty; the Reading List is a folder whose heading has `id="com.apple.ReadingList"` |
| Folder attributes | `ADD_DATE`, `LAST_MODIFIED` | `ADD_DATE`, `LAST_MODIFIED` | a bare `FOLDED` |
| Link attributes | `HREF`, `ADD_DATE`, `ICON` (a `data:` address) | `HREF`, `ADD_DATE`, `LAST_MODIFIED`, `ICON_URI`, `ICON`, `SHORTCUTURL`, `POST_DATA`, `LAST_CHARSET`, `TAGS` | `HREF` only |
| Escaping in a title | `&amp; &lt; &gt; &quot; &#39;` | the same five | not known; assume the same |
| Escaping in an address | only `"`, as `&quot;`. A `&` stays a bare `&` | only `"`, as `%22`. A `&` stays a bare `&` | not known |
| Links that are not web pages | whatever was bookmarked: `javascript:`, `file:`, `chrome:` | the same, plus `place:` queries ("Most Visited", "Recent Tags") | whatever was bookmarked |
| Extras | none | `<HR>` separators, with the next entry on the same line; a `<DD>` description after an entry in older versions | none |

Other writers (old Internet Explorer, bookmark managers, Arc, the Search browser, hand-edited
files) vary further: lower-case tags, single-quoted or unquoted attributes, real closing tags, no
doctype, other encodings. The rules below read all of them.

## How a file is read

The rules are written so that a Swift, a TypeScript and a C# reader produce the same result without
an HTML parser. Comparisons of tag and attribute names ignore case. **White space** here means
space, tab, CR, LF, form feed and the no-break space U+00A0.

### 1. Size, encoding, is it a bookmarks file

1. A file longer than 67 108 864 bytes (64 MB) is **refused**, part `size`, before anything else.
2. A leading UTF-8 byte-order mark is passed over. The bytes are decoded as UTF-8. If they are not
   valid UTF-8, they are decoded as ISO-8859-1 instead: each byte is the character with the same
   number. A file is never refused over its encoding, and the `META` line is not consulted
   (`legacy-latin1.html`).
3. The text must contain `NETSCAPE-Bookmark-file-1` or a `<DL` tag. Otherwise it is **refused**,
   part `format`: an ordinary web page, a JSON file, an empty file
   (`damaged-not-a-bookmarks-file.html`, `damaged-chrome-json.html`, `damaged-empty.html`).

A file that passes and holds nothing to import is not refused. The result is empty, and the product
says there is nothing to import.

### 2. The tags that matter

Go through the text from left to right. A tag *named X* is `<X` (or `</X`) followed by white space,
`>` or `/`, so `<ADDRESS>` is not `<A>`. A tag ends at the next `>`.

| Found | Meaning |
| --- | --- |
| `<!--` … `-->` | A comment: passed over whole, links inside it included. A `<!--` with no `-->` after it is ordinary text. |
| `<DL …>` | A list opens. |
| `</DL …>` | The innermost open list closes. With no list open, it is passed over. |
| `<H3 …>` text `</H3>` | A folder heading. |
| `<A …>` text `</A>` | A link. |
| anything else | Passed over: `<DT>`, `<DD>` and the description after it, `<p>`, `<HR>`, `<H1>`, `<META>`, `<TITLE>`, `<HTML>`. |

The text of a heading or link runs to its closing tag. If a `<DT`, `<DL`, `</DL`, `<H3` or `<A` tag
comes first, or the file ends, the text stops there: an element that was never closed is still
read. If the start tag itself has no `>`, the file was cut inside it: reading stops, and that
element is dropped without being counted (`lenient-truncated.html`).

**Attributes** of a start tag are `name=value` pairs, with optional white space around `=`. A value
is in double quotes, in single quotes, or runs to the next white space. A name alone (`FOLDED`) has
an empty value. If a name occurs twice, the first counts. Values have their entities decoded. Only
two attributes are used: `HREF` on a link, and `PERSONAL_TOOLBAR_FOLDER` on a heading.

**Text** is cleaned in this order: remove every tag inside it (`<b>Bold</b>` gives `Bold`); decode
entities; turn every run of white space into one space; trim both ends.

**Entities.** One pass from left to right, so that `&amp;lt;` gives the four characters `&lt;`:

- `&amp;` `&lt;` `&gt;` `&quot;` `&apos;` `&nbsp;`, in any case, give `&` `<` `>` `"` `'` and U+00A0;
- `&#` digits `;` and `&#x` hexadecimal digits `;` (the `x` in either case) give the character with
  that number, if the number is a Unicode scalar value other than 0;
- everything else stays exactly as written: other names (`&eacute;`, `&copy;`), numbers that are
  not characters, an entity with no `;`, a bare `&`.

No other change is made to text. In particular nothing is recomposed or case-folded.

### 3. Folders and links

Keep a stack of open lists and one *pending heading*.

- A **heading** first settles any pending heading (below), then becomes the pending heading.
- A **list opening** gives the pending heading its list: a folder with that name is added to the
  current list and becomes the current list. With no pending heading, the list is anonymous: it
  opens and closes, but its entries belong to the list around it (the outer `<DL>` of a Chrome or
  Firefox file is one).
- A **list closing** settles any pending heading, then closes the innermost open list.
- A **link** settles any pending heading, then is added to the current list.
- At the **end of the file**, any pending heading is settled, and lists still open are closed.
- **Settling** a pending heading that never got a list: it is added to the current list as an empty
  folder.

With no list open, the current list is the top level, which is how a Safari file works.

A folder's name is the heading's cleaned text, or `Untitled Folder` if that is empty.

**The toolbar folder.** A heading whose `PERSONAL_TOOLBAR_FOLDER` value is `true` (in any case)
makes no folder: its list is anonymous, so its entries take its place. The bookmarks bar is what
people use most, and keeping it as a folder would spend one of Lifeboat's three folder levels on a
wrapper. Safari marks nothing, so its "Favorites" stays a folder; so do Firefox's "Other Bookmarks"
and Safari's "Reading List" and "Bookmarks Menu". The user can dissolve a folder afterwards.

### 4. From the tree to the result

Walk the tree from top to bottom, each folder followed at once by its contents.

- **Folders.** Lifeboat folders nest at most 3 deep. A folder that would be at level 4 or deeper is
  not created: its contents take its place, in order, inside its level-3 ancestor. This is the rule
  of Arc import. There is no depth at which a file is refused or cut short, so a reader must not
  recurse once per level without a bound (`lenient-very-deep-folders.html` is 300 deep).
- **Empty folders are imported**, as in Arc import, including a folder left empty because none of
  its links could be taken.
- **Links.** The address is the `HREF` value with white space trimmed. Only an address that begins
  with `http://` or `https://`, compared without regard to case, is taken. A link with any other
  address, an empty one or none is **skipped and counted** under `nonWeb`.
- **Credentials.** A user name and password inside the address are removed, by the textual rule of
  Arc import: from the end of `://`, up to and including the last `@` that comes before the first
  `/`, `?` or `#`. Nothing else about the address changes; it is never normalised for storage.
- **Title.** The link's cleaned text, or the address (after its credentials were removed) if that
  is empty. `customTitle` is always null: a bookmark has one name, and it becomes the title.
- **Duplicates.** The whole file goes into one Space, so a link whose normalised address
  (`shared/schema/README.md`, "Address normalisation") equals that of an earlier link of the file,
  in any folder, is **skipped and counted** under `duplicates`.
- Dates, icons, tags, keywords, descriptions and separators are not imported and not counted.

### 5. Into a Space that already has items

- A link whose normalised address is already pinned anywhere in the chosen Space is not added again,
  and is counted under `duplicates`.
- A folder matches an existing folder with the same parent and the same name, compared without
  regard to case. A matched folder is used as it is; the file's entries for it go inside it, after
  what it already holds.
- Nothing that is already in the Space is changed, moved or renamed.
- So importing the same file twice adds nothing the second time.

Favorites are never touched by this import, and a pin in another Space is not a duplicate.

## Samples

| Sample | What it proves |
| --- | --- |
| `chrome.html` | Chrome's own shape: CRLF, `ADD_DATE`, `ICON`, the marked toolbar folder (not created; its entries come first, at the top), "Other bookmarks" entries straight in the outer list, a title with all five of Chrome's entities, an address with a bare `&`. Nested folders. |
| `firefox.html` | Firefox's own shape: the second `<meta>`, the Bookmarks Menu's entries in the outer list, the marked toolbar folder (not created), the unfiled folder (an ordinary folder), `<HR>` with the next entry on the same line, a `<DD>` description, `TAGS` and `SHORTCUTURL`, two `place:` queries and a `javascript:` bookmarklet counted under `nonWeb`, the outer list closed without `<p>`. |
| `safari.html` | Safari's own shape: tabs, `<HTML>`, no outer list, `FOLDED`, "Favorites" kept as a folder, an empty "Bookmarks Menu", a loose top-level link, the Reading List. |
| `deep-folders.html` | Folders 5 deep: levels 4 and 5 are not created and their links land in the level-3 folder, in order. A branch exactly 3 deep is untouched. |
| `duplicates.html` | The same address again in the same list, in another folder, with `www.`, a closing slash, a fragment and capitals: 4 skipped. Plain `http`, a query and a capital in the path make different addresses. A folder left empty by this is kept. |
| `non-web-links.html` | 13 links that are not web addresses: `javascript:`, `file:`, `place:`, `data:`, `chrome:`, `edge:`, `about:`, `mailto:`, `ftp:`, `feed:`, an empty `HREF`, no `HREF`, no scheme. `HTTPS://` in capitals and a padded `http://` address are taken. |
| `credentials.html` | A user name and password are removed; an `@` in the path or the query is not; the port and the fragment stay; the last `@` of the authority ends the credentials; a missing title becomes the cleaned address; a duplicate is found after cleaning. |
| `entities-and-unicode.html` | Entities in titles and addresses (named, numbered, in capitals, doubled, unknown, unusable, unfinished), and titles in Japanese, Arabic, Greek, German, with emoji, an emoji sequence and a combining accent. Markup inside a title, a title over two lines, no-break spaces, an empty title, a folder with no name. |
| `empty-folders.html` | Every way a folder can be empty: an empty list, no list, only links that cannot be taken, empty inside another folder, two headings in a row, a heading at the very end. All are kept. |
| `lenient-loose-markup.html` | No doctype, lower-case tags, single-quoted and unquoted attributes, spaces around `=`, a commented-out link, `<address>`, a link never closed, the toolbar marker in lower case, closing tags with nothing to close, a link with no `<DT>`, two `HREF`s, lists never closed. |
| `lenient-truncated.html` | `chrome.html` cut off inside a link's address. Everything complete before the cut is imported; the folder that had just been opened comes in empty; the half-written link is dropped and not counted. |
| `lenient-very-deep-folders.html` | 300 folders one inside the other, one link in each: 3 folders and 300 pinned tabs. No depth limit, no stack overflow. |
| `legacy-latin1.html` | Bytes that are not UTF-8 are read as ISO-8859-1, not refused. |
| `damaged-not-a-bookmarks-file.html` | An ordinary web page with links in it. Refused, part `format`. |
| `damaged-chrome-json.html` | Chrome's own `Bookmarks` file, which is JSON. Refused, part `format`. |
| `damaged-empty.html` | Zero bytes. Refused, part `format`. |
| `into-existing-space.expected.json` | `chrome.html` into a Space that already pins three of its addresses (written differently) and has a folder named `work`: 3 duplicates skipped, the folder reused, 2 folders and 9 pinned tabs added. |

A file over 64 MB is refused with part `size`. No such sample is kept: a test makes one by padding
`chrome.html` with spaces to 67 108 865 bytes (refused), and to exactly 67 108 864 bytes (imported,
equal to `chrome.expected.json`).

## The expected-result file

All keys are always present.

```json
{
  "description": "What the sample is. Not compared.",
  "exportedBy": "chrome",
  "counts": { "folders": 1, "pinnedTabs": 2 },
  "skipped": { "duplicates": 0, "nonWeb": 1 },
  "items": [
    { "kind": "pin", "title": "Example News", "customTitle": null,
      "url": "https://news.example.org/", "folderPath": [] },
    { "kind": "folder", "title": "Recipes", "customTitle": null, "url": null, "folderPath": [] },
    { "kind": "pin", "title": "Meal planner", "customTitle": null,
      "url": "https://recipes.example.net/planner?week=current", "folderPath": ["Recipes"] }
  ]
}
```

| Field | Meaning |
| --- | --- |
| `description` | Prose for people. Never compared. |
| `exportedBy` | Whose shape the sample copies: `chrome`, `firefox`, `safari` or `other`. For people; never compared. An importer does not need to know. |
| `counts` | What the preview shows: `folders` and `pinnedTabs` that an import into an empty Space creates. Each equals the number of entries of that kind in `items`. |
| `skipped` | What the summary reports as not imported: `duplicates` (a link whose address was already taken) and `nonWeb` (a link whose address is missing or is not `http` or `https`). |
| `items` | Every imported item, in file order, each folder followed at once by its contents. |
| `items[].kind` | `pin` or `folder`. |
| `items[].title` | The link's name or the folder's name. Never empty. |
| `items[].customTitle` | Always null. Present so that the row has the shape of an Arc import row. |
| `items[].url` | The address, trimmed and without credentials. Null for a folder. |
| `items[].folderPath` | The names of the folders the item is inside, outermost first. At most 3 names for a link and 2 for a folder. |

These rows have no `space` (the user chooses the Space) and no id (a bookmarks file has none).

A refusal, with `part` one of `size`, `format`:

```json
{ "description": "Why. Not compared.", "error": { "part": "format" } }
```

`into-existing-space.expected.json`:

| Field | Meaning |
| --- | --- |
| `sample` | The file to import. |
| `existing` | The chosen Space's pinned zone before the import, as `items[]` rows. A test creates these first. |
| `addedCounts` | `folders` and `pinnedTabs` the import adds. |
| `added` | The rows it adds, in file order. `folderPath` names folders as the file spells them; a path that names an existing folder means that folder. |
| `skipped` | The summary for this import. |

## Checking the fixtures themselves

The generator (`bookmarks_build.py`), a separately written reference reader (`bookmarks_ref.py`) and
the checker (`check_all.py`) are in [`../tools`](../tools/README.md). Change a sample by changing the
generator, then run the checker.
