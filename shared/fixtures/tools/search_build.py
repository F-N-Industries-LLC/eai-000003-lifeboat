"""Writes the "search-spaces" samples and their hand-declared expected results.

Usage: python3 -I -B search_build.py <output directory>   (shared/fixtures/search-spaces)

The samples are written the way the exporting browser writes them (Swift's JSONEncoder: pretty
printed, keys sorted, '"key" : value'). Every sample is this project's own invention; none of the
exporting project's test data is used. search_ref.py is a separate reader that only sees the file;
check_all.py compares the two.
"""
import json
import os
import sys
import uuid

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from arc_lib import PALETTE  # noqa: E402

OUT = sys.argv[1]
SAMPLES = {}       # name -> (text, expected dict)
NS = uuid.UUID("6ba7b810-9dad-11d1-80b4-00c04fd430c8")
EXPORTED = "2026-12-04T22:10:00Z"

BLUE, GREEN, ORANGE, RED, VIOLET = "#4285F5", "#33A873", "#F59E33", "#E65466", "#9E66E6"


def fid(label):
    """A folder id as the exporter writes one: an upper-case UUID."""
    return str(uuid.uuid5(NS, "lifeboat-fixture/search-spaces/" + label)).upper()


# -- the export's shape --------------------------------------------------------
def pin(title, url, listed=False, folder=None):
    out = {"listed": listed, "title": title, "url": url}
    if folder is not None:
        out["folder"] = folder
    return out


def fold(ident, name, parent=None, feed=None, items=None):
    out = {"id": ident, "name": name}
    if parent is not None:
        out["parent"] = parent
    if feed is not None:
        out["feed"] = feed
        out["items"] = items or []
    return out


def tab(title, url, group=None):
    out = {"title": title, "url": url}
    if group is not None:
        out["group"] = group
    return out


def space(name, colour=0, icon=None, gradient=None, pins=(), folders=(), tabs=(), groups=()):
    out = {"name": name, "colour": colour, "pins": list(pins), "folders": list(folders),
           "tabs": list(tabs), "groups": list(groups)}
    if icon is not None:
        out["icon"] = icon
    if gradient is not None:
        out["gradient"] = gradient
    return out


def profile(name, every=(), spaces=()):
    return {"name": name, "everySpace": list(every), "spaces": list(spaces)}


def bundle(profiles):
    return {"format": "search-spaces", "version": 1, "exported": EXPORTED, "profiles": list(profiles)}


def dumps(obj):
    return json.dumps(obj, indent=2, sort_keys=True, ensure_ascii=False, separators=(",", " : ")) + "\n"


# -- the expected result's shape -----------------------------------------------
def e_space(name, color, icon, prof="Personal"):
    return {"name": name, "color": color, "icon": icon, "searchProfile": prof}


def e_fav(title, url):
    return {"space": None, "kind": "favorite", "title": title, "customTitle": None, "url": url, "folderPath": []}


def e_pin(space_name, title, url, path=()):
    return {"space": space_name, "kind": "pin", "title": title, "customTitle": None, "url": url,
            "folderPath": list(path)}


def e_folder(space_name, title, path=()):
    return {"space": space_name, "kind": "folder", "title": title, "customTitle": None, "url": None,
            "folderPath": list(path)}


def result(description, spaces, items, counts, open_tabs=0, duplicates=0, other=0):
    real = {"spaces": len(spaces),
            "folders": sum(1 for i in items if i["kind"] == "folder"),
            "pinnedTabs": sum(1 for i in items if i["kind"] == "pin"),
            "favorites": sum(1 for i in items if i["kind"] == "favorite")}
    stated = dict(zip(("spaces", "folders", "pinnedTabs", "favorites"), counts))
    assert real == stated, (description[:40], real, stated)
    return {"description": description, "counts": real,
            "skipped": {"openTabs": open_tabs, "duplicates": duplicates, "other": other},
            "spaces": spaces, "items": items}


def error(description, part):
    return {"description": description, "error": {"part": part}}


def sample(name, obj, expected, text=None):
    SAMPLES[name] = (text if text is not None else dumps(obj), expected)


