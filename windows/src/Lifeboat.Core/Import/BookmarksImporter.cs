using System.Globalization;
using System.Text;
using Lifeboat.Core.Model;
using Lifeboat.Core.Sidebar;

namespace Lifeboat.Core.Import;

/// <summary>The part of a bookmarks file that could not be read. A refused import changes nothing.</summary>
public enum BookmarksRefusalPart { Size, Format }

/// <summary>What the summary names as not imported from a bookmarks file.</summary>
/// <param name="Duplicates">Links whose address was already taken, in the file or in the chosen Space.</param>
/// <param name="NonWeb">Links that are not http or https pages (javascript:, file:, place: and the like).</param>
public sealed record BookmarksSkipped(int Duplicates, int NonWeb);

/// <summary>A bookmarks file that was read, or the part that could not be. Nothing has been imported yet.</summary>
public sealed class BookmarksFile
{
    private BookmarksFile() { }

    public bool IsOk => RefusedPart is null;
    public BookmarksRefusalPart? RefusedPart { get; private init; }
    /// <summary>What to tell the user. It names the part that failed.</summary>
    public string? Message { get; private init; }
    /// <summary>Folders and pinned tabs the file brings. Spaces is always 0: the user picks the Space.</summary>
    public ImportCounts Counts { get; private init; } = new(0, 0, 0, 0);
    public BookmarksSkipped Skipped { get; private init; } = new(0, 0);
    /// <summary>The items in file order, in the shape of the shared expected files. Their Space is null.</summary>
    public IReadOnlyList<ImportRow> Items { get; private init; } = [];
    /// <summary>The same as a tree, at most three folders deep, each address once.</summary>
    internal List<ImportNode> Nodes { get; private init; } = [];

    internal static BookmarksFile Ok(List<ImportNode> nodes, BookmarksSkipped skipped)
    {
        var rows = new SidebarImport { Spaces = { new ImportSpace { Name = "", Nodes = nodes } } }.Rows(withSpaceNames: false);
        return new BookmarksFile { Nodes = nodes, Skipped = skipped, Items = rows, Counts = ImportCounts.Of(0, rows) };
    }

    internal static BookmarksFile Refused(BookmarksRefusalPart part) => new()
    {
        RefusedPart = part,
        Message = part == BookmarksRefusalPart.Size
            ? "This file is too large to be a bookmarks file: it is over 64 MB. Nothing was changed."
            : "This is not a bookmarks file: it has no bookmarks list in the format browsers export. Nothing was changed.",
    };
}

/// <summary>What importing a bookmarks file into one Space would add. Nothing has been changed yet.</summary>
public sealed class BookmarksImportPlan : SidebarImportPlan
{
    public required BookmarksFile File { get; init; }
    public required string SpaceId { get; init; }
    /// <summary>The file's own skips plus the links already pinned in the chosen Space.</summary>
    public required BookmarksSkipped Skipped { get; init; }
}

/// <summary>
/// Reads the bookmarks HTML file every browser exports (X2), exactly as
/// shared/fixtures/bookmarks-html/README.md fixes it, without an HTML parser and without recursion.
/// Folders become folders (flattened into the third level when deeper), links become pinned tabs,
/// in file order, inside the Space the user chose.
/// </summary>
public static class BookmarksImporter
{
    private const string Whitespace = " \t\r\n\f ";
    private static readonly (string Name, char Value)[] Named =
        [("amp", '&'), ("lt", '<'), ("gt", '>'), ("quot", '"'), ("apos", '\''), ("nbsp", ' ')];
    private static readonly string[] Structural = ["<dt", "<dl", "</dl", "<h3", "<a"];

    /// <summary>Read a bookmarks file from disk. The length is checked before the file is read.</summary>
    /// <exception cref="IOException">The file could not be opened.</exception>
    public static BookmarksFile ReadFile(string path) =>
        ImportLimits.ReadFile(path) is { } bytes ? Parse(bytes) : BookmarksFile.Refused(BookmarksRefusalPart.Size);

