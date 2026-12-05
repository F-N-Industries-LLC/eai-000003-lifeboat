"""Checks every fixture under shared/fixtures: arc, backup, bookmarks-html and search-spaces.

Usage: uv run --with 'jsonschema[format-nongpl]' python -B check_all.py <repository root>

Prints one line per failed check, then the totals; exits 1 if anything failed. It checks that:
  Arc             - every sample has an expected file and the other way round
                  - every expected file is consistent with itself (counts match the items listed,
                    folder paths name folders listed earlier, at most 12 favorites, no duplicate
                    pins in a Space, every row has an arcId, no credentials, ...)
                  - an independent reader (arc_ref.py) produces exactly the expected result
                  - importing twice adds nothing, and the edits scenario holds
                  - the 64 MB limit, with a file made in memory
                  - no sample mentions a host outside the reserved example domains
  Backup          - files meant to be valid validate against backup.schema.json; the others fail
                    as stated
                  - ids are unique, references resolve, counts match expected-results.json
                  - an independent Merge (merge_ref.py) produces exactly merge.expected.json
  Bookmarks HTML  - the same pairing and consistency checks; an independent reader
                    (bookmarks_ref.py) agrees; each browser's sample has that browser's shape;
                    import into a Space that already has pins; the 64 MB limit
  search-spaces   - the same; an independent reader (search_ref.py) agrees; the colour table
                    follows from the exporter's palette; samples are written as the exporter writes
"""
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from arc_ref import import_arc, normalise  # noqa: E402
from bookmarks_ref import add_to_space, import_bookmarks  # noqa: E402
import merge_ref  # noqa: E402
import search_ref  # noqa: E402

ROOT = sys.argv[1]
ARC = os.path.join(ROOT, "shared/fixtures/arc")
BACKUP = os.path.join(ROOT, "shared/fixtures/backup")
SCHEMA = os.path.join(ROOT, "shared/schema/backup.schema.json")

passed, failed = 0, []


def check(name, cond, detail=""):
    global passed
    if cond:
        passed += 1
    else:
        failed.append(f"{name}: {detail}")
        print("FAIL", name, detail)


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def first_difference(got, want, path="$"):
    """Where two JSON values first differ, for a readable failure."""
    if type(got) is not type(want):
        return f"{path}: got {json.dumps(got, ensure_ascii=False)[:200]} want {json.dumps(want, ensure_ascii=False)[:200]}"
    if isinstance(got, dict):
        for k in sorted(set(got) | set(want)):
            if k not in got or k not in want:
                return f"{path}.{k}: only in {'got' if k in got else 'want'}"
            d = first_difference(got[k], want[k], f"{path}.{k}")
            if d:
                return d
        return ""
    if isinstance(got, list):
        for n, (g, w) in enumerate(zip(got, want)):
            d = first_difference(g, w, f"{path}[{n}]")
            if d:
                return d
        return "" if len(got) == len(want) else f"{path}: {len(got)} entries, want {len(want)}"
    return "" if got == want else f"{path}: got {got!r} want {want!r}"


HOST_OK = re.compile(r"^([a-z0-9-]+\.)*example\.(com|org|net)$")
URL_RE = re.compile(r"\b([a-zA-Z][a-zA-Z0-9+.-]*)://([^/\s\"'<>?#\\]*)")
VS16 = chr(0xFE0F)


def check_hosts(name, text):
    """Every http(s) address in a fixture is on a reserved example domain (or localhost)."""
    for scheme, authority in URL_RE.findall(text):
        if scheme.lower() not in ("http", "https"):
            continue
        host = authority.rsplit("@", 1)[-1]
        host = re.sub(r":[0-9]*$", "", host).lower()
        if not re.fullmatch(r"[a-z0-9.-]*", host):          # a regex rule's pattern, not an address
            continue
        check(f"{name}: host {host}", bool(HOST_OK.match(host)) or host == "localhost", "not an example domain")


def has_credentials(url):
    m = re.match(r"^[A-Za-z][A-Za-z0-9+.-]*://([^/?#]*)", url)
    return bool(m and "@" in m.group(1))


def no_vs16(value):
    return value.replace(VS16, "") if isinstance(value, str) else value


# =============================================================================
# Arc
# =============================================================================
ARC_PARTS = ("size", "json", "sidebar", "spaces")
ARC_SKIPPED = {"unpinnedTabs", "easels", "boosts", "splitViews", "duplicates", "orphans", "other"}
ARC_NO_SAMPLE = ("acceptance-reimport.expected.json", "reimport-after-edits.expected.json",
                 "damaged-too-large.expected.json")
ITEM_KEYS = {"space", "kind", "title", "customTitle", "url", "folderPath", "arcId"}


def item_checks(name, items, names, id_key="arcId", with_space=True, keys=ITEM_KEYS):
    """Checks shared by every expected item list (Arc, search-spaces, bookmarks)."""
    folders_seen, pins_seen, ids = set(), set(), []
    for n, i in enumerate(items):
        check(f"{name}: item {n} keys", set(i) == keys, str(sorted(i)))
        space = i.get("space") if with_space else "-"
        check(f"{name}: item {n} kind", i["kind"] in (("favorite", "pin", "folder") if with_space else ("pin", "folder")))
        if with_space:
            check(f"{name}: item {n} space", (space is None) == (i["kind"] == "favorite")
                  and (space is None or space in names))
        check(f"{name}: item {n} depth", len(i["folderPath"]) <= (2 if i["kind"] == "folder" else 3))
        if i["folderPath"]:
            check(f"{name}: item {n} path exists", (space, tuple(i["folderPath"])) in folders_seen,
                  str(i["folderPath"]))
        if id_key:
            check(f"{name}: item {n} {id_key}", isinstance(i[id_key], str) and i[id_key] != "")
            ids.append(i[id_key])
        if i["kind"] == "folder":
            check(f"{name}: folder {n} fields", i["url"] is None and i["customTitle"] is None and i["title"] != "")
            folders_seen.add((space, tuple(i["folderPath"]) + (i["title"],)))
        else:
            check(f"{name}: item {n} url", re.match(r"^https?://", i["url"], re.I) is not None)
            check(f"{name}: item {n} url has no credentials", not has_credentials(i["url"]), i["url"])
            check(f"{name}: item {n} title", i["title"] != "" and i["title"] == i["title"].strip())
            check(f"{name}: item {n} custom", i["customTitle"] is None
                  or (i["customTitle"] != "" and i["customTitle"] != i["title"]))
            if i["kind"] == "favorite":
                check(f"{name}: favorite {n} path", i["folderPath"] == [])
            key = (space, normalise(i["url"]))
            check(f"{name}: item {n} unique in its Space", key not in pins_seen, str(key))
            pins_seen.add(key)
    if id_key:
        check(f"{name}: item ids unique", len(ids) == len(set(ids)))