# =============================================================================
def build_simple():
    cooking = fid("simple/cooking")
    doc = bundle([profile("Personal",
                          [pin("Example Mail", "https://mail.example.com/"),
                           pin("Calendar", "https://calendar.example.com/")],
                          [space("Home", 2, "house",
                                 pins=[pin("Example News", "https://news.example.org/"),
                                       pin("Recipes index", "https://recipes.example.net/", listed=True),
                                       pin("Weather", "https://weather.example.net/today?city=lisbon"),
                                       pin("Weeknight dinners", "https://recipes.example.net/collections/weeknight",
                                           listed=True, folder=cooking),
                                       pin("Online banking", "https://bank.example.com/accounts", listed=True)],
                                 folders=[fold(cooking, "Cooking")],
                                 tabs=[tab("Train times", "https://rail.example.net/departures"),
                                       tab("Film listings", "https://cinema.example.org/tonight")])])])
    exp = result(
        "The smallest realistic file: one profile, one Space with a colour (index 2, green) and an "
        "icon (the SF Symbol 'house'). The 2 pins every Space shows become favorites. The Space's 2 "
        "square pins (listed: false) come first in its pinned zone, then its folder with the row "
        "inside it, then its 2 loose rows: folders before rows, whatever the order of the 'pins' "
        "list. The 2 open tabs are not imported and are counted.",
        [e_space("Home", GREEN, "symbol:house")],
        [e_fav("Example Mail", "https://mail.example.com/"),
         e_fav("Calendar", "https://calendar.example.com/"),
         e_pin("Home", "Example News", "https://news.example.org/"),
         e_pin("Home", "Weather", "https://weather.example.net/today?city=lisbon"),
         e_folder("Home", "Cooking"),
         e_pin("Home", "Weeknight dinners", "https://recipes.example.net/collections/weeknight", ["Cooking"]),
         e_pin("Home", "Recipes index", "https://recipes.example.net/"),
         e_pin("Home", "Online banking", "https://bank.example.com/accounts")],
        (1, 1, 5, 2), open_tabs=2)
    sample("simple.json", doc, exp)
    return dumps(doc)


def build_colours():
    def grad(colours, angle=135, grain=False):
        return {"angle": angle, "colours": colours, "grain": grain}

    doc = bundle([profile("Personal", [], [
        space("No colour", 0, pins=[pin("Start", "https://start.example.org/")]),
        space("Blue", 1, "briefcase"),
        space("Green", 2, "leaf"),
        space("Orange", 3, "cup.and.saucer"),
        space("Red", 4, "heart"),
        space("Violet", 5, "chevron.left.forwardslash.chevron.right"),
        space("From a newer Search", 9, "building.2"),
        space("Negative", -1, ""),
        space("Gradient", 1, "paintpalette", grad(["#ff7a59", "#7A5CFF", "#2ec4b6"], 90, True)),
        space("Short gradient", 4, "film", grad(["#123456"])),
        space("Unreadable gradient", 0, "camera", grad(["tomato", "#12345", "#ABCDEF", 7])),
        space("Gradient past a bad entry", 2, "sparkles", grad(["not a colour", "#0A0B0C", "#0d0e0f"])),
        space("Another symbol", 3, "figure.surfing"),
    ])])
    exp = result(
        "Colour and icon. 'colour' is an index into the export's palette: 1 blue, 2 green, 3 orange, "
        "4 red, 5 violet, each with a fixed #RRGGBB. Index 0 means no colour, and so does an index "
        "outside 0 to 5 (a newer version's, or a negative one): the Space then takes Lifeboat's "
        "fallback colour for its position, as in Arc import. A gradient with at least two readable "
        "'#RRGGBB' colours wins over the index and gives its first readable colour, in upper case; "
        "with fewer, the index stands. 'icon' is an SF Symbol name and becomes 'symbol:<name>' "
        "unchanged, whether or not it is one of the 24 the exporter offers; a missing or empty icon "
        "is null.",
        [e_space("No colour", PALETTE[0], None),
         e_space("Blue", BLUE, "symbol:briefcase"),
         e_space("Green", GREEN, "symbol:leaf"),
         e_space("Orange", ORANGE, "symbol:cup.and.saucer"),
         e_space("Red", RED, "symbol:heart"),
         e_space("Violet", VIOLET, "symbol:chevron.left.forwardslash.chevron.right"),
         e_space("From a newer Search", PALETTE[6], "symbol:building.2"),
         e_space("Negative", PALETTE[7], None),
         e_space("Gradient", "#FF7A59", "symbol:paintpalette"),
         e_space("Short gradient", RED, "symbol:film"),
         e_space("Unreadable gradient", PALETTE[2], "symbol:camera"),
         e_space("Gradient past a bad entry", "#0A0B0C", "symbol:sparkles"),
         e_space("Another symbol", ORANGE, "symbol:figure.surfing")],
        [e_pin("No colour", "Start", "https://start.example.org/")],
        (13, 0, 1, 0))
    sample("colours-and-icons.json", doc, exp)


