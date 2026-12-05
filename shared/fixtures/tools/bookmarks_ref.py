"""Reference reader for Netscape bookmarks files, following shared/fixtures/bookmarks-html/README.md.

It exists to check the fixtures. It reads nothing but the sample, and is written apart from
bookmarks_build.py (which declares the expected results by hand).

import_bookmarks(bytes) -> {"counts", "skipped", "items"} or {"error": {"part": ...}}.
add_to_space(existing rows, imported result) -> (added rows, duplicates) for an import into a Space
that already holds something.
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from arc_ref import importable, normalise, strip_credentials  # noqa: E402

MAX_BYTES = 64 * 1024 * 1024
MAX_DEPTH = 3
SPACE_CHARS = " \t\r\n\f" + chr(0xA0)
NAMED = {"amp": "&", "lt": "<", "gt": ">", "quot": '"', "apos": "'", "nbsp": chr(0xA0)}
STRUCTURAL = ("<dt", "<dl", "</dl", "<h3", "<a")


def decode_entities(text):
    """&amp; &lt; &gt; &quot; &apos; &nbsp; (in any case) and numbered ones, in one pass from left to
    right. The semicolon is required. Anything else stays as written."""
    out, i, n = [], 0, len(text)
    while True:
        j = text.find("&", i)
        if j == -1:
            out.append(text[i:])
            return "".join(out)
        out.append(text[i:j])
        char, end = None, j
        for name, value in NAMED.items():
            if text[j + 1:j + 2 + len(name)].lower() == name + ";":
                char, end = value, j + 2 + len(name)
                break
        if char is None and text[j + 1:j + 2] == "#":
            k = j + 2
            base = 10
            if text[k:k + 1] in ("x", "X"):
                base, k = 16, k + 1
            start = k
            allowed = "0123456789abcdefABCDEF" if base == 16 else "0123456789"
            while k < n and text[k] in allowed:
                k += 1
            if k > start and text[k:k + 1] == ";":
                code = int(text[start:k], base)
                if 0 < code <= 0x10FFFF and not 0xD800 <= code <= 0xDFFF:
                    char, end = chr(code), k + 1
        if char is None:
            out.append("&")
            i = j + 1
        else:
            out.append(char)
            i = end


def clean_text(raw):
    """Markup out, entities decoded, runs of white space made one space, ends trimmed."""
    out, i = [], 0
    while True:
        j = raw.find("<", i)
        if j == -1:
            out.append(raw[i:])
            break
        out.append(raw[i:j])
        k = raw.find(">", j)
        if k == -1:
            break
        i = k + 1
    text = decode_entities("".join(out))
    words, word = [], []
    for ch in text:
        if ch in SPACE_CHARS:
            if word:
                words.append("".join(word))
                word = []
        else:
            word.append(ch)
    if word:
        words.append("".join(word))
    return " ".join(words)


def attributes(tag_body):
    """name=value pairs of a start tag; names lower-cased, first one wins, values entity-decoded."""
    out, i, n = {}, 0, len(tag_body)
    while i < n:
        before = i
        while i < n and (tag_body[i] in SPACE_CHARS or tag_body[i] == "/"):
            i += 1
        start = i
        while i < n and tag_body[i] not in SPACE_CHARS and tag_body[i] not in "=/":
            i += 1
        name = tag_body[start:i].lower()
        while i < n and tag_body[i] in SPACE_CHARS:
            i += 1
        value = None
        if i < n and tag_body[i] == "=":
            i += 1
            while i < n and tag_body[i] in SPACE_CHARS:
                i += 1
            if i < n and tag_body[i] in "\"'":
                quote = tag_body[i]
                close = tag_body.find(quote, i + 1)
                close = n if close == -1 else close
                value = tag_body[i + 1:close]
                i = close + 1
            else:
                start = i
                while i < n and tag_body[i] not in SPACE_CHARS:
                    i += 1
                value = tag_body[start:i]
        if name and name not in out:
            out[name] = decode_entities(value) if value is not None else ""
        if i == before:                        # a stray character: step over it
            i += 1
    return out


def tokens(text):
    """Yields ("open",) ("close",) ("folder", title, attrs) ("link", title, attrs), in file order."""
    low = text.lower()
    n, i = len(text), 0

    def is_tag(at, name):
        after = at + len(name)
        return low.startswith(name, at) and (after >= n or low[after] in SPACE_CHARS or low[after] in ">/")

    while True:
        i = low.find("<", i)
        if i == -1:
            return
        if low.startswith("<!--", i):
            end = low.find("-->", i + 4)
            if end != -1:                      # a comment that never ends is ordinary text
                i = end + 3
                continue
            i += 4
            continue
        if is_tag(i, "</dl"):
            yield ("close",)
        elif is_tag(i, "<dl"):
            yield ("open",)
        elif is_tag(i, "<h3") or is_tag(i, "<a"):
            name = "h3" if is_tag(i, "<h3") else "a"
            gt = low.find(">", i)
            if gt == -1:                       # the start tag itself is cut off: nothing to read
                return
            attrs = attributes(text[i + 1 + len(name):gt])
            stop = n
            closing = low.find("</" + name, gt + 1)
            while closing != -1 and not is_tag(closing, "</" + name):
                closing = low.find("</" + name, closing + 1)
            if closing != -1:
                stop = closing
            for other in STRUCTURAL:           # an element left open ends where the next entry begins
                at = low.find(other, gt + 1)
                while at != -1 and at < stop and not is_tag(at, other):
                    at = low.find(other, at + 1)
                if at != -1 and at < stop:
                    stop = at
            title = clean_text(text[gt + 1:stop])
            yield ("folder" if name == "h3" else "link", title, attrs)
            i = stop
            if stop == closing:
                after = low.find(">", closing)
                i = n if after == -1 else after + 1
            continue
        i += 1


class Refuse(Exception):
    def __init__(self, part):
        self.part = part


def import_bookmarks(raw):
    try:
        return _import(raw)
    except Refuse as r:
        return {"error": {"part": r.part}}


def _import(raw):
    if len(raw) > MAX_BYTES:
        raise Refuse("size")
    if raw.startswith(b"\xef\xbb\xbf"):
        raw = raw[3:]
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        text = raw.decode("iso-8859-1")        # an old export: every byte is the character of that number
    low = text.lower()
    if "netscape-bookmark-file-1" not in low and not any(
            low.startswith("<dl", m) and (m + 3 >= len(low) or low[m + 3] in SPACE_CHARS or low[m + 3] in ">/")
            for m in _finds(low, "<dl")):
        raise Refuse("format")

    # --- the tree: folders are {"title", "children"}; links are {"title", "href"} ---
    root = []
    stack = []                 # the open lists, innermost last
    pending = None             # a heading waiting for its list: (title, lifted)

    def here():
        return stack[-1] if stack else root

    def flush():
        nonlocal pending
        if pending is not None and not pending[1]:
            here().append({"title": pending[0], "children": []})
        pending = None

    for tok in tokens(text):
        if tok[0] == "folder":
            flush()
            lifted = tok[2].get("personal_toolbar_folder", "").strip(SPACE_CHARS).lower() == "true"
            pending = (tok[1] or "Untitled Folder", lifted)
        elif tok[0] == "open":
            if pending is None or pending[1]:
                stack.append(here())           # no heading, or the toolbar folder: nothing of its own
            else:
                folder = {"title": pending[0], "children": []}
                here().append(folder)
                stack.append(folder["children"])
            pending = None
        elif tok[0] == "close":
            flush()
            if stack:
                stack.pop()
        else:
            flush()
            here().append({"title": tok[1], "href": tok[2].get("href")})
    flush()

    # --- the result: only web addresses, no credentials, 3 levels, each address once ---
    items, seen = [], set()
    skipped = {"duplicates": 0, "nonWeb": 0}
    todo = [(node, []) for node in reversed(root)]          # an explicit stack: depth is no limit
    while todo:
        node, path = todo.pop()
        if "children" in node:
            inner = path
            if len(path) < MAX_DEPTH:
                items.append({"kind": "folder", "title": node["title"], "customTitle": None, "url": None,
                              "folderPath": list(path)})
                inner = path + [node["title"]]
            todo.extend((child, inner) for child in reversed(node["children"]))
            continue
        url = (node["href"] or "").strip(SPACE_CHARS)
        if not url or not importable(url):
            skipped["nonWeb"] += 1
            continue
        url = strip_credentials(url)
        key = normalise(url)
        if key in seen:
            skipped["duplicates"] += 1
            continue
        seen.add(key)
        items.append({"kind": "pin", "title": node["title"] or url, "customTitle": None, "url": url,
                      "folderPath": list(path)})
    return {
        "counts": {"folders": sum(1 for i in items if i["kind"] == "folder"),
                   "pinnedTabs": sum(1 for i in items if i["kind"] == "pin")},
        "skipped": skipped,
        "items": items,
    }


def _finds(text, needle):
    at = text.find(needle)
    while at != -1:
        yield at
        at = text.find(needle, at + 1)


def add_to_space(existing, imported):
    """Import into a Space that already holds 'existing' (rows of the same shape). A pin whose
    normalised address is already pinned anywhere in the Space is not added again; a folder with the
    same parent and the same name (case ignored) is used as it is."""
    pinned = {normalise(r["url"]) for r in existing if r["kind"] == "pin"}
    folders = {(tuple(p.lower() for p in r["folderPath"]), r["title"].lower())
               for r in existing if r["kind"] == "folder"}
    added, duplicates = [], 0
    for row in imported["items"]:
        if row["kind"] == "folder":
            key = (tuple(p.lower() for p in row["folderPath"]), row["title"].lower())
            if key not in folders:
                folders.add(key)
                added.append(row)
        elif normalise(row["url"]) in pinned:
            duplicates += 1
        else:
            pinned.add(normalise(row["url"]))
            added.append(row)
    return added, duplicates


if __name__ == "__main__":
    with open(sys.argv[1], "rb") as f:
        print(json.dumps(import_bookmarks(f.read()), indent=2, ensure_ascii=False))
