"""Writes the backup fixtures (shared/fixtures/backup). Throwaway tooling, not part of the product.

Usage: python3 -I backup_build.py <output directory>

merge.expected.json and expected-results.json are written out by hand below. merge_ref.py is a
separate implementation of the Merge rules; check_all.py compares the two.
"""
import json
import os
import sys

OUT = sys.argv[1]
FILES = {}


def gid(side, kind, n):
    """Readable ids: side letter x8, then record kind (1 space, 2 item, 3 rule, 4 boost, 5 archive)."""
    return f"{side * 8}-{kind:04d}-4000-8000-{n:012d}"


def dumps(obj):
    return json.dumps(obj, indent=2, ensure_ascii=False) + "\n"


def t(day, clock="10:00:00"):
    return f"2026-11-{day:02d}T{clock}Z"


def space(sid, name, color, icon, browser, profile, profile_name, period, order, updated=None, **extra):
    s = {"id": sid, "name": name, "color": color, "icon": icon, "homeBrowser": browser,
         "profile": profile, "profileName": profile_name, "archivePeriod": period, "order": order}
    if updated:
        s["updatedAt"] = updated
    s.update(extra)
    return s


def item(iid, space_id, parent, kind, title, url, order, updated=None, **extra):
    it = {"id": iid, "spaceId": space_id, "parentId": parent, "kind": kind, "title": title,
          "customTitle": extra.pop("customTitle", None), "url": url, "order": order}
    if kind == "splitPair":
        it["secondUrl"] = extra.pop("secondUrl")
        it["secondTitle"] = extra.pop("secondTitle", None)
    if kind == "folder":
        it["collapsed"] = extra.pop("collapsed", False)
    if updated:
        it["updatedAt"] = updated
    it.update(extra)
    return it


def rule(rid, match_type, value, source, dest_kind, dest_value, enabled, order, updated=None, **extra):
    r = {"id": rid, "matchType": match_type, "matchValue": value, "sourceApp": source,
         "destinationKind": dest_kind, "destinationValue": dest_value, "enabled": enabled, "order": order}
    if updated:
        r["updatedAt"] = updated
    r.update(extra)
    return r


def document(exported, product, spaces, items, rules, settings, boosts=None, archive=None,
             tombstones=None, fallback="miniWindow", version=1, app_version="1.0.0"):
    doc = {"format": "lifeboat-backup", "version": version, "exportedAt": exported,
           "app": {"product": product, "version": app_version},
           "spaces": spaces, "items": items, "rules": rules,
           "routingFallback": {"kind": fallback}}
    if boosts is not None:
        doc["boosts"] = boosts
    doc["settings"] = settings
    if archive is not None:
        doc["archive"] = archive
    if tombstones is not None:
        doc["tombstones"] = tombstones
    return doc


