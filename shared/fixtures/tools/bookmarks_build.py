"""Writes the Netscape bookmarks samples and their hand-declared expected results.

Usage: python3 -I -B bookmarks_build.py <output directory>   (shared/fixtures/bookmarks-html)

Each sample is written out here as the text a browser would export, and each expected result is
declared by hand next to it. bookmarks_ref.py is a separate reader that only sees the file;
check_all.py compares the two.
"""
import json
import os
import sys

OUT = sys.argv[1]
SAMPLES = {}       # name -> (bytes, expected dict)

# A real 1x1 PNG, so the ICON attributes hold what a browser writes: a data: address.
ICON = ("data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA"
        "60e6kgAAAABJRU5ErkJggg==")

NETSCAPE_HEAD = """<!DOCTYPE NETSCAPE-Bookmark-file-1>
<!-- This is an automatically generated file.
     It will be read and overwritten.
     DO NOT EDIT! -->
<META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
<TITLE>Bookmarks</TITLE>
<H1>Bookmarks</H1>
"""


def pin(title, url, path=()):
    return {"kind": "pin", "title": title, "customTitle": None, "url": url, "folderPath": list(path)}


def folder(title, path=()):
    return {"kind": "folder", "title": title, "customTitle": None, "url": None, "folderPath": list(path)}


def result(description, exported_by, items, duplicates=0, non_web=0):
    return {
        "description": description,
        "exportedBy": exported_by,
        "counts": {"folders": sum(1 for i in items if i["kind"] == "folder"),
                   "pinnedTabs": sum(1 for i in items if i["kind"] == "pin")},
        "skipped": {"duplicates": duplicates, "nonWeb": non_web},
        "items": items,
    }


def error(description, part):
    return {"description": description, "error": {"part": part}}


def sample(name, text, expected, counts=None, encoding="utf-8", newline="\n"):
    if counts is not None and "error" not in expected:
        stated = {"folders": counts[0], "pinnedTabs": counts[1]}
        assert expected["counts"] == stated, (name, expected["counts"], stated)
    data = text if isinstance(text, bytes) else text.replace("\n", newline).encode(encoding)
    SAMPLES[name] = (data, expected)


# =============================================================================
# chrome.html: as Chrome's bookmark_html_writer.cc writes it
# =============================================================================
CHROME = NETSCAPE_HEAD + """<DL><p>
    <DT><H3 ADD_DATE="1717232400" LAST_MODIFIED="1764842400" PERSONAL_TOOLBAR_FOLDER="true">Bookmarks bar</H3>
    <DL><p>
        <DT><A HREF="https://mail.example.com/inbox" ADD_DATE="1717232401" ICON="%(icon)s">Inbox – Example Mail</A>
        <DT><A HREF="https://calendar.example.com/week" ADD_DATE="1717232402">Team Calendar</A>
        <DT><H3 ADD_DATE="1717232500" LAST_MODIFIED="1764842000">Work</H3>
        <DL><p>
            <DT><A HREF="https://tracker.example.com/board?view=mine&sort=updated" ADD_DATE="1717232501" ICON="%(icon)s">Issue tracker</A>
            <DT><H3 ADD_DATE="1717232510" LAST_MODIFIED="1764841000">Docs</H3>
            <DL><p>
                <DT><A HREF="https://developer.example.org/api/v2" ADD_DATE="1717232511">API reference</A>
                <DT><A HREF="https://design.example.org/system" ADD_DATE="1717232512">Design system</A>
            </DL><p>
            <DT><A HREF="https://ci.example.com/pipelines" ADD_DATE="1717232520">CI dashboard</A>
        </DL><p>
        <DT><A HREF="https://news.example.org/" ADD_DATE="1717232600">Example News</A>
    </DL><p>
    <DT><A HREF="https://recipes.example.net/collections/weeknight" ADD_DATE="1717232700">Weeknight dinners</A>
    <DT><H3 ADD_DATE="1717232800" LAST_MODIFIED="1764840000">Travel</H3>
    <DL><p>
        <DT><A HREF="https://flights.example.net/search" ADD_DATE="1717232801">Flight search</A>
        <DT><A HREF="https://travel.example.org/guides/lisbon" ADD_DATE="1717232802">Lisbon city guide</A>
    </DL><p>
    <DT><A HREF="https://search.example.com/?q=%%22quoted%%22&lang=en" ADD_DATE="1717232900">Sam&#39;s &quot;quoted&quot; search &amp; more &lt;beta&gt;</A>
    <DT><A HREF="https://library.example.org/account/holds" ADD_DATE="1717233000">Library holds</A>
</DL><p>
""" % {"icon": ICON}


