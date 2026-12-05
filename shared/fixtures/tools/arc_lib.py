"""Helpers that build synthetic Arc StorableSidebar.json documents.

Tooling for writing the fixtures in shared/fixtures/arc. Not part of the product.
"""
import json
import random
import re
import uuid

NS = uuid.UUID("6ba7b810-9dad-11d1-80b4-00c04fd430c8")

DEFAULT_SPACE_ID = "thebrowser.company.defaultPersonalSpaceID"
DEFAULT_PINNED_ID = "thebrowser.company.defaultPersonalSpacePinnedContainerID"
DEFAULT_UNPINNED_ID = "thebrowser.company.defaultPersonalSpaceUnpinnedContainerID"


def uid(label):
    """A stable, upper-case UUID for a label (Arc writes upper-case UUIDs)."""
    return str(uuid.uuid5(NS, "lifeboat-fixture/" + label)).upper()


def color(r, g, b, a=1):
    return {"red": r, "green": g, "blue": b, "alpha": a, "colorSpace": "extendedSRGB"}


def theme(mid=None, single=None, gradient=None, appearance="light"):
    """A windowTheme with any of the three colour representations."""
    t = {}
    if single is not None or gradient is not None:
        if single is not None:
            style = {"blendedSingleColor": {"_0": {
                "color": single,
                "modifiers": {"intensityFactor": 0.7, "noiseFactor": 0.25, "overlay": "grain"},
                "translucencyStyle": appearance,
            }}}
        else:
            style = {"blendedGradient": {"_0": {
                "baseColors": gradient,
                "overlayColors": [color(1, 1, 1, 0.2)],
                "modifiers": {"intensityFactor": 0.6, "noiseFactor": 0, "overlay": "grain"},
                "translucencyStyle": appearance,
                "wheel": {"analogous": {}},
            }}}
        t["background"] = {"single": {"_0": {
            "contentOverBackgroundAppearance": appearance,
            "isVibrant": True,
            "style": {"color": {"_0": style}},
        }}}
    if mid is not None:
        t["primaryColorPalette"] = {
            "midTone": mid,
            "shaded": color(mid["red"] * 0.5, mid["green"] * 0.5, mid["blue"] * 0.5),
            "shadedDark": color(mid["red"] * 0.25, mid["green"] * 0.25, mid["blue"] * 0.25),
            "tintedLight": color(0.95, 0.95, 0.95),
        }
    return t