# =============================================================================
# valid-v1.lifeboat.json
# =============================================================================
def build_valid_v1():
    A = lambda kind, n: gid("a", kind, n)
    work, home, research, travel = A(1, 1), A(1, 2), A(1, 3), A(1, 4)
    spaces = [
        space(work, "Work", "#3366CC", "symbol:briefcase", "chrome", "Profile 1", "Company", "12h", 1, "2026-11-28T09:15:00Z"),
        space(home, "Home", "#CC6633", "🏡", "safari", None, None, "24h", 2, "2026-11-20T18:40:00Z"),
        space(research, "Research", "#339966", None, "chrome", None, None, "7d", 3, "2026-11-12T08:00:00Z"),
        space(travel, "Travel", "#8B5CF6", "✈️", "safari", None, None, "never", 4, "2026-10-30T21:05:00Z"),
    ]
    u = "2026-11-25T12:00:00Z"
    items = [
        # Favorites: shared by every Space, so spaceId is null.
        item(A(2, 1), None, None, "favorite", "Inbox – Example Mail", "https://mail.example.com/inbox", 1, u),
        item(A(2, 2), None, None, "favorite", "Team Calendar", "https://calendar.example.com/week", 2, u, customTitle="Calendar"),
        item(A(2, 3), None, None, "favorite", "Example Chat", "https://chat.example.com/", 3, u, icon="💬"),
        # Work
        item(A(2, 10), work, None, "pin", "Issue tracker", "https://tracker.example.com/board", 1, u),
        item(A(2, 11), work, None, "pin", "Team handbook – Example Docs", "https://docs.example.com/handbook", 2, u,
             customTitle="Handbook", peekDisabled=True),
        item(A(2, 12), work, None, "folder", "Planning", None, 3, u),
        item(A(2, 13), work, A(2, 12), "pin", "Roadmap 2026", "https://docs.example.com/planning/roadmap", 1, u),
        item(A(2, 14), work, A(2, 12), "folder", "Q3", None, 2, u),
        item(A(2, 15), work, A(2, 14), "pin", "Q3 goals", "https://docs.example.com/planning/q3/goals", 1, u),
        item(A(2, 16), work, A(2, 14), "folder", "Budget", None, 2, u, collapsed=True),
        item(A(2, 17), work, A(2, 16), "pin", "Q3 budget", "https://sheets.example.com/d/q3-budget", 1, u),
        # Listed before the split pair on purpose: readers sort siblings by 'order'.
        item(A(2, 19), work, None, "pin", "CI dashboard", "https://ci.example.com/pipelines", 5, u, icon="symbol:hammer"),
        item(A(2, 18), work, None, "splitPair", "Spec", "https://docs.example.com/spec", 4, u,
             secondUrl="https://tracker.example.com/board?view=list", secondTitle="Board – list view"),
        # Home
        item(A(2, 20), home, None, "pin", "Example News", "https://news.example.org/", 1, u),
        item(A(2, 21), home, None, "folder", "Recipes", None, 2, u, collapsed=True),
        item(A(2, 22), home, A(2, 21), "pin", "Weeknight dinners", "https://recipes.example.net/collections/weeknight", 1, u),
        item(A(2, 23), home, A(2, 21), "pin", "Meal planner", "https://recipes.example.net/planner?week=current", 2, u),
        # Research: 'order' is a number, not an index. 1.5 sorts between 1 and 2.
        item(A(2, 30), research, None, "pin", "Paper search", "https://papers.example.org/search", 1, u),
        item(A(2, 31), research, None, "pin", "Reading notes", "https://notes.example.org/n/reading", 2, u),
        item(A(2, 32), research, None, "pin", "Dataset catalogue", "https://data.example.org/catalogue", 1.5, u),
        # Travel
        item(A(2, 40), travel, None, "pin", "Bookings", "https://stays.example.net/bookings", 1, u),
    ]
    rules = [   # out of order on purpose: readers sort by 'order'
        rule(A(3, 4), "hostEndsWith", "example.net", None, "browser", "safari", True, 4, u),
        rule(A(3, 1), "hostIs", "meet.example.com", None, "space", work, True, 1, u),
        rule(A(3, 2), "contains", "tracker.example.com/board", None, "space", work, True, 2, u),
        rule(A(3, 3), "startsWith", "https://docs.example.com/planning", None, "profile", "chrome:Profile 1", True, 3, u),
        rule(A(3, 5), "regex", "^https://([a-z0-9-]+\\.)?example\\.org/tickets/\\d+", None, "miniWindow", None, True, 5, u),
        rule(A(3, 6), "contains", "", "com.tinyspeck.slackmacgap", "browser", "chrome", True, 6, u),
        rule(A(3, 7), "hostIs", "news.example.org", "Mail", "space", home, False, 7, u),
    ]
    boosts = [
        {"id": A(4, 1), "site": "news.example.org", "enabled": True, "tint": "#FFCC00", "colorScheme": "dark",
         "font": "Georgia", "textSize": 110, "hiddenElements": [".ad-banner", "#newsletter-popup"],
         "css": "article { max-width: 42rem; }\n", "javascript": "", "javascriptEnabled": False, "updatedAt": u},
        {"id": A(4, 2), "site": "video.example.net", "enabled": True, "tint": None, "colorScheme": None,
         "font": None, "textSize": None, "hiddenElements": [], "css": "",
         "javascript": "document.documentElement.classList.add('wide');\n", "javascriptEnabled": True,
         "updatedAt": u},
    ]
    settings = {
        "appearance": "dark", "sidebarMode": "dockedLeft", "compactSidebar": False,
        "connectedBrowsers": ["chrome", "safari"],
        "miniWindowEnabled": True, "miniWindowBrowser": None, "miniWindowIdleHours": 6,
        "archiveRetentionDays": 30, "commandBarReplacesNewTab": True, "spacePerWindow": False,
        "checkForUpdates": True, "searchEngine": "https://search.example.com/find?q=%s",
        "shortcuts": {
            "commandBar.open": "Ctrl+Cmd+K", "sidebar.toggle": "Ctrl+Cmd+S",
            "space.switch1": "Ctrl+1", "space.switch2": "Ctrl+2",
            "tab.copyUrl": "Shift+Cmd+C", "tab.copyMarkdownLink": "Alt+Shift+Cmd+C",
            "tab.switchToPrevious": "Ctrl+Alt+P", "miniWindow.new": "",
        },
        "modules": {"spaces": True, "sidebar": True, "miniWindow": True, "routing": True, "commandBar": True,
                    "quickKeys": True, "autoArchive": True, "arcImport": True, "backup": True, "peek": True,
                    "splitView": True, "boosts": True, "media": False, "pairing": True},
    }
    tombstones = [{"id": A(2, 99), "deletedAt": "2026-11-20T08:00:00Z"}]
    return document("2026-12-01T10:30:00Z", "mac", spaces, items, rules, settings, boosts, None, tombstones)