def grouped_in_order(name, items, names):
    seq = [i["space"] for i in items]
    order = []
    for s in seq:
        if not order or order[-1] != s:
            order.append(s)
    check(f"{name}: items grouped by Space in order", order == [s for s in [None] + names if s in seq],
          str(order))


def arc_consistency(name, exp):
    if "error" in exp:
        check(f"{name}: error shape", set(exp) == {"description", "error"} and set(exp["error"]) == {"part"})
        check(f"{name}: part name", exp["error"]["part"] in ARC_PARTS)
        return
    check(f"{name}: keys", set(exp) == {"description", "boostsFolder", "counts", "skipped", "spaces", "items"},
          str(sorted(exp)))
    items, spaces = exp["items"], exp["spaces"]
    kinds = [i["kind"] for i in items]
    check(f"{name}: counts.spaces", exp["counts"]["spaces"] == len(spaces))
    check(f"{name}: counts.folders", exp["counts"]["folders"] == kinds.count("folder"))
    check(f"{name}: counts.pinnedTabs", exp["counts"]["pinnedTabs"] == kinds.count("pin"))
    check(f"{name}: counts.favorites", exp["counts"]["favorites"] == kinds.count("favorite"))
    check(f"{name}: count keys", set(exp["counts"]) == {"spaces", "folders", "pinnedTabs", "favorites"})
    check(f"{name}: skipped keys", set(exp["skipped"]) == ARC_SKIPPED, str(sorted(exp["skipped"])))
    check(f"{name}: skipped values", all(isinstance(v, int) and v >= 0 for v in exp["skipped"].values()))
    check(f"{name}: at most 12 favorites", kinds.count("favorite") <= 12)
    names = [s["name"] for s in spaces]
    check(f"{name}: space names unique", len({n.lower() for n in names}) == len(names))
    for s in spaces:
        check(f"{name}: space keys", set(s) == {"name", "color", "icon", "arcProfile", "arcId", "note"},
              str(sorted(s)))
        check(f"{name}: colour {s['color']}", bool(re.match(r"^#[0-9A-F]{6}$", s["color"])))
        check(f"{name}: icon", s["icon"] is None or (isinstance(s["icon"], str) and s["icon"]))
        check(f"{name}: icon is given without U+FE0F", s["icon"] is None or VS16 not in s["icon"])
        check(f"{name}: name trimmed", s["name"] == s["name"].strip() and s["name"] != "")
        check(f"{name}: arcProfile", isinstance(s["arcProfile"], str) and s["arcProfile"] != "")
        check(f"{name}: space arcId", isinstance(s["arcId"], str) and s["arcId"] != "")
        check(f"{name}: note", s["note"] in (None, "noPinnedSection"))
        if s["note"] == "noPinnedSection":
            check(f"{name}: a Space with no pinned section is empty",
                  not any(i["space"] == s["name"] for i in items))
    check(f"{name}: space arcIds unique", len({s["arcId"] for s in spaces}) == len(spaces))
    grouped_in_order(name, items, names)
    item_checks(name, items, names)


def reimport(state_spaces, state_items, incoming):
    """What importing 'incoming' adds to a Lifeboat that holds state_spaces and state_items.
    Matching is by Arc id first, then by name and address (FORMAT.md, 'Importing again')."""
    space_of = {}                                        # incoming Space name -> state Space name
    added_spaces = []
    for sp in incoming["spaces"]:
        hit = next((s for s in state_spaces if s["arcId"] == sp["arcId"]), None)
        if hit is None:
            hit = next((s for s in state_spaces if s["name"].strip().lower() == sp["name"].strip().lower()), None)
        if hit is None:
            hit = dict(sp)
            state_spaces.append(hit)
            added_spaces.append(hit)
        space_of[sp["name"]] = hit["name"]
    added = []
    folder_at = {}                                       # (incoming Space, incoming path) -> state folder row
    for row in incoming["items"]:
        space = space_of[row["space"]] if row["space"] is not None else None
        parent = folder_at.get((row["space"], tuple(row["folderPath"]))) if row["folderPath"] else None
        path = (parent["folderPath"] + [parent["title"]]) if parent else []
        hit = next((i for i in state_items if i["arcId"] == row["arcId"]), None)
        if hit is None and row["kind"] == "folder":
            hit = next((i for i in state_items if i["kind"] == "folder" and i["space"] == space
                        and i["folderPath"] == path and i["title"].lower() == row["title"].lower()), None)
        elif hit is None and row["kind"] == "pin":
            hit = next((i for i in state_items if i["kind"] == "pin" and i["space"] == space
                        and normalise(i["url"]) == normalise(row["url"])), None)
        elif hit is None:
            hit = next((i for i in state_items if i["kind"] == "favorite"
                        and normalise(i["url"]) == normalise(row["url"])), None)
        if hit is None:
            hit = dict(row, space=space, folderPath=path)
            state_items.append(hit)
            added.append(hit)
        if row["kind"] == "folder":
            folder_at[(row["space"], tuple(row["folderPath"]) + (row["title"],))] = hit
    return added_spaces, added


def apply_edits(spaces, items, edits):
    for e in edits:
        if e["what"] == "space":
            sp = next(s for s in spaces if s["arcId"] == e["arcId"])
            old = sp["name"]
            sp.update(e["set"])
            for i in items:
                if i["space"] == old:
                    i["space"] = sp["name"]
            continue
        it = next(i for i in items if i["arcId"] == e["arcId"])
        if "set" in e:
            old_path = it["folderPath"] + [it["title"]]
            it.update(e["set"])
            if it["kind"] == "folder" and "title" in e["set"]:
                for i in items:
                    if i["space"] == it["space"] and i["folderPath"][:len(old_path)] == old_path:
                        i["folderPath"] = it["folderPath"] + [it["title"]] + i["folderPath"][len(old_path):]
        if "moveTo" in e:
            it["space"], it["folderPath"] = e["moveTo"]["space"], list(e["moveTo"]["folderPath"])