def build_two_profiles():
    personal_every = [
        pin("Example Mail", "https://mail.example.com/"),                      # 1
        pin("Calendar", "https://calendar.example.com/"),                      # 2
        pin("Example Chat", "https://chat.example.com/"),                      # 3
        pin("Drive", "https://drive.example.com/my-files"),                    # 4
        pin("Maps", "https://maps.example.org/"),                              # 5
        pin("Music", "https://music.example.net/player"),                      # 6
        pin("Video", "https://video.example.net/"),                            # 7
        pin("Notes", "https://notes.example.org/"),                            # 8
        pin("Tasks", "https://tasks.example.com/today"),                       # 9
    ]
    work_every = [
        pin("Work mail", "https://mail.example.com/?account=work"),            # 10
        pin("Issue tracker", "https://tracker.example.com/board"),             # 11
        pin("Team calendar", "HTTPS://WWW.calendar.example.com/#week"),        # same as 2 -> dropped
        pin("Wiki", "https://wiki.example.com/home"),                          # 12
        pin("Current sprint", "https://tracker.example.com/sprints/current/"), # extra, already pinned in Office
        pin("Time tracking", "https://time.example.com/week"),                 # extra -> pin in Office
    ]
    side_every = [pin("Side notes", "https://notes.example.org/side")]         # extra, its profile has no Space
    doc = bundle([
        profile("Personal", personal_every, [
            space("Home", 2, "house", pins=[pin("Example News", "https://news.example.org/", listed=True)]),
            space("Reading", 5, "book", pins=[pin("Long reads", "https://longreads.example.org/", listed=True)]),
        ]),
        profile("Work", work_every, [
            space("Office", 1, "briefcase",
                  pins=[pin("Example Mail", "https://mail.example.com/"),           # also favorite 1: kept
                        pin("Sprint board", "https://tracker.example.com/sprints/current", listed=True)]),
            space("Lab", 3, "terminal", pins=[pin("Experiments", "https://lab.example.org/experiments", listed=True)]),
        ]),
        profile("Side", side_every, []),
    ])
    exp = result(
        "Three profiles. The pins every Space of a profile shows become favorites, profile by "
        "profile in file order: Personal's 9, then Work's. One of Work's repeats a Personal one once "
        "addresses are normalised and is dropped. Lifeboat shows at most 12, so Work's next 3 make "
        "12. Each extra becomes a pinned tab at the end of the first Space of its own profile: "
        "Work's two go to 'Office' (where one is already pinned and is dropped), and the one from "
        "'Side', a profile with no Space, goes to the first Space of the file, 'Home'. Each Space "
        "reports the name of its profile. A pin with the same address as a favorite is kept.",
        [e_space("Home", GREEN, "symbol:house"),
         e_space("Reading", VIOLET, "symbol:book"),
         e_space("Office", BLUE, "symbol:briefcase", "Work"),
         e_space("Lab", ORANGE, "symbol:terminal", "Work")],
        [e_fav(p["title"], p["url"]) for p in personal_every] + [
            e_fav("Work mail", "https://mail.example.com/?account=work"),
            e_fav("Issue tracker", "https://tracker.example.com/board"),
            e_fav("Wiki", "https://wiki.example.com/home"),
            e_pin("Home", "Example News", "https://news.example.org/"),
            e_pin("Home", "Side notes", "https://notes.example.org/side"),
            e_pin("Reading", "Long reads", "https://longreads.example.org/"),
            e_pin("Office", "Example Mail", "https://mail.example.com/"),
            e_pin("Office", "Sprint board", "https://tracker.example.com/sprints/current"),
            e_pin("Office", "Time tracking", "https://time.example.com/week"),
            e_pin("Lab", "Experiments", "https://lab.example.org/experiments")],
        (4, 0, 7, 12), duplicates=2)
    sample("two-profiles.json", doc, exp)


