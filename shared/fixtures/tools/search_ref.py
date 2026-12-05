"""Reference reader for the "search-spaces" JSON export, following shared/fixtures/search-spaces/README.md.

It exists to check the fixtures. It reads nothing but the sample, and is written apart from
search_build.py (which declares the expected results by hand).

import_search(bytes) -> {"counts", "skipped", "spaces", "items"} or {"error": {"part": ...}}.
"""
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from arc_ref import PALETTE, importable, normalise, strip_credentials  # noqa: E402

MAX_BYTES = 64 * 1024 * 1024
MAX_FAVORITES = 12
MAX_DEPTH = 3
WS = " \t\r\n"
# Index 0 is "no colour". The others are the export's palette, as #RRGGBB.
COLOURS = {1: "#4285F5", 2: "#33A873", 3: "#F59E33", 4: "#E65466", 5: "#9E66E6"}
HEX = re.compile(r"^#[0-9A-Fa-f]{6}$")


class Refuse(Exception):
    def __init__(self, part):
        self.part = part


def is_obj(x):
    return isinstance(x, dict)


def text_of(x):
    return x.strip(WS) if isinstance(x, str) else ""


def objects(x):
    return [el for el in x if is_obj(el)] if isinstance(x, list) else []


def whole_number(x):
    return isinstance(x, (int, float)) and not isinstance(x, bool) and float(x) == int(x)


def import_search(raw):
    try:
        return _import(raw)
    except Refuse as r:
        return {"error": {"part": r.part}}


def colour_of(space, position):
    gradient = space.get("gradient")
    if is_obj(gradient) and isinstance(gradient.get("colours"), list):
        readable = [c for c in gradient["colours"] if isinstance(c, str) and HEX.match(c)]
        if len(readable) >= 2:
            return readable[0].upper()
    index = space.get("colour")
    if whole_number(index) and int(index) in COLOURS:
        return COLOURS[int(index)]
    return PALETTE[position % len(PALETTE)]


def link_of(entry, skipped):
    """A pin or favorite from {title, url}; None (and counted under other) if it is not a web address."""
    url = text_of(entry.get("url"))
    if not url or not importable(url):
        skipped["other"] += 1
        return None
    url = strip_credentials(url)
    return {"title": text_of(entry.get("title")) or url, "url": url}


def pinned_zone(space, skipped):
    """The Space's pinned zone, top to bottom, as (kind, title, url, folderPath): squares first, then
    level by level the folders and after them the rows. No recursion: folders may nest to any depth."""
    folders, live = {}, set()
    for f in objects(space.get("folders")):
        fid = f.get("id")
        if not isinstance(fid, str) or fid == "" or fid in folders or fid in live:
            continue
        if text_of(f.get("feed")):
            live.add(fid)
            skipped["other"] += 1
            continue
        folders[fid] = f

    def parent_of(fid):
        p = folders[fid].get("parent")
        if not isinstance(p, str) or p not in folders:
            return None
        cur, steps = p, 0                      # a folder on a loop of parents sits at the top
        while cur is not None and steps <= len(folders):
            if cur == fid:
                return None
            nxt = folders[cur].get("parent")
            cur = nxt if isinstance(nxt, str) and nxt in folders else None
            steps += 1
        return p

    inside = {}                                 # parent id (None: the top level) -> folder ids, in list order
    for fid in folders:
        inside.setdefault(parent_of(fid), []).append(fid)
    squares, rows = [], {}
    for p in objects(space.get("pins")):
        node = link_of(p, skipped)
        if node is None:
            continue
        if p.get("listed") is True:
            where = p.get("folder")
            rows.setdefault(where if isinstance(where, str) and where in folders else None, []).append(node)
        else:
            squares.append(node)

    out = [("pin", n["title"], n["url"], []) for n in squares]
    stack = [[None, [], 0]]                     # the folder being written, the path inside it, next child
    while stack:
        frame = stack[-1]
        parent, path, i = frame
        below = inside.get(parent, [])
        if i < len(below):
            frame[2] += 1
            title = text_of(folders[below[i]].get("name")) or "Untitled Folder"
            if len(path) >= MAX_DEPTH:          # too deep: not created, its contents take its place
                stack.append([below[i], path, 0])
            else:
                out.append(("folder", title, None, path))
                stack.append([below[i], path + [title], 0])
        else:
            out.extend(("pin", n["title"], n["url"], path) for n in rows.get(parent, []))
            stack.pop()
    return out


