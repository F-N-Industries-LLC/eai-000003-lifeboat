"""Writes the Arc sidebar samples and their hand-declared expected results.

Usage: python3 -I -B arc_build.py <output directory>

Every expected result below is written out by hand (or, for plain trees, listed straight from the
declared tree). arc_ref.py is a separate reader that only sees the JSON; check_all.py compares them.
"""
import copy
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from arc_lib import (DEFAULT_PINNED_ID, DEFAULT_SPACE_ID, DEFAULT_UNPINNED_ID, EASEL, F, PALETTE,  # noqa: E402
                     SPLIT, T, Doc, arc_dumps, attach_ids, color, e_fav, e_folder, e_pin, error,
                     expect_tree, main_container, result, theme, uid)

OUT = sys.argv[1]
SAMPLES = {}      # name -> (text, expected dict)
EXTRA_FILES = {}  # relative path -> text


def sample(name, doc_obj, expected, text=None, main=None):
    """Register a sample. Each expected row's arcId is looked up in the sample here."""
    if "error" not in expected:
        attach_ids(expected, main if main is not None else main_container(doc_obj))
    SAMPLES[name] = (text if text is not None else arc_dumps(doc_obj), expected)


def check_counts(exp, spaces, folders, pins, favorites):
    """The preview counts, stated by hand, must agree with the hand-written item list."""
    stated = {"spaces": spaces, "folders": folders, "pinnedTabs": pins, "favorites": favorites}
    assert exp["counts"] == stated, (exp["description"][:40], exp["counts"], stated)
    return exp


# =============================================================================
# 1. simple.json
# =============================================================================
def build_simple():
    d = Doc("simple")
    pinned = [
        T("Inbox – Example Mail", "https://mail.example.com/inbox"),
        T("Team Calendar", "https://calendar.example.com/week"),
        F("Reading", T("Getting started – Example Docs", "https://docs.example.org/start")),
        T("Weather", "https://weather.example.net/today?city=lisbon"),
    ]
    d.favorites("default", [
        T("Example Chat", "https://chat.example.com/"),
        T("Music", "https://music.example.net/player"),
    ])
    d.space("personal", "Personal", pinned,
            [T("lifeboats – Example Search", "https://search.example.com/?q=lifeboats")],
            space_id=DEFAULT_SPACE_ID, pinned_id=DEFAULT_PINNED_ID, unpinned_id=DEFAULT_UNPINNED_ID,
            custom_info={"iconType": {"emoji": 127969, "emoji_v2": "🏡"},
                         "windowTheme": theme(mid=color(0.2, 0.6, 0.4), single=color(0.2, 0.6, 0.4))})
    exp = result(
        "The smallest realistic file: one Space with an emoji icon and a colour, 4 pinned tabs "
        "(one inside a folder), 2 favorites and 1 unpinned tab.",
        [{"name": "Personal", "color": "#339966", "icon": "🏡"}],
        [e_fav("Example Chat", "https://chat.example.com/"),
         e_fav("Music", "https://music.example.net/player"),
         e_pin("Personal", "Inbox – Example Mail", "https://mail.example.com/inbox"),
         e_pin("Personal", "Team Calendar", "https://calendar.example.com/week"),
         e_folder("Personal", "Reading"),
         e_pin("Personal", "Getting started – Example Docs", "https://docs.example.org/start", ["Reading"]),
         e_pin("Personal", "Weather", "https://weather.example.net/today?city=lisbon")],
        {"unpinnedTabs": 1})
    check_counts(exp, 1, 1, 4, 2)
    return d.document(shuffle=None), exp


# =============================================================================
# 2 + 3. acceptance-3-spaces-40-pins.json and ...-plus-2.json
# =============================================================================
def acceptance_trees(plus_two):
    q3 = [
        T("Q3 goals", "https://docs.example.com/planning/q3/goals"),
        F("Budget",
          T("Q3 budget", "https://sheets.example.com/d/q3-budget"),
          T("Vendor quotes", "https://sheets.example.com/d/vendor-quotes?tab=2")),
        T("Q3 retro notes", "https://docs.example.com/planning/q3/retro"),
    ]
    if plus_two:
        q3.append(T("Q3 hiring plan", "https://docs.example.com/planning/q3/hiring"))
    work = [
        T("Inbox – Example Mail", "https://mail.example.com/inbox"),
        T("Team Calendar", "https://calendar.example.com/team/week"),
        F("Planning",
          T("Roadmap 2026", "https://docs.example.com/planning/roadmap"),
          T("Team OKRs", "https://docs.example.com/planning/okrs"),
          F("Q3", *q3),
          T("Hiring plan", "https://docs.example.com/planning/hiring")),
        T("Issue tracker", "https://tracker.example.com/projects/harbour/board"),
        T("Code review queue", "https://code.example.com/reviews?assigned=me"),
        F("Docs",
          T("API reference", "https://developer.example.org/api/v2"),
          T("Design system", "https://design.example.org/system"),
          T("Runbook", "https://wiki.example.com/ops/runbook#paging")),
        T("CI dashboard", "https://ci.example.com/pipelines"),
        T("Team chat", "https://chat.example.com/channels/general"),
        T("Video meetings", "https://meet.example.com/"),
        T("Expenses", "https://finance.example.com/expenses/new"),
    ]
    personal = [
        T("Example News", "https://news.example.org/"),
        F("Recipes",
          T("Weeknight dinners", "https://recipes.example.net/collections/weeknight"),
          T("Sourdough starter guide", "https://recipes.example.net/bread/sourdough-starter"),
          T("Meal planner", "https://recipes.example.net/planner?week=current"),
          T("Shopping list", "https://lists.example.com/shopping")),
        T("Online banking", "https://bank.example.com/accounts"),
        T("Photos", "https://photos.example.com/albums"),
        F("Travel",
          T("Flight search", "https://flights.example.net/search"),
          F("Lisbon",
            T("Lisbon city guide", "https://travel.example.org/guides/lisbon"),
            T("Apartment booking", "https://stays.example.net/bookings/48213")),
          T("Packing checklist", "https://lists.example.com/packing")),
        T("Weather", "https://weather.example.net/today?city=lisbon"),
        T("Music", "https://music.example.net/player"),
        T("Library holds", "https://library.example.org/account/holds"),
    ]
    if plus_two:
        personal.append(T("Portuguese course", "https://learn.example.org/courses/portuguese-a1"))
    side = [
        T("Weekend project repo", "https://code.example.com/sam/weekend-project"),
        T("Hosting console", "https://console.example.net/projects"),
        F("Ideas",
          T("Idea board", "https://boards.example.com/b/ideas"),
          T("Name generator", "https://tools.example.org/names"),
          T("Domain search", "https://domains.example.net/search?q=")),
        T("Analytics", "https://analytics.example.com/sites/weekend"),
        T("Font library", "https://fonts.example.org/browse"),
        T("Colour palettes", "https://design.example.org/palettes"),
    ]
    return work, personal, side


def build_acceptance(plus_two):
    # The same Doc name for both versions, so every item keeps its id from one version to the next,
    # as it would in Arc. The two added pins are appended last in their folders and get new ids.
    d = Doc("acceptance")
    work, personal, side = acceptance_trees(False)
    d.favorites("default", [])
    d.space("work", "Work", work,
            [T("Pull request #482", "https://code.example.com/acme/harbour/pull/482"),
             T("Stack trace search", "https://search.example.com/?q=EPIPE+broken+pipe"),
             T("Standup notes", "https://docs.example.com/d/standup-notes")],
            profile="Profile 1",
            custom_info={"iconType": {"icon": "briefcase"},
                         "windowTheme": theme(single=color(0.2, 0.4, 0.8))})
    d.space("personal", "Personal", personal,
            [T("Train times", "https://rail.example.net/departures"),
             T("Film listings", "https://cinema.example.org/tonight")],
            space_id=DEFAULT_SPACE_ID, pinned_id=DEFAULT_PINNED_ID, unpinned_id=DEFAULT_UNPINNED_ID,
            unpinned_first=True,
            custom_info={"iconType": {"emoji": 127969, "emoji_v2": "🏡"},
                         "windowTheme": theme(mid=color(0.2, 0.6, 0.4), single=color(0.2, 0.6, 0.4))})
    d.space("side", "Side Projects", side, [], custom_info={"iconType": {"emoji_v2": "🚀"}})
    if plus_two:
        # Add the two new pins the way Arc would: new items, appended to their parent's childrenIds.
        q3_id = next(i for i, it in d.items.items() if it["title"] == "Q3")
        new1 = d.add(q3_id, T("Q3 hiring plan", "https://docs.example.com/planning/q3/hiring"), "added/1")
        d.items[q3_id]["childrenIds"].append(new1)
        new2 = d.add(DEFAULT_PINNED_ID,
                     T("Portuguese course", "https://learn.example.org/courses/portuguese-a1"), "added/2")
        d.items[DEFAULT_PINNED_ID]["childrenIds"].append(new2)
    work_x, personal_x, side_x = acceptance_trees(plus_two)
    spaces = [{"name": "Work", "color": "#3366CC", "icon": "symbol:briefcase", "arcProfile": "Profile 1"},
              {"name": "Personal", "color": "#339966", "icon": "🏡"},
              {"name": "Side Projects", "color": PALETTE[2], "icon": "🚀"}]
    items = (expect_tree("Work", work_x) + expect_tree("Personal", personal_x)
             + expect_tree("Side Projects", side_x))
    if plus_two:
        desc = ("The acceptance file after the user pinned 2 more tabs in Arc: one at the end of "
                "Work > Planning > Q3 and one at the end of Personal. Every other item, id and order "
                "is unchanged. Importing it after acceptance-3-spaces-40-pins.json must add exactly "
                "these 2 pins (see acceptance-reimport.expected.json).")
    else:
        desc = ("Acceptance scenario 1 of F2: exactly 3 Spaces and 40 pinned tabs, in 8 folders nested "
                "up to 3 deep, with 5 unpinned tabs to skip. The items array is in shuffled order, so "
                "only childrenIds gives the right order. The preview must read \"3 Spaces, 40 pinned "
                "tabs\".")
    exp = result(desc, spaces, items, {"unpinnedTabs": 5})
    check_counts(exp, 3, 8, 42 if plus_two else 40, 0)
    return d.document(shuffle=20261222, tail=2 if plus_two else 0), exp


