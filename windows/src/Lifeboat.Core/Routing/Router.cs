using System.Text.RegularExpressions;
using Lifeboat.Core.Model;

namespace Lifeboat.Core.Routing;

/// <summary>The app a link came from, when the system reports it.</summary>
/// <param name="Identifier">Executable name on Windows ("slack.exe"), bundle identifier on macOS.</param>
/// <param name="DisplayName">The name the user knows it by ("Slack").</param>
public sealed record SourceApp(string? Identifier, string? DisplayName = null)
{
    /// <summary>A source known by one string that may be either an identifier or a display name.</summary>
    public static SourceApp? FromSingle(string? value) => string.IsNullOrEmpty(value) ? null : new SourceApp(value, value);
}

public enum RouteKind { Space, Browser, Profile, MiniWindow, ActiveSpace }

/// <param name="RuleId">The rule that matched, or null when the fallback decided.</param>
/// <param name="Kind">Where the link goes.</param>
/// <param name="Value">The Space id, the browser id, or "&lt;browserId&gt;:&lt;profile directory&gt;". Null for the mini window and the active Space.</param>
public sealed record RouteDecision(string? RuleId, RouteKind Kind, string? Value)
{
    public bool IsFallback => RuleId is null;

    /// <summary>For a profile destination: the browser id and the profile directory.</summary>
    public (string Browser, string Profile)? ProfileTarget
    {
        get
        {
            if (Kind != RouteKind.Profile || Value is null) return null;
            var colon = Value.IndexOf(':');
            return colon <= 0 ? null : (Value[..colon], Value[(colon + 1)..]);
        }
    }
}

public enum RuleProblem
{
    /// <summary>The regular expression does not compile, so the rule never matches.</summary>
    InvalidPattern,
    /// <summary>The rule sends links to a Space that no longer exists, so it is skipped.</summary>
    SpaceMissing,
    /// <summary>The rule has neither an address part nor a source app, so it never matches.</summary>
    Empty,
    /// <summary>The rule names a Safari profile, which no product can target.</summary>
    SafariProfile,
    /// <summary>The rule names a browser that is not on this device.</summary>
    BrowserNotInstalled,
}

/// <summary>Link routing (F6), exactly as shared/schema/README.md fixes it. Pure: no state, no browser.</summary>
public static class Router
{
    private static readonly TimeSpan MatchTimeout = TimeSpan.FromMilliseconds(250);
    private static readonly Dictionary<string, Regex?> Patterns = new(StringComparer.Ordinal);

    public static RouteDecision Route(
        string address, SourceApp? source, IEnumerable<Rule> rules, IReadOnlySet<string> spaceIds, FallbackKind fallback)
    {
        foreach (var rule in rules.OrderBy(r => r.Order))
        {
            if (!rule.Enabled) continue;
            if (rule.DestinationKind == DestinationKind.Space && (rule.DestinationValue is null || !spaceIds.Contains(rule.DestinationValue))) continue;
            if (!Matches(rule, address, source)) continue;
            return new RouteDecision(rule.Id, rule.DestinationKind switch
            {
                DestinationKind.Space => RouteKind.Space,
                DestinationKind.Browser => RouteKind.Browser,
                DestinationKind.Profile => RouteKind.Profile,
                _ => RouteKind.MiniWindow,
            }, rule.DestinationKind == DestinationKind.MiniWindow ? null : rule.DestinationValue);
        }
        return new RouteDecision(null, fallback == FallbackKind.ActiveSpace ? RouteKind.ActiveSpace : RouteKind.MiniWindow, null);
    }

    public static RouteDecision Route(string address, SourceApp? source, LifeboatDocument document) =>
        Route(address, source, document.Rules, document.Spaces.Select(s => s.Id).ToHashSet(StringComparer.Ordinal), document.RoutingFallback.Kind);