def check_arc():
    files = sorted(os.listdir(ARC))
    samples = [f for f in files if f.endswith(".json") and not f.endswith(".expected.json")]
    expected = [f for f in files if f.endswith(".expected.json")]
    check("arc: at least six samples", len(samples) >= 6)
    for s in samples:
        check(f"arc: {s} has an expected file", s[:-5] + ".expected.json" in expected)
    for e in expected:
        if e in ARC_NO_SAMPLE:
            continue
        check(f"arc: {e} has a sample", e[:-14] + ".json" in samples)
    for e in ARC_NO_SAMPLE:
        check(f"arc: {e} exists", e in expected)
    results = {}
    for s in samples:
        exp = load(os.path.join(ARC, s[:-5] + ".expected.json"))
        arc_consistency(s, exp)
        check(f"arc: {s} is refused exactly when its name starts with damaged-",
              ("error" in exp) == s.startswith("damaged-"))
        with open(os.path.join(ARC, s), "rb") as f:
            raw = f.read()
        check(f"arc: {s} no BOM, LF only", not raw.startswith(b"\xef\xbb\xbf") and b"\r" not in raw)
        if "error" not in exp or exp["error"]["part"] != "json":
            check_hosts(s, raw.decode("utf-8"))
        folder = exp.get("boostsFolder")
        if folder:
            check(f"arc: {s} boosts folder exists", os.path.isdir(os.path.join(ARC, folder)))
        got = import_arc(raw, os.path.join(ARC, folder) if folder else None)
        for sp in got.get("spaces", []):
            sp["icon"] = no_vs16(sp["icon"])          # icons are compared with U+FE0F removed
        want = {k: v for k, v in exp.items() if k not in ("description", "boostsFolder")}
        check(f"arc: {s} reference reader agrees", got == want, first_difference(got, want))
        if folder:   # without the folder the only difference is the Boost count
            alone = import_arc(raw, None)
            for sp in alone.get("spaces", []):
                sp["icon"] = no_vs16(sp["icon"])
            want0 = json.loads(json.dumps(want))
            want0["skipped"]["boosts"] = 0
            check(f"arc: {s} without boosts folder", alone == want0)
        results[s] = got

    # README and FORMAT mention every file
    readme = open(os.path.join(ARC, "README.md"), encoding="utf-8").read()
    for f in samples + ["FORMAT.md"] + list(ARC_NO_SAMPLE):
        check(f"arc: README mentions {f}", f in readme)
    fmt = open(os.path.join(ARC, "FORMAT.md"), encoding="utf-8").read()
    for f in ("README.md", "damaged-missing-ids", "damaged-space-without-sections"):
        pass
    for gone in ("damaged-missing-ids.json", "damaged-space-without-sections.json"):
        check(f"arc: {gone} is retired", gone not in files)

    # The acceptance scenarios
    a = results["acceptance-3-spaces-40-pins.json"]
    check("arc: acceptance has exactly 3 Spaces", a["counts"]["spaces"] == 3)
    check("arc: acceptance has exactly 40 pinned tabs", a["counts"]["pinnedTabs"] == 40)
    b = results["acceptance-3-spaces-40-pins-plus-2.json"]
    re_exp = load(os.path.join(ARC, "acceptance-reimport.expected.json"))
    state_spaces, state_items = json.loads(json.dumps(a["spaces"])), json.loads(json.dumps(a["items"]))
    added_spaces, added = reimport(state_spaces, state_items, b)
    check("arc: re-import adds exactly 2", len(added) == 2)
    check("arc: re-import adds the listed items", added == re_exp["added"], first_difference(added, re_exp["added"]))
    check("arc: re-import adds no Space", added_spaces == [])
    check("arc: re-import counts", re_exp["addedCounts"] == {"spaces": 0, "folders": 0, "pinnedTabs": 2, "favorites": 0})
    check("arc: re-import file names", re_exp["first"] in samples and re_exp["second"] in samples
          and re_exp["afterSecondImport"] in expected)
    again_spaces, again = reimport(state_spaces, state_items, b)
    check("arc: a third import adds nothing", again == [] and again_spaces == [])
    # both new pins are last in their folders, so appending them reproduces the second file exactly
    for i in re_exp["added"]:
        sibs = [x for x in b["items"] if x["space"] == i["space"] and x["folderPath"] == i["folderPath"]]
        check(f"arc: added pin '{i['title']}' is last in its folder", sibs[-1] == i)
    # ... and without Arc ids, matching by name and address gives the same answer for this pair
    bare_a = json.loads(json.dumps(a))
    for r in bare_a["spaces"] + bare_a["items"]:
        r["arcId"] = "none-" + str(id(r))
    _, by_name = reimport(bare_a["spaces"], bare_a["items"], b)
    check("arc: re-import by name and address alone also adds exactly those 2",
          [dict(i) for i in by_name] == re_exp["added"])

    # Importing again after edits in Lifeboat: only the Arc ids can get this right
    ed = load(os.path.join(ARC, "reimport-after-edits.expected.json"))
    check("arc: edits file keys", set(ed) == {"description", "first", "edits", "second", "addedCounts", "added"})
    first, second = results[ed["first"]], results[ed["second"]]
    st_spaces, st_items = json.loads(json.dumps(first["spaces"])), json.loads(json.dumps(first["items"]))
    for e in ed["edits"]:
        check("arc: edit shape", e["what"] in ("space", "item") and isinstance(e["arcId"], str)
              and (("set" in e) != ("moveTo" in e)) and set(e) <= {"what", "arcId", "set", "moveTo"})
        pool = st_spaces if e["what"] == "space" else st_items
        check("arc: edit names a record of the first import", any(r["arcId"] == e["arcId"] for r in pool))
    apply_edits(st_spaces, st_items, ed["edits"])
    before = json.loads(json.dumps([st_spaces, st_items]))
    ed_spaces, ed_added = reimport(st_spaces, st_items, second)
    check("arc: after edits, the second import adds no Space", ed_spaces == [])
    check("arc: after edits, the second import adds exactly the listed items", ed_added == ed["added"],
          first_difference(ed_added, ed["added"]))
    check("arc: after edits, counts", ed["addedCounts"] == {"spaces": 0, "folders": 0, "pinnedTabs": len(ed["added"]),
                                                            "favorites": 0} and len(ed["added"]) == 2)
    check("arc: after edits, every edit still holds",
          [st_spaces, [i for i in st_items if i not in ed_added]] == before)
    # the same second import without Arc ids would bring things back, which is what the ids prevent
    bare_spaces, bare_items = json.loads(json.dumps(before))
    for r in bare_spaces + bare_items:
        r["arcId"] = "none-" + str(id(r))
    lost_spaces, lost_items = reimport(bare_spaces, bare_items, second)
    check("arc: the edits scenario really needs Arc ids", len(lost_spaces) == 1 and len(lost_items) > 2)

    # The size limit: no 64 MB file is kept, so make one the way damaged-too-large.expected.json says
    big = load(os.path.join(ARC, "damaged-too-large.expected.json"))
    check("arc: too-large keys", set(big) == {"description", "error", "limitBytes", "generate"}
          and big["error"] == {"part": "size"} and big["limitBytes"] == 64 * 1024 * 1024)
    gen = big["generate"]
    check("arc: too-large numbers", gen["refusedAtBytes"] == big["limitBytes"] + 1
          and gen["acceptedAtBytes"] == big["limitBytes"] and gen["padByte"] == 32)
    base = open(os.path.join(ARC, gen["from"]), "rb").read()
    over = base + bytes([gen["padByte"]]) * (gen["refusedAtBytes"] - len(base))
    check("arc: a file one byte over the limit is refused for its size", import_arc(over) == {"error": {"part": "size"}})
    at = import_arc(over[:-1])
    for sp in at.get("spaces", []):
        sp["icon"] = no_vs16(sp["icon"])
    want = {k: v for k, v in load(os.path.join(ARC, gen["acceptedExpected"])).items()
            if k not in ("description", "boostsFolder")}
    check("arc: a file exactly at the limit is imported", at == want)
    del over, at

    # coverage the task asks for
    def exp_of(sample):
        return load(os.path.join(ARC, sample[:-5] + ".expected.json"))

    def has(sample, fn):
        return fn(exp_of(sample))
    check("arc: 3- and 4-level nesting covered",
          has("nested-folders.json", lambda e: max(len(i["folderPath"]) for i in e["items"]) == 3))
    check("arc: more than 12 favorites covered",
          has("favorites-overflow.json", lambda e: e["counts"]["favorites"] == 12 and e["skipped"]["duplicates"] > 0))
    check("arc: extra favorites go to a Space of their own profile",
          has("favorites-overflow.json", lambda e: any(i["title"] == "Wiki" and i["space"] == "Work" for i in e["items"])
              and any(i["title"] == "Old intranet" and i["space"] == "Home" for i in e["items"])))
    check("arc: two profiles covered",
          has("favorites-two-profiles.json", lambda e: {s["arcProfile"] for s in e["spaces"]} == {"Default", "Profile 3"}
              and e["items"][0]["title"] == "Start page" and e["counts"]["favorites"] == 12))
    check("arc: every skipped kind covered",
          has("skipped-kinds.json", lambda e: all(v > 0 for k, v in e["skipped"].items()
                                                  if k not in ("duplicates", "orphans"))))
    check("arc: orphans covered", has("lenient-missing-parent.json", lambda e: e["skipped"]["orphans"] == 3))
    check("arc: orphans are zero elsewhere",
          all(exp_of(s)["skipped"]["orphans"] == 0 for s in samples
              if "error" not in exp_of(s) and s != "lenient-missing-parent.json"))
    check("arc: a Space with no pinned section covered",
          has("lenient-space-without-sections.json",
              lambda e: [s["note"] for s in e["spaces"]] == [None, "noPinnedSection", "noPinnedSection", None]))
    check("arc: custom titles covered",
          has("custom-titles.json", lambda e: sum(1 for i in e["items"] if i["customTitle"]) >= 4))
    check("arc: credentials and schemes covered",
          has("addresses.json", lambda e: e["skipped"]["other"] == 9 and e["skipped"]["duplicates"] == 1))
    raw_addresses = open(os.path.join(ARC, "addresses.json"), encoding="utf-8").read()
    check("arc: the addresses sample does contain credentials", "sam:hunter2@" in raw_addresses)
    raw_look = open(os.path.join(ARC, "space-appearance.json"), encoding="utf-8").read()
    check("arc: the appearance sample does contain U+FE0F", VS16 in raw_look)
    check("arc: recursion bound covered",
          has("lenient-very-deep-folders.json", lambda e: e["counts"]["pinnedTabs"] == 65 and e["skipped"]["other"] == 1))
    no_global = json.loads(open(os.path.join(ARC, "no-global-marker.json"), encoding="utf-8").read())
    check("arc: the no-global sample has no global marker",
          not any(isinstance(c, dict) and "global" in c for c in no_global["sidebar"]["containers"]))
    parts = {exp_of(s)["error"]["part"] for s in samples if s.startswith("damaged-")}
    check("arc: the damaged samples are exactly not JSON, no sidebar, no Spaces", parts == {"json", "sidebar", "spaces"}
          and len([s for s in samples if s.startswith("damaged-")]) == 3, str(parts))
    for s in samples:
        raw = open(os.path.join(ARC, s), "rb").read()
        if s == "damaged-truncated.json":
            try:
                json.loads(raw)
                check("arc: truncated file is not JSON", False)
            except ValueError:
                check("arc: truncated file is not JSON", True)
        else:
            json.loads(raw)
            check(f"arc: {s} is JSON", True)