def chrome_expected(description, upto=None):
    rows = [
        pin("Inbox – Example Mail", "https://mail.example.com/inbox"),
        pin("Team Calendar", "https://calendar.example.com/week"),
        folder("Work"),
        pin("Issue tracker", "https://tracker.example.com/board?view=mine&sort=updated", ["Work"]),
        folder("Docs", ["Work"]),
        pin("API reference", "https://developer.example.org/api/v2", ["Work", "Docs"]),
        pin("Design system", "https://design.example.org/system", ["Work", "Docs"]),
        pin("CI dashboard", "https://ci.example.com/pipelines", ["Work"]),
        pin("Example News", "https://news.example.org/"),
        pin("Weeknight dinners", "https://recipes.example.net/collections/weeknight"),
        folder("Travel"),
        pin("Flight search", "https://flights.example.net/search", ["Travel"]),
        pin("Lisbon city guide", "https://travel.example.org/guides/lisbon", ["Travel"]),
        pin("Sam's \"quoted\" search & more <beta>", "https://search.example.com/?q=%22quoted%22&lang=en"),
        pin("Library holds", "https://library.example.org/account/holds"),
    ]
    return result(description, "chrome", rows if upto is None else rows[:upto])


def build_chrome():
    sample("chrome.html", CHROME, chrome_expected(
        "A file as Chrome (and Edge, Brave, Vivaldi, Opera and Chromium) exports it: CRLF line ends, "
        "4 spaces of indent, ADD_DATE and ICON attributes, and the whole bookmarks bar inside one "
        "folder marked PERSONAL_TOOLBAR_FOLDER=\"true\". That folder is not created: its contents "
        "take its place at the top. What Chrome keeps under 'Other bookmarks' and 'Mobile bookmarks' "
        "is written straight into the outer list, after the bar. Chrome escapes a title with &amp; "
        "&lt; &gt; &quot; and &#39;, and leaves '&' in an address as it is."),
        counts=(3, 12), newline="\r\n")


# =============================================================================
# firefox.html: as Firefox's BookmarkHTMLUtils writes it
# =============================================================================
FIREFOX = """<!DOCTYPE NETSCAPE-Bookmark-file-1>
<!-- This is an automatically generated file.
     It will be read and overwritten.
     DO NOT EDIT! -->
<META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
<meta http-equiv="Content-Security-Policy"
      content="default-src 'self'; script-src 'none'; img-src data: *; object-src 'none'"></meta>
<TITLE>Bookmarks</TITLE>
<H1>Bookmarks Menu</H1>

<DL><p>
    <DT><A HREF="place:sort=8&maxResults=10" ADD_DATE="1717232400" LAST_MODIFIED="1717232400">Most Visited</A>
    <DT><A HREF="https://news.example.org/" ADD_DATE="1717232410" LAST_MODIFIED="1717232411" ICON_URI="https://news.example.org/favicon.ico" ICON="%(icon)s">Example News</A>
    <HR>    <DT><H3 ADD_DATE="1717232500" LAST_MODIFIED="1764842000">Recipes</H3>
    <DL><p>
        <DT><A HREF="https://recipes.example.net/bread/sourdough-starter" ADD_DATE="1717232501" LAST_MODIFIED="1717232502" TAGS="baking,bread">Sourdough starter guide</A>
        <DT><A HREF="https://recipes.example.net/planner?week=current" ADD_DATE="1717232503" LAST_MODIFIED="1717232504" SHORTCUTURL="meals" LAST_CHARSET="UTF-8">Meal planner</A>
    </DL><p>
    <DT><H3 ADD_DATE="1717232600" LAST_MODIFIED="1764842100" PERSONAL_TOOLBAR_FOLDER="true">Bookmarks Toolbar</H3>
    <DL><p>
        <DT><A HREF="https://mail.example.com/inbox" ADD_DATE="1717232601" LAST_MODIFIED="1717232602">Inbox – Example Mail</A>
        <DT><A HREF="place:type=6&sort=14&maxResults=10" ADD_DATE="1717232603" LAST_MODIFIED="1717232604">Recent Tags</A>
        <DT><H3 ADD_DATE="1717232610" LAST_MODIFIED="1764842200">Reference</H3>
        <DL><p>
            <DT><A HREF="https://standards.example.org/html" ADD_DATE="1717232611" LAST_MODIFIED="1717232612">HTML standard</A>
            <DD>Kept for the forms chapter. See also https://standards.example.org/forms
        </DL><p>
    </DL><p>
    <DT><H3 ADD_DATE="1717232700" LAST_MODIFIED="1764842300" UNFILED_BOOKMARKS_FOLDER="true">Other Bookmarks</H3>
    <DL><p>
        <DT><A HREF="https://weather.example.net/today?city=lisbon" ADD_DATE="1717232701" LAST_MODIFIED="1717232702">Weather</A>
        <DT><A HREF="javascript:(function(){document.title=%%22read%%22})()" ADD_DATE="1717232703" LAST_MODIFIED="1717232704">Mark as read</A>
    </DL><p>
</DL>
""" % {"icon": ICON}


