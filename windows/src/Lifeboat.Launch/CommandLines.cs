using System.Globalization;
using System.Text;
using System.Text.Json;
using Lifeboat.Drivers;

namespace Lifeboat.Launch;

/// <summary>
/// The exact arguments that make a Chromium-family browser do what Lifeboat asks without any
/// extension (W1): open an address in a tab, in a new window, in a profile, or in a chromeless mini
/// window. Pure functions; each element of a result is one argument, passed to the process unquoted
/// through <c>ProcessStartInfo.ArgumentList</c>.
/// </summary>
public static class ChromiumCommandLine
{
    public const int MiniWindowWidth = 520;
    public const int MiniWindowHeight = 720;

    /// <summary>Start the browser, in a profile when one is named.</summary>
    public static IReadOnlyList<string> Launch(string? profileDirectory = null) => Profile(profileDirectory);

    /// <summary>A new tab in the browser's most recently used window (of the profile, when one is named).</summary>
    public static IReadOnlyList<string> OpenTab(Uri url, string? profileDirectory = null) => [.. Profile(profileDirectory), Address(url)];

    /// <summary>A new ordinary window.</summary>
    public static IReadOnlyList<string> NewWindow(Uri url, string? profileDirectory = null) =>
        [.. Profile(profileDirectory), "--new-window", Address(url)];

    /// <summary>
    /// The mini window: an app window with no tab strip and no address bar, signed in to the same
    /// sites as the browser (or the named profile). Size and position are whole pixels.
    /// </summary>
    public static IReadOnlyList<string> MiniWindow(Uri url, string? profileDirectory = null, WindowFrame? frame = null)
    {
        var arguments = new List<string>(Profile(profileDirectory)) { $"--app={Address(url)}" };
        var width = frame is { } f ? Whole(f.Width) : MiniWindowWidth;
        var height = frame is { } g ? Whole(g.Height) : MiniWindowHeight;
        arguments.Add($"--window-size={Math.Max(width, 200)},{Math.Max(height, 150)}");
        if (frame is { } placed) arguments.Add($"--window-position={Whole(placed.X)},{Whole(placed.Y)}");
        return arguments;
    }

    /// <summary>The arguments for an open request. A window reference in the placement cannot be honoured by launch options and is ignored.</summary>
    /// <param name="supportsProfiles">False drops the profile, as the driver contract says: ignored, never an error.</param>
    public static IReadOnlyList<string> For(OpenRequest request, bool supportsProfiles = true)
    {
        var profile = supportsProfiles ? request.Profile : null;
        return request.EffectivePlacement switch
        {
            OpenPlacement.MiniWindow mini => MiniWindow(request.Url, profile, mini.Frame),
            OpenPlacement.NewWindow => NewWindow(request.Url, profile),
            _ => OpenTab(request.Url, profile),
        };
    }

    private static IReadOnlyList<string> Profile(string? profileDirectory) =>
        profileDirectory is null ? [] : [$"--profile-directory={ValidProfile(profileDirectory)}"];

    /// <summary>
    /// Only an absolute http or https address is ever handed to a browser. Its canonical text has no
    /// spaces or quotes and cannot begin with "-", so it can never be read as an option.
    /// </summary>
    internal static string Address(Uri url)
    {
        if (!url.IsAbsoluteUri || (url.Scheme != Uri.UriSchemeHttp && url.Scheme != Uri.UriSchemeHttps) || url.Host.Length == 0)
            throw new ArgumentException($"Only http and https addresses can be opened, not “{url}”.", nameof(url));
        return url.AbsoluteUri;
    }

    /// <summary>A profile directory is a folder name inside User Data ("Default", "Profile 1"), never a path.</summary>
    internal static string ValidProfile(string profileDirectory)
    {
        var name = profileDirectory.Trim();
        if (name.Length == 0 || name is "." or ".." || name.StartsWith('-') ||
            name.Any(c => char.IsControl(c) || c is '\\' or '/' or ':' or '"' or '<' or '>' or '|' or '?' or '*'))
            throw new ArgumentException($"“{profileDirectory}” is not a profile directory.", nameof(profileDirectory));
        return name;
    }