class Doc:
    """Collects items and spaces, then renders one sidebar data container."""

    def __init__(self, name, device="device"):
        self.name = name
        self.device = uid(name + "/" + device)
        self.items = {}          # id -> item, in creation order
        self.spaces = []         # space objects
        self.top_apps = []       # flat [profile, container id, ...]
        self.clock = 780000000.0

    def _tick(self):
        self.clock += 3611.137
        return round(self.clock, 6)

    def new_id(self, label):
        return uid(self.name + "/" + label)

    def item(self, item_id, data, title, parent, children, **extra):
        it = {
            "id": item_id,
            "title": title,
            "parentID": parent,
            "childrenIds": list(children),
            "createdAt": self._tick(),
            "isUnread": False,
            "originatingDevice": self.device,
            "data": data,
        }
        it.update(extra)
        self.items[item_id] = it
        return it

    # -- tree nodes -------------------------------------------------------
    def add(self, parent, node, label):
        """Create the item(s) for one node under parent. Returns the new id."""
        k = node["k"]
        nid = node.get("id") or self.new_id(label)
        if k == "tab":
            tab = {}
            if node.get("saved") is not None:
                tab["savedTitle"] = node["saved"]
            if node.get("url") is not None:
                tab["savedURL"] = node["url"]
            tab["timeLastActiveAt"] = self._tick()
            tab["savedMuteStatus"] = "allowAudio"
            if node.get("icon"):
                tab["customInfo"] = {"iconType": node["icon"]}
            self.item(nid, {"tab": tab}, node.get("title"), parent, [])
        elif k == "folder":
            it = self.item(nid, {"list": {}}, node.get("title"), parent, [])
            it["childrenIds"] = self.add_all(nid, node.get("children", []), label)
        elif k == "live":
            self.item(nid, {"list": {"automaticLiveFolderData": {"dataSource": "github"}}},
                      node.get("title"), parent, [])
        elif k == "split":
            it = self.item(nid, {"splitView": {
                "layoutOrientation": "horizontal",
                "itemWidthFactors": [0.5, 0.5],
                "focusItemID": None,
                "customInfo": {},
                "timeLastActiveAt": self._tick(),
            }}, None, parent, [])
            it["childrenIds"] = self.add_all(nid, node.get("children", []), label)
            it["data"]["splitView"]["focusItemID"] = it["childrenIds"][0] if it["childrenIds"] else None
        elif k == "easel":
            self.item(nid, {"easel": {"easelID": self.new_id(label + "/easel"),
                                      "title": node.get("title", "Untitled Easel")}},
                      node.get("title"), parent, [])
        elif k == "note":
            self.item(nid, {"arcDocument": {"arcDocumentID": self.new_id(label + "/doc")}},
                      node.get("title"), parent, [])
        elif k == "welcome":
            self.item(nid, {"welcomeToArc": {"tabType": "welcome", "timeLastActiveAt": self._tick()}},
                      None, parent, [])
        elif k == "unknown":
            self.item(nid, {node.get("key", "somethingNew"): {}}, node.get("title"), parent, [])
        else:
            raise ValueError(k)
        return nid

    def add_all(self, parent, nodes, label):
        return [self.add(parent, n, f"{label}/{i}") for i, n in enumerate(nodes)]

    def container(self, cid, container_type, nodes, label):
        it = self.item(cid, {"itemContainer": {"containerType": container_type}}, None, None, [])
        it["childrenIds"] = self.add_all(cid, nodes, label)
        return cid

    # -- spaces -----------------------------------------------------------
    def profile_tag(self, profile):
        """Arc's enum for a profile. 'default' -> {"default": true}; 'default-empty' -> {"default": {}};
        'bare:<dir>' -> the custom form without the "_0" wrapper; anything else -> the usual custom form."""
        if profile == "default":
            return {"default": True}
        if profile == "default-empty":
            return {"default": {}}
        if profile.startswith("bare:"):
            return {"custom": {"directoryBasename": profile[5:], "machineID": self.new_id("machine")}}
        return {"custom": {"_0": {"directoryBasename": profile, "machineID": self.new_id("machine")}}}

    def space(self, label, title, pinned=(), unpinned=(), *, space_id=None, pinned_id=None,
              unpinned_id=None, profile="default", custom_info=None, layout="both",
              unpinned_first=False, with_containers=True, old_labels="string", new_labels="object"):
        sid = space_id or self.new_id("space/" + label)
        pid = pinned_id or self.new_id("space/" + label + "/pinned")
        uidn = unpinned_id or self.new_id("space/" + label + "/unpinned")
        if with_containers:
            self.container(pid, {"spaceItems": {"_0": sid}}, list(pinned), label + "/p")
            self.container(uidn, {"spaceItems": {"_0": sid}}, list(unpinned), label + "/u")
        sp = {"id": sid}
        if title is not None:
            sp["title"] = title
        if profile is not None:
            sp["profile"] = self.profile_tag(profile)
        if custom_info is not None:
            sp["customInfo"] = custom_info

        def pairs(style):
            p_label = "pinned" if style == "string" else {"pinned": {}}
            u_label = "unpinned" if style == "string" else {"unpinned": {"_0": {"shared": {}}}}
            return [u_label, uidn, p_label, pid] if unpinned_first else [p_label, pid, u_label, uidn]

        old, new = pairs(old_labels), pairs(new_labels)
        if layout in ("both", "old-only"):
            sp["containerIDs"] = old
        if layout in ("both", "new-only"):
            sp["newContainerIDs"] = new
        self.spaces.append(sp)
        return sp

    def favorites(self, label, nodes, profile="default", with_container=True, container_id=None):
        cid = container_id or self.new_id("topapps/" + label)
        tag = self.profile_tag(profile)
        if with_container:
            self.container(cid, {"topApps": {"_0": tag}}, list(nodes), label + "/f")
        self.top_apps += [tag, cid]
        return cid

    # -- rendering --------------------------------------------------------
    def data_container(self, shuffle=None, tail=0):
        """tail: how many of the newest items keep their place at the end when shuffling."""
        ids = list(self.items)
        if shuffle is not None:
            head, rest = (ids[:len(ids) - tail], ids[len(ids) - tail:]) if tail else (ids, [])
            random.Random(shuffle).shuffle(head)
            ids = head + rest
        items = []
        for i in ids:
            items += [i, self.items[i]]
        spaces = []
        for sp in self.spaces:
            spaces += [sp["id"], sp]
        return {"spaces": spaces, "items": items, "topAppsContainerIDs": list(self.top_apps)}

    def document(self, shuffle=None, sync=None, firebase=None, containers=None, tail=0):
        doc = {
            "version": 1,
            "sidebar": {"containers": containers or [{"global": {}}, self.data_container(shuffle, tail)]},
        }
        doc["sidebarSyncState"] = sync if sync is not None else {}
        doc["firebaseSyncState"] = firebase if firebase is not None else {}
        return doc