def build_firefox():
    sample("firefox.html", FIREFOX, result(
        "A file as Firefox exports it: LF line ends, the Bookmarks Menu's own entries straight in the "
        "outer list, the toolbar in a folder marked PERSONAL_TOOLBAR_FOLDER=\"true\" (not created: its "
        "contents take its place) and unsorted bookmarks in a folder marked "
        "UNFILED_BOOKMARKS_FOLDER=\"true\" (an ordinary folder for Lifeboat). Firefox also writes "
        "LAST_MODIFIED, ICON_URI, TAGS, SHORTCUTURL and LAST_CHARSET attributes, a second META line "
        "that spans two lines, <HR> separators with the next entry on the same line, and, in older "
        "versions, a <DD> description after an entry. Its 'place:' queries (Most Visited, Recent Tags) "
        "and a javascript: bookmarklet are not web addresses and are counted under nonWeb. The outer "
        "list ends with </DL> and no <p>.",
        "firefox",
        [pin("Example News", "https://news.example.org/"),
         folder("Recipes"),
         pin("Sourdough starter guide", "https://recipes.example.net/bread/sourdough-starter", ["Recipes"]),
         pin("Meal planner", "https://recipes.example.net/planner?week=current", ["Recipes"]),
         pin("Inbox – Example Mail", "https://mail.example.com/inbox"),
         folder("Reference"),
         pin("HTML standard", "https://standards.example.org/html", ["Reference"]),
         folder("Other Bookmarks"),
         pin("Weather", "https://weather.example.net/today?city=lisbon", ["Other Bookmarks"])],
        non_web=3), counts=(3, 6))


# =============================================================================
# safari.html: as Safari's File > Export > Bookmarks writes it
# =============================================================================
SAFARI = """<!DOCTYPE NETSCAPE-Bookmark-file-1>
\t<HTML>
\t<META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
\t<Title>Bookmarks</Title>
\t<H1>Bookmarks</H1>
\t<DT><H3 FOLDED>Favorites</H3>
\t<DL><p>
\t\t<DT><A HREF="https://mail.example.com/inbox">Inbox – Example Mail</A>
\t\t<DT><A HREF="https://calendar.example.com/week">Team Calendar</A>
\t\t<DT><H3 FOLDED>News</H3>
\t\t<DL><p>
\t\t\t<DT><A HREF="https://news.example.org/">Example News</A>
\t\t\t<DT><A HREF="https://longreads.example.org/">Long reads</A>
\t\t</DL><p>
\t</DL><p>
\t<DT><H3 FOLDED>Bookmarks Menu</H3>
\t<DL><p>
\t</DL><p>
\t<DT><A HREF="https://weather.example.net/today?city=lisbon">Weather</A>
\t<DT><H3 FOLDED>Travel</H3>
\t<DL><p>
\t\t<DT><A HREF="https://flights.example.net/search">Flight search</A>
\t\t<DT><A HREF="https://travel.example.org/guides/lisbon">Lisbon city guide</A>
\t</DL><p>
\t<DT><H3 FOLDED id="com.apple.ReadingList">Reading List</H3>
\t<DL><p>
\t\t<DT><A HREF="https://longreads.example.org/2026/on-lifeboats">On lifeboats</A>
\t</DL><p>
</HTML>
"""


def build_safari():
    sample("safari.html", SAFARI, result(
        "A file as Safari exports it: tabs for indent, an <HTML> wrapper, a mixed-case <Title>, no "
        "outer <DL> at all (the top-level entries follow the <H1> directly), a bare FOLDED attribute "
        "on every folder, and no dates or icons. Safari marks nothing as the toolbar: its Favorites "
        "bar is a folder named 'Favorites' and stays a folder. 'Bookmarks Menu' is written even when "
        "empty and comes in as an empty folder. The Reading List is a folder whose heading carries "
        "id=\"com.apple.ReadingList\"; it is an ordinary folder for Lifeboat.",
        "safari",
        [folder("Favorites"),
         pin("Inbox – Example Mail", "https://mail.example.com/inbox", ["Favorites"]),
         pin("Team Calendar", "https://calendar.example.com/week", ["Favorites"]),
         folder("News", ["Favorites"]),
         pin("Example News", "https://news.example.org/", ["Favorites", "News"]),
         pin("Long reads", "https://longreads.example.org/", ["Favorites", "News"]),
         folder("Bookmarks Menu"),
         pin("Weather", "https://weather.example.net/today?city=lisbon"),
         folder("Travel"),
         pin("Flight search", "https://flights.example.net/search", ["Travel"]),
         pin("Lisbon city guide", "https://travel.example.org/guides/lisbon", ["Travel"]),
         folder("Reading List"),
         pin("On lifeboats", "https://longreads.example.org/2026/on-lifeboats", ["Reading List"])]),
        counts=(5, 8))


# =============================================================================
# deep-folders.html
# =============================================================================
DEEP = NETSCAPE_HEAD + """<DL><p>
    <DT><A HREF="https://docs.example.com/projects/overview">Project overview</A>
    <DT><H3>Clients</H3>
    <DL><p>
        <DT><A HREF="https://crm.example.com/clients">Client list</A>
        <DT><H3>Northwind</H3>
        <DL><p>
            <DT><A HREF="https://docs.example.com/northwind/brief">Northwind brief</A>
            <DT><H3>Design</H3>
            <DL><p>
                <DT><A HREF="https://boards.example.com/b/northwind-design">Design board</A>
                <DT><H3>Archive 2025</H3>
                <DL><p>
                    <DT><A HREF="https://files.example.net/northwind/logo-drafts">Old logo drafts</A>
                    <DT><H3>Rejected</H3>
                    <DL><p>
                        <DT><A HREF="https://files.example.net/northwind/palette-v1">Rejected palette</A>
                    </DL><p>
                    <DT><A HREF="https://boards.example.com/b/northwind-2025">Old moodboard</A>
                </DL><p>
                <DT><A HREF="https://docs.example.com/northwind/handoff">Design handoff</A>
            </DL><p>
            <DT><A HREF="https://finance.example.com/clients/northwind">Northwind invoices</A>
        </DL><p>
    </DL><p>
    <DT><H3>Reference</H3>
    <DL><p>
        <DT><H3>Standards</H3>
        <DL><p>
            <DT><H3>Web</H3>
            <DL><p>
                <DT><A HREF="https://standards.example.org/html">HTML standard</A>
            </DL><p>
        </DL><p>
    </DL><p>
</DL><p>
"""