def build_reimport(first_exp, second_exp):
    key = lambda i: (i["space"], i["kind"], i["url"], i["title"], tuple(i["folderPath"]))
    seen = {key(i) for i in first_exp["items"]}
    added = [i for i in second_exp["items"] if key(i) not in seen]
    assert len(added) == 2 and all(i["kind"] == "pin" for i in added)
    assert [i["title"] for i in added] == ["Q3 hiring plan", "Portuguese course"]
    return {
        "description": "Acceptance scenario 2 of F2. Import 'first' into an empty Lifeboat, then import "
                       "'second'. The second import must add exactly the items in 'added' and change "
                       "nothing else; afterwards the sidebar equals 'afterSecondImport'. Importing "
                       "'second' a third time must add nothing.",
        "first": "acceptance-3-spaces-40-pins.json",
        "second": "acceptance-3-spaces-40-pins-plus-2.json",
        "addedCounts": {"spaces": 0, "folders": 0, "pinnedTabs": 2, "favorites": 0},
        "added": added,
        "afterSecondImport": "acceptance-3-spaces-40-pins-plus-2.expected.json",
    }


# =============================================================================
# 4. nested-folders.json
# =============================================================================
def build_nested():
    d = Doc("nested")
    pinned = [
        T("Project overview", "https://docs.example.com/projects/overview"),
        F("Clients",                                             # level 1
          T("Client list", "https://crm.example.com/clients"),
          F("Northwind",                                         # level 2
            T("Northwind brief", "https://docs.example.com/northwind/brief"),
            F("Design",                                          # level 3
              T("Design board", "https://boards.example.com/b/northwind-design"),
              F("Archive 2025",                                  # level 4: flattened into Design
                T("Old logo drafts", "https://files.example.net/northwind/logo-drafts"),
                F("Rejected",                                    # level 5: flattened into Design
                  T("Rejected palette", "https://files.example.net/northwind/palette-v1")),
                T("Old moodboard", "https://boards.example.com/b/northwind-2025")),
              T("Design handoff", "https://docs.example.com/northwind/handoff")),
            T("Northwind invoices", "https://finance.example.com/clients/northwind"))),
        F("Empty for now"),                                      # an empty folder is still imported
        F(None, T("Loose note", "https://notes.example.org/n/loose")),   # no name: "Untitled Folder"
        F("Reference",                                           # exactly 3 levels: untouched
          F("Standards",
            F("Web",
              T("HTML standard", "https://standards.example.org/html")))),
        dict(k="live", title="Open pull requests"),            # live folder: skipped, counted as other
    ]
    d.favorites("default", [])
    d.space("studio", "Studio", pinned, [], custom_info={"iconType": {"icon": "layers"}})
    S = "Studio"
    exp = result(
        "Folders nested 3, 4 and 5 levels deep. Lifeboat folders nest at most 3 deep, so the level-4 "
        "folder 'Archive 2025' and the level-5 folder 'Rejected' are not created: their tabs take "
        "the folder's place, in order, inside the level-3 folder 'Design'. Also: an empty folder (kept), "
        "a folder with no name ('Untitled Folder') and a live folder (skipped, counted under other).",
        [{"name": "Studio", "color": PALETTE[0], "icon": "symbol:layers"}],
        [e_pin(S, "Project overview", "https://docs.example.com/projects/overview"),
         e_folder(S, "Clients"),
         e_pin(S, "Client list", "https://crm.example.com/clients", ["Clients"]),
         e_folder(S, "Northwind", ["Clients"]),
         e_pin(S, "Northwind brief", "https://docs.example.com/northwind/brief", ["Clients", "Northwind"]),
         e_folder(S, "Design", ["Clients", "Northwind"]),
         e_pin(S, "Design board", "https://boards.example.com/b/northwind-design", ["Clients", "Northwind", "Design"]),
         e_pin(S, "Old logo drafts", "https://files.example.net/northwind/logo-drafts", ["Clients", "Northwind", "Design"]),
         e_pin(S, "Rejected palette", "https://files.example.net/northwind/palette-v1", ["Clients", "Northwind", "Design"]),
         e_pin(S, "Old moodboard", "https://boards.example.com/b/northwind-2025", ["Clients", "Northwind", "Design"]),
         e_pin(S, "Design handoff", "https://docs.example.com/northwind/handoff", ["Clients", "Northwind", "Design"]),
         e_pin(S, "Northwind invoices", "https://finance.example.com/clients/northwind", ["Clients", "Northwind"]),
         e_folder(S, "Empty for now"),
         e_folder(S, "Untitled Folder"),
         e_pin(S, "Loose note", "https://notes.example.org/n/loose", ["Untitled Folder"]),
         e_folder(S, "Reference"),
         e_folder(S, "Standards", ["Reference"]),
         e_folder(S, "Web", ["Reference", "Standards"]),
         e_pin(S, "HTML standard", "https://standards.example.org/html", ["Reference", "Standards", "Web"])],
        {"other": 1})
    check_counts(exp, 1, 8, 11, 0)
    return d.document(shuffle=4), exp


# =============================================================================
# 5. favorites-overflow.json and favorites-two-profiles.json
# =============================================================================
def build_favorites():
    d = Doc("favorites")
    default_favs = [
        T("Example Mail", "https://mail.example.com/"),                       # 1
        T("Calendar", "https://calendar.example.com/"),                       # 2
        T("Example Chat", "https://example.com/chat"),                        # 3
        T("Drive", "https://drive.example.com/my-files"),                     # 4
        T("Maps", "https://maps.example.org/"),                               # 5
        T("Music", "https://music.example.net/player"),                       # 6
        T("Video", "https://video.example.net/"),                             # 7
        T("Translate", "https://translate.example.org/?sl=pt&tl=en"),         # 8
        T("Notes", "https://notes.example.org/"),                             # 9
        T("Tasks", "https://tasks.example.com/today"),                        # 10
    ]
    profile1_favs = [
        T("Work Mail", "https://mail.example.com/?account=work"),             # 11 (query differs from 1)
        T("Issue tracker", "https://tracker.example.com/board"),              # 12
        T("Chat", "HTTPS://WWW.Example.com/chat/#general"),                   # same as 3 -> dropped
        T("Wiki", "https://wiki.example.com/home"),                           # extra -> pin in Work
        T("Current sprint", "https://tracker.example.com/sprints/current/"),  # extra, already pinned in Work
        T("Time tracking", "https://time.example.com/week"),                  # extra -> pin in Work
    ]
    profile2_favs = [
        T("Old intranet", "https://intranet.example.com/"),                   # extra, no Space on Profile 2
    ]
    d.favorites("default", default_favs)
    d.favorites("profile1", profile1_favs, profile="Profile 1")
    d.favorites("profile2", profile2_favs, profile="Profile 2")
    d.space("home", "Home",
            [T("Example News", "https://news.example.org/"),
             T("Meal plan", "https://recipes.example.net/week"),
             T("Photos", "https://photos.example.com/albums")], [],
            space_id=DEFAULT_SPACE_ID, pinned_id=DEFAULT_PINNED_ID, unpinned_id=DEFAULT_UNPINNED_ID,
            custom_info={"iconType": {"emoji_v2": "🏠"}})
    d.space("work", "Work",
            [T("Example Mail", "https://mail.example.com/"),       # same address as favorite 1: kept
             T("Sprint board", "https://tracker.example.com/sprints/current")], [],
            profile="Profile 1", custom_info={"iconType": {"icon": "briefcase"}})
    favs = [e_fav(n["saved"], n["url"]) for n in default_favs] + [
        e_fav("Work Mail", "https://mail.example.com/?account=work"),
        e_fav("Issue tracker", "https://tracker.example.com/board"),
    ]
    exp = result(
        "17 favorites across three Arc profiles: 10 on the default profile, 6 on 'Profile 1' and 1 on "
        "'Profile 2'. They are taken profile by profile, the default profile first. One of Profile 1's "
        "repeats an earlier favorite once addresses are normalised and is dropped. Lifeboat shows at "
        "most 12, so the default profile's 10 and Profile 1's first 2 stay favorites. Every extra "
        "becomes a pinned tab at the end of the first Space of its own profile: Profile 1's three go "
        "to 'Work' (where one is already pinned and is dropped), and Profile 2's one, whose profile "
        "has no Space, goes to the first Space of all, 'Home'. A pinned tab with the same address as a "
        "favorite (Work > Example Mail) is not a duplicate.",
        [{"name": "Home", "color": PALETTE[0], "icon": "🏠"},
         {"name": "Work", "color": PALETTE[1], "icon": "symbol:briefcase", "arcProfile": "Profile 1"}],
        favs + [
            e_pin("Home", "Example News", "https://news.example.org/"),
            e_pin("Home", "Meal plan", "https://recipes.example.net/week"),
            e_pin("Home", "Photos", "https://photos.example.com/albums"),
            e_pin("Home", "Old intranet", "https://intranet.example.com/"),
            e_pin("Work", "Example Mail", "https://mail.example.com/"),
            e_pin("Work", "Sprint board", "https://tracker.example.com/sprints/current"),
            e_pin("Work", "Wiki", "https://wiki.example.com/home"),
            e_pin("Work", "Time tracking", "https://time.example.com/week"),
        ],
        {"duplicates": 2})
    check_counts(exp, 2, 0, 8, 12)
    return d.document(shuffle=12), exp