def build_nested():
    a, b, c, d, e = (fid("nested/" + x) for x in "abcde")
    g, h, live, r = fid("nested/g"), fid("nested/h"), fid("nested/live"), fid("nested/r")
    group = fid("nested/group")
    doc = bundle([profile("Personal", [], [space(
        "Studio", 5, "paintpalette",
        pins=[
            pin("Project overview", "https://docs.example.com/projects/overview", listed=True),
            pin("Canvas", "https://canvas.example.com/"),
            pin("Client list", "https://crm.example.com/clients", listed=True, folder=a),
            pin("Northwind brief", "https://docs.example.com/northwind/brief", listed=True, folder=b),
            pin("Design board", "https://boards.example.com/b/northwind-design", listed=True, folder=c),
            pin("Old logo drafts", "https://files.example.net/northwind/logo-drafts", listed=True, folder=d),
            pin("Rejected palette", "https://files.example.net/northwind/palette-v1", listed=True, folder=e),
            pin("Old moodboard", "https://boards.example.com/b/northwind-2025", listed=True, folder=d),
            pin("Palette", "https://design.example.org/palettes"),
            pin("Design handoff", "https://docs.example.com/northwind/handoff", listed=True, folder=c),
            pin("Northwind invoices", "https://finance.example.com/clients/northwind", listed=True, folder=b),
            pin("HTML standard", "https://standards.example.org/html", listed=True, folder=r),
            pin("Loose note", "https://notes.example.org/n/loose", listed=True, folder=h),
            pin("Feed reader", "https://reader.example.org/", listed=True, folder=live),
            pin("Last row", "https://example.com/last-row", listed=True),
        ],
        folders=[
            fold(r, "Reference"),
            fold(a, "Clients"),
            fold(g, "Empty for now"),
            fold(b, "Northwind", parent=a),
            fold(h, ""),
            fold(live, "Design news", feed="https://news.example.org/design/feed.xml",
                 items=[{"title": "Ten typefaces", "url": "https://news.example.org/design/ten-typefaces"},
                        {"title": "Grid systems", "url": "https://news.example.org/design/grid-systems"}]),
            fold(c, "Design", parent=b),
            fold(d, "Archive 2025", parent=c),
            fold(e, "Rejected", parent=d),
        ],
        tabs=[tab("Pull request #482", "https://code.example.com/acme/harbour/pull/482", group),
              tab("Stack trace search", "https://search.example.com/?q=EPIPE", group),
              tab("Standup notes", "https://docs.example.com/d/standup-notes")],
        groups=[{"id": group, "name": "Review"}])])])
    s = "Studio"
    deep = ["Clients", "Northwind", "Design"]
    exp = result(
        "Folders. A folder says which folder it is in with 'parent', and a row says which folder it "
        "is in with 'folder'; the lists are flat and in no tree order. The pinned zone is built level "
        "by level: the square pins first, then at each level the folders in the order of the "
        "'folders' list, then the rows in the order of the 'pins' list. Folders nest 5 deep here; "
        "the level-4 and level-5 folders are not created and their rows land in the level-3 folder, "
        "in order, as in Arc import. An empty folder is kept, a folder with no name is 'Untitled "
        "Folder', and a live folder (one with a 'feed') is skipped and counted under other: its "
        "fetched posts are not imported and a row that names it sits at the top level. The 3 open "
        "tabs and their tab group are not imported.",
        [e_space(s, VIOLET, "symbol:paintpalette")],
        [e_pin(s, "Canvas", "https://canvas.example.com/"),
         e_pin(s, "Palette", "https://design.example.org/palettes"),
         e_folder(s, "Reference"),
         e_pin(s, "HTML standard", "https://standards.example.org/html", ["Reference"]),
         e_folder(s, "Clients"),
         e_folder(s, "Northwind", ["Clients"]),
         e_folder(s, "Design", ["Clients", "Northwind"]),
         e_pin(s, "Rejected palette", "https://files.example.net/northwind/palette-v1", deep),
         e_pin(s, "Old logo drafts", "https://files.example.net/northwind/logo-drafts", deep),
         e_pin(s, "Old moodboard", "https://boards.example.com/b/northwind-2025", deep),
         e_pin(s, "Design board", "https://boards.example.com/b/northwind-design", deep),
         e_pin(s, "Design handoff", "https://docs.example.com/northwind/handoff", deep),
         e_pin(s, "Northwind brief", "https://docs.example.com/northwind/brief", ["Clients", "Northwind"]),
         e_pin(s, "Northwind invoices", "https://finance.example.com/clients/northwind", ["Clients", "Northwind"]),
         e_pin(s, "Client list", "https://crm.example.com/clients", ["Clients"]),
         e_folder(s, "Empty for now"),
         e_folder(s, "Untitled Folder"),
         e_pin(s, "Loose note", "https://notes.example.org/n/loose", ["Untitled Folder"]),
         e_pin(s, "Project overview", "https://docs.example.com/projects/overview"),
         e_pin(s, "Feed reader", "https://reader.example.org/"),
         e_pin(s, "Last row", "https://example.com/last-row")],
        (1, 6, 15, 0), open_tabs=3, other=1)
    sample("nested-folders.json", doc, exp)