def build_deep():
    path = ["Clients", "Northwind", "Design"]
    sample("deep-folders.html", DEEP, result(
        "Folders nested 5 deep. Lifeboat folders nest at most 3 deep, so the level-4 folder "
        "'Archive 2025' and the level-5 folder 'Rejected' are not created: their links take the "
        "folder's place, in order, inside the level-3 folder 'Design'. A branch exactly 3 deep is "
        "untouched. The same rule as for Arc import.",
        "other",
        [pin("Project overview", "https://docs.example.com/projects/overview"),
         folder("Clients"),
         pin("Client list", "https://crm.example.com/clients", ["Clients"]),
         folder("Northwind", ["Clients"]),
         pin("Northwind brief", "https://docs.example.com/northwind/brief", ["Clients", "Northwind"]),
         folder("Design", ["Clients", "Northwind"]),
         pin("Design board", "https://boards.example.com/b/northwind-design", path),
         pin("Old logo drafts", "https://files.example.net/northwind/logo-drafts", path),
         pin("Rejected palette", "https://files.example.net/northwind/palette-v1", path),
         pin("Old moodboard", "https://boards.example.com/b/northwind-2025", path),
         pin("Design handoff", "https://docs.example.com/northwind/handoff", path),
         pin("Northwind invoices", "https://finance.example.com/clients/northwind", ["Clients", "Northwind"]),
         folder("Reference"),
         folder("Standards", ["Reference"]),
         folder("Web", ["Reference", "Standards"]),
         pin("HTML standard", "https://standards.example.org/html", ["Reference", "Standards", "Web"])]),
        counts=(6, 10))


def build_very_deep():
    lines = [NETSCAPE_HEAD + "<DL><p>"]
    for n in range(1, 301):
        lines.append('<DT><H3>Level %03d</H3>' % n)
        lines.append('<DL><p>')
        lines.append('<DT><A HREF="https://deep.example.com/level/%03d">Page %03d</A>' % (n, n))
    lines += ["</DL><p>"] * 301
    rows = [folder("Level 001"),
            pin("Page 001", "https://deep.example.com/level/001", ["Level 001"]),
            folder("Level 002", ["Level 001"]),
            pin("Page 002", "https://deep.example.com/level/002", ["Level 001", "Level 002"]),
            folder("Level 003", ["Level 001", "Level 002"])]
    rows += [pin("Page %03d" % n, "https://deep.example.com/level/%03d" % n,
                 ["Level 001", "Level 002", "Level 003"]) for n in range(3, 301)]
    sample("lenient-very-deep-folders.html", "\n".join(lines) + "\n", result(
        "300 folders, each inside the one before and each holding one link. There is no depth at "
        "which a bookmarks file is refused or cut short: the first 3 folders are created and the "
        "links of the other 297 land in 'Level 003', in order. A reader must not recurse once per "
        "level without a bound, or a file like this one, made deeper, would exhaust its stack.",
        "other", rows), counts=(3, 300))


# =============================================================================
# duplicates.html, non-web-links.html, credentials.html
# =============================================================================
DUPLICATES = NETSCAPE_HEAD + """<DL><p>
    <DT><A HREF="https://example.com/page">Example page</A>
    <DT><H3>Later</H3>
    <DL><p>
        <DT><A HREF="https://www.example.com/page/">Same, with www and a closing slash</A>
        <DT><A HREF="HTTPS://EXAMPLE.COM/page#section">Same, with a fragment and capitals</A>
        <DT><A HREF="http://example.com/page">Plain http is another address</A>
        <DT><A HREF="https://example.com/page?x=1">A query makes another address</A>
        <DT><A HREF="https://example.com/Page">A capital in the path makes another address</A>
    </DL><p>
    <DT><A HREF="https://example.com/page">Example page again</A>
    <DT><H3>Only repeats</H3>
    <DL><p>
        <DT><A HREF="https://example.com/page?x=1">The query one again</A>
    </DL><p>
</DL><p>
"""