def build_two_profiles():
    d = Doc("two-profiles")
    client_favs = [
        T("Client portal", "https://portal.example.com/acme"),                # 11
        T("Client tracker", "https://tracker.example.com/acme/board"),        # 12
        T("Client drive", "https://drive.example.com/acme"),                  # extra -> pin in Client
        T("Client invoices", "https://billing.example.com/acme"),             # extra -> pin in Client
    ]
    stray_favs = [T("Start page", "https://start.example.org/")]              # 1
    default_favs = [
        T("Example Mail", "https://mail.example.com/"),                       # 2
        T("Calendar", "https://calendar.example.com/"),                       # 3
        T("Example Chat", "https://chat.example.com/"),                       # 4
        T("Drive", "https://drive.example.com/my-files"),                     # 5
        T("Maps", "https://maps.example.org/"),                               # 6
        T("Music", "https://music.example.net/player"),                       # 7
        T("Video", "https://video.example.net/"),                             # 8
        T("Notes", "https://notes.example.org/"),                             # 9
        T("Tasks", "https://tasks.example.com/today"),                        # 10
    ]
    # In the file the custom profile's favorites come first, then a root with no profile written
    # before it, then the default profile's.
    d.favorites("client", client_favs, profile="Profile 3")
    stray = d.favorites("stray", stray_favs)
    d.top_apps = d.top_apps[:-2] + [stray]            # drop the profile object written before it
    d.favorites("default", default_favs)
    d.space("home", "Home", [T("Example News", "https://news.example.org/")], [],
            space_id=DEFAULT_SPACE_ID, pinned_id=DEFAULT_PINNED_ID, unpinned_id=DEFAULT_UNPINNED_ID,
            profile="default-empty", custom_info={"iconType": {"emoji_v2": "🏠"}})
    d.space("client", "Client", [T("Statement of work", "https://docs.example.com/acme/sow")], [],
            profile="bare:Profile 3", custom_info={"iconType": {"icon": "people"}})
    d.space("archive", "Client archive", [T("2025 handover", "https://docs.example.com/acme/handover")], [],
            profile="Profile 3")
    d.space("scratch", "Scratch", [T("Scratchpad", "https://notes.example.org/scratch")], [], profile=None)
    exp = result(
        "Two Arc profiles. Each Space's profile is read: {\"default\": {}} and a missing 'profile' are "
        "'Default'; the custom form gives its directory, with or without the \"_0\" wrapper. Favorites "
        "are taken profile by profile with the default profile first, although the file lists "
        "Profile 3's root first: the default profile's 10 (one of them under a root that has no profile "
        "object before it, which counts as the default profile), then Profile 3's first 2. Profile 3's "
        "other 2 become pinned tabs at the end of the first Space on Profile 3, 'Client', which is the "
        "second Space of the file.",
        [{"name": "Home", "color": PALETTE[0], "icon": "🏠"},
         {"name": "Client", "color": PALETTE[1], "icon": "symbol:people", "arcProfile": "Profile 3"},
         {"name": "Client archive", "color": PALETTE[2], "icon": None, "arcProfile": "Profile 3"},
         {"name": "Scratch", "color": PALETTE[3], "icon": None}],
        [e_fav(n["saved"], n["url"]) for n in stray_favs + default_favs] + [
            e_fav("Client portal", "https://portal.example.com/acme"),
            e_fav("Client tracker", "https://tracker.example.com/acme/board"),
            e_pin("Home", "Example News", "https://news.example.org/"),
            e_pin("Client", "Statement of work", "https://docs.example.com/acme/sow"),
            e_pin("Client", "Client drive", "https://drive.example.com/acme"),
            e_pin("Client", "Client invoices", "https://billing.example.com/acme"),
            e_pin("Client archive", "2025 handover", "https://docs.example.com/acme/handover"),
            e_pin("Scratch", "Scratchpad", "https://notes.example.org/scratch"),
        ])
    check_counts(exp, 4, 0, 6, 12)
    return d.document(shuffle=21), exp


# =============================================================================
# 6. space-appearance.json
# =============================================================================
def build_appearance():
    d = Doc("appearance")
    d.favorites("default", [])
    # 1. emoji_v2 wins over the older emoji number; midTone wins over the background colour.
    d.space("studio", "Studio", [T("Canvas", "https://canvas.example.com/")], [],
            custom_info={"iconType": {"emoji": 127912, "emoji_v2": "🎨"},
                         "windowTheme": theme(mid=color(0.8, 0.4, 0.2), single=color(0.1, 0.1, 0.1))})
    # 2. built-in icon name; colour only as a single background colour.
    d.space("lab", "Lab", [T("Experiments", "https://lab.example.org/experiments")], [],
            profile="Profile 1",
            custom_info={"iconType": {"icon": "flash"},
                         "windowTheme": theme(single=color(0.2, 0.4, 0.8), appearance="dark")})
    # 3. older emoji stored as a code point; colour only as a gradient (first stop is used).
    d.space("garden", "Garden", [T("Seed catalogue", "https://seeds.example.net/catalogue")], [],
            profile="default-empty",
            custom_info={"iconType": {"emoji": 127793},
                         "windowTheme": theme(gradient=[color(0.4, 0.8, 0.2), color(0.2, 0.2, 0.8)])})
    # 4. no icon; extended sRGB components outside 0...1 are clamped.
    d.space("neon", "Neon", [T("Sign maker", "https://signs.example.com/maker")], [],
            custom_info={"windowTheme": theme(mid=color(1.0931, -0.0412, 0.502))})
    # 5. no title, no customInfo: generated name, fallback colour, no icon, and no pinned tabs.
    d.space("untitled", None, [], [T("Blank search", "https://search.example.com/")], profile=None)
    # 6. same name as Space 1 apart from case and spaces: gets a number. Built-in icon, no colour.
    d.space("studio2", " studio ", [T("Second canvas", "https://canvas.example.com/second")], [],
            custom_info={"iconType": {"icon": "planet"}})
    # 7. rounding to the nearest of 255 steps; alpha is ignored.
    d.space("rounding", "Rounding", [T("Colour maths", "https://maths.example.org/colour")], [],
            custom_info={"iconType": {"emoji_v2": "🧮"},
                         "windowTheme": theme(mid=color(0.501, 0.999, 0.0019, 0.5))})
    # 8. an emoji written with the variation selector U+FE0F after it.
    d.space("heart", "Heart", [T("Favourites list", "https://lists.example.com/favourites")], [],
            custom_info={"iconType": {"emoji_v2": chr(0x2764) + chr(0xFE0F)}})
    # 9. the same emoji as an older code point, which cannot carry a selector.
    d.space("oldheart", "Old heart", [T("Keepsakes", "https://lists.example.com/keepsakes")], [],
            custom_info={"iconType": {"emoji": 0x2764}})
    # 10. both an emoji and a built-in icon name: the emoji is used.
    d.space("both", "Both", [T("Cycle routes", "https://maps.example.org/cycling")], [],
            custom_info={"iconType": {"emoji_v2": "🚲", "icon": "planet"}})
    # 11. an emoji sequence with a selector in the middle (flag, selector, joiner, rainbow).
    d.space("flag", "Flag", [T("Events", "https://events.example.org/")], [],
            custom_info={"iconType": {"emoji_v2": chr(0x1F3F3) + chr(0xFE0F) + chr(0x200D) + chr(0x1F308)}})
    exp = result(
        "Eleven Spaces covering every way a Space's colour and icon are stored: emoji_v2, the older "
        "emoji code point, a built-in icon name, and no icon; colour from primaryColorPalette.midTone, "
        "from a single background colour, from a gradient, clamped from extended sRGB, rounded, and "
        "absent (fallback palette by position). Also a Space with no title and two Spaces with the "
        "same name. The last four are about icons: 'Heart' and 'Flag' are written in the sample with "
        "the variation selector U+FE0F and listed here without it, because icons are compared with "
        "U+FE0F removed; 'Old heart' is the same emoji stored as a code point; 'Both' has an emoji_v2 "
        "and a built-in icon name at once, and the emoji is used.",
        [{"name": "Studio", "color": "#CC6633", "icon": "🎨"},
         {"name": "Lab", "color": "#3366CC", "icon": "symbol:flash", "arcProfile": "Profile 1"},
         {"name": "Garden", "color": "#66CC33", "icon": "🌱"},
         {"name": "Neon", "color": "#FF0080", "icon": None},
         {"name": "Space 5", "color": PALETTE[4], "icon": None},
         {"name": "studio 2", "color": PALETTE[5], "icon": "symbol:planet"},
         {"name": "Rounding", "color": "#80FF00", "icon": "🧮"},
         {"name": "Heart", "color": PALETTE[7], "icon": chr(0x2764)},
         {"name": "Old heart", "color": PALETTE[0], "icon": chr(0x2764)},
         {"name": "Both", "color": PALETTE[1], "icon": "🚲"},
         {"name": "Flag", "color": PALETTE[2], "icon": chr(0x1F3F3) + chr(0x200D) + chr(0x1F308)}],
        [e_pin("Studio", "Canvas", "https://canvas.example.com/"),
         e_pin("Lab", "Experiments", "https://lab.example.org/experiments"),
         e_pin("Garden", "Seed catalogue", "https://seeds.example.net/catalogue"),
         e_pin("Neon", "Sign maker", "https://signs.example.com/maker"),
         e_pin("studio 2", "Second canvas", "https://canvas.example.com/second"),
         e_pin("Rounding", "Colour maths", "https://maths.example.org/colour"),
         e_pin("Heart", "Favourites list", "https://lists.example.com/favourites"),
         e_pin("Old heart", "Keepsakes", "https://lists.example.com/keepsakes"),
         e_pin("Both", "Cycle routes", "https://maps.example.org/cycling"),
         e_pin("Flag", "Events", "https://events.example.org/")],
        {"unpinnedTabs": 1})
    check_counts(exp, 11, 0, 10, 0)
    return d.document(shuffle=6), exp