# =============================================================================
# Backup
# =============================================================================
def semantic_problems(doc):
    """Reference checks a reader makes beyond the schema."""
    out = []
    ids = [r["id"] for coll in ("spaces", "items", "rules", "boosts", "archive") for r in doc.get(coll, [])]
    if len(ids) != len(set(ids)):
        out.append("duplicate id")
    spaces = {s["id"] for s in doc["spaces"]}
    items = {i["id"]: i for i in doc["items"]}
    for i in doc["items"]:
        if i["kind"] == "favorite":
            if i.get("spaceId") is not None:
                out.append("favorite with a Space")
        elif i.get("spaceId") not in spaces:
            out.append("danglingReference: item %s names a Space that is not in the file" % i["id"])
        p = i.get("parentId")
        if p is not None:
            if p not in items or items[p]["kind"] != "folder" or items[p].get("spaceId") != i.get("spaceId"):
                out.append("danglingReference: item %s has a bad parent" % i["id"])
        depth, cur = 0, i
        while cur.get("parentId") in items:
            cur = items[cur["parentId"]]
            depth += 1
        if i["kind"] == "folder" and depth > 2:
            out.append("folder deeper than 3 levels")
        if i["kind"] == "folder" and i.get("url") is not None:
            out.append("folder with url")
        if i["kind"] != "folder" and not i.get("url"):
            out.append("item without url")
        if i["kind"] == "splitPair" and not i.get("secondUrl"):
            out.append("split pair without secondUrl")
    for r in doc["rules"]:
        if r["matchValue"] == "" and not r.get("sourceApp"):
            out.append("rule with neither value nor source app")
        k, v = r["destinationKind"], r.get("destinationValue")
        if k == "miniWindow" and v is not None:
            out.append("miniWindow rule with a value")
        if k == "profile" and (not v or ":" not in v or v.startswith("safari")):
            out.append("bad profile destination")
        if k in ("space", "browser") and not v:
            out.append("rule without destination")
    for s in doc["spaces"]:
        if s["homeBrowser"].startswith("safari") and s.get("profile") is not None:
            out.append("Safari Space with a profile")
    return out