NON_WEB = NETSCAPE_HEAD + """<DL><p>
    <DT><A HREF="https://example.com/kept">Kept</A>
    <DT><A HREF="javascript:void(window.open('https://example.com/share?u='+encodeURIComponent(location.href)))">Share bookmarklet</A>
    <DT><A HREF="file:///Users/sam/Documents/report.pdf">Local report</A>
    <DT><A HREF="place:sort=8&maxResults=10">Most Visited</A>
    <DT><A HREF="data:text/html,%3Ch1%3EHello%3C%2Fh1%3E">Inline page</A>
    <DT><A HREF="chrome://bookmarks/">Bookmark manager</A>
    <DT><A HREF="edge://settings/profiles">Edge settings</A>
    <DT><A HREF="about:config">Configuration</A>
    <DT><A HREF="mailto:sam@example.org">Write to Sam</A>
    <DT><A HREF="ftp://files.example.com/pub/">FTP site</A>
    <DT><A HREF="feed:https://news.example.org/rss">News feed</A>
    <DT><A HREF="">Empty address</A>
    <DT><A NAME="anchor">No address at all</A>
    <DT><A HREF="example.com/no-scheme">No scheme</A>
    <DT><A HREF="HTTPS://Example.COM/Shouting">Scheme in capitals</A>
    <DT><A HREF="  http://plain.example.net/a  ">Padded, plain http</A>
</DL><p>
"""

CREDENTIALS = NETSCAPE_HEAD + """<DL><p>
    <DT><A HREF="https://sam:hunter2@intranet.example.com/wiki/Home">Wiki</A>
    <DT><A HREF="https://sam@files.example.net/shared">Shared files</A>
    <DT><A HREF="https://social.example.org/@sam">Profile page</A>
    <DT><A HREF="https://mail.example.com/compose?to=sam@example.org">Compose</A>
    <DT><A HREF="http://deploy:p%40ss@staging.example.com:8080/status#top">Staging</A>
    <DT><A HREF="https://sam:p@ss@vault.example.com/">Vault</A>
    <DT><A HREF="https://sam:secret@untitled.example.com/x"></A>
    <DT><A HREF="https://intranet.example.com/wiki/Home/">Wiki again</A>
</DL><p>
"""


def build_addresses():
    sample("duplicates.html", DUPLICATES, result(
        "The same address more than once. Addresses are compared after normalising (scheme and host "
        "in lower case, a leading 'www.' dropped, the fragment dropped, a closing '/' dropped; the "
        "query and the rest of the path kept). The whole import goes into one Space, so the first "
        "link with an address wins wherever the later ones are, and each later one is counted under "
        "duplicates. A folder left with nothing in it is still created.",
        "other",
        [pin("Example page", "https://example.com/page"),
         folder("Later"),
         pin("Plain http is another address", "http://example.com/page", ["Later"]),
         pin("A query makes another address", "https://example.com/page?x=1", ["Later"]),
         pin("A capital in the path makes another address", "https://example.com/Page", ["Later"]),
         folder("Only repeats")],
        duplicates=4), counts=(2, 4))

    sample("non-web-links.html", NON_WEB, result(
        "Only http and https links are taken, whatever the case of the scheme, and with white space "
        "around the address removed. Everything else is counted under nonWeb: javascript:, file:, "
        "place:, data:, chrome:, edge:, about:, mailto:, ftp:, feed:, an empty HREF, a link with no "
        "HREF and an address with no scheme.",
        "other",
        [pin("Kept", "https://example.com/kept"),
         pin("Scheme in capitals", "HTTPS://Example.COM/Shouting"),
         pin("Padded, plain http", "http://plain.example.net/a")],
        non_web=13), counts=(0, 3))

    sample("credentials.html", CREDENTIALS, result(
        "A user name and password inside an address are removed before it is stored: everything from "
        "the end of '://' up to and including the last '@' that comes before the first '/', '?' or "
        "'#'. Nothing else changes; an '@' in the path or the query stays. A link with no title takes "
        "the cleaned address as its title, and duplicates are found after cleaning.",
        "other",
        [pin("Wiki", "https://intranet.example.com/wiki/Home"),
         pin("Shared files", "https://files.example.net/shared"),
         pin("Profile page", "https://social.example.org/@sam"),
         pin("Compose", "https://mail.example.com/compose?to=sam@example.org"),
         pin("Staging", "http://staging.example.com:8080/status#top"),
         pin("Vault", "https://vault.example.com/"),
         pin("https://untitled.example.com/x", "https://untitled.example.com/x")],
        duplicates=1), counts=(0, 7))


# =============================================================================
# entities-and-unicode.html, empty-folders.html
# =============================================================================
E_ACUTE = "e" + chr(0x301)      # 'e' followed by a combining acute accent: kept as two characters