def _import(raw):
    if len(raw) > MAX_BYTES:
        raise Refuse("size")
    try:
        text = raw.decode("utf-8")
        if text.startswith(chr(0xFEFF)):
            text = text[1:]
        root = json.loads(text)
    except (UnicodeDecodeError, ValueError, RecursionError):
        raise Refuse("json")
    if not is_obj(root) or root.get("format") != "search-spaces":
        raise Refuse("format")
    version = root.get("version")
    if isinstance(version, (int, float)) and not isinstance(version, bool) and version > 1:
        raise Refuse("version")
    if not isinstance(root.get("profiles"), list):
        raise Refuse("format")
    profiles = objects(root["profiles"])

    skipped = {"openTabs": 0, "duplicates": 0, "other": 0}
    found = []                                  # (profile index, Space object)
    profile_names = []
    for n, prof in enumerate(profiles):
        profile_names.append(text_of(prof.get("name")) or "Profile %d" % (n + 1))
        for sp in objects(prof.get("spaces")):
            found.append((n, sp))
    if not found:
        raise Refuse("spaces")

    # favorites: each profile's "every Space" pins, profile by profile
    favorites = []
    for n, prof in enumerate(profiles):
        for entry in objects(prof.get("everySpace")):
            node = link_of(entry, skipped)
            if node:
                favorites.append(dict(node, profile=n))

    out_spaces, taken, trees = [], set(), []
    for pos, (n, sp) in enumerate(found):
        name = text_of(sp.get("name")) or "Space %d" % (pos + 1)
        base, k = name, 2
        while name.lower() in taken:
            name = "%s %d" % (base, k)
            k += 1
        taken.add(name.lower())
        icon = text_of(sp.get("icon"))
        out_spaces.append({"name": name, "color": colour_of(sp, pos), "icon": "symbol:" + icon if icon else None,
                           "searchProfile": profile_names[n]})
        trees.append(pinned_zone(sp, skipped))
        skipped["openTabs"] += len(objects(sp.get("tabs")))

    items, seen, extras = [], set(), {}
    for node in favorites:
        key = normalise(node["url"])
        if key in seen:
            skipped["duplicates"] += 1
            continue
        seen.add(key)
        if len(items) < MAX_FAVORITES:
            items.append({"space": None, "kind": "favorite", "title": node["title"], "customTitle": None,
                          "url": node["url"], "folderPath": []})
        else:
            target = next((pos for pos, (n, _) in enumerate(found) if n == node["profile"]), 0)
            extras.setdefault(target, []).append(("pin", node["title"], node["url"], []))

    for pos, zone in enumerate(trees):
        name = out_spaces[pos]["name"]
        seen_here = set()
        for kind, title, url, path in zone + extras.get(pos, []):
            if kind == "pin":
                key = normalise(url)
                if key in seen_here:
                    skipped["duplicates"] += 1
                    continue
                seen_here.add(key)
            items.append({"space": name, "kind": kind, "title": title, "customTitle": None,
                          "url": url, "folderPath": list(path)})

    return {
        "counts": {"spaces": len(out_spaces),
                   "folders": sum(1 for i in items if i["kind"] == "folder"),
                   "pinnedTabs": sum(1 for i in items if i["kind"] == "pin"),
                   "favorites": sum(1 for i in items if i["kind"] == "favorite")},
        "skipped": skipped,
        "spaces": out_spaces,
        "items": items,
    }


if __name__ == "__main__":
    with open(sys.argv[1], "rb") as f:
        print(json.dumps(import_search(f.read()), indent=2, ensure_ascii=False))