# =============================================================================
# 7. custom-titles.json
# =============================================================================
def build_titles():
    d = Doc("titles")
    d.favorites("default", [T("general – Example Chat", "https://chat.example.com/channels/general", "Chat")])
    pinned = [
        T("Inbox (3) – Example Mail", "https://mail.example.com/inbox", "Mail"),          # renamed
        T("Team Calendar", "https://calendar.example.com/week", None),                    # never renamed
        T("Wiki", "https://wiki.example.com/home", "Wiki"),                               # same text: not a rename
        T("  Dashboard  ", "https://metrics.example.com/dashboard", "  Metrics\t"),       # both trimmed
        T(None, "https://sheets.example.com/d/budget-2026", "Budget"),                    # no page title
        T("", "https://files.example.net/shared/", ""),                                   # nothing at all
        T("Notes", "https://notes.example.org/", "   "),                                  # blank rename
        F("  Finance ",
          T("Invoice #1042 – Example Billing", "https://billing.example.com/invoices/1042", "Latest invoice")),
        T("Fahrpläne – Beispielbahn 🚆", "https://rail.example.net/fahrplan?von=Köln", "Züge"),  # non-ASCII
    ]
    d.space("desk", "Desk", pinned, [], custom_info={"iconType": {"emoji_v2": "🗂️"}})
    S = "Desk"
    exp = result(
        "Title overrides. An item's own 'title' is the name the user typed; data.tab.savedTitle is the "
        "page title. Covers: renamed, never renamed, a rename equal to the page title (not a rename), "
        "surrounding spaces, a missing page title (the address is used), blank values, a renamed tab "
        "inside a folder whose own name needs trimming, a renamed favorite, and non-ASCII text.",
        [{"name": "Desk", "color": PALETTE[0], "icon": "🗂️"}],
        [e_fav("general – Example Chat", "https://chat.example.com/channels/general", "Chat"),
         e_pin(S, "Inbox (3) – Example Mail", "https://mail.example.com/inbox", [], "Mail"),
         e_pin(S, "Team Calendar", "https://calendar.example.com/week"),
         e_pin(S, "Wiki", "https://wiki.example.com/home"),
         e_pin(S, "Dashboard", "https://metrics.example.com/dashboard", [], "Metrics"),
         e_pin(S, "https://sheets.example.com/d/budget-2026", "https://sheets.example.com/d/budget-2026", [], "Budget"),
         e_pin(S, "https://files.example.net/shared/", "https://files.example.net/shared/"),
         e_pin(S, "Notes", "https://notes.example.org/"),
         e_folder(S, "Finance"),
         e_pin(S, "Invoice #1042 – Example Billing", "https://billing.example.com/invoices/1042", ["Finance"], "Latest invoice"),
         e_pin(S, "Fahrpläne – Beispielbahn 🚆", "https://rail.example.net/fahrplan?von=Köln", [], "Züge")])
    check_counts(exp, 1, 1, 9, 1)
    return d.document(shuffle=7), exp


# =============================================================================
# 8. skipped-kinds.json  (+ skipped-kinds.boosts/)
# =============================================================================
def build_skipped():
    d = Doc("skipped")
    d.favorites("default", [
        T("Example Mail", "https://mail.example.com/"),
        F("Stray folder", T("Calendar", "https://calendar.example.com/")),   # folder in favorites: flattened
        EASEL("Pinned easel"),                                                # easel #1
    ])
    pinned = [
        T("Kept pin", "https://example.com/kept"),
        SPLIT(T("Spec", "https://docs.example.com/spec"),                    # split view #1: skipped whole
              T("Review", "https://code.example.com/reviews/77")),
        EASEL("Moodboard"),                                                   # easel #2
        dict(k="note", title="Meeting notes"),                               # other #1
        F("Mixed",
          T("Kept in folder", "https://example.org/kept-in-folder"),
          EASEL("Sketches"),                                                  # easel #3
          SPLIT(T("Left", "https://example.net/left"), T("Right", "https://example.net/right")),  # split #2
          T("Settings", "arc://settings"),                                    # other #2: not http(s)
          T("No address yet", None),                                          # other #3: no savedURL
          T("Local report", "file:///Users/sam/Documents/report.pdf")),       # other #4: not http(s)
        dict(k="welcome"),                                                    # other #5
        dict(k="live", title="Review requests"),                             # other #6
        dict(k="unknown", key="somethingNew", title="From a future Arc"),    # other #7
    ]
    unpinned = [
        T("Search one", "https://search.example.com/?q=one"),
        T("Search two", "https://search.example.com/?q=two"),
        SPLIT(T("Compare A", "https://shop.example.com/a"), T("Compare B", "https://shop.example.com/b")),  # split #3
        T("Article", "https://news.example.org/2026/11/article"),
        EASEL("Scratch easel"),                                               # easel #4
        T("New tab", "arc://newtab"),                                         # still an unpinned tab
    ]
    d.space("workshop", "Workshop", pinned, unpinned, custom_info={"iconType": {"icon": "construction"}})
    d.space("second", "Second", [T("Other pin", "https://example.com/other")],
            [T("Video", "https://video.example.net/watch?v=1"), T("Map", "https://maps.example.org/")])
    exp = result(
        "Everything Lifeboat does not import, to be skipped and counted: 6 unpinned tabs, 4 Easels "
        "(in the favorites, pinned and unpinned sections), 3 split views (their tabs are not imported "
        "or counted separately), 2 Boosts (folders in skipped-kinds.boosts/, because Arc does not keep "
        "Boosts in the sidebar file) and 7 other things: a note, an arc:// page, a tab with no address, "
        "a file:// address, the welcome card, a live folder and an unknown kind of item. A folder found "
        "among the favorites gives up its tab.",
        [{"name": "Workshop", "color": PALETTE[0], "icon": "symbol:construction"},
         {"name": "Second", "color": PALETTE[1], "icon": None}],
        [e_fav("Example Mail", "https://mail.example.com/"),
         e_fav("Calendar", "https://calendar.example.com/"),
         e_pin("Workshop", "Kept pin", "https://example.com/kept"),
         e_folder("Workshop", "Mixed"),
         e_pin("Workshop", "Kept in folder", "https://example.org/kept-in-folder", ["Mixed"]),
         e_pin("Second", "Other pin", "https://example.com/other")],
        {"unpinnedTabs": 6, "easels": 4, "boosts": 2, "splitViews": 3, "other": 7},
        boosts_folder="skipped-kinds.boosts")
    check_counts(exp, 2, 1, 3, 2)

    b1, b2 = uid("skipped/boost/1"), uid("skipped/boost/2")
    EXTRA_FILES[f"skipped-kinds.boosts/{b1}/boost.config.json"] = json.dumps({
        "id": b1, "name": "Quiet news", "scope": "news.example.org", "pinned": False,
        "extensionEnabled": True, "installedInProfiles": [{"default": {}}],
        "components": {"contentStylesheet": {"path": "styles.css", "enabled": True}},
    }, indent=2) + "\n"
    EXTRA_FILES[f"skipped-kinds.boosts/{b1}/manifest.json"] = json.dumps({
        "manifest_version": 3, "name": "Quiet news", "version": "0.0.1", "description": "",
        "content_scripts": [{"matches": ["*://*.news.example.org/*"], "css": ["styles.css"],
                             "run_at": "document_start"}],
        "permissions": [],
    }, indent=2) + "\n"
    EXTRA_FILES[f"skipped-kinds.boosts/{b1}/styles.css"] = ".ad-banner, .newsletter-popup { display: none; }\n"
    EXTRA_FILES[f"skipped-kinds.boosts/{b2}/boost.config.json"] = json.dumps({
        "id": b2, "name": "Wide video", "scope": "video.example.net", "pinned": False,
        "extensionEnabled": True, "installedInProfiles": [{"default": {}}],
        "components": {"contentScript": {"path": "content.js", "enabled": True,
                                         "settings": {"run_at": "After page loads"}}},
    }, indent=2) + "\n"
    EXTRA_FILES[f"skipped-kinds.boosts/{b2}/manifest.json"] = json.dumps({
        "manifest_version": 3, "name": "Wide video", "version": "0.0.1", "description": "",
        "content_scripts": [{"matches": ["*://*.video.example.net/*"], "js": ["content.js"],
                             "run_at": "document_end"}],
        "permissions": [],
    }, indent=2) + "\n"
    EXTRA_FILES[f"skipped-kinds.boosts/{b2}/content.js"] = "document.documentElement.classList.add('wide');\n"
    EXTRA_FILES["skipped-kinds.boosts/not-a-boost/notes.txt"] = (
        "This folder has neither boost.config.json nor manifest.json, so it is not counted as a Boost.\n")
    return d.document(shuffle=8), exp