    public static BookmarksFile Parse(ReadOnlySpan<byte> raw)
    {
        if (raw.Length > ImportLimits.MaxBytes) return BookmarksFile.Refused(BookmarksRefusalPart.Size);
        if (raw.StartsWith(Encoding.UTF8.Preamble)) raw = raw[Encoding.UTF8.Preamble.Length..];
        string text;
        try
        {
            text = new UTF8Encoding(false, throwOnInvalidBytes: true).GetString(raw);
        }
        catch (DecoderFallbackException)
        {
            // An old export: every byte is the character of that number.
            text = Encoding.Latin1.GetString(raw);
        }

        if (text.IndexOf("netscape-bookmark-file-1", StringComparison.OrdinalIgnoreCase) < 0 && !HasTag(text, "<dl"))
            return BookmarksFile.Refused(BookmarksRefusalPart.Format);

        // ---- The tree. A heading waits for its list; the toolbar folder has nothing of its own. ----
        var root = new List<Entry>();
        var stack = new List<List<Entry>>();
        (string Title, bool Lifted)? pending = null;
        List<Entry> Here() => stack.Count > 0 ? stack[^1] : root;
        void Flush()
        {
            if (pending is { Lifted: false } waiting) Here().Add(new Entry(waiting.Title, null, []));
            pending = null;
        }

        foreach (var token in Tokens(text))
        {
            switch (token.Kind)
            {
                case TokenKind.Folder:
                    Flush();
                    var lifted = token.Attributes!.TryGetValue("personal_toolbar_folder", out var marker) &&
                                 marker.Trim(Whitespace.ToCharArray()).Equals("true", StringComparison.OrdinalIgnoreCase);
                    pending = (token.Title!.Length > 0 ? token.Title : "Untitled Folder", lifted);
                    break;
                case TokenKind.Open:
                    if (pending is not { Lifted: false } heading) stack.Add(Here());
                    else
                    {
                        var folder = new Entry(heading.Title, null, []);
                        Here().Add(folder);
                        stack.Add(folder.Children!);
                    }
                    pending = null;
                    break;
                case TokenKind.Close:
                    Flush();
                    if (stack.Count > 0) stack.RemoveAt(stack.Count - 1);
                    break;
                default:
                    Flush();
                    Here().Add(new Entry(token.Title!, token.Attributes!.GetValueOrDefault("href"), null));
                    break;
            }
        }
        Flush();

        // ---- The result: only web addresses, no credentials, three levels, each address once. No recursion: depth is no limit. ----
        var nonWeb = 0;
        var top = new List<ImportNode>();
        var todo = new Stack<(Entry Entry, List<ImportNode> Into)>();
        for (var i = root.Count - 1; i >= 0; i--) todo.Push((root[i], top));
        while (todo.Count > 0)
        {
            var (entry, into) = todo.Pop();
            if (entry.Children is { } children)
            {
                var folder = new ImportNode { IsFolder = true, Title = entry.Title };
                into.Add(folder);
                for (var i = children.Count - 1; i >= 0; i--) todo.Push((children[i], folder.Children));
                continue;
            }
            var url = (entry.Href ?? "").Trim(Whitespace.ToCharArray());
            if (url.Length == 0 || !ImportAddresses.IsImportable(url))
            {
                nonWeb++;
                continue;
            }
            url = ImportAddresses.StripCredentials(url);
            into.Add(new ImportNode { IsFolder = false, Title = entry.Title.Length > 0 ? entry.Title : url, Url = url });
        }
        var duplicates = 0;
        var shaped = SidebarImport.Shape(top, new HashSet<string>(StringComparer.Ordinal), ref duplicates);
        return BookmarksFile.Ok(shaped, new BookmarksSkipped(duplicates, nonWeb));
    }

    /// <summary>
    /// Work out what importing the file into one Space adds. A link already pinned anywhere in that
    /// Space is not added again and counts as a duplicate; a folder with the same parent and name is
    /// used as it is. Favorites and other Spaces are never touched.
    /// </summary>
    public static BookmarksImportPlan Plan(LifeboatDocument device, BookmarksFile file, string spaceId, DateTimeOffset now)
    {
        if (!file.IsOk) throw new ArgumentException("A refused file cannot be imported.", nameof(file));
        var space = device.Space(spaceId) ?? throw new EditException(EditError.NotFound, "The Space chosen for this import no longer exists.");
        var import = new SidebarImport { Spaces = { new ImportSpace { Name = space.Name, TargetSpaceId = space.Id, Nodes = file.Nodes } } };
        var plan = SidebarImportPlanner.Plan(device, import, new SidebarImportOptions { DefaultHome = new SpaceHome(space.HomeBrowser) }, now);
        return new BookmarksImportPlan
        {
            File = file, SpaceId = space.Id, Document = plan.Document, Added = plan.Added, AddedRows = plan.AddedRows,
            AddedRowsAsInFile = plan.AddedRowsAsInFile.Select(r => r with { Space = null }).ToArray(), AddedIds = plan.AddedIds, Adopted = plan.Adopted,
            AlreadyHere = plan.AlreadyHere, PinsAlreadyHere = plan.PinsAlreadyHere, FavoritesNotPlaced = 0, IdProperty = null,
            Skipped = file.Skipped with { Duplicates = file.Skipped.Duplicates + plan.PinsAlreadyHere },
        };
    }