# =============================================================================
# valid-v1-with-archive.lifeboat.json
# =============================================================================
def build_with_archive():
    B = lambda kind, n: gid("b", kind, n)
    work, home, gone = B(1, 1), B(1, 2), B(1, 9)
    spaces = [
        space(work, "Work", "#3366CC", "symbol:briefcase", "chrome", None, None, "30d", 1, "2026-11-28T09:15:00Z"),
        space(home, "Home", "#CC6633", "🏡", "brave", "Default", "Personal", "12h", 2, "2026-11-20T18:40:00Z"),
    ]
    u = "2026-11-25T12:00:00Z"
    items = [
        item(B(2, 1), None, None, "favorite", "Inbox – Example Mail", "https://mail.example.com/inbox", 1, u),
        item(B(2, 10), work, None, "pin", "Issue tracker", "https://tracker.example.com/board", 1, u),
        item(B(2, 20), home, None, "folder", "Recipes", None, 1, u),
        item(B(2, 21), home, B(2, 20), "pin", "Weeknight dinners", "https://recipes.example.net/collections/weeknight", 1, u),
    ]
    rules = [rule(B(3, 1), "hostIs", "meet.example.com", None, "space", work, True, 1, u)]
    archive = [
        {"id": B(5, 1), "title": "Pull request #482", "url": "https://code.example.com/acme/harbour/pull/482",
         "spaceId": work, "spaceName": "Work", "browser": "chrome", "closedAt": "2026-11-30T21:04:05Z", "reason": "auto"},
        {"id": B(5, 2), "title": "Film listings", "url": "https://cinema.example.org/tonight",
         "spaceId": home, "spaceName": "Home", "browser": "brave", "closedAt": "2026-11-30T19:30:00Z", "reason": "manual"},
        {"id": B(5, 3), "title": "Stack trace search", "url": "https://search.example.com/?q=EPIPE+broken+pipe",
         "spaceId": work, "spaceName": "Work", "browser": "chrome", "closedAt": "2026-11-29T17:45:12Z", "reason": "clear"},
        # Its Space was deleted and is not in this file. spaceName keeps the entry readable.
        {"id": B(5, 4), "title": "Launch checklist", "url": "https://docs.example.com/d/launch-checklist",
         "spaceId": gone, "spaceName": "Old project", "browser": "safari", "closedAt": "2026-11-27T09:00:00Z", "reason": "spaceDeleted"},
        # A mini window belongs to no Space.
        {"id": B(5, 5), "title": "Parcel tracking", "url": "https://post.example.net/track/RR123456785PT",
         "spaceId": None, "spaceName": None, "browser": "chrome", "closedAt": "2026-11-26T14:20:00Z", "reason": "miniWindow"},
        # Fractional seconds are accepted; the browser is unknown.
        {"id": B(5, 6), "title": "Standup notes", "url": "https://docs.example.com/d/standup-notes",
         "spaceId": work, "spaceName": "Work", "browser": None, "closedAt": "2026-11-25T08:15:30.250Z", "reason": "auto"},
    ]
    settings = {"archiveRetentionDays": None, "connectedBrowsers": ["chrome", "brave"]}
    return document("2026-12-01T10:45:00Z", "extension", spaces, items, rules, settings, None, archive, None,
                    fallback="activeSpace")