# =============================================================================
# 9. older-layout.json
# =============================================================================
def build_older():
    d = Doc("older")
    fav_id = d.new_id("topapps/default")
    d.top_apps += [{"default": {}}, fav_id]
    p1, u1 = DEFAULT_PINNED_ID, DEFAULT_UNPINNED_ID
    s2 = d.new_id("space/two")
    p2, u2 = d.new_id("space/two/pinned"), d.new_id("space/two/unpinned")
    s3 = d.new_id("space/three")
    p3, u3 = d.new_id("space/three/pinned"), d.new_id("space/three/unpinned")

    def new_ids(pinned, unpinned):
        return [{"unpinned": {"_0": {"shared": {}}}}, unpinned, {"pinned": {}}, pinned]

    d.spaces += [
        {"id": DEFAULT_SPACE_ID, "newContainerIDs": new_ids(p1, u1)},
        {"id": s2, "newContainerIDs": new_ids(p2, u2), "customInfo": {"iconType": {"icon": "book"}}},
        {"id": s3, "title": "Reading", "newContainerIDs": new_ids(p3, u3),
         "customInfo": {"iconType": {"emoji": 128218}}},
    ]

    order = []

    def tab(label, parent, saved, url, title=None):
        nid = d.new_id(label)
        d.item(nid, {"tab": {"savedTitle": saved, "savedURL": url}}, title, parent, [])
        del d.items[nid]["childrenIds"]
        order.append(nid)
        return nid

    def folder(label, parent, title):
        nid = d.new_id(label)
        d.item(nid, {"list": {}}, title, parent, [])
        del d.items[nid]["childrenIds"]
        order.append(nid)
        return nid

    # File order is the only order there is. Sections are interleaved on purpose.
    tab("f1", fav_id, "Example Mail", "https://mail.example.com/")
    tab("a1", p1, "Example News", "https://news.example.org/")
    recipes = folder("a2", p1, "Recipes")
    tab("b1", p2, "Issue tracker", "https://tracker.example.com/board")
    tab("a3", recipes, "Weeknight dinners", "https://recipes.example.net/collections/weeknight")
    tab("u1", u1, "Train times", "https://rail.example.net/departures")
    tab("f2", fav_id, "Music", "https://music.example.net/player")
    tab("a4", p1, "Photos", "https://photos.example.com/albums")
    tab("a5", recipes, "Shopping list", "https://lists.example.com/shopping", "Groceries")
    tab("c1", p3, "Long reads", "https://longreads.example.org/")
    tab("b2", p2, "Team chat", "https://chat.example.com/channels/general")
    tab("u2", u2, "Search", "https://search.example.com/?q=sync")

    stale = {"value": {"id": s3, "title": "Books (old name)"},
             "encodedCKRecordFields": "YnBsaXN0MDDUAQIDBAUGBwpYJHZlcnNpb24="}
    firebase = {"syncData": {
        "spaceModels": [s3, stale],
        "containerModels": [p3, {"value": {"id": p3, "spaceID": s3, "containerType": {"pinned": {}}}}],
        "items": [uid("older/stale"), {"value": {
            "id": uid("older/stale"), "parentID": p3, "title": None,
            "data": {"tab": {"savedTitle": "Deleted long ago", "savedURL": "https://stale.example.com/"}}}}],
    }}
    doc = d.document(shuffle=None, firebase=firebase)
    del doc["sidebarSyncState"]
    exp = result(
        "The layout the oldest public reader (arc-export, 2023) was written for: Spaces carry only "
        "newContainerIDs with object markers, the section containers are not in the items list, and "
        "items have no childrenIds, so parentID links and file order are all there is. The first Space "
        "has no title ('Personal', because of its fixed id), the second has none either ('Space 2'), and "
        "the third stores its emoji as a code point. No Space has a colour. firebaseSyncState holds "
        "stale copies that must be ignored.",
        [{"name": "Personal", "color": PALETTE[0], "icon": None},
         {"name": "Space 2", "color": PALETTE[1], "icon": "symbol:book"},
         {"name": "Reading", "color": PALETTE[2], "icon": "📚"}],
        [e_fav("Example Mail", "https://mail.example.com/"),
         e_fav("Music", "https://music.example.net/player"),
         e_pin("Personal", "Example News", "https://news.example.org/"),
         e_folder("Personal", "Recipes"),
         e_pin("Personal", "Weeknight dinners", "https://recipes.example.net/collections/weeknight", ["Recipes"]),
         e_pin("Personal", "Shopping list", "https://lists.example.com/shopping", ["Recipes"], "Groceries"),
         e_pin("Personal", "Photos", "https://photos.example.com/albums"),
         e_pin("Space 2", "Issue tracker", "https://tracker.example.com/board"),
         e_pin("Space 2", "Team chat", "https://chat.example.com/channels/general"),
         e_pin("Reading", "Long reads", "https://longreads.example.org/")],
        {"unpinnedTabs": 2})
    check_counts(exp, 3, 1, 7, 2)
    return doc, exp


# =============================================================================
# 10. sync-state-variant.json
# =============================================================================
def build_sync():
    d = Doc("sync")
    d.favorites("default", [T("Example Mail", "https://mail.example.com/")])
    d.space("work", "Work",
            [T("Issue tracker", "https://tracker.example.com/board"),
             T("Roadmap", "https://docs.example.com/planning/roadmap", "Plan"),
             F("Docs", T("API reference", "https://developer.example.org/api/v2"))], [],
            custom_info={"iconType": {"icon": "briefcase"},
                         "windowTheme": theme(mid=color(0.2, 0.4, 0.8))})
    d.space("home", "Home",
            [T("Example News", "https://news.example.org/"),
             T("Photos", "https://photos.example.com/albums")],
            [T("Film listings", "https://cinema.example.org/tonight")],
            custom_info={"iconType": {"emoji_v2": "🏡"}})
    live = d.data_container(shuffle=10)

    # The sync copy is the same data as it stood some time ago: a Space since deleted, an old Space
    # name, a pin since removed and a pin since renamed. Every record is wrapped in {"value": ...}.
    ck = "YnBsaXN0MDDUAQIDBAUGBwpYJHZlcnNpb24="
    stale_spaces = copy.deepcopy(d.spaces)
    stale_spaces[0]["title"] = "Job"
    gone_id, gone_pin = d.new_id("space/gone"), d.new_id("space/gone/pinned")
    stale_spaces.append({"id": gone_id, "title": "Deleted Space",
                         "containerIDs": ["pinned", gone_pin, "unpinned", d.new_id("space/gone/unpinned")]})
    stale_items = copy.deepcopy(d.items)
    for it in stale_items.values():
        if it["title"] == "Plan":
            it["title"] = None
    removed = d.new_id("removed-pin")
    work_pinned = next(sp for sp in d.spaces if sp.get("title") == "Work")["containerIDs"][1]
    stale_items[removed] = {
        "id": removed, "title": None, "parentID": work_pinned, "childrenIds": [],
        "createdAt": 779000000.5, "isUnread": False, "originatingDevice": d.device,
        "data": {"tab": {"savedTitle": "Removed long ago", "savedURL": "https://stale.example.com/"}}}
    stale_items[work_pinned]["childrenIds"].insert(0, removed)
    stale_items[gone_pin] = {
        "id": gone_pin, "title": None, "parentID": None, "childrenIds": [],
        "createdAt": 779000001.5, "isUnread": False, "originatingDevice": d.device,
        "data": {"itemContainer": {"containerType": {"spaceItems": {"_0": gone_id}}}}}
    space_models, item_models = [], []
    for sp in stale_spaces:
        space_models += [sp["id"], {"value": sp, "encodedCKRecordFields": ck}]
    for iid, it in stale_items.items():
        item_models += [iid, {"value": it, "encodedCKRecordFields": ck}]
    sync = {
        "lastSuccessfulSyncDate": 797852587.363433,
        "spaceModels": space_models,
        "items": item_models,
        "container": {"value": {"topAppsContainerIDs": list(d.top_apps)}, "encodedCKRecordFields": ck},
        "syncMetadata": {},
    }
    doc = {"version": 1, "sidebarSyncState": sync,
           "sidebar": {"containers": [{"global": {}}, live]},
           "firebaseSyncState": {"syncData": {}}}
    exp = result(
        "A file from an Arc with sync on. sidebarSyncState comes first in the file and holds an older "
        "copy of everything, each record wrapped in {\"value\": ..., \"encodedCKRecordFields\": ...}: a "
        "Space since deleted, Work under its old name 'Job', a pin since removed and a pin before it "
        "was renamed. Only 'sidebar' is read, so none of that appears.",
        [{"name": "Work", "color": "#3366CC", "icon": "symbol:briefcase"},
         {"name": "Home", "color": PALETTE[1], "icon": "🏡"}],
        [e_fav("Example Mail", "https://mail.example.com/"),
         e_pin("Work", "Issue tracker", "https://tracker.example.com/board"),
         e_pin("Work", "Roadmap", "https://docs.example.com/planning/roadmap", [], "Plan"),
         e_folder("Work", "Docs"),
         e_pin("Work", "API reference", "https://developer.example.org/api/v2", ["Docs"]),
         e_pin("Home", "Example News", "https://news.example.org/"),
         e_pin("Home", "Photos", "https://photos.example.com/albums")],
        {"unpinnedTabs": 1})
    check_counts(exp, 2, 1, 5, 1)
    return doc, exp


# =============================================================================
# 11. extra-window-containers.json
# =============================================================================
def build_windows():
    # A standalone window's own container pair comes first, then the main sidebar after "global".
    w = Doc("window")
    wc = w.new_id("window/container")
    w.container(wc, {"spaceItems": {"_0": w.new_id("window/space")}},
                [T("Receipt", "https://shop.example.com/orders/9917"),
                 T("Parcel tracking", "https://post.example.net/track/RR123456785PT")], "w")
    window_data = w.data_container()

    d = Doc("windows-main")
    d.favorites("default", [T("Music", "https://music.example.net/player")])
    d.space("home", "Home",
            [T("Example News", "https://news.example.org/"),
             T("Weather", "https://weather.example.net/today?city=lisbon")],
            [T("Film listings", "https://cinema.example.org/tonight")],
            space_id=DEFAULT_SPACE_ID, pinned_id=DEFAULT_PINNED_ID, unpinned_id=DEFAULT_UNPINNED_ID,
            custom_info={"iconType": {"emoji_v2": "🏡"}})
    d.space("work", "Work", [T("Issue tracker", "https://tracker.example.com/board")], [])
    containers = [{"standalone": {"_0": w.new_id("window/id")}}, window_data,
                  {"global": {}}, d.data_container(shuffle=11)]
    exp = result(
        "sidebar.containers holds marker/data pairs, and the main sidebar is the data object right "
        "after the {\"global\": {}} marker, wherever that is. Here a standalone window's pair comes "
        "first, so the main sidebar is containers[3], not containers[1]. The window's 2 tabs are not "
        "part of the sidebar: they are neither imported nor counted.",
        [{"name": "Home", "color": PALETTE[0], "icon": "🏡"},
         {"name": "Work", "color": PALETTE[1], "icon": None}],
        [e_fav("Music", "https://music.example.net/player"),
         e_pin("Home", "Example News", "https://news.example.org/"),
         e_pin("Home", "Weather", "https://weather.example.net/today?city=lisbon"),
         e_pin("Work", "Issue tracker", "https://tracker.example.com/board")],
        {"unpinnedTabs": 1})
    check_counts(exp, 2, 0, 3, 1)
    return d.document(containers=containers), exp


