"""Reference implementation of 'Import: Merge' from shared/schema/README.md.

Throwaway: it exists to cross-check merge.expected.json, which was written by hand.
"""
import copy
from datetime import datetime


def when(record):
    v = record.get("updatedAt")
    return datetime.fromisoformat(v.replace("Z", "+00:00")).timestamp() if v else float("-inf")


def stamp(v):
    return datetime.fromisoformat(v.replace("Z", "+00:00")).timestamp()


def normalise(url):
    if url is None:
        return None
    rest = url.split("#", 1)[0]
    scheme, sep, after = rest.partition("://")
    if not sep:
        return rest
    cut = min([i for i in (after.find("/"), after.find("?")) if i != -1] or [len(after)])
    host, tail = after[:cut].lower(), after[cut:]
    if host.startswith("www."):
        host = host[4:]
    path, q, query = tail.partition("?")
    if path.endswith("/"):
        path = path[:-1]
    return scheme.lower() + "://" + host + path + q + query


def merge(device, incoming):
    dev = copy.deepcopy(device)
    inc = copy.deepcopy(incoming)
    deleted = []

    # Tombstones in the file delete device records that have not changed since.
    for tomb in inc.get("tombstones", []):
        for coll in ("spaces", "items", "rules", "boosts"):
            for rec in list(dev.get(coll, [])):
                if rec["id"] == tomb["id"] and stamp(tomb["deletedAt"]) > when(rec):
                    dev[coll].remove(rec)
                    deleted.append(rec["id"])

    def pair_up(dev_records, inc_records, keys):
        """keys: list of functions(record, side) -> hashable or None, tried in order. Returns inc id -> dev record."""
        pairs, used = {}, set()
        for key in keys:
            for r in inc_records:
                if r["id"] in pairs:
                    continue
                k = key(r, "inc")
                if k is None:
                    continue
                for d in dev_records:
                    if d["id"] not in used and key(d, "dev") == k:
                        pairs[r["id"]] = d
                        used.add(d["id"])
                        break
        return pairs

    by_id = lambda r, side: ("id", r["id"])

    # --- Spaces ----------------------------------------------------------------
    space_pairs = pair_up(dev["spaces"], inc["spaces"],
                          [by_id, lambda r, side: ("name", r["name"].strip().lower())])
    space_map = {}                        # incoming Space id -> final Space id
    dev["spaces"].sort(key=lambda s: s["order"])
    for s in sorted(inc["spaces"], key=lambda s: s["order"]):
        d = space_pairs.get(s["id"])
        if d is not None:
            space_map[s["id"]] = d["id"]
            if when(s) > when(d):
                keep = d["id"]
                d.clear()
                d.update(s)
                d["id"] = keep
        else:
            space_map[s["id"]] = s["id"]
            s["order"] = max([x["order"] for x in dev["spaces"]] or [0]) + 1
            dev["spaces"].append(s)

    # --- Items -----------------------------------------------------------------
    item_map = {}                         # incoming item id -> final item id
    inc_items = {i["id"]: i for i in inc["items"]}
    dev_ids = {i["id"]: i for i in dev["items"]}
    paired, used = {}, set()
    for i in inc["items"]:                # 1. same id
        if i["id"] in dev_ids:
            paired[i["id"]] = dev_ids[i["id"]]
            used.add(i["id"])
            item_map[i["id"]] = i["id"]

    def depth(i):
        n = 0
        while i.get("parentId"):
            i = inc_items[i["parentId"]]
            n += 1
        return n

    def mapped_space(i):
        return space_map.get(i["spaceId"], i["spaceId"]) if i.get("spaceId") else None

    for i in sorted(inc["items"], key=depth):          # parents before children
        if i["id"] in paired:
            continue
        sid = mapped_space(i)
        cand = None
        if i["kind"] == "folder":
            pid = i.get("parentId")
            if pid is None or pid in paired:          # a folder under a new folder cannot match
                parent = paired[pid]["id"] if pid else None
                for d in dev["items"]:
                    if (d["id"] not in used and d["kind"] == "folder" and d.get("spaceId") == sid
                            and d.get("parentId") == parent and d["title"].lower() == i["title"].lower()):
                        cand = d
                        break
        else:
            for d in dev["items"]:
                if d["id"] in used or d["kind"] != i["kind"]:
                    continue
                if i["kind"] != "favorite" and d.get("spaceId") != sid:
                    continue
                if normalise(d.get("url")) != normalise(i.get("url")):
                    continue
                if i["kind"] == "splitPair" and normalise(d.get("secondUrl")) != normalise(i.get("secondUrl")):
                    continue
                cand = d
                break
        if cand is not None:
            paired[i["id"]] = cand
            used.add(cand["id"])
            item_map[i["id"]] = cand["id"]
        else:
            item_map[i["id"]] = i["id"]

    def zone(i):
        return (i.get("spaceId"), i.get("parentId"))

    for i in sorted(inc["items"], key=lambda i: (depth(i), i["order"])):
        rewritten = dict(i)
        rewritten["spaceId"] = mapped_space(i)
        rewritten["parentId"] = item_map[i["parentId"]] if i.get("parentId") else None
        d = paired.get(i["id"])
        if d is not None:
            if when(i) > when(d):
                keep = d["id"]
                d.clear()
                d.update(rewritten)
                d["id"] = keep
        else:
            siblings = [x["order"] for x in dev["items"] if zone(x) == zone(rewritten)]
            rewritten["order"] = max(siblings or [0]) + 1
            dev["items"].append(rewritten)

    # --- Rules -----------------------------------------------------------------
    def rule_key(r, side):
        dest = r.get("destinationValue")
        if r["destinationKind"] == "space" and side == "inc":
            dest = space_map.get(dest, dest)
        return ("rule", r["matchType"], r["matchValue"], r.get("sourceApp"), r["destinationKind"], dest)

    rule_pairs = pair_up(dev["rules"], inc["rules"], [by_id, rule_key])
    dev["rules"].sort(key=lambda r: r["order"])
    for r in sorted(inc["rules"], key=lambda r: r["order"]):
        rewritten = dict(r)
        if r["destinationKind"] == "space":
            rewritten["destinationValue"] = space_map.get(r["destinationValue"], r["destinationValue"])
        d = rule_pairs.get(r["id"])
        if d is not None:
            if when(r) > when(d):
                keep = d["id"]
                d.clear()
                d.update(rewritten)
                d["id"] = keep
        else:
            rewritten["order"] = max([x["order"] for x in dev["rules"]] or [0]) + 1
            dev["rules"].append(rewritten)

    # --- Boosts ----------------------------------------------------------------
    dev.setdefault("boosts", [])
    boost_pairs = pair_up(dev["boosts"], inc.get("boosts", []), [by_id, lambda b, side: ("site", b["site"])])
    for b in inc.get("boosts", []):
        d = boost_pairs.get(b["id"])
        if d is not None:
            if when(b) > when(d):
                keep = d["id"]
                d.clear()
                d.update(b)
                d["id"] = keep
                d["javascriptEnabled"] = False      # a Boost that has just been imported
        else:
            new = dict(b)
            new["javascriptEnabled"] = False
            dev["boosts"].append(new)

    # --- Settings: the file wins only for keys the device never set ------------
    for k, v in inc["settings"].items():
        dev["settings"].setdefault(k, v)

    return dev, deleted