# =============================================================================
# valid-v1-unknown-properties.lifeboat.json
# =============================================================================
def build_unknown():
    C = lambda kind, n: gid("c", kind, n)
    sp = C(1, 1)
    u = "2026-11-25T12:00:00Z"
    doc = document(
        "2026-12-01T11:00:00Z", "windows",
        [space(sp, "Lab", "#14B8A6", "symbol:flask", "orion", None, None, "24h", 1, u, futureSpaceField={"pinnedFirst": True})],
        [item(C(2, 1), None, None, "favorite", "Example Chat", "https://chat.example.com/", 1, u, futureItemField="kept"),
         item(C(2, 2), sp, None, "pin", "Experiments", "https://lab.example.org/experiments", 1, u, futureItemField=42)],
        [rule(C(3, 1), "hostIs", "lab.example.org", None, "space", sp, True, 1, u, futureRuleField=[1, 2, 3])],
        {"appearance": "system", "futureSetting": 3,
         "shortcuts": {"commandBar.open": "Ctrl+K", "future.command": "Ctrl+Alt+F"},
         "modules": {"boosts": True, "futureFeature": True}},
        [{"id": C(4, 1), "site": "lab.example.org", "enabled": True, "css": "body { font-size: 110%; }",
          "updatedAt": u, "futureBoostField": None}],
        None,
        [{"id": C(2, 99), "deletedAt": "2026-11-20T08:00:00Z", "futureTombstoneField": "x"}])
    doc["app"]["build"] = 1234
    doc["routingFallback"]["futureFallbackField"] = True
    doc["futureTopLevelField"] = {"anything": ["goes", 1, None]}
    return doc


# =============================================================================
# newer versions and damaged files
# =============================================================================
def small_valid(letter):
    X = lambda kind, n: gid(letter, kind, n)
    sp = X(1, 1)
    u = "2026-11-25T12:00:00Z"
    return document(
        "2026-12-01T11:15:00Z", "mac",
        [space(sp, "Work", "#3366CC", "symbol:briefcase", "chrome", None, None, "12h", 1, u)],
        [item(X(2, 1), None, None, "favorite", "Example Chat", "https://chat.example.com/", 1, u),
         item(X(2, 2), sp, None, "pin", "Issue tracker", "https://tracker.example.com/board", 1, u)],
        [rule(X(3, 1), "hostIs", "meet.example.com", None, "space", sp, True, 1, u)],
        {"appearance": "light"})


def build_newer():
    doc = small_valid("f")
    doc["version"] = 99
    doc["exportedAt"] = "2031-03-01T12:00:00Z"
    doc["app"]["version"] = "9.0.0"
    return doc


def build_newer_other_shape():
    return {
        "format": "lifeboat-backup", "version": 99, "exportedAt": "2031-03-01T12:00:00Z",
        "app": {"product": "mac", "version": "9.0.0"},
        "workspaces": {"byId": {"w1": {"label": "Work", "tint": "oklch(0.6 0.15 250)"}}, "order": ["w1"]},
        "spaces": {"moved": "see workspaces"},
        "items": {"w1": [{"type": "pin", "href": "https://tracker.example.com/board"}]},
        "rules": "see routing", "routing": {"table": []},
        "routingFallback": "miniWindow", "settings": [],
    }


def build_wrong_format():
    doc = small_valid("f")
    doc["format"] = "lifeboat-boost"
    return doc


def build_wrong_shape():
    doc = small_valid("f")
    doc["spaces"] = {s["id"]: {"name": s["name"]} for s in doc["spaces"]}
    del doc["items"]
    return doc


def build_dangling():
    doc = small_valid("f")
    doc["items"].append(item(gid("f", 2, 3), gid("f", 1, 9), None, "pin", "Lost pin",
                             "https://example.com/lost", 1, "2026-11-25T12:00:00Z"))
    return doc


# =============================================================================
# The merge trio
# =============================================================================
D = lambda kind, n: gid("d", kind, n)
E = lambda kind, n: gid("e", kind, n)