    private sealed record Entry(string Title, string? Href, List<Entry>? Children);

    private enum TokenKind { Open, Close, Folder, Link }

    private readonly record struct Token(TokenKind Kind, string? Title, Dictionary<string, string>? Attributes);

    private static bool IsSpace(char c) => Whitespace.Contains(c);

    /// <summary>True when a tag of this name starts here: the name, then white space, "&gt;", "/" or the end.</summary>
    private static bool IsTag(string text, int at, string name)
    {
        if (at < 0 || at + name.Length > text.Length || string.Compare(text, at, name, 0, name.Length, StringComparison.OrdinalIgnoreCase) != 0) return false;
        var after = at + name.Length;
        return after >= text.Length || IsSpace(text[after]) || text[after] is '>' or '/';
    }

    private static bool HasTag(string text, string name)
    {
        for (var at = Find(text, name, 0); at >= 0; at = Find(text, name, at + 1))
            if (IsTag(text, at, name)) return true;
        return false;
    }

    private static int Find(string text, string needle, int from) =>
        from >= text.Length ? -1 : text.IndexOf(needle, from, StringComparison.OrdinalIgnoreCase);

    private static IEnumerable<Token> Tokens(string text)
    {
        var n = text.Length;
        var i = 0;
        while (true)
        {
            i = i >= n ? -1 : text.IndexOf('<', i);
            if (i < 0) yield break;
            if (string.CompareOrdinal(text, i, "<!--", 0, 4) == 0)
            {
                var end = Find(text, "-->", i + 4);
                // A comment that never ends is ordinary text.
                i = end >= 0 ? end + 3 : i + 4;
                continue;
            }
            if (IsTag(text, i, "</dl")) yield return new Token(TokenKind.Close, null, null);
            else if (IsTag(text, i, "<dl")) yield return new Token(TokenKind.Open, null, null);
            else if (IsTag(text, i, "<h3") || IsTag(text, i, "<a"))
            {
                var name = IsTag(text, i, "<h3") ? "h3" : "a";
                var gt = text.IndexOf('>', i);
                // The start tag itself is cut off: nothing to read.
                if (gt < 0) yield break;
                var attributes = Attributes(text.AsSpan(i + 1 + name.Length, gt - (i + 1 + name.Length)));
                var stop = n;
                var closeTag = "</" + name;
                var closing = Find(text, closeTag, gt + 1);
                while (closing >= 0 && !IsTag(text, closing, closeTag)) closing = Find(text, closeTag, closing + 1);
                if (closing >= 0) stop = closing;
                // An element left open ends where the next entry begins.
                foreach (var other in Structural)
                {
                    var at = Find(text, other, gt + 1);
                    while (at >= 0 && at < stop && !IsTag(text, at, other)) at = Find(text, other, at + 1);
                    if (at >= 0 && at < stop) stop = at;
                }
                var title = CleanText(text.AsSpan(gt + 1, stop - (gt + 1)));
                yield return new Token(name == "h3" ? TokenKind.Folder : TokenKind.Link, title, attributes);
                i = stop;
                if (stop == closing)
                {
                    var after = text.IndexOf('>', closing);
                    i = after < 0 ? n : after + 1;
                }
                continue;
            }
            i++;
        }
    }