    /// <summary>Whether one rule's source-app part and address part both match.</summary>
    public static bool Matches(Rule rule, string address, SourceApp? source)
    {
        var hasSource = !string.IsNullOrEmpty(rule.SourceApp);
        if (hasSource)
        {
            if (source is null) return false;
            var matchesSource =
                (!string.IsNullOrEmpty(source.Identifier) && string.Equals(source.Identifier, rule.SourceApp, StringComparison.OrdinalIgnoreCase)) ||
                (!string.IsNullOrEmpty(source.DisplayName) && string.Equals(source.DisplayName, rule.SourceApp, StringComparison.OrdinalIgnoreCase));
            if (!matchesSource) return false;
        }
        if (rule.MatchValue.Length == 0) return hasSource;

        var value = rule.MatchValue;
        switch (rule.MatchType)
        {
            case MatchType.Contains:
                return address.Contains(value, StringComparison.OrdinalIgnoreCase);

            case MatchType.StartsWith:
                if (value.Contains("://", StringComparison.Ordinal)) return address.StartsWith(value, StringComparison.OrdinalIgnoreCase);
                return StripSchemeAndWww(address).StartsWith(StripWww(value), StringComparison.OrdinalIgnoreCase);

            case MatchType.HostIs:
            {
                var host = Address.Host(address);
                return host is not null && string.Equals(StripWww(host), StripWww(value), StringComparison.OrdinalIgnoreCase);
            }

            case MatchType.HostEndsWith:
            {
                var host = Address.Host(address);
                if (host is null) return false;
                var suffix = value.StartsWith('.') ? value[1..] : value;
                if (suffix.Length == 0) return false;
                return string.Equals(host, suffix, StringComparison.OrdinalIgnoreCase) ||
                       host.EndsWith("." + suffix, StringComparison.OrdinalIgnoreCase);
            }

            case MatchType.Regex:
            {
                var pattern = Compile(value);
                if (pattern is null) return false;
                try
                {
                    return pattern.IsMatch(address);
                }
                catch (RegexMatchTimeoutException)
                {
                    return false;
                }
            }

            default:
                return false;
        }
    }

    /// <summary>True when a regular expression compiles. A pattern that does not is flagged in settings and never matches.</summary>
    public static bool IsValidPattern(string pattern) => Compile(pattern) is not null;

    /// <summary>What settings should flag about a rule, or null when it is in order.</summary>
    public static RuleProblem? Diagnose(Rule rule, IReadOnlySet<string> spaceIds, Func<string, bool>? isBrowserInstalled = null)
    {
        if (rule.MatchValue.Length == 0 && string.IsNullOrEmpty(rule.SourceApp)) return RuleProblem.Empty;
        if (rule.MatchType == MatchType.Regex && rule.MatchValue.Length > 0 && !IsValidPattern(rule.MatchValue)) return RuleProblem.InvalidPattern;
        switch (rule.DestinationKind)
        {
            case DestinationKind.Space when rule.DestinationValue is null || !spaceIds.Contains(rule.DestinationValue):
                return RuleProblem.SpaceMissing;
            case DestinationKind.Browser when rule.DestinationValue is { } browser && isBrowserInstalled is not null && !isBrowserInstalled(browser):
                return RuleProblem.BrowserNotInstalled;
            case DestinationKind.Profile:
                var target = new RouteDecision(rule.Id, RouteKind.Profile, rule.DestinationValue).ProfileTarget;
                if (target is null) return RuleProblem.BrowserNotInstalled;
                if (new Drivers.BrowserId(target.Value.Browser).IsSafari) return RuleProblem.SafariProfile;
                if (isBrowserInstalled is not null && !isBrowserInstalled(target.Value.Browser)) return RuleProblem.BrowserNotInstalled;
                break;
        }
        return null;
    }

    private static Regex? Compile(string pattern)
    {
        lock (Patterns)
        {
            if (Patterns.TryGetValue(pattern, out var cached)) return cached;
            Regex? compiled;
            try
            {
                compiled = new Regex(pattern, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant, MatchTimeout);
            }
            catch (ArgumentException)
            {
                compiled = null;
            }
            if (Patterns.Count > 512) Patterns.Clear();
            return Patterns[pattern] = compiled;
        }
    }

    private static string StripWww(string text) =>
        text.StartsWith("www.", StringComparison.OrdinalIgnoreCase) ? text[4..] : text;

    private static string StripSchemeAndWww(string address)
    {
        var index = address.IndexOf("://", StringComparison.Ordinal);
        return StripWww(index >= 0 ? address[(index + 3)..] : address);
    }
}