def build_merge_device():
    work, home, reading = D(1, 1), D(1, 2), D(1, 3)
    spaces = [
        space(work, "Work", "#3366CC", "symbol:briefcase", "chrome", "Profile 1", "Company", "12h", 1, t(10)),
        space(home, "Home", "#CC6633", "🏡", "safari", None, None, "24h", 2, t(12)),
        space(reading, "Reading List", "#339966", None, "chrome", None, None, "7d", 3, t(1)),
    ]
    items = [
        item(D(2, 1), None, None, "favorite", "Example Mail", "https://mail.example.com/", 1, t(10)),
        item(D(2, 2), None, None, "favorite", "Team Calendar", "https://calendar.example.com/week", 2, t(10)),
        item(D(2, 10), work, None, "pin", "Issue tracker", "https://tracker.example.com/board", 1, t(10)),
        item(D(2, 11), work, None, "pin", "Handbook", "https://docs.example.com/handbook/", 2, t(8)),
        item(D(2, 12), work, None, "folder", "Reading", None, 3, t(15)),
        item(D(2, 13), work, D(2, 12), "pin", "Style guide", "https://docs.example.com/style", 1, t(9)),
        item(D(2, 14), work, D(2, 12), "folder", "Papers", None, 2, t(2)),
        item(D(2, 15), work, D(2, 14), "pin", "Paper A", "https://papers.example.org/a", 1, t(2)),
        item(D(2, 16), work, None, "pin", "Old wiki", "https://wiki.example.com/old", 4, t(3)),
        item(D(2, 17), work, None, "pin", "Build status", "https://ci.example.com/status", 5, t(22, "08:00:00")),
        item(D(2, 18), work, None, "splitPair", "Spec", "https://docs.example.com/spec", 6, t(11),
             secondUrl="https://tracker.example.com/board?view=list", secondTitle="Board – list view"),
        item(D(2, 20), home, None, "pin", "Recipes", "https://recipes.example.net/", 1, t(10)),
        item(D(2, 21), home, None, "folder", "Reading", None, 2, t(10)),
        item(D(2, 22), home, D(2, 21), "pin", "Novel", "https://books.example.net/novel", 1, t(10)),
        item(D(2, 30), reading, None, "pin", "Long read", "https://longreads.example.org/1", 1),   # no updatedAt
    ]
    rules = [
        rule(D(3, 1), "hostIs", "tracker.example.com", None, "space", work, True, 1, t(10)),
        rule(D(3, 2), "contains", "recipes", None, "space", home, True, 2, t(10)),
        rule(D(3, 3), "hostEndsWith", "example.org", None, "browser", "safari", True, 3, t(4)),
    ]
    boosts = [
        {"id": D(4, 1), "site": "news.example.org", "enabled": True, "tint": "#FFCC00",
         "css": "article { max-width: 42rem; }", "javascript": "", "javascriptEnabled": False, "updatedAt": t(10)},
        {"id": D(4, 2), "site": "video.example.net", "enabled": True, "tint": None, "css": "",
         "javascript": "document.documentElement.classList.add('wide');", "javascriptEnabled": False,
         "updatedAt": t(18)},
    ]
    settings = {"appearance": "dark", "sidebarMode": "dockedLeft",
                "connectedBrowsers": ["chrome", "safari"], "modules": {"boosts": False}}
    return document(t(24, "09:00:00"), "mac", spaces, items, rules, settings, boosts, None, [])


def build_merge_incoming():
    work, home, travel = D(1, 1), E(1, 2), E(1, 4)     # Work has the device's id on purpose
    spaces = [
        space(work, "Work HQ", "#224499", "symbol:briefcase", "chrome", "Profile 1", "Company", "24h", 1, t(18)),
        space(home, "  home ", "#000000", None, "chrome", None, None, "12h", 2, t(5)),
        space(travel, "Travel", "#8B5CF6", "✈️", "safari", None, None, "never", 3, t(15)),
    ]
    items = [
        item(E(2, 1), None, None, "favorite", "Mail", "https://WWW.Mail.Example.com/#inbox", 1, t(4)),
        item(E(2, 3), None, None, "favorite", "Music", "https://music.example.net/player", 2, t(15)),
        item(D(2, 10), work, None, "pin", "Issue tracker", "https://tracker.example.com/board", 1, t(19), customTitle="Board"),
        item(E(2, 11), work, None, "pin", "Team handbook", "https://docs.example.com/handbook", 2, t(14)),
        item(E(2, 12), work, None, "folder", "READING", None, 3, t(5), collapsed=True),
        item(E(2, 13), work, E(2, 12), "pin", "Style guide (draft)", "https://docs.example.com/style#colours", 1, t(1)),
        item(E(2, 14), work, E(2, 12), "folder", "papers", None, 2, t(16)),
        item(E(2, 16), work, E(2, 14), "pin", "Paper B", "https://papers.example.org/b", 2, t(16)),
        item(E(2, 17), work, E(2, 14), "pin", "Paper A (plain http)", "http://papers.example.org/a", 3, t(16)),
        item(E(2, 18), work, None, "splitPair", "Spec and board", "https://www.docs.example.com/spec/", 6, None,
             secondUrl="https://tracker.example.com/board?view=list#top", secondTitle="Board"),   # no updatedAt
        item(E(2, 19), work, None, "pin", "Roadmap", "https://tracker.example.com/roadmap", 2.5, t(17)),
        item(E(2, 20), work, None, "pin", "Board (list view)", "https://tracker.example.com/board?view=list", 2.7, t(17)),
        item(E(2, 30), home, None, "pin", "Recipes", "https://recipes.example.net", 1, t(1)),
        item(E(2, 32), home, None, "folder", "Reading", None, 2, t(20)),
        item(E(2, 33), home, E(2, 32), "pin", "Poetry", "https://books.example.net/poetry", 2, t(20)),
        item(E(2, 31), home, None, "pin", "Issue tracker", "https://tracker.example.com/board", 3, t(17)),
        item(E(2, 40), travel, None, "folder", "Reading", None, 1, t(15)),
        item(E(2, 41), travel, E(2, 40), "pin", "Lisbon guide", "https://travel.example.org/guides/lisbon", 1, t(15)),
        item(E(2, 42), travel, None, "pin", "Bookings", "https://stays.example.net/bookings", 2, t(15)),
    ]
    rules = [
        rule(D(3, 1), "hostIs", "tracker.example.com", None, "space", work, False, 1, t(1)),
        rule(E(3, 2), "contains", "recipes", None, "space", home, False, 2, t(20)),
        rule(E(3, 4), "startsWith", "https://stays.example.net/bookings", None, "space", travel, True, 3, t(15)),
        rule(E(3, 5), "contains", "", "com.tinyspeck.slackmacgap", "profile", "chrome:Profile 1", True, 4, t(15)),
        rule(E(3, 7), "hostIs", "tracker.example.com", "Mail", "space", work, True, 5, t(15)),
    ]
    boosts = [
        {"id": E(4, 1), "site": "news.example.org", "enabled": False, "tint": "#00CCFF",
         "css": "article { max-width: 36rem; }", "javascript": "", "javascriptEnabled": False, "updatedAt": t(19)},
        {"id": E(4, 2), "site": "video.example.net", "enabled": False, "tint": None, "css": "",
         "javascript": "", "javascriptEnabled": False, "updatedAt": t(1)},
        {"id": E(4, 3), "site": "forum.example.org", "enabled": True, "tint": None,
         "hiddenElements": [".sidebar-promo"], "css": "",
         "javascript": "document.body.classList.add('compact');", "javascriptEnabled": True,
         "updatedAt": t(15)},
    ]
    settings = {"appearance": "light", "compactSidebar": True, "miniWindowIdleHours": 12,
                "shortcuts": {"commandBar.open": "Ctrl+Cmd+K"}}
    tombstones = [
        {"id": D(2, 16), "deletedAt": t(21, "12:00:00")},     # later than the device's copy: deletes it
        {"id": D(2, 17), "deletedAt": t(21, "12:00:00")},     # the device changed it afterwards: it stays
        {"id": D(3, 3), "deletedAt": t(21, "12:00:00")},      # a rule: deleted
        {"id": E(2, 99), "deletedAt": t(21, "12:00:00")},     # names nothing on the device: no effect
    ]
    return document(t(25, "09:00:00"), "extension", spaces, items, rules, settings, boosts, None, tombstones)


