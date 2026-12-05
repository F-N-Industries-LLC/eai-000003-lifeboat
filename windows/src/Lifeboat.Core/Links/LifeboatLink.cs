using Lifeboat.Core.Commands;
using Lifeboat.Core.Model;
using Lifeboat.Core.Session;
using Lifeboat.Drivers;

namespace Lifeboat.Core.Links;

/// <summary>Why a <c>lifeboat://</c> link was refused. A refused link has no side effects.</summary>
public enum LinkRefusal
{
    /// <summary>Not a lifeboat:// link, or not one of the three forms.</summary>
    NotALifeboatLink,
    /// <summary>The address to open is missing or is not http or https.</summary>
    InvalidAddress,
    /// <summary>The Space named is not one of this device's Spaces.</summary>
    UnknownSpace,
    /// <summary>The command is not on the short list of commands that destroy nothing.</summary>
    CommandNotAllowed,
    /// <summary>The browser named is not one Lifeboat knows.</summary>
    UnknownBrowser,
    /// <summary>The profile named is not one the browser has. A Chromium browser handed an unknown profile directory would create it.</summary>
    UnknownProfile,
}

public enum LifeboatLinkKind { Open, Space, Command }

/// <summary>A <c>lifeboat://</c> link that passed the allow-list (X4), ready to be carried out.</summary>
/// <param name="Url">For <see cref="LifeboatLinkKind.Open"/>: the http or https address.</param>
/// <param name="SpaceId">The Space to open in or switch to, resolved from its name or id.</param>
/// <param name="Browser">For Open: the browser id, when named.</param>
/// <param name="Profile">For Open: the profile directory, when named with a browser.</param>
/// <param name="Mini">For Open: in a mini window.</param>
/// <param name="CommandId">For <see cref="LifeboatLinkKind.Command"/>: the canonical command id.</param>
public sealed record LifeboatLink(
    LifeboatLinkKind Kind, string? Url = null, string? SpaceId = null, string? Browser = null, string? Profile = null, bool Mini = false,
    string? CommandId = null);

/// <summary>Either a link to carry out, or why it was refused.</summary>
public sealed record LifeboatLinkResult(LifeboatLink? Link, LinkRefusal? Refusal)
{
    public bool IsAllowed => Link is not null;
}

/// <summary>
/// The <c>lifeboat://</c> scheme, exactly as shared/schema/README.md fixes it:
/// <c>lifeboat://open?url=…&amp;space=…&amp;browser=…&amp;profile=…&amp;mini=1</c>,
/// <c>lifeboat://space/&lt;name or id&gt;</c> and <c>lifeboat://command/&lt;command id&gt;</c>.
/// Because any web page can try to open such a link, only commands that destroy nothing are
/// accepted. Anything else, an address that is not http or https, or an unknown Space is refused
/// without side effects. Parsing is pure: it reads the document and changes nothing.
/// </summary>
public static class LifeboatLinks
{
    public const string Scheme = "lifeboat";

    /// <summary>The only commands a link may run: opening, switching, showing.</summary>
    public static IReadOnlySet<string> AllowedCommands { get; } = new HashSet<string>(StringComparer.Ordinal)
    {
        CommandIds.CommandBarOpen, CommandIds.SidebarToggle, CommandIds.SidebarToggleCompact, CommandIds.SpaceNext, CommandIds.SpacePrevious,
        "space.switch1", "space.switch2", "space.switch3", "space.switch4", "space.switch5", "space.switch6", "space.switch7", "space.switch8",
        "space.switch9", CommandIds.MiniWindowNew, CommandIds.ArchiveOpen, CommandIds.SettingsOpen, CommandIds.TabShowRecent, CommandIds.HelpGuide,
    };

    /// <summary>True for text that begins with the scheme, whatever follows. Such text is never handed to a browser.</summary>
    public static bool IsLifeboatLink(string? text) =>
        text is not null && text.TrimStart().StartsWith(Scheme + ":", StringComparison.OrdinalIgnoreCase);