    private static int Whole(double value) => (int)Math.Round(value, MidpointRounding.AwayFromZero);

    /// <summary>
    /// The arguments as one command-line string, quoted the way Windows programs parse it
    /// (CommandLineToArgvW). For display and logs; processes are started from the list, not from this.
    /// </summary>
    public static string Quote(IEnumerable<string> arguments) => string.Join(' ', arguments.Select(QuoteOne));

    /// <summary>The executable and its arguments as one line.</summary>
    public static string CommandLine(string executable, IEnumerable<string> arguments) => Quote([executable, .. arguments]);

    private static string QuoteOne(string argument)
    {
        if (argument.Length > 0 && !argument.Any(c => char.IsWhiteSpace(c) || c == '"')) return argument;
        var quoted = new StringBuilder("\"");
        var backslashes = 0;
        foreach (var c in argument)
        {
            if (c == '\\')
            {
                backslashes++;
                continue;
            }
            if (c == '"')
            {
                // Backslashes before a quote are doubled, and the quote itself is escaped.
                quoted.Append('\\', backslashes * 2 + 1).Append('"');
            }
            else quoted.Append('\\', backslashes).Append(c);
            backslashes = 0;
        }
        // Backslashes at the end are doubled, so that the closing quote stays a quote.
        return quoted.Append('\\', backslashes * 2).Append('"').ToString();
    }
}

/// <summary>Reads the profiles out of a Chromium browser's "Local State" file.</summary>
public static class ChromiumProfiles
{
    /// <summary>
    /// The profiles in <c>profile.info_cache</c>: directory and the name the browser shows. In the
    /// browser's own order when the file gives one (<c>profile.profiles_order</c>), otherwise
    /// "Default" first and then by directory. Empty when the text is not what was expected.
    /// </summary>
    public static IReadOnlyList<BrowserProfile> Parse(string localStateJson)
    {
        try
        {
            using var document = JsonDocument.Parse(localStateJson);
            if (document.RootElement.ValueKind != JsonValueKind.Object ||
                !document.RootElement.TryGetProperty("profile", out var profile) || profile.ValueKind != JsonValueKind.Object ||
                !profile.TryGetProperty("info_cache", out var cache) || cache.ValueKind != JsonValueKind.Object)
                return [];

            var found = new Dictionary<string, BrowserProfile>(StringComparer.Ordinal);
            foreach (var entry in cache.EnumerateObject())
            {
                if (entry.Value.ValueKind != JsonValueKind.Object || entry.Name is "System Profile" or "Guest Profile") continue;
                var name = Text(entry.Value, "name");
                if (string.IsNullOrWhiteSpace(name)) name = Text(entry.Value, "gaia_name");
                if (string.IsNullOrWhiteSpace(name)) name = entry.Name;
                found[entry.Name] = new BrowserProfile(entry.Name, name!.Trim());
            }

            var ordered = new List<BrowserProfile>();
            if (profile.TryGetProperty("profiles_order", out var order) && order.ValueKind == JsonValueKind.Array)
                foreach (var directory in order.EnumerateArray())
                    if (directory.ValueKind == JsonValueKind.String && found.Remove(directory.GetString()!, out var listed)) ordered.Add(listed);
            ordered.AddRange(found.Values.OrderBy(p => p.Directory == "Default" ? 0 : 1).ThenBy(p => ProfileNumber(p.Directory))
                .ThenBy(p => p.Directory, StringComparer.Ordinal));
            return ordered;
        }
        catch (JsonException)
        {
            return [];
        }
    }

    private static string? Text(JsonElement element, string property) =>
        element.TryGetProperty(property, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;

    private static int ProfileNumber(string directory) =>
        directory.StartsWith("Profile ", StringComparison.Ordinal) &&
        int.TryParse(directory.AsSpan(8), NumberStyles.None, CultureInfo.InvariantCulture, out var number)
            ? number
            : int.MaxValue;
}
