"""Reference reader for Arc's StorableSidebar.json, following shared/fixtures/arc/FORMAT.md.

It exists to check the fixtures, and reads nothing but the sample itself. It is written apart from
arc_build.py (which declares the expected results by hand), so the two only agree when both follow
FORMAT.md.

import_arc(bytes, boost_folder=None) -> the expected-result shape (without 'description' and
'boostsFolder'). Icons are returned as Arc wrote them; the caller compares them with U+FE0F removed.
"""
import json
import math
import os

PALETTE = ["#3B82F6", "#EF4444", "#F59E0B", "#10B981", "#8B5CF6", "#EC4899", "#14B8A6", "#64748B"]
DEFAULT_SPACE_ID = "thebrowser.company.defaultPersonalSpaceID"
MAX_FAVORITES = 12
MAX_DEPTH = 3                      # Lifeboat folders nest at most 3 deep
MAX_WALK_LEVEL = 64                # folders are entered down to this level; deeper ones are skipped
MAX_BYTES = 64 * 1024 * 1024       # a larger file is refused before it is parsed
WS = " \t\r\n"


class Refuse(Exception):
    def __init__(self, part):
        self.part = part


def is_obj(x):
    return isinstance(x, dict)


def is_num(x):
    return isinstance(x, (int, float)) and not isinstance(x, bool)


def trimmed(x):
    return x.strip(WS) if isinstance(x, str) else ""


def normalise(url):
    """shared/schema/README.md, 'Address normalisation'. Used for matching only."""
    rest, _, _fragment = url.partition("#")
    scheme, sep, after = rest.partition("://")
    if not sep:
        return rest
    cut = len(after)
    for ch in "/?":
        i = after.find(ch)
        if i != -1:
            cut = min(cut, i)
    host, tail = after[:cut].lower(), after[cut:]
    if host.startswith("www."):
        host = host[4:]
    path, q, query = tail.partition("?")
    if path.endswith("/"):
        path = path[:-1]
    return scheme.lower() + "://" + host + path + (q + query)


def strip_credentials(url):
    """Remove 'user:password@' from the authority, changing nothing else."""
    i = url.find("://")
    if i < 0:
        return url
    start = i + 3
    end = len(url)
    for ch in "/?#":
        j = url.find(ch, start)
        if j != -1:
            end = min(end, j)
    at = url.rfind("@", start, end)
    if at == -1:
        return url
    return url[:start] + url[at + 1:]


def profile_name(value):
    """'Default', or the directory of a custom profile (with or without the '_0' wrapper)."""
    custom = value.get("custom") if is_obj(value) else None
    if not is_obj(custom):
        return "Default"
    inner = custom["_0"] if is_obj(custom.get("_0")) else custom
    name = inner.get("directoryBasename")
    return name if isinstance(name, str) and name != "" else "Default"


def importable(url):
    low = url.lower()
    return low.startswith("http://") or low.startswith("https://")


def channel(v):
    v = min(1.0, max(0.0, float(v)))
    return int(math.floor(v * 255 + 0.5))


def colour_of(obj):
    if is_obj(obj) and all(is_num(obj.get(k)) for k in ("red", "green", "blue")):
        return "#%02X%02X%02X" % (channel(obj["red"]), channel(obj["green"]), channel(obj["blue"]))
    return None


def dig(obj, *keys):
    for k in keys:
        if not is_obj(obj):
            return None
        obj = obj.get(k)
    return obj


def space_colour(space, position):
    wt = dig(space, "customInfo", "windowTheme")
    c = colour_of(dig(wt, "primaryColorPalette", "midTone"))
    if c:
        return c
    style = dig(wt, "background", "single", "_0", "style", "color", "_0")
    c = colour_of(dig(style, "blendedSingleColor", "_0", "color"))
    if c:
        return c
    stops = dig(style, "blendedGradient", "_0", "baseColors")
    if isinstance(stops, list):
        for s in stops:
            c = colour_of(s)
            if c:
                return c
    return PALETTE[position % len(PALETTE)]


def space_icon(space):
    it = dig(space, "customInfo", "iconType")
    if not is_obj(it):
        return None
    if isinstance(it.get("emoji_v2"), str) and it["emoji_v2"]:
        return it["emoji_v2"]
    e = it.get("emoji")
    if isinstance(e, int) and not isinstance(e, bool) and 0 < e <= 0x10FFFF and not 0xD800 <= e <= 0xDFFF:
        return chr(e)
    if isinstance(it.get("icon"), str) and it["icon"]:
        return "symbol:" + it["icon"]
    return None


def section_ids(space):
    """(pinned id, unpinned id, every id that follows a label): newContainerIDs first, containerIDs
    for what it lacks."""
    found, mentioned = {}, set()
    for key in ("newContainerIDs", "containerIDs"):
        arr = space.get(key)
        if not isinstance(arr, list):
            continue
        for i in range(len(arr) - 1):
            marker, nxt = arr[i], arr[i + 1]
            for label in ("pinned", "unpinned"):
                if (marker == label or (is_obj(marker) and label in marker)) and isinstance(nxt, str):
                    found.setdefault(label, nxt)
                    mentioned.add(nxt)
    return found.get("pinned"), found.get("unpinned"), mentioned