# =============================================================================
# 12. stale-child-lists.json
# =============================================================================
def build_stale():
    d = Doc("stale")
    d.favorites("default", [])
    sp = d.space("ops", "Ops", [], [], custom_info={"iconType": {"icon": "terminal"}})
    pc = sp["containerIDs"][1]

    def tab(label, parent, saved, url):
        nid = d.new_id(label)
        d.item(nid, {"tab": {"savedTitle": saved, "savedURL": url}}, None, parent, [])
        return nid

    # Creation order below is the file order (the document is not shuffled).
    z = tab("z", pc, "Zone map", "https://ops.example.com/zones")            # listed by the folder, lives in the container
    a = tab("a", pc, "Alerts", "https://ops.example.com/alerts")
    folder = d.new_id("folder")
    d.item(folder, {"list": {}}, "Runbooks", pc, [])
    dd = tab("d", pc, "Deploys", "https://ops.example.com/deploys")           # not listed anywhere
    x = tab("x", folder, "Restart guide", "https://wiki.example.com/ops/restart")
    b = tab("b", pc, "Billing", "https://ops.example.com/billing")
    c = tab("c", pc, "Capacity", "https://ops.example.com/capacity")          # not listed anywhere
    y = tab("y", folder, "Failover guide", "https://wiki.example.com/ops/failover")   # not listed by the folder
    w = tab("w", None, "On-call rota", "https://wiki.example.com/ops/rota")   # no parentID, listed by the folder
    gone1, gone2 = d.new_id("gone/1"), d.new_id("gone/2")
    d.items[pc]["childrenIds"] = [a, gone1, b, folder, a]          # a missing id and a repeat
    d.items[folder]["childrenIds"] = [x, gone2, z, w]              # a missing id, z (wrong parent), w (no parent)
    exp = result(
        "childrenIds lists that have drifted from the items, which public readers report in real files. "
        "They are tolerated, never refused: ids that name no item and repeated ids are passed over; an "
        "item listed by a folder but whose parentID is another parent ('Zone map') belongs to its "
        "parentID; an item with no parentID that a folder lists ('On-call rota') belongs to that "
        "folder; items a list leaves out follow the listed ones in file order.",
        [{"name": "Ops", "color": PALETTE[0], "icon": "symbol:terminal"}],
        [e_pin("Ops", "Alerts", "https://ops.example.com/alerts"),
         e_pin("Ops", "Billing", "https://ops.example.com/billing"),
         e_folder("Ops", "Runbooks"),
         e_pin("Ops", "Restart guide", "https://wiki.example.com/ops/restart", ["Runbooks"]),
         e_pin("Ops", "On-call rota", "https://wiki.example.com/ops/rota", ["Runbooks"]),
         e_pin("Ops", "Failover guide", "https://wiki.example.com/ops/failover", ["Runbooks"]),
         e_pin("Ops", "Zone map", "https://ops.example.com/zones"),
         e_pin("Ops", "Deploys", "https://ops.example.com/deploys"),
         e_pin("Ops", "Capacity", "https://ops.example.com/capacity")])
    check_counts(exp, 1, 1, 8, 0)
    return d.document(shuffle=None), exp


# =============================================================================
# 13. container-lists-disagree.json
# =============================================================================
def build_disagree():
    d = Doc("disagree")
    d.favorites("default", [])

    # Atlas: both lists name a pinned section, and they differ. newContainerIDs is right.
    atlas = d.space("atlas", "Atlas",
                    [T("Atlas board", "https://boards.example.com/b/atlas"),
                     F("Atlas docs", T("Atlas spec", "https://docs.example.com/atlas/spec"))],
                    [T("Atlas search", "https://search.example.com/?q=atlas")])
    old_pinned = d.new_id("space/atlas/old-pinned")
    d.container(old_pinned, {"spaceItems": {"_0": atlas["id"]}},
                [T("Atlas board (old)", "https://boards.example.com/b/atlas-2024"),
                 T("Atlas wiki (old)", "https://wiki.example.com/atlas-2024")], "atlas/old")
    atlas["containerIDs"][atlas["containerIDs"].index("pinned") + 1] = old_pinned

    # Borealis: newContainerIDs has only the unpinned pair, so the pinned id comes from containerIDs.
    # The two lists also name different unpinned sections; newContainerIDs is right again.
    borealis = d.space("borealis", "Borealis",
                       [T("Borealis roadmap", "https://docs.example.com/borealis/roadmap")],
                       [T("Borealis ticket", "https://tracker.example.com/borealis/812"),
                        T("Borealis build", "https://ci.example.com/borealis/builds/77")])
    old_unpinned = d.new_id("space/borealis/old-unpinned")
    d.container(old_unpinned, {"spaceItems": {"_0": borealis["id"]}},
                [T("Borealis ticket (closed)", "https://tracker.example.com/borealis/640")], "borealis/old")
    borealis["newContainerIDs"] = borealis["newContainerIDs"][2:]          # keep the unpinned pair only
    borealis["containerIDs"][borealis["containerIDs"].index("unpinned") + 1] = old_unpinned

    # Cirrus: newContainerIDs is present but empty, so both ids come from containerIDs.
    cirrus = d.space("cirrus", "Cirrus", [T("Cirrus status", "https://status.example.net/cirrus")],
                     [T("Cirrus logs", "https://logs.example.net/cirrus")])
    cirrus["newContainerIDs"] = []

    # Dune: newContainerIDs names a pinned section that has no root item; its tabs hang on by
    # parentID alone. containerIDs still names an older section that does have a root item.
    dune = d.space("dune", "Dune", [T("Dune notes (old)", "https://notes.example.org/dune-2024")], [])
    new_pinned = d.new_id("space/dune/new-pinned")
    for n, (saved, url) in enumerate([("Dune plan", "https://docs.example.com/dune/plan"),
                                      ("Dune budget", "https://sheets.example.com/d/dune-budget")]):
        nid = d.new_id("dune/new/%d" % n)
        d.item(nid, {"tab": {"savedTitle": saved, "savedURL": url}}, None, new_pinned, [])
    dune["newContainerIDs"][dune["newContainerIDs"].index({"pinned": {}}) + 1] = new_pinned

    exp = result(
        "A Space's two section lists disagree. newContainerIDs is read first and containerIDs fills in "
        "only what it lacks, label by label. Atlas: both name a pinned section and newContainerIDs "
        "wins. Borealis: newContainerIDs has only the unpinned pair, so the pinned id comes from "
        "containerIDs, while its unpinned id still wins. Cirrus: newContainerIDs is empty, so both ids "
        "come from containerIDs. Dune: the section newContainerIDs names has no root item and its two "
        "tabs are found by parentID. Whatever sits in a section that lost is neither imported nor "
        "counted: it is not an orphan, because a Space still names its section.",
        [{"name": "Atlas", "color": PALETTE[0], "icon": None},
         {"name": "Borealis", "color": PALETTE[1], "icon": None},
         {"name": "Cirrus", "color": PALETTE[2], "icon": None},
         {"name": "Dune", "color": PALETTE[3], "icon": None}],
        [e_pin("Atlas", "Atlas board", "https://boards.example.com/b/atlas"),
         e_folder("Atlas", "Atlas docs"),
         e_pin("Atlas", "Atlas spec", "https://docs.example.com/atlas/spec", ["Atlas docs"]),
         e_pin("Borealis", "Borealis roadmap", "https://docs.example.com/borealis/roadmap"),
         e_pin("Cirrus", "Cirrus status", "https://status.example.net/cirrus"),
         e_pin("Dune", "Dune plan", "https://docs.example.com/dune/plan"),
         e_pin("Dune", "Dune budget", "https://sheets.example.com/d/dune-budget")],
        {"unpinnedTabs": 4})
    check_counts(exp, 4, 1, 6, 0)
    return d.document(shuffle=None), exp


# =============================================================================
# 14. section-labels-strings.json and section-labels-objects.json
# =============================================================================
def build_labels_strings():
    d = Doc("labels-strings")
    d.favorites("default", [])
    d.space("first", "Only the old list", [T("Old list pin", "https://example.com/old-list")],
            [T("Old list tab", "https://example.org/old-list-tab")], layout="old-only")
    d.space("second", "Strings in the new list", [T("New list pin", "https://example.com/new-list")],
            [T("New list tab", "https://example.org/new-list-tab")],
            layout="new-only", new_labels="string", unpinned_first=True)
    exp = result(
        "Section labels written as plain strings: [\"pinned\", <id>, \"unpinned\", <id>]. The first Space "
        "has them in containerIDs and has no newContainerIDs. The second has them in newContainerIDs, "
        "unpinned first, and has no containerIDs.",
        [{"name": "Only the old list", "color": PALETTE[0], "icon": None},
         {"name": "Strings in the new list", "color": PALETTE[1], "icon": None}],
        [e_pin("Only the old list", "Old list pin", "https://example.com/old-list"),
         e_pin("Strings in the new list", "New list pin", "https://example.com/new-list")],
        {"unpinnedTabs": 2})
    check_counts(exp, 2, 0, 2, 0)
    return d.document(shuffle=None), exp


def build_labels_objects():
    d = Doc("labels-objects")
    d.favorites("default", [])
    d.space("first", "Only the new list", [T("New list pin", "https://example.com/new-list")],
            [T("New list tab", "https://example.org/new-list-tab")], layout="new-only")
    d.space("second", "Objects in the old list", [T("Old list pin", "https://example.com/old-list")],
            [T("Old list tab", "https://example.org/old-list-tab")],
            layout="old-only", old_labels="object", unpinned_first=True)
    mixed = d.space("third", "One of each", [T("Mixed pin", "https://example.com/mixed")],
                    [T("Mixed tab", "https://example.org/mixed-tab")], layout="new-only")
    mixed["newContainerIDs"][2] = "unpinned"            # object label for pinned, string for unpinned
    exp = result(
        "Section labels written as objects keyed by the label: [{\"pinned\": {}}, <id>, {\"unpinned\": "
        "{\"_0\": {\"shared\": {}}}}, <id>]. The first Space has them in newContainerIDs and has no "
        "containerIDs. The second has them in containerIDs, unpinned first, and has no "
        "newContainerIDs. The third mixes an object label and a string label in one list.",
        [{"name": "Only the new list", "color": PALETTE[0], "icon": None},
         {"name": "Objects in the old list", "color": PALETTE[1], "icon": None},
         {"name": "One of each", "color": PALETTE[2], "icon": None}],
        [e_pin("Only the new list", "New list pin", "https://example.com/new-list"),
         e_pin("Objects in the old list", "Old list pin", "https://example.com/old-list"),
         e_pin("One of each", "Mixed pin", "https://example.com/mixed")],
        {"unpinnedTabs": 3})
    check_counts(exp, 3, 0, 3, 0)
    return d.document(shuffle=None), exp