ENTITIES = NETSCAPE_HEAD + """<DL><p>
    <DT><H3>R&amp;D &lt;internal&gt;</H3>
    <DL><p>
        <DT><A HREF="https://example.com/picks">Tom&#39;s &quot;best&quot; picks</A>
        <DT><A HREF="https://example.com/drill">&#x1F6DF; Lifeboat drill &#128674;</A>
        <DT><A HREF="https://example.com/escaped">&amp;lt;not a tag&amp;gt;</A>
        <DT><A HREF="https://example.com/menu">Caf&eacute; menu &copy; 2026</A>
        <DT><A HREF="https://example.com/odd">&#0; &#xD800; &#1114112; &#; &#x; & &amp</A>
        <DT><A HREF="https://example.com/caps">&AMP; &LT;b&GT; &QUOT;loud&QUOT; &apos;quiet&apos; &#X41;&#x62;&#067;</A>
    </DL><p>
    <DT><A HREF="https://example.com/search?q=a&amp;b=c">An address with &amp;amp; in it</A>
    <DT><A HREF="https://example.com/p?a=1&copy=2&lt=3">An address with a bare &amp;</A>
    <DT><A HREF="https://example.com/q?say=&quot;hi&quot;&#38;x=&#x31;">An address with other entities</A>
    <DT><A HREF="https://example.org/wiki/%%E6%%97%%A5%%E6%%9C%%AC%%E8%%AA%%9E">日本語のブックマーク</A>
    <DT><A HREF="https://example.org/wiki/مرحبا">مرحبا بالعالم</A>
    <DT><A HREF="https://rail.example.net/fahrplan?von=Köln">Zürich – Fahrpläne 🚆</A>
    <DT><A HREF="https://example.org/el">Ελληνικά και العربية</A>
    <DT><A HREF="https://example.org/cafe">Caf%(e_acute)s au lait</A>
    <DT><A HREF="https://example.org/family">👨‍👩‍👧 Family album</A>
    <DT><A HREF="https://example.com/markup"><b>Bold</b> and <i>italic</i> title</A>
    <DT><A HREF="https://example.com/lines">Spread   over
        two lines</A>
    <DT><A HREF="https://example.com/nbsp">&nbsp;Padded&nbsp;&nbsp;with&nbsp;nbsp&nbsp;</A>
    <DT><A HREF="https://untitled.example.com/x"></A>
    <DT><A HREF="https://blank.example.com/y">   &nbsp;
    </A>
    <DT><H3>   </H3>
    <DL><p>
        <DT><A HREF="https://example.com/in-untitled">Inside a folder with no name</A>
    </DL><p>
</DL><p>
""" % {"e_acute": E_ACUTE}

EMPTY_FOLDERS = NETSCAPE_HEAD + """<DL><p>
    <DT><H3>Empty, with a list</H3>
    <DL><p>
    </DL><p>
    <DT><H3>Empty, with no list</H3>
    <DT><A HREF="https://example.com/after">After the folder with no list</A>
    <DT><H3>Only bookmarklets</H3>
    <DL><p>
        <DT><A HREF="javascript:void(0)">Do nothing</A>
        <DT><A HREF="javascript:history.back()">Go back</A>
    </DL><p>
    <DT><H3>Outer</H3>
    <DL><p>
        <DT><H3>Inner, empty</H3>
        <DL><p>
        </DL><p>
    </DL><p>
    <DT><H3>Two headings in a row</H3>
    <DT><H3>The second one gets the list</H3>
    <DL><p>
        <DT><A HREF="https://example.com/second">In the second one</A>
    </DL><p>
    <DT><H3>Last, with no list</H3>
</DL><p>
"""


def build_text():
    rd = "R&D <internal>"
    sample("entities-and-unicode.html", ENTITIES, result(
        "Titles and addresses with HTML entities and with text outside ASCII. Six named entities are "
        "decoded, in any case: &amp; &lt; &gt; &quot; &apos; &nbsp;, and so are numbered ones "
        "(&#39; &#x1F6DF;), in one pass, so &amp;lt; becomes the text '&lt;'. Every other named "
        "entity (&eacute; &copy;) and every unusable number stays as written, and so does a bare "
        "'&'. Addresses are decoded the same way. Markup inside a title is removed, runs of white "
        "space (no-break spaces included) become one space, and the ends are trimmed. A link with no "
        "title takes its address; a folder with none is 'Untitled Folder'. Text is kept as written: "
        "nothing is recomposed, so 'e' with a combining accent stays two characters.",
        "other",
        [folder(rd),
         pin("Tom's \"best\" picks", "https://example.com/picks", [rd]),
         pin(chr(0x1F6DF) + " Lifeboat drill " + chr(128674), "https://example.com/drill", [rd]),
         pin("&lt;not a tag&gt;", "https://example.com/escaped", [rd]),
         pin("Caf&eacute; menu &copy; 2026", "https://example.com/menu", [rd]),
         pin("&#0; &#xD800; &#1114112; &#; &#x; & &amp", "https://example.com/odd", [rd]),
         pin("& <b> \"loud\" 'quiet' AbC", "https://example.com/caps", [rd]),
         pin("An address with &amp; in it", "https://example.com/search?q=a&b=c"),
         pin("An address with a bare &", "https://example.com/p?a=1&copy=2&lt=3"),
         pin("An address with other entities", "https://example.com/q?say=\"hi\"&x=1"),
         pin("日本語のブックマーク", "https://example.org/wiki/%E6%97%A5%E6%9C%AC%E8%AA%9E"),
         pin("مرحبا بالعالم", "https://example.org/wiki/مرحبا"),
         pin("Zürich – Fahrpläne 🚆", "https://rail.example.net/fahrplan?von=Köln"),
         pin("Ελληνικά και العربية", "https://example.org/el"),
         pin("Caf" + E_ACUTE + " au lait", "https://example.org/cafe"),
         pin("👨‍👩‍👧 Family album", "https://example.org/family"),
         pin("Bold and italic title", "https://example.com/markup"),
         pin("Spread over two lines", "https://example.com/lines"),
         pin("Padded with nbsp", "https://example.com/nbsp"),
         pin("https://untitled.example.com/x", "https://untitled.example.com/x"),
         pin("https://blank.example.com/y", "https://blank.example.com/y"),
         folder("Untitled Folder"),
         pin("Inside a folder with no name", "https://example.com/in-untitled", ["Untitled Folder"])]),
        counts=(2, 21))

    sample("empty-folders.html", EMPTY_FOLDERS, result(
        "Empty folders are imported, as in Arc import: a heading with an empty list, a heading with "
        "no list at all (the link after it is its sibling, not its child), a folder that holds only "
        "links that are not web addresses, an empty folder inside a folder, two headings in a row "
        "(the first is empty, the second gets the list), and a heading at the very end.",
        "other",
        [folder("Empty, with a list"),
         folder("Empty, with no list"),
         pin("After the folder with no list", "https://example.com/after"),
         folder("Only bookmarklets"),
         folder("Outer"),
         folder("Inner, empty", ["Outer"]),
         folder("Two headings in a row"),
         folder("The second one gets the list"),
         pin("In the second one", "https://example.com/second", ["The second one gets the list"]),
         folder("Last, with no list")],
        non_web=2), counts=(8, 2))