def check_backup():
    import jsonschema
    schema = load(SCHEMA)
    validator = jsonschema.Draft202012Validator(schema, format_checker=jsonschema.FormatChecker())
    jsonschema.Draft202012Validator.check_schema(schema)
    check("backup: date-time format is really checked",
          not jsonschema.FormatChecker().conforms("not a time", "date-time"))
    manifest = load(os.path.join(BACKUP, "expected-results.json"))
    listed = {f["file"]: f for f in manifest["files"]}
    on_disk = sorted(f for f in os.listdir(BACKUP) if f.endswith(".lifeboat.json"))
    check("backup: expected-results lists every backup file", sorted(listed) == on_disk,
          str(set(listed) ^ set(on_disk)))
    readme = open(os.path.join(BACKUP, "README.md"), encoding="utf-8").read()
    for f in on_disk + ["merge.expected.json", "expected-results.json"]:
        check(f"backup: README mentions {f}", f in readme)
    for name in on_disk:
        entry = listed.get(name, {})
        raw = open(os.path.join(BACKUP, name), "rb").read()
        check(f"backup: {name} no BOM, LF only", not raw.startswith(b"\xef\xbb\xbf") and b"\r" not in raw)
        try:
            doc = json.loads(raw)
        except ValueError:
            check(f"backup: {name} not JSON as stated", entry.get("schemaValid") is None
                  and entry.get("reason") == "notJson" and entry.get("result") == "refused")
            continue
        check_hosts(name, raw.decode("utf-8"))
        errors = sorted(validator.iter_errors(doc), key=lambda e: list(e.path))
        check(f"backup: {name} schema validity as stated", (not errors) == entry.get("schemaValid"),
              "; ".join(e.message[:80] for e in errors[:3]))
        # what a reader decides, in the order a reader must decide it
        if doc.get("format") != "lifeboat-backup":
            verdict = ("refused", "wrongFormat")
        elif isinstance(doc.get("version"), int) and doc["version"] > 1:
            verdict = ("refused", "newerVersion")
        elif errors:
            verdict = ("refused", "wrongShape")
        else:
            problems = semantic_problems(doc)
            dangling = [p for p in problems if p.startswith("danglingReference")]
            other = [p for p in problems if not p.startswith("danglingReference")]
            check(f"backup: {name} has no other semantic problem", not other, str(other))
            verdict = ("refused", "danglingReference") if dangling else ("ok", None)
        check(f"backup: {name} verdict", verdict == (entry.get("result"), entry.get("reason")),
              f"{verdict} vs {(entry.get('result'), entry.get('reason'))}")
        if verdict[0] == "ok":
            kinds = [i["kind"] for i in doc["items"]]
            counts = {"spaces": len(doc["spaces"]), "favorites": kinds.count("favorite"),
                      "pins": kinds.count("pin"), "folders": kinds.count("folder"),
                      "splitPairs": kinds.count("splitPair"), "rules": len(doc["rules"]),
                      "boosts": len(doc.get("boosts", [])), "archive": len(doc.get("archive", [])),
                      "tombstones": len(doc.get("tombstones", []))}
            check(f"backup: {name} counts", counts == entry.get("counts"), str(counts))
            check(f"backup: {name} javascriptTurnedOff",
                  [b["site"] for b in doc.get("boosts", []) if b.get("javascriptEnabled")]
                  == entry.get("javascriptTurnedOff"))
            for coll in ("spaces", "items", "rules", "boosts", "archive", "tombstones"):
                for r in doc.get(coll, []):
                    for key in ("updatedAt", "closedAt", "deletedAt"):
                        if key in r:
                            check(f"backup: {name} time ends with Z", r[key].endswith("Z"))
            orders = {}
            for i in doc["items"]:
                orders.setdefault((i.get("spaceId"), i.get("parentId")), []).append(i["order"])
            check(f"backup: {name} sibling orders distinct",
                  all(len(v) == len(set(v)) for v in orders.values()))

    # what the task asks valid-v1 to contain
    v1 = load(os.path.join(BACKUP, "valid-v1.lifeboat.json"))
    check("backup: valid-v1 has 4 Spaces", len(v1["spaces"]) == 4)
    check("backup: valid-v1 Spaces across chrome and safari",
          {s["homeBrowser"] for s in v1["spaces"]} == {"chrome", "safari"})
    check("backup: valid-v1 one Space has a profile", sum(1 for s in v1["spaces"] if s["profile"]) == 1)
    check("backup: valid-v1 has every item kind",
          {i["kind"] for i in v1["items"]} == {"favorite", "pin", "folder", "splitPair"})
    check("backup: valid-v1 has every match type",
          {r["matchType"] for r in v1["rules"]} == {"contains", "startsWith", "hostIs", "hostEndsWith", "regex"})
    check("backup: valid-v1 has every destination kind",
          {r["destinationKind"] for r in v1["rules"]} == {"space", "browser", "profile", "miniWindow"})
    check("backup: valid-v1 has two Boosts, one with JavaScript",
          len(v1["boosts"]) == 2 and sum(1 for b in v1["boosts"] if b.get("javascript")) == 1)
    check("backup: valid-v1 has shortcuts and modules",
          bool(v1["settings"].get("shortcuts")) and bool(v1["settings"].get("modules")))
    items = {i["id"]: i for i in v1["items"]}
    depth3 = any(items.get(items.get(i.get("parentId"), {}).get("parentId"), {}).get("parentId") is None
                 and items.get(items.get(i.get("parentId"), {}).get("parentId")) is not None
                 for i in v1["items"] if i["kind"] == "folder")
    check("backup: valid-v1 has folders nested 3 deep", depth3)
    for sc in v1["settings"]["shortcuts"].values():
        mods = sc.split("+")[:-1]
        check(f"backup: shortcut {sc!r} modifier order",
              mods == [m for m in ("Ctrl", "Alt", "Shift", "Cmd") if m in mods])
    arch = load(os.path.join(BACKUP, "valid-v1-with-archive.lifeboat.json"))
    check("backup: archive has every reason",
          {a["reason"] for a in arch["archive"]} == {"auto", "manual", "clear", "spaceDeleted", "miniWindow"})
    check("backup: newer versions are 99",
          load(os.path.join(BACKUP, "newer-version.lifeboat.json"))["version"] == 99
          and load(os.path.join(BACKUP, "newer-version-other-shape.lifeboat.json"))["version"] == 99)

    # the merge trio
    device = load(os.path.join(BACKUP, "merge-device.lifeboat.json"))
    incoming = load(os.path.join(BACKUP, "merge-incoming.lifeboat.json"))
    expected = load(os.path.join(BACKUP, "merge.expected.json"))
    merged, deleted = merge_ref.merge(device, incoming)
    got = merge_ref.by_content(merged, deleted, device)
    want = {k: v for k, v in expected.items() if k != "description"}
    for key in want:
        check(f"backup: merge {key}", got.get(key) == want[key],
              "\n   got  " + json.dumps(got.get(key), ensure_ascii=False)[:1500]
              + "\n   want " + json.dumps(want[key], ensure_ascii=False)[:1500])
    check("backup: merge keys", set(got) == set(want))
    errors = list(validator.iter_errors(merged))
    check("backup: merged document is schema-valid", not errors)
    check("backup: merged document has no semantic problem", not semantic_problems(merged),
          str(semantic_problems(merged)))
    # no ties: every matched pair has a strict winner, or the fixture would be ambiguous
    dev_by_id = {r["id"]: r for c in ("spaces", "items", "rules", "boosts") for r in device.get(c, [])}
    for c in ("spaces", "items", "rules", "boosts"):
        for r in incoming.get(c, []):
            if r["id"] in dev_by_id:
                check(f"backup: merge same-id pair {r['id']} has a strict winner",
                      r.get("updatedAt") != dev_by_id[r["id"]].get("updatedAt"))
    # an item on both sides appears once
    urls = [(i["space"], i["kind"], normalise(i["url"]), normalise(i["secondUrl"]) if i["secondUrl"] else None)
            for i in expected["items"] if i["kind"] != "folder"]
    check("backup: merge result has no duplicate item", len(urls) == len(set(urls)))