def build_merge_expected():
    def sp(device_id, name, color, icon, browser, profile, profile_name, period):
        return {"deviceId": device_id, "name": name, "color": color, "icon": icon, "homeBrowser": browser,
                "profile": profile, "profileName": profile_name, "archivePeriod": period}

    def it(device_id, space_name, kind, title, url, path=(), custom=None, second=None):
        return {"deviceId": device_id, "space": space_name, "kind": kind, "title": title,
                "customTitle": custom, "url": url, "secondUrl": second, "folderPath": list(path)}

    def ru(device_id, match_type, value, source, kind, dest_space, dest_value, enabled):
        return {"deviceId": device_id, "matchType": match_type, "matchValue": value, "sourceApp": source,
                "destinationKind": kind, "destinationSpace": dest_space, "destinationValue": dest_value,
                "enabled": enabled}

    W, H, R, T = "Work HQ", "Home", "Reading List", "Travel"
    return {
        "description": "The result of importing merge-incoming.lifeboat.json with Merge into a device that "
                       "holds merge-device.lifeboat.json. Records are listed by content and in their "
                       "final order. 'deviceId' is the id the record must keep, or null for a record added "
                       "from the file (its id is not checked). README.md in this folder explains every line.",
        "spaces": [
            sp(D(1, 1), W, "#224499", "symbol:briefcase", "chrome", "Profile 1", "Company", "24h"),
            sp(D(1, 2), H, "#CC6633", "🏡", "safari", None, None, "24h"),
            sp(D(1, 3), R, "#339966", None, "chrome", None, None, "7d"),
            sp(None, T, "#8B5CF6", "✈️", "safari", None, None, "never"),
        ],
        "items": [
            it(D(2, 1), None, "favorite", "Example Mail", "https://mail.example.com/"),
            it(D(2, 2), None, "favorite", "Team Calendar", "https://calendar.example.com/week"),
            it(None, None, "favorite", "Music", "https://music.example.net/player"),

            it(D(2, 10), W, "pin", "Issue tracker", "https://tracker.example.com/board", [], "Board"),
            it(D(2, 11), W, "pin", "Team handbook", "https://docs.example.com/handbook"),
            it(D(2, 12), W, "folder", "Reading", None),
            it(D(2, 13), W, "pin", "Style guide", "https://docs.example.com/style", ["Reading"]),
            it(D(2, 14), W, "folder", "papers", None, ["Reading"]),
            it(D(2, 15), W, "pin", "Paper A", "https://papers.example.org/a", ["Reading", "papers"]),
            it(None, W, "pin", "Paper B", "https://papers.example.org/b", ["Reading", "papers"]),
            it(None, W, "pin", "Paper A (plain http)", "http://papers.example.org/a", ["Reading", "papers"]),
            it(D(2, 17), W, "pin", "Build status", "https://ci.example.com/status"),
            it(D(2, 18), W, "splitPair", "Spec", "https://docs.example.com/spec", [], None,
               "https://tracker.example.com/board?view=list"),
            it(None, W, "pin", "Roadmap", "https://tracker.example.com/roadmap"),
            it(None, W, "pin", "Board (list view)", "https://tracker.example.com/board?view=list"),

            it(D(2, 20), H, "pin", "Recipes", "https://recipes.example.net/"),
            it(D(2, 21), H, "folder", "Reading", None),
            it(D(2, 22), H, "pin", "Novel", "https://books.example.net/novel", ["Reading"]),
            it(None, H, "pin", "Poetry", "https://books.example.net/poetry", ["Reading"]),
            it(None, H, "pin", "Issue tracker", "https://tracker.example.com/board"),

            it(D(2, 30), R, "pin", "Long read", "https://longreads.example.org/1"),

            it(None, T, "folder", "Reading", None),
            it(None, T, "pin", "Lisbon guide", "https://travel.example.org/guides/lisbon", ["Reading"]),
            it(None, T, "pin", "Bookings", "https://stays.example.net/bookings"),
        ],
        "rules": [
            ru(D(3, 1), "hostIs", "tracker.example.com", None, "space", W, None, True),
            ru(D(3, 2), "contains", "recipes", None, "space", H, None, False),
            ru(None, "startsWith", "https://stays.example.net/bookings", None, "space", T, None, True),
            ru(None, "contains", "", "com.tinyspeck.slackmacgap", "profile", None, "chrome:Profile 1", True),
            ru(None, "hostIs", "tracker.example.com", "Mail", "space", W, None, True),
        ],
        "boosts": [
            {"deviceId": D(4, 1), "site": "news.example.org", "enabled": False, "tint": "#00CCFF",
             "css": "article { max-width: 36rem; }", "javascriptEnabled": False},
            {"deviceId": D(4, 2), "site": "video.example.net", "enabled": True, "tint": None,
             "css": "", "javascriptEnabled": False},
            {"deviceId": None, "site": "forum.example.org", "enabled": True, "tint": None,
             "css": "", "javascriptEnabled": False},
        ],
        "routingFallback": {"kind": "miniWindow"},
        "settings": {"appearance": "dark", "sidebarMode": "dockedLeft",
                     "connectedBrowsers": ["chrome", "safari"], "modules": {"boosts": False},
                     "compactSidebar": True, "miniWindowIdleHours": 12,
                     "shortcuts": {"commandBar.open": "Ctrl+Cmd+K"}},
        "deletedDeviceIds": [D(2, 16), D(3, 3)],
    }