    /// <summary>The name=value pairs of a start tag: names lower-cased, the first one wins, values entity-decoded.</summary>
    private static Dictionary<string, string> Attributes(ReadOnlySpan<char> body)
    {
        var result = new Dictionary<string, string>(StringComparer.Ordinal);
        var n = body.Length;
        var i = 0;
        while (i < n)
        {
            var before = i;
            while (i < n && (IsSpace(body[i]) || body[i] == '/')) i++;
            var start = i;
            while (i < n && !IsSpace(body[i]) && body[i] is not ('=' or '/')) i++;
            var name = body[start..i].ToString().ToLowerInvariant();
            while (i < n && IsSpace(body[i])) i++;
            string? value = null;
            if (i < n && body[i] == '=')
            {
                i++;
                while (i < n && IsSpace(body[i])) i++;
                if (i < n && body[i] is '"' or '\'')
                {
                    var quote = body[i];
                    var close = body[(i + 1)..].IndexOf(quote);
                    close = close < 0 ? n : close + i + 1;
                    value = body[(i + 1)..close].ToString();
                    i = close + 1;
                }
                else
                {
                    start = i;
                    while (i < n && !IsSpace(body[i])) i++;
                    value = body[start..i].ToString();
                }
            }
            if (name.Length > 0 && !result.ContainsKey(name)) result[name] = value is null ? "" : DecodeEntities(value);
            // A stray character: step over it.
            if (i == before) i++;
        }
        return result;
    }

    /// <summary>Markup out, entities decoded, runs of white space made one space, ends trimmed.</summary>
    private static string CleanText(ReadOnlySpan<char> raw)
    {
        var plain = new StringBuilder(raw.Length);
        var i = 0;
        while (true)
        {
            var j = i >= raw.Length ? -1 : raw[i..].IndexOf('<');
            if (j < 0)
            {
                plain.Append(raw[i..]);
                break;
            }
            j += i;
            plain.Append(raw[i..j]);
            var k = raw[j..].IndexOf('>');
            if (k < 0) break;
            i = j + k + 1;
        }
        var text = DecodeEntities(plain.ToString());
        var result = new StringBuilder(text.Length);
        var pendingSpace = false;
        foreach (var c in text)
        {
            if (IsSpace(c))
            {
                pendingSpace = result.Length > 0;
                continue;
            }
            if (pendingSpace) result.Append(' ');
            pendingSpace = false;
            result.Append(c);
        }
        return result.ToString();
    }

    /// <summary>
    /// &amp;amp; &amp;lt; &amp;gt; &amp;quot; &amp;apos; &amp;nbsp; (in any case) and numbered ones, in one pass from left to right.
    /// The semicolon is required. Anything else stays as written.
    /// </summary>
    internal static string DecodeEntities(string text)
    {
        var first = text.IndexOf('&');
        if (first < 0) return text;
        var result = new StringBuilder(text.Length);
        var n = text.Length;
        var i = 0;
        while (true)
        {
            var j = i >= n ? -1 : text.IndexOf('&', i);
            if (j < 0)
            {
                result.Append(text, i, n - i);
                return result.ToString();
            }
            result.Append(text, i, j - i);
            string? decoded = null;
            var end = j;
            foreach (var (name, value) in Named)
            {
                var length = name.Length + 1;
                if (j + 1 + length > n || string.Compare(text, j + 1, name, 0, name.Length, StringComparison.OrdinalIgnoreCase) != 0 || text[j + length] != ';') continue;
                decoded = value.ToString();
                end = j + 1 + length;
                break;
            }
            if (decoded is null && j + 1 < n && text[j + 1] == '#')
            {
                var k = j + 2;
                var hex = k < n && text[k] is 'x' or 'X';
                if (hex) k++;
                var start = k;
                while (k < n && (hex ? char.IsAsciiHexDigit(text[k]) : char.IsAsciiDigit(text[k]))) k++;
                if (k > start && k < n && text[k] == ';')
                {
                    // More digits than any code point has cannot name one.
                    var digits = text.AsSpan(start, k - start).TrimStart('0');
                    if (digits.Length is > 0 and <= 8 &&
                        long.TryParse(digits, hex ? NumberStyles.AllowHexSpecifier : NumberStyles.None, CultureInfo.InvariantCulture, out var code) &&
                        code is > 0 and <= 0x10FFFF and not (>= 0xD800 and <= 0xDFFF))
                    {
                        decoded = char.ConvertFromUtf32((int)code);
                        end = k + 1;
                    }
                }
            }
            if (decoded is null)
            {
                result.Append('&');
                i = j + 1;
            }
            else
            {
                result.Append(decoded);
                i = end;
            }
        }
    }
}