    public static LifeboatLinkResult Parse(
        string text, LifeboatDocument document, Func<string, bool>? isKnownBrowser = null, Func<string, string, bool>? isKnownProfile = null)
    {
        static LifeboatLinkResult Refuse(LinkRefusal why) => new(null, why);

        var link = text.Trim();
        const string prefix = Scheme + "://";
        if (!link.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) return Refuse(LinkRefusal.NotALifeboatLink);
        var rest = link[prefix.Length..];
        var hash = rest.IndexOf('#');
        if (hash >= 0) rest = rest[..hash];
        var question = rest.IndexOf('?');
        var path = question < 0 ? rest : rest[..question];
        var query = question < 0 ? "" : rest[(question + 1)..];
        var slash = path.IndexOf('/');
        var head = (slash < 0 ? path : path[..slash]).ToLowerInvariant();
        var tail = slash < 0 ? "" : path[(slash + 1)..];

        switch (head)
        {
            case "open":
            {
                if (tail.Trim('/').Length > 0) return Refuse(LinkRefusal.NotALifeboatLink);
                var values = ParseQuery(query);
                if (values is null) return Refuse(LinkRefusal.NotALifeboatLink);
                if (!values.TryGetValue("url", out var url) || !IsHttp(url)) return Refuse(LinkRefusal.InvalidAddress);
                string? spaceId = null;
                if (values.TryGetValue("space", out var spaceName))
                {
                    if (FindSpace(document, spaceName) is not { } space) return Refuse(LinkRefusal.UnknownSpace);
                    spaceId = space.Id;
                }
                values.TryGetValue("browser", out var browser);
                values.TryGetValue("profile", out var profile);
                if (browser is not null && (!IsBrowserId(browser) || isKnownBrowser?.Invoke(browser) == false)) return Refuse(LinkRefusal.UnknownBrowser);
                // A profile is a directory name of the browser's own; it is passed on as one argument and never as a path.
                if (profile is not null && (browser is null || profile.Length is 0 or > 64 || profile.IndexOfAny(['/', '\\', '"', '\0']) >= 0 ||
                                            profile.StartsWith('-') || profile.Contains("..", StringComparison.Ordinal)))
                    return Refuse(LinkRefusal.NotALifeboatLink);
                // A Chromium browser handed a profile directory it does not have creates one, so a link
                // may only name a profile the browser already lists.
                if (profile is not null && isKnownProfile?.Invoke(browser!, profile) == false) return Refuse(LinkRefusal.UnknownProfile);
                var mini = values.TryGetValue("mini", out var flag) && flag == "1";
                return new LifeboatLinkResult(new LifeboatLink(LifeboatLinkKind.Open, Url: url, SpaceId: spaceId, Browser: browser, Profile: profile, Mini: mini), null);
            }
            case "space":
            {
                if (query.Length > 0) return Refuse(LinkRefusal.NotALifeboatLink);
                var name = Decode(tail.TrimEnd('/'));
                if (string.IsNullOrEmpty(name)) return Refuse(LinkRefusal.NotALifeboatLink);
                return FindSpace(document, name) is { } space
                    ? new LifeboatLinkResult(new LifeboatLink(LifeboatLinkKind.Space, SpaceId: space.Id), null)
                    : Refuse(LinkRefusal.UnknownSpace);
            }
            case "command":
            {
                if (query.Length > 0) return Refuse(LinkRefusal.NotALifeboatLink);
                var id = Decode(tail.TrimEnd('/'));
                if (string.IsNullOrEmpty(id)) return Refuse(LinkRefusal.NotALifeboatLink);
                return AllowedCommands.Contains(id)
                    ? new LifeboatLinkResult(new LifeboatLink(LifeboatLinkKind.Command, CommandId: id), null)
                    : Refuse(LinkRefusal.CommandNotAllowed);
            }
            default:
                return Refuse(LinkRefusal.NotALifeboatLink);
        }
    }