def arc_dumps(obj):
    """Arc writes Swift's pretty-printed JSON: '"key" : value'."""
    return json.dumps(obj, indent=2, ensure_ascii=False, separators=(",", " : ")) + "\n"


# -- node shorthands ----------------------------------------------------------
def T(saved, url, title=None, **kw):
    return dict(k="tab", saved=saved, url=url, title=title, **kw)


def F(title, *children, **kw):
    return dict(k="folder", title=title, children=list(children), **kw)


def SPLIT(*children):
    return dict(k="split", children=list(children))


def EASEL(title):
    return dict(k="easel", title=title)


# -- expected-result shorthands ----------------------------------------------
# 'arc' is the item's id in the Arc file. Leave it out and attach_ids() finds it from what the row
# says (kind, address, title, place); give it only where two items would otherwise look the same.
def e_fav(title, url, custom=None, arc=None):
    return {"space": None, "kind": "favorite", "title": title, "customTitle": custom,
            "url": url, "folderPath": [], "arcId": arc}


def e_pin(space, title, url, path=(), custom=None, arc=None):
    return {"space": space, "kind": "pin", "title": title, "customTitle": custom,
            "url": url, "folderPath": list(path), "arcId": arc}


def e_folder(space, title, path=(), arc=None):
    return {"space": space, "kind": "folder", "title": title, "customTitle": None,
            "url": None, "folderPath": list(path), "arcId": arc}


def expect_tree(space, nodes, path=()):
    """Pre-order listing of a tree made only of tabs and folders (no special rules)."""
    out = []
    for n in nodes:
        if n["k"] == "tab":
            out.append(e_pin(space, n["saved"], n["url"], path, n.get("title")))
        elif n["k"] == "folder":
            out.append(e_folder(space, n["title"], path))
            out += expect_tree(space, n["children"], list(path) + [n["title"]])
        else:
            raise ValueError("expect_tree handles tabs and folders only")
    return out


VS16 = chr(0xFE0F)      # the emoji variation selector; expected files give icons without it


def e_space(name, color, icon, profile="Default", note=None):
    """An expected Space. arcId is attached later, by position."""
    return {"name": name, "color": color, "icon": icon, "arcProfile": profile, "arcId": None, "note": note}


def result(description, spaces, items, skipped=None, boosts_folder=None):
    sk = {"unpinnedTabs": 0, "easels": 0, "boosts": 0, "splitViews": 0, "duplicates": 0, "orphans": 0,
          "other": 0}
    sk.update(skipped or {})
    full_spaces = []
    for sp in spaces:
        full = e_space(sp["name"], sp["color"], sp["icon"], sp.get("arcProfile", "Default"), sp.get("note"))
        if isinstance(full["icon"], str):
            full["icon"] = full["icon"].replace(VS16, "")
        full_spaces.append(full)
    return {
        "description": description,
        "boostsFolder": boosts_folder,
        "counts": {
            "spaces": len(full_spaces),
            "folders": sum(1 for i in items if i["kind"] == "folder"),
            "pinnedTabs": sum(1 for i in items if i["kind"] == "pin"),
            "favorites": sum(1 for i in items if i["kind"] == "favorite"),
        },
        "skipped": sk,
        "spaces": full_spaces,
        "items": items,
    }