# =============================================================================
# Bookmarks HTML
# =============================================================================
BM_ITEM_KEYS = {"kind", "title", "customTitle", "url", "folderPath"}


def bookmarks_consistency(name, exp):
    if "error" in exp:
        check(f"{name}: error shape", set(exp) == {"description", "error"} and set(exp["error"]) == {"part"})
        check(f"{name}: part name", exp["error"]["part"] in ("size", "format"))
        return
    check(f"{name}: keys", set(exp) == {"description", "exportedBy", "counts", "skipped", "items"}, str(sorted(exp)))
    check(f"{name}: exportedBy", exp["exportedBy"] in ("chrome", "firefox", "safari", "other"))
    kinds = [i["kind"] for i in exp["items"]]
    check(f"{name}: counts", exp["counts"] == {"folders": kinds.count("folder"), "pinnedTabs": kinds.count("pin")})
    check(f"{name}: skipped keys", set(exp["skipped"]) == {"duplicates", "nonWeb"}
          and all(isinstance(v, int) and v >= 0 for v in exp["skipped"].values()))
    item_checks(name, exp["items"], None, id_key=None, with_space=False, keys=BM_ITEM_KEYS)


def check_bookmarks():
    files = sorted(f for f in os.listdir(BOOKMARKS) if not f.startswith("."))
    samples = [f for f in files if f.endswith(".html")]
    expected = [f for f in files if f.endswith(".expected.json")]
    check("bookmarks: samples exist", len(samples) >= 10)
    for s in samples:
        check(f"bookmarks: {s} has an expected file", s[:-5] + ".expected.json" in expected)
    for e in expected:
        check(f"bookmarks: {e} has a sample", e == "into-existing-space.expected.json" or e[:-14] + ".html" in samples)
    readme = open(os.path.join(BOOKMARKS, "README.md"), encoding="utf-8").read()
    for f in samples + ["into-existing-space.expected.json"]:
        check(f"bookmarks: README mentions {f}", f in readme)
    results = {}
    for s in samples:
        exp = load(os.path.join(BOOKMARKS, s[:-5] + ".expected.json"))
        bookmarks_consistency(s, exp)
        check(f"bookmarks: {s} is refused exactly when its name starts with damaged-",
              ("error" in exp) == s.startswith("damaged-"))
        raw = open(os.path.join(BOOKMARKS, s), "rb").read()
        try:
            check_hosts(s, raw.decode("utf-8"))
        except UnicodeDecodeError:
            check_hosts(s, raw.decode("iso-8859-1"))
        got = import_bookmarks(raw)
        want = {k: v for k, v in exp.items() if k not in ("description", "exportedBy")}
        check(f"bookmarks: {s} reference reader agrees", got == want, first_difference(got, want))
        results[s] = got
        if "error" not in got:      # importing the same file again into the same Space adds nothing
            added, dup = add_to_space(got["items"], got)
            check(f"bookmarks: {s} imported twice adds nothing",
                  added == [] and dup == got["counts"]["pinnedTabs"])

    # the shapes of the three browsers' own exports
    raw = {s: open(os.path.join(BOOKMARKS, s), "rb").read() for s in samples}
    check("bookmarks: chrome sample has CRLF line ends and a marked toolbar",
          b"\r\n" in raw["chrome.html"] and b"\n" not in raw["chrome.html"].replace(b"\r\n", b"")
          and b'PERSONAL_TOOLBAR_FOLDER="true"' in raw["chrome.html"] and b"ICON=\"data:image/png;base64," in raw["chrome.html"])
    check("bookmarks: firefox sample has LF line ends, place: links and the unfiled folder",
          b"\r" not in raw["firefox.html"] and b'HREF="place:' in raw["firefox.html"]
          and b'UNFILED_BOOKMARKS_FOLDER="true"' in raw["firefox.html"] and b"<HR>" in raw["firefox.html"]
          and raw["firefox.html"].rstrip().endswith(b"</DL>"))
    check("bookmarks: safari sample has tabs, FOLDED, the Reading List and no outer list",
          b"\t<DT><H3 FOLDED>Favorites</H3>" in raw["safari.html"] and b'id="com.apple.ReadingList"' in raw["safari.html"]
          and raw["safari.html"].index(b"<DT>") < raw["safari.html"].index(b"<DL>"))
    check("bookmarks: the toolbar folder is not created",
          not any(i["title"] in ("Bookmarks bar", "Bookmarks Toolbar") for s in ("chrome.html", "firefox.html")
                  for i in results[s]["items"]))
    check("bookmarks: deeper than three levels covered",
          b"Rejected" in raw["deep-folders.html"]
          and max(len(i["folderPath"]) for i in results["deep-folders.html"]["items"]) == 3)
    check("bookmarks: duplicates covered", results["duplicates.html"]["skipped"]["duplicates"] == 4)
    check("bookmarks: non-web links covered", results["non-web-links.html"]["skipped"]["nonWeb"] == 13
          and all(x in raw["non-web-links.html"] for x in (b"javascript:", b"file:", b"place:")))
    check("bookmarks: credentials covered", b"sam:hunter2@" in raw["credentials.html"])
    check("bookmarks: entities and non-ASCII covered",
          b"&amp;" in raw["entities-and-unicode.html"] and b"&#x1F6DF;" in raw["entities-and-unicode.html"]
          and any(ord(c) > 0x2FF for i in results["entities-and-unicode.html"]["items"] for c in i["title"]))
    check("bookmarks: an empty folder covered",
          sum(1 for i in results["empty-folders.html"]["items"] if i["kind"] == "folder") == 8)
    check("bookmarks: a refused file covered",
          [s for s in samples if s.startswith("damaged-")] ==
          ["damaged-chrome-json.html", "damaged-empty.html", "damaged-not-a-bookmarks-file.html"])
    try:
        raw["legacy-latin1.html"].decode("utf-8")
        check("bookmarks: the latin-1 sample is not UTF-8", False)
    except UnicodeDecodeError:
        check("bookmarks: the latin-1 sample is not UTF-8", True)
    check("bookmarks: every other sample is UTF-8 without a BOM",
          all(not raw[s].startswith(b"\xef\xbb\xbf") and (s == "legacy-latin1.html" or raw[s].decode("utf-8") is not None)
              for s in samples))
    over = raw["chrome.html"] + b" " * (64 * 1024 * 1024 + 1 - len(raw["chrome.html"]))
    check("bookmarks: a file over 64 MB is refused for its size", import_bookmarks(over) == {"error": {"part": "size"}})
    check("bookmarks: a file of exactly 64 MB is read", import_bookmarks(over[:-1]) == results["chrome.html"])
    del over
    check("bookmarks: .gitattributes keeps the bytes",
          "*.html -text" in open(os.path.join(BOOKMARKS, ".gitattributes"), encoding="utf-8").read())

    # into a Space that already has pins
    ex = load(os.path.join(BOOKMARKS, "into-existing-space.expected.json"))
    check("bookmarks: existing keys", set(ex) == {"description", "sample", "existing", "addedCounts", "added", "skipped"})
    item_checks("into-existing-space existing", ex["existing"], None, id_key=None, with_space=False, keys=BM_ITEM_KEYS)
    added, dup = add_to_space(ex["existing"], results[ex["sample"]])
    check("bookmarks: existing Space, added", added == ex["added"], first_difference(added, ex["added"]))
    check("bookmarks: existing Space, skipped", ex["skipped"] == {"duplicates": dup, "nonWeb": results[ex["sample"]]["skipped"]["nonWeb"]}
          and dup == 3)
    kinds = [i["kind"] for i in ex["added"]]
    check("bookmarks: existing Space, counts",
          ex["addedCounts"] == {"folders": kinds.count("folder"), "pinnedTabs": kinds.count("pin")})