def by_content(doc, deleted, device):
    """The shape of merge.expected.json."""
    device_ids = set()
    for coll in ("spaces", "items", "rules", "boosts"):
        device_ids |= {r["id"] for r in device.get(coll, [])}
    did = lambda r: r["id"] if r["id"] in device_ids else None
    spaces = sorted(doc["spaces"], key=lambda s: s["order"])
    names = {s["id"]: s["name"] for s in spaces}
    items_by_id = {i["id"]: i for i in doc["items"]}

    def path(i):
        out = []
        while i.get("parentId"):
            i = items_by_id[i["parentId"]]
            out.insert(0, i["title"])
        return out

    out_items = []

    def emit(space_id, parent_id):
        kids = [i for i in doc["items"] if i.get("spaceId") == space_id and i.get("parentId") == parent_id]
        for i in sorted(kids, key=lambda i: i["order"]):
            out_items.append({"deviceId": did(i), "space": names.get(space_id), "kind": i["kind"],
                              "title": i["title"], "customTitle": i.get("customTitle"), "url": i.get("url"),
                              "secondUrl": i.get("secondUrl"), "folderPath": path(i)})
            if i["kind"] == "folder":
                emit(space_id, i["id"])

    emit(None, None)
    for s in spaces:
        emit(s["id"], None)
    return {
        "spaces": [{"deviceId": did(s), "name": s["name"], "color": s["color"], "icon": s.get("icon"),
                    "homeBrowser": s["homeBrowser"], "profile": s.get("profile"),
                    "profileName": s.get("profileName"), "archivePeriod": s["archivePeriod"]} for s in spaces],
        "items": out_items,
        "rules": [{"deviceId": did(r), "matchType": r["matchType"], "matchValue": r["matchValue"],
                   "sourceApp": r.get("sourceApp"), "destinationKind": r["destinationKind"],
                   "destinationSpace": names.get(r["destinationValue"]) if r["destinationKind"] == "space" else None,
                   "destinationValue": None if r["destinationKind"] == "space" else r.get("destinationValue"),
                   "enabled": r["enabled"]} for r in sorted(doc["rules"], key=lambda r: r["order"])],
        "boosts": [{"deviceId": did(b), "site": b["site"], "enabled": b["enabled"], "tint": b.get("tint"),
                    "css": b.get("css", ""), "javascriptEnabled": b.get("javascriptEnabled", False)}
                   for b in doc["boosts"]],
        "routingFallback": doc["routingFallback"],
        "settings": doc["settings"],
        "deletedDeviceIds": deleted,
    }