def error(description, part):
    return {"description": description, "error": {"part": part}}


PALETTE = ["#3B82F6", "#EF4444", "#F59E0B", "#10B981", "#8B5CF6", "#EC4899", "#14B8A6", "#64748B"]


# -- finding each expected row's Arc id ---------------------------------------
def _without_credentials(url):
    return re.sub(r"^([A-Za-z][A-Za-z0-9+.-]*://)[^/?#]*@", r"\1", url)


def _text(value):
    return value.strip(" \t\r\n") if isinstance(value, str) else ""


def main_container(document):
    """The data object after the "global" marker (the builders that have no marker pass their own)."""
    containers = document["sidebar"]["containers"]
    for i, c in enumerate(containers):
        if isinstance(c, dict) and "global" in c:
            return containers[i + 1]
    raise ValueError("no global marker: pass main= to sample()")


def attach_ids(exp, main):
    """Fill in 'arcId' on the expected Spaces (by position) and on every expected item that does not
    state one, by looking the row up in the sample by what it says. Fails if a row is ambiguous."""
    if "error" in exp:
        return exp
    items = {}
    for el in main["items"]:
        if isinstance(el, dict) and isinstance(el.get("id"), str) and el["id"] not in items:
            items[el["id"]] = el
    spaces = [el for el in main["spaces"] if isinstance(el, dict)]
    assert len(spaces) == len(exp["spaces"]), "expected Spaces do not line up with the sample"
    for want, sp in zip(exp["spaces"], spaces):
        want["arcId"] = sp["id"] if isinstance(sp.get("id"), str) else None
    fav_roots = {el for el in main.get("topAppsContainerIDs", []) if isinstance(el, str)}
    zone_of_space = {}
    for want, sp in zip(exp["spaces"], spaces):
        ids = set()
        for key in ("containerIDs", "newContainerIDs"):
            ids |= {el for el in sp.get(key, []) if isinstance(el, str)}
        zone_of_space[want["name"]] = ids - {"pinned", "unpinned"}

    def top_and_path(iid):
        path, cur, seen = [], iid, set()
        while True:
            parent = items[cur].get("parentID") if cur in items else None
            if not isinstance(parent, str) or parent in seen:
                return cur, path
            if parent not in items:
                return parent, path
            seen.add(parent)
            if "list" in items[parent].get("data", {}):
                path.insert(0, _text(items[parent].get("title")) or "Untitled Folder")
            cur = parent

    def says(item, row):
        data = item.get("data") if isinstance(item.get("data"), dict) else {}
        if row["kind"] == "folder":
            return ("list" in data and "automaticLiveFolderData" not in (data["list"] or {})
                    and (_text(item.get("title")) or "Untitled Folder") == row["title"])
        if "tab" not in data:
            return False
        url = _without_credentials(_text(data["tab"].get("savedURL")))
        return url == row["url"] and (_text(data["tab"].get("savedTitle")) or url) == row["title"]

    used = set()
    for row in exp["items"]:
        if row.get("arcId") is not None:
            used.add(row["arcId"])
            continue
        found = [i for i, it in items.items() if says(it, row) and i not in used]
        zones = fav_roots if row["space"] is None else zone_of_space[row["space"]]
        in_zone = [i for i in found if top_and_path(i)[0] in zones]
        if not in_zone and row["kind"] == "pin":            # a favorite that became a pin
            in_zone = [i for i in found if top_and_path(i)[0] in fav_roots]
        found = in_zone or found
        if len(found) > 1:
            by_path = [i for i in found if top_and_path(i)[1][:3] == row["folderPath"]]
            found = by_path or found
        assert len(found) == 1, ("cannot tell which Arc item this row is; give arc=", row, found)
        row["arcId"] = found[0]
        used.add(found[0])
    return exp