# =============================================================================
# search-spaces
# =============================================================================
SEARCH_PARTS = ("size", "json", "format", "version", "spaces")
SEARCH_ITEM_KEYS = {"space", "kind", "title", "customTitle", "url", "folderPath"}
# The exporting browser's palette (its Spaces.swift), as red, green, blue from 0 to 1. Index 0 is "none".
SEARCH_PALETTE = {1: ("0.26", "0.52", "0.96"), 2: ("0.20", "0.66", "0.45"), 3: ("0.96", "0.62", "0.20"),
                  4: ("0.90", "0.33", "0.40"), 5: ("0.62", "0.40", "0.90")}


def search_consistency(name, exp):
    if "error" in exp:
        check(f"{name}: error shape", set(exp) == {"description", "error"} and set(exp["error"]) == {"part"})
        check(f"{name}: part name", exp["error"]["part"] in SEARCH_PARTS)
        return
    check(f"{name}: keys", set(exp) == {"description", "counts", "skipped", "spaces", "items"}, str(sorted(exp)))
    items, spaces = exp["items"], exp["spaces"]
    kinds = [i["kind"] for i in items]
    check(f"{name}: counts", exp["counts"] == {"spaces": len(spaces), "folders": kinds.count("folder"),
                                               "pinnedTabs": kinds.count("pin"), "favorites": kinds.count("favorite")})
    check(f"{name}: skipped keys", set(exp["skipped"]) == {"openTabs", "duplicates", "other"}
          and all(isinstance(v, int) and v >= 0 for v in exp["skipped"].values()))
    check(f"{name}: at most 12 favorites", kinds.count("favorite") <= 12)
    names = [s["name"] for s in spaces]
    check(f"{name}: space names unique", len({n.lower() for n in names}) == len(names))
    for sp in spaces:
        check(f"{name}: space keys", set(sp) == {"name", "color", "icon", "searchProfile"}, str(sorted(sp)))
        check(f"{name}: colour {sp['color']}", bool(re.match(r"^#[0-9A-F]{6}$", sp["color"])))
        check(f"{name}: icon", sp["icon"] is None or re.match(r"^symbol:\S+$", sp["icon"]) is not None)
        check(f"{name}: name and profile", sp["name"] == sp["name"].strip() != "" and sp["searchProfile"].strip() != "")
    grouped_in_order(name, items, names)
    item_checks(name, items, names, id_key=None, keys=SEARCH_ITEM_KEYS)
    check(f"{name}: no custom titles", all(i["customTitle"] is None for i in items))