# =============================================================================
# lenient-*.html: files with something wrong in them that are imported all the same
# =============================================================================
LOOSE = """<html><head><title>my links</title></head><body>
<h1>Links</h1>
<dl>
  <dt><a add_date=1717232400 href='https://example.com/single-quoted'>Single-quoted address</a>
  <dt><a href=https://example.com/unquoted target=_blank>Unquoted address</a>
  <dt><A   HREF = "https://example.com/spaced"   >Spaces around the equals sign</A  >
  <!-- <dt><a href="https://example.com/commented-out">Commented out</a> -->
  <dt><address>Not a link: 1 Harbour Road</address>
  <dt><a href="https://example.com/unclosed">A link that is never closed
  <dt><h3 personal_toolbar_folder='TRUE'>toolbar in lower case</h3>
  <dl>
    <dt><a href="https://example.com/from-the-toolbar">From the toolbar</a>
  </dl>
  </dl>
  </dl>
  <dt><h3>After the stray closing tags</h3>
  <dl><p>
    <a href="https://example.com/no-dt">No DT before this one</a>
    <dt><a href="https://example.com/first-href" href="https://example.com/second-href">Two HREFs: the first counts</a>
    <dt><h3>A list that is never closed</h3>
    <dl>
      <dt><a href="https://example.com/last">Last link</a>
</body></html>
"""


def build_lenient():
    sample("lenient-loose-markup.html", LOOSE, result(
        "Markup a careful writer would not produce, read all the same. No NETSCAPE doctype (a <dl> is "
        "enough). Tags and attribute names in lower case; attribute values in single quotes or with "
        "no quotes; spaces around '='; attributes in any order. A link inside a comment is not a "
        "link. <address> is not <a>. A link that is never closed ends where the next entry begins. "
        "The toolbar marker is recognised in any case. Closing tags with nothing left to close are "
        "passed over. A link with no <DT> is still a link. Of two HREFs the first counts. Lists still "
        "open at the end of the file are closed there.",
        "other",
        [pin("Single-quoted address", "https://example.com/single-quoted"),
         pin("Unquoted address", "https://example.com/unquoted"),
         pin("Spaces around the equals sign", "https://example.com/spaced"),
         pin("A link that is never closed", "https://example.com/unclosed"),
         pin("From the toolbar", "https://example.com/from-the-toolbar"),
         folder("After the stray closing tags"),
         pin("No DT before this one", "https://example.com/no-dt", ["After the stray closing tags"]),
         pin("Two HREFs: the first counts", "https://example.com/first-href", ["After the stray closing tags"]),
         folder("A list that is never closed", ["After the stray closing tags"]),
         pin("Last link", "https://example.com/last",
             ["After the stray closing tags", "A list that is never closed"])]),
        counts=(2, 8))

    marker = '<DT><A HREF="https://flights.example.net/sea'
    cut = CHROME.index(marker) + len(marker)
    sample("lenient-truncated.html", CHROME[:cut], chrome_expected(
        "chrome.html cut off in the middle of a link's address, as after an interrupted copy. A "
        "bookmarks file has no closing bracket to miss, so it is not refused: everything complete "
        "before the cut is imported (the folder 'Travel' had been opened, so it comes in empty), and "
        "the half-written link is dropped without being counted.", upto=11),
        counts=(3, 8), newline="\r\n")

    latin1 = ("""<!DOCTYPE NETSCAPE-Bookmark-file-1>
<META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=iso-8859-1">
<TITLE>Bookmarks</TITLE>
<H1>Bookmarks</H1>
<DL><p>
    <DT><H3>Cafés in München</H3>
    <DL><p>
        <DT><A HREF="https://example.com/caf%E9">Café Zürich</A>
        <DT><A HREF="https://example.org/ano">Señor Año ¿qué tal?</A>
    </DL><p>
</DL><p>
""").encode("iso-8859-1")
    sample("legacy-latin1.html", latin1, result(
        "An old export that is not UTF-8: the bytes are ISO-8859-1, so the file fails to decode as "
        "UTF-8. It is then read with every byte standing for the character of the same number "
        "(ISO-8859-1), never refused over its encoding. What the META line claims is not consulted.",
        "other",
        [folder("Cafés in München"),
         pin("Café Zürich", "https://example.com/caf%E9", ["Cafés in München"]),
         pin("Señor Año ¿qué tal?", "https://example.org/ano", ["Cafés in München"])]),
        counts=(1, 2))