def build_addresses():
    doc = bundle([profile("Personal",
                          [pin("Admin console", "https://root:toor@admin.example.com/"),
                           pin("Scratch text", "data:text/plain,hello")],                        # other 1
                          [space("Links", 1, "book", pins=[
                              pin("Wiki", "https://sam:hunter2@intranet.example.com/wiki/Home"),
                              pin("FTP site", "ftp://files.example.com/pub"),                    # other 2
                              pin("Profile page", "https://social.example.org/@sam", listed=True),
                              pin("Compose", "https://mail.example.com/compose?to=sam@example.org", listed=True),
                              pin("Staging", "http://deploy:p%40ss@staging.example.com:8080/status#top", listed=True),
                              pin("Bookmarklet", "javascript:void(0)", listed=True),             # other 3
                              pin("Blank", "about:blank", listed=True),                          # other 4
                              pin("Nothing", "", listed=True),                                   # other 5
                              pin("", "https://sam:secret@untitled.example.com/x", listed=True),
                              pin("Wiki again", "https://intranet.example.com/wiki/Home/", listed=True),
                              pin("Shouting", "HTTPS://Example.COM/Path", listed=True),
                              pin("Padded", "  https://padded.example.com/a  ", listed=True),
                              pin("Local notes", "file:///Users/sam/notes.txt", listed=True),    # other 6
                          ], tabs=[tab("New tab", "about:blank"),
                                   tab("Search", "https://search.example.com/?q=lifeboats")])])])
    s = "Links"
    exp = result(
        "Addresses, by the rules of Arc import. Only http and https are imported, whatever the case "
        "of the scheme and with surrounding white space removed; 6 others (data, ftp, javascript, "
        "about, an empty address, file) are counted under other. A user name and password inside an "
        "address are removed and nothing else about it changes. A pin with no title takes its "
        "cleaned address as its title. A second pin with the same normalised address in the same "
        "Space is dropped and counted under duplicates. Both open tabs are counted, whatever their "
        "address.",
        [e_space(s, BLUE, "symbol:book")],
        [e_fav("Admin console", "https://admin.example.com/"),
         e_pin(s, "Wiki", "https://intranet.example.com/wiki/Home"),
         e_pin(s, "Profile page", "https://social.example.org/@sam"),
         e_pin(s, "Compose", "https://mail.example.com/compose?to=sam@example.org"),
         e_pin(s, "Staging", "http://staging.example.com:8080/status#top"),
         e_pin(s, "https://untitled.example.com/x", "https://untitled.example.com/x"),
         e_pin(s, "Shouting", "HTTPS://Example.COM/Path"),
         e_pin(s, "Padded", "https://padded.example.com/a")],
        (1, 0, 7, 1), open_tabs=2, duplicates=1, other=6)
    sample("addresses.json", doc, exp)