def check_search():
    from decimal import Decimal, ROUND_HALF_UP
    for index, rgb in SEARCH_PALETTE.items():
        want = "#" + "".join("%02X" % int((Decimal(c) * 255).quantize(Decimal(1), rounding=ROUND_HALF_UP)) for c in rgb)
        check(f"search-spaces: palette index {index} is {want}", search_ref.COLOURS[index] == want)
    files = sorted(os.listdir(SEARCH))
    samples = [f for f in files if f.endswith(".json") and not f.endswith(".expected.json")]
    expected = [f for f in files if f.endswith(".expected.json")]
    check("search-spaces: samples exist", len(samples) >= 8)
    for s in samples:
        check(f"search-spaces: {s} has an expected file", s[:-5] + ".expected.json" in expected)
    for e in expected:
        check(f"search-spaces: {e} has a sample", e[:-14] + ".json" in samples)
    readme = open(os.path.join(SEARCH, "README.md"), encoding="utf-8").read()
    for f in samples:
        check(f"search-spaces: README mentions {f}", f in readme)
    for index, colour in search_ref.COLOURS.items():
        check(f"search-spaces: README gives colour {index}", f"`{colour}`" in readme)
    results = {}
    for s in samples:
        exp = load(os.path.join(SEARCH, s[:-5] + ".expected.json"))
        search_consistency(s, exp)
        check(f"search-spaces: {s} is refused exactly when its name starts with damaged-",
              ("error" in exp) == s.startswith("damaged-"))
        raw = open(os.path.join(SEARCH, s), "rb").read()
        check(f"search-spaces: {s} no BOM, LF only", not raw.startswith(b"\xef\xbb\xbf") and b"\r" not in raw)
        check_hosts(s, raw.decode("utf-8"))
        got = search_ref.import_search(raw)
        want = {k: v for k, v in exp.items() if k != "description"}
        check(f"search-spaces: {s} reference reader agrees", got == want, first_difference(got, want))
        results[s] = got
        if "error" not in got:
            doc = json.loads(raw)
            check(f"search-spaces: {s} says what it is", doc["format"] == "search-spaces")
    parts = sorted(results[s]["error"]["part"] for s in samples if s.startswith("damaged-"))
    check("search-spaces: every refusal but size has a sample", parts == ["format", "format", "json", "spaces", "version"],
          str(parts))
    simple = open(os.path.join(SEARCH, "simple.json"), "rb").read()
    over = simple + b" " * (64 * 1024 * 1024 + 1 - len(simple))
    check("search-spaces: a file over 64 MB is refused for its size",
          search_ref.import_search(over) == {"error": {"part": "size"}})
    check("search-spaces: a file of exactly 64 MB is read", search_ref.import_search(over[:-1]) == results["simple.json"])
    del over
    # what the samples are there to cover
    two = results["two-profiles.json"]
    check("search-spaces: favorites per profile and the limit of 12 covered",
          two["counts"]["favorites"] == 12 and {s["searchProfile"] for s in two["spaces"]} == {"Personal", "Work"}
          and any(i["title"] == "Time tracking" and i["space"] == "Office" for i in two["items"])
          and any(i["title"] == "Side notes" and i["space"] == "Home" for i in two["items"]))
    look = results["colours-and-icons.json"]
    check("search-spaces: every palette colour covered",
          set(search_ref.COLOURS.values()) <= {s["color"] for s in look["spaces"]})
    check("search-spaces: open tabs are counted, never imported",
          results["nested-folders.json"]["skipped"]["openTabs"] == 3
          and not any("standup" in (i["url"] or "") for i in results["nested-folders.json"]["items"]))
    check("search-spaces: folders deeper than three covered",
          max(len(i["folderPath"]) for i in results["nested-folders.json"]["items"]) == 3
          and not any(i["title"] in ("Archive 2025", "Rejected") for i in results["nested-folders.json"]["items"]))
    deep = results["lenient-very-deep-folders.json"]
    check("search-spaces: no depth limit covered",
          deep["counts"] == {"spaces": 1, "folders": 3, "pinnedTabs": 300, "favorites": 0}
          and deep["items"][3]["title"] == "Page 300" and deep["items"][-1]["folderPath"] == ["Level 1"])
    check("search-spaces: credentials covered",
          b"sam:hunter2@" in open(os.path.join(SEARCH, "addresses.json"), "rb").read())
    # the samples are in the shape the exporter itself writes: sorted keys and every list it always writes
    for s in ("simple.json", "colours-and-icons.json", "two-profiles.json", "nested-folders.json", "addresses.json",
              "lenient-very-deep-folders.json"):
        doc = json.loads(open(os.path.join(SEARCH, s), encoding="utf-8").read())
        text = open(os.path.join(SEARCH, s), encoding="utf-8").read()
        check(f"search-spaces: {s} is written as the exporter writes",
              text == json.dumps(doc, indent=2, sort_keys=True, ensure_ascii=False, separators=(",", " : ")) + "\n"
              and set(doc) == {"format", "version", "exported", "profiles"}
              and all(set(p) == {"name", "everySpace", "spaces"} for p in doc["profiles"])
              and all({"name", "colour", "pins", "folders", "tabs", "groups"} <= set(sp)
                      for p in doc["profiles"] for sp in p["spaces"])
              and all({"title", "url", "listed"} <= set(pin) for p in doc["profiles"]
                      for sp in p["spaces"] for pin in sp["pins"]))


BOOKMARKS = os.path.join(ROOT, "shared/fixtures/bookmarks-html")
SEARCH = os.path.join(ROOT, "shared/fixtures/search-spaces")

check_arc()
check_backup()
check_bookmarks()
check_search()

print(f"\n{passed} checks passed, {len(failed)} failed")
sys.exit(1 if failed else 0)