# =============================================================================
# 15. no-global-marker.json
# =============================================================================
def build_no_global():
    # Three data objects and no "global" marker anywhere. The one holding the most Spaces is the sidebar.
    w = Doc("no-global/window")
    wc = w.new_id("window/container")
    w.container(wc, {"spaceItems": {"_0": w.new_id("window/space")}},
                [T("Receipt", "https://shop.example.com/orders/5521")], "w")

    one = Doc("no-global/one")
    one.favorites("default", [T("Leftover favorite", "https://example.net/leftover-favorite")])
    one.space("leftover", "Leftover", [T("Leftover pin", "https://example.net/leftover-pin")], [])

    d = Doc("no-global/main")
    d.favorites("default", [T("Music", "https://music.example.net/player")])
    d.space("home", "Home",
            [T("Example News", "https://news.example.org/"),
             F("Trips", T("Flight search", "https://flights.example.net/search"))],
            [T("Film listings", "https://cinema.example.org/tonight")],
            space_id=DEFAULT_SPACE_ID, pinned_id=DEFAULT_PINNED_ID, unpinned_id=DEFAULT_UNPINNED_ID,
            custom_info={"iconType": {"emoji_v2": "🏡"}})
    d.space("work", "Work", [T("Issue tracker", "https://tracker.example.com/board")], [])
    main = d.data_container()
    containers = [{"standalone": {"_0": w.new_id("window/id")}}, w.data_container(),
                  one.data_container(), main]
    exp = result(
        "sidebar.containers has no {\"global\": {}} marker. The sidebar is then the container object "
        "holding the most Spaces: the last of three here (2 Spaces), not the first object with a "
        "'spaces' key (a window's, with none) and not the second (1 Space). Nothing from the other two "
        "is imported or counted.",
        [{"name": "Home", "color": PALETTE[0], "icon": "🏡"},
         {"name": "Work", "color": PALETTE[1], "icon": None}],
        [e_fav("Music", "https://music.example.net/player"),
         e_pin("Home", "Example News", "https://news.example.org/"),
         e_folder("Home", "Trips"),
         e_pin("Home", "Flight search", "https://flights.example.net/search", ["Trips"]),
         e_pin("Work", "Issue tracker", "https://tracker.example.com/board")],
        {"unpinnedTabs": 1})
    check_counts(exp, 2, 1, 3, 1)
    return d.document(containers=containers), exp, main


# =============================================================================
# 16. addresses.json
# =============================================================================
def build_addresses():
    d = Doc("addresses")
    d.favorites("default", [T("Admin console", "https://root:toor@admin.example.com/")])
    pinned = [
        T("Wiki", "https://sam:hunter2@intranet.example.com/wiki/Home"),          # user and password
        T("Shared files", "https://sam@files.example.net/shared"),                # user only
        T("Profile page", "https://social.example.org/@sam"),                     # @ in the path: untouched
        T("Compose", "https://mail.example.com/compose?to=sam@example.org"),      # @ in the query: untouched
        T("Staging", "http://deploy:p%40ss@staging.example.com:8080/status#top"), # port and fragment kept
        T("Vault", "https://sam:p@ss@vault.example.com/"),                        # the last @ ends the credentials
        T(None, "https://sam:secret@untitled.example.com/x"),                     # the title is the cleaned address
        T("Wiki again", "https://intranet.example.com/wiki/Home/"),               # same as the first once cleaned
        T("Shouting", "HTTPS://Example.COM/Path"),                                # scheme in any case
        T("Padded", "  https://padded.example.com/a  "),                          # trimmed
        T("FTP site", "ftp://files.example.com/pub"),                             # other 1
        T("Bookmarklet", "javascript:void(0)"),                                   # other 2
        T("Inline page", "data:text/html,<h1>hi</h1>"),                           # other 3
        T("Write to Sam", "mailto:sam@example.org"),                              # other 4
        T("Extensions", "chrome://extensions/"),                                  # other 5
        T("Blank", "about:blank"),                                                # other 6
        T("Blob", "blob:https://example.com/4f6c2d1e"),                           # other 7
        T("Page source", "view-source:https://example.com/"),                     # other 8
        T("No scheme", "example.com/page"),                                       # other 9
    ]
    d.space("links", "Links", pinned, [], custom_info={"iconType": {"icon": "bookmark"}})
    S = "Links"
    exp = result(
        "Addresses. Only http and https are imported, whatever the case of the scheme; everything else "
        "(ftp, javascript, data, mailto, chrome, about, blob, view-source, no scheme at all) is "
        "counted under other. A user name and password inside an address are removed before it is "
        "stored: everything from the end of '://' up to and including the last '@' that comes before "
        "the first '/', '?' or '#'. Nothing else in the address changes, and an '@' in the path or "
        "the query is left alone. Duplicates are found after the credentials are gone, and a missing "
        "title falls back to the cleaned address.",
        [{"name": "Links", "color": PALETTE[0], "icon": "symbol:bookmark"}],
        [e_fav("Admin console", "https://admin.example.com/"),
         e_pin(S, "Wiki", "https://intranet.example.com/wiki/Home"),
         e_pin(S, "Shared files", "https://files.example.net/shared"),
         e_pin(S, "Profile page", "https://social.example.org/@sam"),
         e_pin(S, "Compose", "https://mail.example.com/compose?to=sam@example.org"),
         e_pin(S, "Staging", "http://staging.example.com:8080/status#top"),
         e_pin(S, "Vault", "https://vault.example.com/"),
         e_pin(S, "https://untitled.example.com/x", "https://untitled.example.com/x"),
         e_pin(S, "Shouting", "HTTPS://Example.COM/Path"),
         e_pin(S, "Padded", "https://padded.example.com/a")],
        {"duplicates": 1, "other": 9})
    check_counts(exp, 1, 0, 9, 1)
    return d.document(shuffle=16), exp


# =============================================================================
# 17. lenient-*.json: imperfect files that are imported all the same
# =============================================================================
def build_lenient_missing_parent():
    d = Doc("missing-ids")
    d.favorites("default", [T("Example Mail", "https://mail.example.com/")])
    d.space("work", "Work",
            [T("Issue tracker", "https://tracker.example.com/board"),
             F("Clients",
               T("Northwind brief", "https://docs.example.com/northwind/brief"),
               T("Northwind invoices", "https://finance.example.com/clients/northwind")),
             T("Team chat", "https://chat.example.com/channels/general")], [])
    folder_id = next(i for i, it in d.items.items() if it["title"] == "Clients")
    del d.items[folder_id]                       # orphans 1 and 2: the folder's two tabs
    # orphan 3: a folder whose own parent is gone. The tab inside it has a parent that exists, so it
    # is not an orphan itself; it is simply unreachable and is not counted.
    lost = d.new_id("lost-folder")
    d.item(lost, {"list": {}}, "Lost folder", d.new_id("never-existed"), [])
    inside = d.new_id("lost-folder/tab")
    d.item(inside, {"tab": {"savedTitle": "Inside the lost folder", "savedURL": "https://example.org/inside"}},
           None, lost, [])
    d.items[lost]["childrenIds"] = [inside]
    # not an orphan: only tabs and folders are counted
    d.item(d.new_id("lost-easel"), {"easel": {"easelID": d.new_id("lost-easel/easel"), "title": "Lost easel"}},
           "Lost easel", d.new_id("never-existed-either"), [])
    exp = result(
        "Formerly damaged-missing-ids.json, which was refused. The folder 'Clients' is gone from the "
        "items list, but its two pinned tabs still name it as their parent and the pinned section's "
        "childrenIds still lists it. A second folder, 'Lost folder', names a parent that was never in "
        "the file. Nothing is refused: the two tabs and the folder cannot be placed, so they are "
        "skipped and counted as 3 orphans, and everything else is imported. The tab inside the lost "
        "folder is not counted (its own parent exists), and neither is an Easel with a missing parent "
        "(only tabs and folders are counted as orphans).",
        [{"name": "Work", "color": PALETTE[0], "icon": None}],
        [e_fav("Example Mail", "https://mail.example.com/"),
         e_pin("Work", "Issue tracker", "https://tracker.example.com/board"),
         e_pin("Work", "Team chat", "https://chat.example.com/channels/general")],
        {"orphans": 3})
    check_counts(exp, 1, 0, 2, 1)
    return d.document(shuffle=13), exp


def build_lenient_no_sections():
    d = Doc("no-pinned")
    d.favorites("default", [])
    d.space("ok", "Fine", [T("Example News", "https://news.example.org/")], [])
    broken = d.space("broken", "Broken", [T("Lost pin", "https://example.com/lost")], [])
    del broken["containerIDs"], broken["newContainerIDs"]
    half = d.space("half", "Half", [T("Unreachable pin", "https://example.com/unreachable")],
                   [T("Open tab one", "https://example.org/open-1"), T("Open tab two", "https://example.org/open-2")])
    half["containerIDs"] = half["containerIDs"][2:]            # the unpinned pair only
    half["newContainerIDs"] = half["newContainerIDs"][2:]
    d.space("empty", "Empty on purpose", [], [])
    exp = result(
        "Formerly damaged-space-without-sections.json, which was refused. 'Broken' has neither "
        "containerIDs nor newContainerIDs, and 'Half' lists only its unpinned section. Nothing says "
        "where their pinned tabs are, so each is imported empty with the note 'noPinnedSection' for "
        "the preview, and the other Spaces are imported as usual. Half's 2 unpinned tabs are still "
        "counted. 'Empty on purpose' has a pinned section with nothing in it: that is an ordinary "
        "empty Space and carries no note.",
        [{"name": "Fine", "color": PALETTE[0], "icon": None},
         {"name": "Broken", "color": PALETTE[1], "icon": None, "note": "noPinnedSection"},
         {"name": "Half", "color": PALETTE[2], "icon": None, "note": "noPinnedSection"},
         {"name": "Empty on purpose", "color": PALETTE[3], "icon": None}],
        [e_pin("Fine", "Example News", "https://news.example.org/")],
        {"unpinnedTabs": 2})
    check_counts(exp, 4, 0, 1, 0)
    return d.document(), exp