def build_lenient():
    x, y, z, w = (fid("lenient/" + n) for n in "xyzw")
    doc = {
        "format": "search-spaces",
        "madeBy": "edited by hand",
        "profiles": [
            {"spaces": [
                {"name": "  "},
                {"name": "Desk", "icon": "desktopcomputer",
                 "folders": [
                     {"id": x, "name": "Inbox", "parent": "NO-SUCH-FOLDER"},
                     {"id": y, "name": "Loop A", "parent": z},
                     "junk",
                     {"id": z, "name": "Loop B", "parent": y},
                     {"id": w, "name": "Under the loop", "parent": y},
                     {"id": x, "name": "Second folder with the same id"},
                     {"name": "Folder with no id"},
                 ],
                 "pins": [
                     {"title": "Row in a folder that is not there", "url": "https://example.com/stranded",
                      "listed": True, "folder": "NO-SUCH-FOLDER"},
                     {"title": "Row under the loop", "url": "https://example.com/under-the-loop",
                      "listed": True, "folder": w},
                     42,
                     {"title": "Row in Inbox", "url": "https://example.com/in-inbox", "listed": True, "folder": x},
                     {"title": "No address", "listed": True},
                     {"title": "Listed is not a boolean", "url": "https://example.com/square", "listed": "yes"},
                     {"title": "No listed key", "url": "https://example.com/another-square"},
                 ]},
                {"name": "desk", "colour": "blue", "icon": 7, "tabs": [{"title": "Tab", "url": "https://example.org/tab"}]},
            ]},
            None,
            {"name": "Work", "everySpace": [{"title": "Work mail", "url": "https://mail.example.com/?account=work"}],
             "spaces": []},
        ],
    }
    exp = result(
        "A file with loose ends, read all the same. No 'version' and no 'exported'; an unknown key; "
        "entries that are not objects are passed over. A profile with no name is 'Profile 1'. A "
        "Space with a blank name is 'Space 1', and one whose name repeats an earlier one is "
        "'desk 2'. Missing lists count as empty. A folder whose parent is not in the file sits at "
        "the top level, and so do two folders that name each other as parent; a folder under one of "
        "them stays under it. Of two folders with one id the first counts; a folder with no id is "
        "passed over. A row whose folder is not in the file sits at the top level. A pin is a row "
        "only when 'listed' is exactly true; otherwise it is a square. A pin with no address is "
        "counted under other. A colour that is not a number and an icon that is not a string are "
        "ignored. A profile with no Space still gives its favorites.",
        [e_space("Space 1", PALETTE[0], None, "Profile 1"),
         e_space("Desk", PALETTE[1], "symbol:desktopcomputer", "Profile 1"),
         e_space("desk 2", PALETTE[2], None, "Profile 1")],
        [e_fav("Work mail", "https://mail.example.com/?account=work"),
         e_pin("Desk", "Listed is not a boolean", "https://example.com/square"),
         e_pin("Desk", "No listed key", "https://example.com/another-square"),
         e_folder("Desk", "Inbox"),
         e_pin("Desk", "Row in Inbox", "https://example.com/in-inbox", ["Inbox"]),
         e_folder("Desk", "Loop A"),
         e_folder("Desk", "Under the loop", ["Loop A"]),
         e_pin("Desk", "Row under the loop", "https://example.com/under-the-loop", ["Loop A", "Under the loop"]),
         e_folder("Desk", "Loop B"),
         e_pin("Desk", "Row in a folder that is not there", "https://example.com/stranded")],
        (3, 4, 5, 1), open_tabs=1, other=1)
    sample("lenient-loose-ends.json", doc, exp)