# =============================================================================
# damaged-*.html: refused
# =============================================================================
WEB_PAGE = """<!DOCTYPE html>
<html lang="en">
<head><meta charset="utf-8"><title>Ten harbours worth the detour</title></head>
<body>
<h1>Ten harbours worth the detour</h1>
<p>Start with <a href="https://travel.example.org/guides/lisbon">Lisbon</a>, then follow the coast
to <a href="https://travel.example.org/guides/porto">Porto</a>.</p>
<ul>
  <li><a href="https://example.com/one">One</a></li>
  <li><a href="https://example.com/two">Two</a></li>
</ul>
</body>
</html>
"""

CHROME_JSON = json.dumps({
    "checksum": "5d41402abc4b2a76b9719d911017c592",
    "roots": {
        "bookmark_bar": {"children": [{"date_added": "13361706000000000", "guid": "00000000-0000-4000-8000-000000000001",
                                       "id": "5", "name": "Example News", "type": "url",
                                       "url": "https://news.example.org/"}],
                         "date_added": "13361706000000000", "id": "1", "name": "Bookmarks bar", "type": "folder"},
        "other": {"children": [], "id": "2", "name": "Other bookmarks", "type": "folder"},
        "synced": {"children": [], "id": "3", "name": "Mobile bookmarks", "type": "folder"}},
    "version": 1}, indent=3) + "\n"


def build_damaged():
    sample("damaged-not-a-bookmarks-file.html", WEB_PAGE, error(
        "An ordinary web page saved from a browser. It is HTML and it has links, but it has neither "
        "the NETSCAPE-Bookmark-file-1 line nor a <DL> list, so it is not a bookmarks file. Refused; "
        "the part named is the format. Nothing is imported from it.", "format"))
    sample("damaged-chrome-json.html", CHROME_JSON, error(
        "Chrome's own 'Bookmarks' file, which is JSON, picked by mistake in place of an exported "
        "HTML file. Refused; the part named is the format.", "format"))
    sample("damaged-empty.html", b"", error(
        "A file with nothing in it. Refused; the part named is the format.", "format"))


# =============================================================================
# Importing into a Space that already has pins
# =============================================================================
def into_existing_space():
    existing = [
        pin("News (already pinned)", "https://www.news.example.org"),             # same as 'Example News'
        folder("work"),                                                           # same name as 'Work'
        pin("CI", "https://ci.example.com/pipelines/", ["work"]),                 # same as 'CI dashboard'
        pin("Flights", "https://flights.example.net/search#results"),             # same as 'Flight search'
        pin("Standup notes", "https://docs.example.com/d/standup-notes"),         # not in the file
    ]
    added = [i for i in chrome_expected("")["items"]
             if not (i["kind"] == "folder" and i["title"] == "Work")
             and i["title"] not in ("Example News", "CI dashboard", "Flight search")]
    return {
        "description": "Importing chrome.html into a Space that already holds the items in 'existing' "
                       "(the same row shape; this is the Space's pinned zone before the import). A "
                       "link whose normalised address is already pinned anywhere in the Space is not "
                       "added again and is counted under duplicates. A folder with the same parent "
                       "and the same name, compared without regard to case, is used as it is, so "
                       "'Work' is not created a second time and its new links go into the existing "
                       "'work'. 'added' lists what the import adds, in file order, with folderPath "
                       "as the file names the folders. Nothing already in the Space changes. "
                       "Importing the same file again then adds nothing at all.",
        "sample": "chrome.html",
        "existing": existing,
        "addedCounts": {"folders": sum(1 for i in added if i["kind"] == "folder"),
                        "pinnedTabs": sum(1 for i in added if i["kind"] == "pin")},
        "added": added,
        "skipped": {"duplicates": 3, "nonWeb": 0},
    }


def main():
    build_chrome()
    build_firefox()
    build_safari()
    build_deep()
    build_very_deep()
    build_addresses()
    build_text()
    build_lenient()
    build_damaged()
    os.makedirs(OUT, exist_ok=True)
    for name, (data, exp) in SAMPLES.items():
        with open(os.path.join(OUT, name), "wb") as f:
            f.write(data)
        with open(os.path.join(OUT, name[:-5] + ".expected.json"), "w", encoding="utf-8", newline="\n") as f:
            f.write(json.dumps(exp, indent=2, ensure_ascii=False) + "\n")
    with open(os.path.join(OUT, "into-existing-space.expected.json"), "w", encoding="utf-8", newline="\n") as f:
        f.write(json.dumps(into_existing_space(), indent=2, ensure_ascii=False) + "\n")
    # Line ends and encodings are part of these samples: keep git from rewriting them.
    with open(os.path.join(OUT, ".gitattributes"), "w", encoding="utf-8", newline="\n") as f:
        f.write("# The samples are byte-exact: CRLF line ends and a non-UTF-8 file are deliberate.\n*.html -text\n")
    print(f"wrote {len(SAMPLES)} samples to {OUT}")


main()