def counts(doc):
    kinds = [i["kind"] for i in doc["items"]]
    return {"spaces": len(doc["spaces"]), "favorites": kinds.count("favorite"), "pins": kinds.count("pin"),
            "folders": kinds.count("folder"), "splitPairs": kinds.count("splitPair"),
            "rules": len(doc["rules"]), "boosts": len(doc.get("boosts", [])),
            "archive": len(doc.get("archive", [])), "tombstones": len(doc.get("tombstones", []))}


def main():
    v1 = build_valid_v1()
    FILES["valid-v1.lifeboat.json"] = dumps(v1)
    arch = build_with_archive()
    FILES["valid-v1-with-archive.lifeboat.json"] = dumps(arch)
    unk = build_unknown()
    FILES["valid-v1-unknown-properties.lifeboat.json"] = dumps(unk)
    FILES["newer-version.lifeboat.json"] = dumps(build_newer())
    FILES["newer-version-other-shape.lifeboat.json"] = dumps(build_newer_other_shape())
    text = FILES["valid-v1.lifeboat.json"]
    marker = '"title": "Q3 budget",\n      "customTitle": null,\n      "url": "https://sheets.exam'
    cut = text.index(marker) + len(marker)
    FILES["damaged-truncated.lifeboat.json"] = text[:cut]
    FILES["damaged-wrong-format.lifeboat.json"] = dumps(build_wrong_format())
    FILES["damaged-wrong-shape.lifeboat.json"] = dumps(build_wrong_shape())
    FILES["damaged-dangling-space.lifeboat.json"] = dumps(build_dangling())
    dev, inc = build_merge_device(), build_merge_incoming()
    FILES["merge-device.lifeboat.json"] = dumps(dev)
    FILES["merge-incoming.lifeboat.json"] = dumps(inc)
    FILES["merge.expected.json"] = dumps(build_merge_expected())

    # Stated by hand; check_all.py recounts them from the files.
    hand = {
        "valid-v1.lifeboat.json": {"spaces": 4, "favorites": 3, "pins": 13, "folders": 4, "splitPairs": 1,
                                   "rules": 7, "boosts": 2, "archive": 0, "tombstones": 1},
        "valid-v1-with-archive.lifeboat.json": {"spaces": 2, "favorites": 1, "pins": 2, "folders": 1,
                                                "splitPairs": 0, "rules": 1, "boosts": 0, "archive": 6,
                                                "tombstones": 0},
        "valid-v1-unknown-properties.lifeboat.json": {"spaces": 1, "favorites": 1, "pins": 1, "folders": 0,
                                                      "splitPairs": 0, "rules": 1, "boosts": 1, "archive": 0,
                                                      "tombstones": 1},
        "merge-device.lifeboat.json": {"spaces": 3, "favorites": 2, "pins": 9, "folders": 3, "splitPairs": 1,
                                       "rules": 3, "boosts": 2, "archive": 0, "tombstones": 0},
        "merge-incoming.lifeboat.json": {"spaces": 3, "favorites": 2, "pins": 12, "folders": 4,
                                         "splitPairs": 1, "rules": 5, "boosts": 3, "archive": 0,
                                         "tombstones": 4},
    }
    for name, doc in [("valid-v1.lifeboat.json", v1), ("valid-v1-with-archive.lifeboat.json", arch),
                      ("valid-v1-unknown-properties.lifeboat.json", unk),
                      ("merge-device.lifeboat.json", dev), ("merge-incoming.lifeboat.json", inc)]:
        assert counts(doc) == hand[name], (name, counts(doc), hand[name])

    newer = "This file was made by a newer version of Lifeboat. Update Lifeboat and try again."
    js = {"valid-v1.lifeboat.json": ["video.example.net"], "merge-incoming.lifeboat.json": ["forum.example.org"]}
    ok = lambda name: {"file": name, "schemaValid": True, "result": "ok", "reason": None, "counts": hand[name],
                       "javascriptTurnedOff": js.get(name, [])}
    refused = lambda name, valid, reason: {"file": name, "schemaValid": valid, "result": "refused",
                                           "reason": reason, "counts": None, "javascriptTurnedOff": None}
    FILES["expected-results.json"] = dumps({
        "description": "What a reader must do with each backup file in this folder. 'schemaValid' says "
                       "whether the file validates against shared/schema/backup.schema.json (null when it "
                       "is not JSON at all). 'result' is 'ok' (the file can be previewed and imported) or "
                       "'refused' (nothing on the device changes). 'reason' is null, or one of notJson, "
                       "wrongFormat, newerVersion, wrongShape, danglingReference, tested in that order. "
                       "'counts' is the number of records of each kind in the file. 'javascriptTurnedOff' "
                       "lists the sites of Boosts that the file stores with javascriptEnabled true: after "
                       "an import with Replace each of them has javascriptEnabled false.",
        "newerVersionMessage": newer,
        "files": [
            ok("valid-v1.lifeboat.json"),
            ok("valid-v1-with-archive.lifeboat.json"),
            ok("valid-v1-unknown-properties.lifeboat.json"),
            ok("merge-device.lifeboat.json"),
            ok("merge-incoming.lifeboat.json"),
            refused("newer-version.lifeboat.json", True, "newerVersion"),
            refused("newer-version-other-shape.lifeboat.json", False, "newerVersion"),
            refused("damaged-truncated.lifeboat.json", None, "notJson"),
            refused("damaged-wrong-format.lifeboat.json", False, "wrongFormat"),
            refused("damaged-wrong-shape.lifeboat.json", False, "wrongShape"),
            refused("damaged-dangling-space.lifeboat.json", True, "danglingReference"),
        ],
    })

    os.makedirs(OUT, exist_ok=True)
    for name, text in FILES.items():
        with open(os.path.join(OUT, name), "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
    print(f"wrote {len(FILES)} files to {OUT}")


main()