def build_very_deep():
    depth = 300
    ids = [fid("deep/%d" % n) for n in range(1, depth + 1)]
    folders = [fold(ids[n - 1], "Level %d" % n, parent=ids[n - 2] if n > 1 else None)
               for n in range(depth, 0, -1)]                       # written innermost first
    pins = [pin("Page %d" % n, "https://deep.example.org/level/%d" % n, listed=True, folder=ids[n - 1])
            for n in range(1, depth + 1)]
    doc = bundle([profile("Personal", [], [space("Deep", 3, "book", pins=pins, folders=folders)])])
    three = ["Level 1", "Level 2", "Level 3"]
    exp = result(
        "300 folders one inside the other, written innermost first, one row in each. There is no "
        "depth at which the file is refused or cut short: the first 3 folders are created and "
        "every row of a deeper folder lands in 'Level 3'. Folders come before rows at every level, "
        "so the innermost row comes first: 'Page 300' down to 'Page 3' in 'Level 3', then 'Page 2' "
        "in 'Level 2', then 'Page 1' in 'Level 1'. A reader that calls itself once per level "
        "must not run out of stack here.",
        [e_space("Deep", ORANGE, "symbol:book")],
        [e_folder("Deep", "Level 1"), e_folder("Deep", "Level 2", three[:1]), e_folder("Deep", "Level 3", three[:2])]
        + [e_pin("Deep", "Page %d" % n, "https://deep.example.org/level/%d" % n, three) for n in range(depth, 2, -1)]
        + [e_pin("Deep", "Page 2", "https://deep.example.org/level/2", three[:2]),
           e_pin("Deep", "Page 1", "https://deep.example.org/level/1", three[:1])],
        (1, 3, 300, 0))
    sample("lenient-very-deep-folders.json", doc, exp)


def build_damaged(simple_text):
    marker = '"url" : "https://calendar.example.com'
    cut = simple_text.index(marker) + len(marker)
    sample("damaged-truncated.json", None, error(
        "simple.json cut off in the middle of an address. It is not JSON, so the import is refused "
        "and the part named is the file itself.", "json"), text=simple_text[:cut])

    sample("damaged-other-format.json", {
        "format": "lifeboat-backup", "version": 1, "exportedAt": "2026-12-04T22:10:00Z",
        "spaces": [], "items": [], "rules": [], "routingFallback": {"kind": "miniWindow"}, "settings": {}},
        error("JSON, but not a search-spaces file: 'format' says something else (here, a Lifeboat "
              "backup picked by mistake). Refused; the part named is the format.", "format"))

    sample("damaged-profiles-not-a-list.json",
           {"format": "search-spaces", "version": 1, "exported": EXPORTED,
            "profiles": {"Personal": {"spaces": [{"name": "Home"}]}}},
           error("The right 'format' and 'version', but 'profiles' is an object where a list belongs. "
                 "Refused; the part named is the format.", "format"))

    sample("damaged-newer-version.json",
           {"format": "search-spaces", "version": 2, "exported": EXPORTED,
            "windows": [{"spaces": [{"title": "Home", "tint": "#33A873"}]}]},
           error("'version' is 2, and the layout is one this reader does not know. The answer is that "
                 "the file comes from a newer version of the exporting browser, not that it is "
                 "damaged, so the version is checked before the rest of the shape. Refused; the part "
                 "named is the version.", "version"))

    sample("damaged-no-spaces.json",
           bundle([profile("Personal", [pin("Example Mail", "https://mail.example.com/")], [])]),
           error("A well-formed file with a favorite in it but no Space in any profile. As with an Arc "
                 "sidebar that has no Spaces, there is nowhere to import to. Refused; the part named "
                 "is the Spaces.", "spaces"))


def main():
    simple_text = build_simple()
    build_colours()
    build_two_profiles()
    build_nested()
    build_addresses()
    build_lenient()
    build_very_deep()
    build_damaged(simple_text)
    os.makedirs(OUT, exist_ok=True)
    for name, (text, exp) in SAMPLES.items():
        with open(os.path.join(OUT, name), "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
        with open(os.path.join(OUT, name[:-5] + ".expected.json"), "w", encoding="utf-8", newline="\n") as f:
            f.write(json.dumps(exp, indent=2, ensure_ascii=False) + "\n")
    print(f"wrote {len(SAMPLES)} samples to {OUT}")


main()