def build_lenient_deep():
    # 70 folders, each inside the one before. Folder NN holds one tab and then folder NN+1.
    d = Doc("deep")
    d.favorites("default", [])
    node = None
    for n in range(70, 0, -1):
        kids = [T("Page %02d" % n, "https://deep.example.com/level/%02d" % n)]
        if node is not None:
            kids.append(node)
        node = F("Level %02d" % n, *kids)
    d.space("deep", "Deep", [T("Top page", "https://deep.example.com/"), node], [])
    S = "Deep"
    rows = [e_pin(S, "Top page", "https://deep.example.com/"),
            e_folder(S, "Level 01"),
            e_pin(S, "Page 01", "https://deep.example.com/level/01", ["Level 01"]),
            e_folder(S, "Level 02", ["Level 01"]),
            e_pin(S, "Page 02", "https://deep.example.com/level/02", ["Level 01", "Level 02"]),
            e_folder(S, "Level 03", ["Level 01", "Level 02"])]
    for n in range(3, 65):
        rows.append(e_pin(S, "Page %02d" % n, "https://deep.example.com/level/%02d" % n,
                          ["Level 01", "Level 02", "Level 03"]))
    exp = result(
        "Folder recursion is bounded. 70 folders sit one inside the other, each holding one tab and "
        "the next folder. Folders are followed down to level 64. The folder at level 65 is not "
        "entered: it is skipped whole and counted once under other, so the 6 tabs in it and below it "
        "are neither imported nor counted. Of the 64 folders that are followed, only the first 3 "
        "exist in Lifeboat; the tabs of the other 61 land in 'Level 03', in order.",
        [{"name": "Deep", "color": PALETTE[0], "icon": None}],
        rows, {"other": 1})
    check_counts(exp, 1, 3, 65, 0)
    return d.document(shuffle=70), exp


# =============================================================================
# Damaged files: exactly four kinds are refused
# =============================================================================
SIZE_LIMIT = 64 * 1024 * 1024


def build_damaged(simple_text):
    marker = '"savedURL" : "https://calendar.example.com/we'
    cut = simple_text.index(marker) + len(marker)
    assert 0.2 < cut / len(simple_text) < 0.9
    SAMPLES["damaged-truncated.json"] = (simple_text[:cut], error(
        "simple.json cut off in the middle of an address, as after an interrupted copy. It is not "
        "JSON, so the import is refused and the part named is the file itself.", "json"))

    archive_id = uid("wrong-shape/1")
    wrong = {"version": 1, "items": [archive_id, {
        "archivedAt": 795000000.25, "reason": "auto",
        "source": {"space": {"_0": DEFAULT_SPACE_ID}},
        "sidebarItem": {"id": archive_id, "title": None, "parentID": None, "childrenIds": [],
                        "createdAt": 794000000.5, "isUnread": False,
                        "originatingDevice": uid("wrong-shape/device"),
                        "data": {"tab": {"savedTitle": "Old article",
                                         "savedURL": "https://news.example.org/2026/10/old-article"}}}}]}
    sample("damaged-wrong-shape.json", wrong, error(
        "JSON with no sidebar in it: this is the shape of Arc's StorableArchiveItems.json, an easy "
        "file to pick by mistake. There is no sidebar.containers, so the part named is the sidebar.",
        "sidebar"))

    sample("damaged-no-spaces.json",
           {"version": 1, "sidebar": {"containers": [{"global": {}}, {"spaces": [], "items": [],
                                                                    "topAppsContainerIDs": []}]},
            "sidebarSyncState": {}, "firebaseSyncState": {}},
           error("A well-formed sidebar with no Spaces in it. There is nothing to import, so the import "
                 "is refused and the part named is the Spaces.", "spaces"))


def too_large():
    """No 64 MB file is kept in the repository. This says how a test makes one."""
    return {
        "description": "A file over 64 MB is refused before it is parsed, and the part named is the "
                       "size. No sample is kept for this: each product's test makes the file. Take "
                       "'from', and append the byte 'padByte' (a space, which JSON allows after the "
                       "document) until the file is 'refusedAtBytes' long: that must be refused with "
                       "part 'size'. Padded to exactly 'limitBytes' instead, it must import and equal "
                       "'acceptedExpected', which proves the limit is the only thing being tested.",
        "error": {"part": "size"},
        "limitBytes": SIZE_LIMIT,
        "generate": {"from": "simple.json", "padByte": 32, "refusedAtBytes": SIZE_LIMIT + 1,
                     "acceptedAtBytes": SIZE_LIMIT, "acceptedExpected": "simple.expected.json"},
    }


# =============================================================================
# Importing again
# =============================================================================
def build_reimport_after_edits(first_exp, second_exp):
    def row(exp, **want):
        found = [i for i in exp["items"] if all(i[k] == v for k, v in want.items())]
        assert len(found) == 1, (want, found)
        return found[0]

    def space_id(name):
        return next(s["arcId"] for s in first_exp["spaces"] if s["name"] == name)

    q3 = row(first_exp, kind="folder", title="Q3")
    goals = row(first_exp, kind="pin", title="Q3 goals")
    music = row(first_exp, kind="pin", title="Music", space="Personal")
    photos = row(first_exp, kind="pin", title="Photos")
    edits = [
        {"what": "space", "arcId": space_id("Work"), "set": {"name": "Job"}},
        {"what": "item", "arcId": q3["arcId"], "set": {"title": "Third quarter"}},
        {"what": "item", "arcId": goals["arcId"],
         "set": {"url": "https://docs.example.com/planning/q3/goals-final"}},
        {"what": "item", "arcId": photos["arcId"], "set": {"customTitle": "Family photos"}},
        {"what": "item", "arcId": music["arcId"], "moveTo": {"space": "Side Projects", "folderPath": []}},
    ]
    hiring = dict(row(second_exp, kind="pin", title="Q3 hiring plan"))
    hiring["space"], hiring["folderPath"] = "Job", ["Planning", "Third quarter"]
    course = dict(row(second_exp, kind="pin", title="Portuguese course"))
    return {
        "description": "Each imported Space and item remembers its Arc id, so a second import matches "
                       "it exactly even after the user edits it in Lifeboat. Import 'first' into an "
                       "empty Lifeboat. Apply 'edits' to the records with those Arc ids: a Space is "
                       "renamed, a folder is renamed, a pin gets a new address, a pin gets a custom "
                       "title, and a pin is moved to another Space. Then import 'second'. Matching by "
                       "name and address alone would bring back a second 'Work' Space with a 'Q3' "
                       "folder, a second 'Q3 goals' and a second 'Music'. Matching by Arc id first "
                       "adds exactly the 2 items in 'added' (given with the names as they are after "
                       "the edits), and every edit still holds afterwards.",
        "first": "acceptance-3-spaces-40-pins.json",
        "edits": edits,
        "second": "acceptance-3-spaces-40-pins-plus-2.json",
        "addedCounts": {"spaces": 0, "folders": 0, "pinnedTabs": 2, "favorites": 0},
        "added": [hiring, course],
    }


# =============================================================================
RETIRED = ["damaged-missing-ids.json", "damaged-missing-ids.expected.json",
           "damaged-space-without-sections.json", "damaged-space-without-sections.expected.json"]


def main():
    doc, exp = build_simple()
    sample("simple.json", doc, exp)
    doc1, exp1 = build_acceptance(False)
    sample("acceptance-3-spaces-40-pins.json", doc1, exp1)
    doc2, exp2 = build_acceptance(True)
    sample("acceptance-3-spaces-40-pins-plus-2.json", doc2, exp2)
    for name, builder in [("nested-folders.json", build_nested),
                          ("favorites-overflow.json", build_favorites),
                          ("favorites-two-profiles.json", build_two_profiles),
                          ("space-appearance.json", build_appearance),
                          ("custom-titles.json", build_titles),
                          ("skipped-kinds.json", build_skipped),
                          ("older-layout.json", build_older),
                          ("sync-state-variant.json", build_sync),
                          ("extra-window-containers.json", build_windows),
                          ("stale-child-lists.json", build_stale),
                          ("container-lists-disagree.json", build_disagree),
                          ("section-labels-strings.json", build_labels_strings),
                          ("section-labels-objects.json", build_labels_objects),
                          ("addresses.json", build_addresses),
                          ("lenient-missing-parent.json", build_lenient_missing_parent),
                          ("lenient-space-without-sections.json", build_lenient_no_sections),
                          ("lenient-very-deep-folders.json", build_lenient_deep)]:
        doc, exp = builder()
        sample(name, doc, exp)
    doc, exp, main_data = build_no_global()
    sample("no-global-marker.json", doc, exp, main=main_data)
    build_damaged(SAMPLES["simple.json"][0])

    def write(rel, text):
        path = os.path.join(OUT, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)

    def as_json(obj):
        return json.dumps(obj, indent=2, ensure_ascii=False) + "\n"

    os.makedirs(OUT, exist_ok=True)
    for name in RETIRED:
        if os.path.exists(os.path.join(OUT, name)):
            os.remove(os.path.join(OUT, name))
    for name, (text, exp) in SAMPLES.items():
        write(name, text)
        write(name[:-5] + ".expected.json", as_json(exp))
    write("acceptance-reimport.expected.json", as_json(build_reimport(exp1, exp2)))
    write("reimport-after-edits.expected.json", as_json(build_reimport_after_edits(exp1, exp2)))
    write("damaged-too-large.expected.json", as_json(too_large()))
    for rel, text in EXTRA_FILES.items():
        write(rel, text)
    print(f"wrote {len(SAMPLES)} samples, {len(EXTRA_FILES)} extra files to {OUT}")


main()