    /// <summary>Carry out a link that <see cref="Parse"/> allowed. An open link goes straight to the named destination: routing rules are not asked.</summary>
    /// <returns>False when the command had nothing to act on.</returns>
    public static async Task<bool> RunAsync(LifeboatLink link, LifeboatSession session, CommandRegistry commands, CancellationToken cancellationToken = default)
    {
        switch (link.Kind)
        {
            case LifeboatLinkKind.Open:
                await session.OpenDirectAsync(link.Url!, link.SpaceId, link.Browser, link.Profile, link.Mini, cancellationToken).ConfigureAwait(false);
                return true;
            case LifeboatLinkKind.Space:
                if (session.Document.Space(link.SpaceId) is null) return false;
                await session.ActivateSpaceAsync(link.SpaceId!, true, cancellationToken).ConfigureAwait(false);
                return true;
            default:
                // Checked again here: nothing but the allow-list ever reaches the registry from a link.
                return AllowedCommands.Contains(link.CommandId!) && await commands.RunAsync(link.CommandId!, null, cancellationToken).ConfigureAwait(false);
        }
    }

    /// <summary>
    /// Whether <paramref name="profile"/> is one of <paramref name="profiles"/>: directory names compared with case ignored,
    /// as Windows compares them. The test a caller gives <see cref="Parse"/> as <c>isKnownProfile</c>.
    /// </summary>
    public static bool IsListedProfile(IEnumerable<BrowserProfile> profiles, string profile) =>
        profiles.Any(p => string.Equals(p.Directory, profile, StringComparison.OrdinalIgnoreCase));

    /// <summary>The words for a refusal, for the one notice the user sees.</summary>
    public static string Describe(LinkRefusal refusal) => refusal switch
    {
        LinkRefusal.InvalidAddress => "A Lifeboat link was refused: it can only open http and https addresses.",
        LinkRefusal.UnknownSpace => "A Lifeboat link was refused: it names a Space that does not exist here.",
        LinkRefusal.CommandNotAllowed => "A Lifeboat link was refused: links may only open, switch and show. They cannot clear, delete, import or export.",
        LinkRefusal.UnknownBrowser => "A Lifeboat link was refused: it names a browser Lifeboat does not know.",
        LinkRefusal.UnknownProfile => "A Lifeboat link was refused: it names a profile that browser does not have.",
        _ => "A Lifeboat link was refused: it is not one Lifeboat understands.",
    };

    /// <summary>By id first, then by name: trimmed, case ignored, the first in sidebar order.</summary>
    private static Space? FindSpace(LifeboatDocument document, string nameOrId)
    {
        var wanted = nameOrId.Trim();
        if (wanted.Length == 0) return null;
        return document.Space(wanted) ?? document.SpacesInOrder().FirstOrDefault(s => string.Equals(s.Name.Trim(), wanted, StringComparison.OrdinalIgnoreCase));
    }

    private static bool IsHttp(string url) =>
        (url.StartsWith("http://", StringComparison.OrdinalIgnoreCase) || url.StartsWith("https://", StringComparison.OrdinalIgnoreCase)) &&
        Uri.TryCreate(url, UriKind.Absolute, out var uri) && uri.Host.Length > 0 && (uri.Scheme == Uri.UriSchemeHttp || uri.Scheme == Uri.UriSchemeHttps);

    private static bool IsBrowserId(string value) =>
        value.Length is > 0 and <= 32 && char.IsAsciiLetterLower(value[0]) && value.All(c => char.IsAsciiLetterOrDigit(c) || c == '-');

    /// <summary>The query's parameters, percent-decoded, the first of each name winning. Null when a value is not valid. Unknown names are ignored.</summary>
    private static Dictionary<string, string>? ParseQuery(string query)
    {
        var values = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var part in query.Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            var equals = part.IndexOf('=');
            var name = equals < 0 ? part : part[..equals];
            var value = Decode(equals < 0 ? "" : part[(equals + 1)..]);
            if (value is null) return null;
            if (name is "url" or "space" or "browser" or "profile" or "mini") values.TryAdd(name, value);
        }
        return values;
    }

    private static string? Decode(string encoded)
    {
        var decoded = Uri.UnescapeDataString(encoded);
        // A value that decodes to a control character is not a name, an id or an address.
        return decoded.Any(char.IsControl) ? null : decoded;
    }
}