def import_arc(raw, boost_folder=None):
    try:
        return _import(raw, boost_folder)
    except Refuse as r:
        return {"error": {"part": r.part}}


def count_boosts(folder):
    if not folder or not os.path.isdir(folder):
        return 0
    n = 0
    for name in sorted(os.listdir(folder)):
        sub = os.path.join(folder, name)
        if os.path.isdir(sub) and any(os.path.isfile(os.path.join(sub, f))
                                      for f in ("boost.config.json", "manifest.json")):
            n += 1
    return n


def _import(raw, boost_folder):
    # --- the file -----------------------------------------------------------
    if len(raw) > MAX_BYTES:
        raise Refuse("size")
    try:
        text = raw.decode("utf-8")
        if text.startswith(chr(0xFEFF)):
            text = text[1:]
        root = json.loads(text)
    except (UnicodeDecodeError, ValueError, RecursionError):
        raise Refuse("json")

    # --- the sidebar --------------------------------------------------------
    containers = dig(root, "sidebar", "containers")
    if not isinstance(containers, list):
        raise Refuse("sidebar")

    def usable(c):
        return is_obj(c) and isinstance(c.get("spaces"), list) and isinstance(c.get("items"), list)

    main = None
    for i, c in enumerate(containers):
        if is_obj(c) and "global" in c:
            if i + 1 < len(containers) and usable(containers[i + 1]):
                main = containers[i + 1]
            break
    if main is None:                       # no marker, or nothing usable after it: the most Spaces wins
        best = -1
        for c in containers:
            if usable(c):
                n = sum(1 for el in c["spaces"] if is_obj(el))
                if n > best:
                    main, best = c, n
    if main is None:
        raise Refuse("sidebar")

    # --- items --------------------------------------------------------------
    items, order = {}, []
    for el in main["items"]:
        if is_obj(el) and isinstance(el.get("id"), str) and el["id"] not in items:
            items[el["id"]] = el
            order.append(el["id"])

    def parent_of(iid):
        p = items[iid].get("parentID")
        return p if isinstance(p, str) else None

    by_parent = {}
    for iid in order:
        p = parent_of(iid)
        if p is not None:
            by_parent.setdefault(p, []).append(iid)

    # --- spaces -------------------------------------------------------------
    spaces = [el for el in main["spaces"] if is_obj(el)]
    if not spaces:
        raise Refuse("spaces")
    sections, known_sections = [], set()
    for sp in spaces:
        pinned, unpinned, mentioned = section_ids(sp)
        sections.append((pinned, unpinned))
        known_sections |= mentioned
    profiles = [profile_name(sp.get("profile")) for sp in spaces]

    # --- favorites roots, each with the profile written just before it ------
    top = main.get("topAppsContainerIDs")
    fav_roots = []                                   # (root id, profile), in file order
    if isinstance(top, list):
        for i, el in enumerate(top):
            if isinstance(el, str) and all(el != r for r, _ in fav_roots):
                before = top[i - 1] if i > 0 else None
                fav_roots.append((el, profile_name(before) if is_obj(before) else "Default"))
    known_sections |= {r for r, _ in fav_roots}
    profile_order = ["Default"]
    for _, prof in fav_roots:
        if prof not in profile_order:
            profile_order.append(prof)

    # --- walking ------------------------------------------------------------
    visited = set()
    skipped = {"unpinnedTabs": 0, "easels": 0, "boosts": count_boosts(boost_folder), "splitViews": 0,
               "duplicates": 0, "orphans": 0, "other": 0}

    # an item that cannot be placed: its parent is neither an item nor a section anyone names
    for iid in order:
        data = items[iid].get("data")
        if is_obj(data) and ("tab" in data or "list" in data):
            p = parent_of(iid)
            if p is not None and p not in items and p not in known_sections:
                skipped["orphans"] += 1

    def children(pid):
        out = []
        listed = items[pid].get("childrenIds") if pid in items else None
        if isinstance(listed, list):
            for cid in listed:
                if isinstance(cid, str) and cid in items and cid not in out and parent_of(cid) in (pid, None):
                    out.append(cid)
        for cid in by_parent.get(pid, []):
            if cid not in out:
                out.append(cid)
        return out

    def kind_of(item):
        data = item.get("data")
        if not is_obj(data):
            return "other"
        if "tab" in data:
            return "tab"
        if "list" in data:
            return "live" if is_obj(data["list"]) and "automaticLiveFolderData" in data["list"] else "folder"
        if "splitView" in data:
            return "splitView"
        if "easel" in data:
            return "easel"
        return "other"

    def tab_node(item):
        tab = item["data"]["tab"] if is_obj(item["data"]["tab"]) else {}
        url = trimmed(tab.get("savedURL"))
        if not url or not importable(url):
            return None
        url = strip_credentials(url)
        title = trimmed(tab.get("savedTitle")) or url
        custom = trimmed(item.get("title"))
        return {"title": title, "customTitle": custom if custom and custom != title else None, "url": url,
                "arcId": item["id"]}

    def walk(pid, mode, level):
        """mode 'pinned' builds a tree; 'favorites' builds a flat tab list; 'unpinned' only counts.
        level is the level of pid's children: 1 for a section's own items."""
        out = []
        for cid in children(pid):
            if cid in visited:
                continue
            visited.add(cid)
            item = items[cid]
            k = kind_of(item)
            if k == "tab":
                if mode == "unpinned":
                    skipped["unpinnedTabs"] += 1
                    continue
                node = tab_node(item)
                if node is None:
                    skipped["other"] += 1
                else:
                    out.append(dict(node, kind="tab"))
            elif k == "folder":
                if level > MAX_WALK_LEVEL:          # too deep to follow: skipped whole
                    skipped["other"] += 1
                    continue
                kids = walk(cid, mode, level + 1)
                if mode == "pinned":
                    out.append({"kind": "folder", "title": trimmed(item.get("title")) or "Untitled Folder",
                                "children": kids, "arcId": cid})
                else:
                    out += kids
            elif k == "splitView":
                skipped["splitViews"] += 1
            elif k == "easel":
                skipped["easels"] += 1
            else:
                skipped["other"] += 1
        return out

    fav_nodes = []                                    # profile by profile, the default profile first
    for prof in profile_order:
        for rid, rprof in fav_roots:
            if rprof == prof:
                fav_nodes += [dict(n, profile=prof) for n in walk(rid, "favorites", 1)]
    trees = []
    for pinned, unpinned in sections:
        trees.append(walk(pinned, "pinned", 1) if pinned is not None else [])
        if unpinned is not None:
            walk(unpinned, "unpinned", 1)

    # --- spaces: name, colour, icon, profile --------------------------------
    out_spaces, taken = [], set()
    for pos, sp in enumerate(spaces):
        name = trimmed(sp.get("title"))
        if not name:
            name = "Personal" if sp.get("id") == DEFAULT_SPACE_ID else "Space %d" % (pos + 1)
        base, n = name, 2
        while name.lower() in taken:
            name = "%s %d" % (base, n)
            n += 1
        taken.add(name.lower())
        out_spaces.append({"name": name, "color": space_colour(sp, pos), "icon": space_icon(sp),
                           "arcProfile": profiles[pos],
                           "arcId": sp["id"] if isinstance(sp.get("id"), str) else None,
                           "note": "noPinnedSection" if sections[pos][0] is None else None})

    # --- favorites: unique, at most 12; the rest go to a Space of their own profile ---
    out_items, seen, overflow = [], set(), {}
    for node in fav_nodes:
        key = normalise(node["url"])
        if key in seen:
            skipped["duplicates"] += 1
            continue
        seen.add(key)
        if sum(1 for i in out_items if i["kind"] == "favorite") < MAX_FAVORITES:
            out_items.append({"space": None, "kind": "favorite", "title": node["title"],
                              "customTitle": node["customTitle"], "url": node["url"], "folderPath": [],
                              "arcId": node["arcId"]})
        else:
            target = profiles.index(node["profile"]) if node["profile"] in profiles else 0
            overflow.setdefault(target, []).append(node)

    # --- pinned items: flatten below level 3, unique per Space --------------
    for pos, tree in enumerate(trees):
        name = out_spaces[pos]["name"]
        seen_here = set()

        def emit(nodes, path):
            for node in nodes:
                if node["kind"] == "tab":
                    key = normalise(node["url"])
                    if key in seen_here:
                        skipped["duplicates"] += 1
                        continue
                    seen_here.add(key)
                    out_items.append({"space": name, "kind": "pin", "title": node["title"],
                                      "customTitle": node["customTitle"], "url": node["url"],
                                      "folderPath": list(path), "arcId": node["arcId"]})
                elif len(path) >= MAX_DEPTH:
                    emit(node["children"], path)          # too deep: its contents take its place
                else:
                    out_items.append({"space": name, "kind": "folder", "title": node["title"],
                                      "customTitle": None, "url": None, "folderPath": list(path),
                                      "arcId": node["arcId"]})
                    emit(node["children"], path + [node["title"]])

        emit(tree, [])
        emit([dict(n, kind="tab") for n in overflow.get(pos, [])], [])

    return {
        "counts": {
            "spaces": len(out_spaces),
            "folders": sum(1 for i in out_items if i["kind"] == "folder"),
            "pinnedTabs": sum(1 for i in out_items if i["kind"] == "pin"),
            "favorites": sum(1 for i in out_items if i["kind"] == "favorite"),
        },
        "skipped": skipped,
        "spaces": out_spaces,
        "items": out_items,
    }


if __name__ == "__main__":
    import sys
    with open(sys.argv[1], "rb") as f:
        print(json.dumps(import_arc(f.read(), sys.argv[2] if len(sys.argv) > 2 else None),
                         indent=2, ensure_ascii=False))
