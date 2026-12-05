using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Lifeboat.Core.Model;
using Lifeboat.Core.Routing;

namespace Lifeboat.Tests;

/// <summary>
/// Review finding 25. Every row of shared/fixtures/routing/regex-portability.json: a regex rule
/// whose pattern uses \w, \W, \d, \D, \b or \B gets a warning (routing rule 5); the warning never
/// stops the rule from being saved or from matching.
/// </summary>
public class RegexPortabilityFixtureTests
{
    private static readonly JsonArray Patterns = Fixtures.Json("routing", "regex-portability.json")["patterns"]!.AsArray();

    public static TheoryData<string, bool> Rows()
    {
        var data = new TheoryData<string, bool>();
        foreach (var row in Patterns) data.Add(row!["pattern"]!.GetValue<string>(), row["warn"]!.GetValue<bool>());
        return data;
    }

    private static Rule RegexRule(string pattern, MatchType type = MatchType.Regex) => new()
    {
        Id = "r", MatchType = type, MatchValue = pattern, DestinationKind = DestinationKind.Space, DestinationValue = "work", Order = 1,
    };

    [Fact]
    public void The_fixture_has_the_rows_this_suite_expects() => Assert.True(Patterns.Count >= 12);

    [Theory, MemberData(nameof(Rows))]
    public void A_regex_rule_gets_the_portability_warning_as_the_fixture_says(string pattern, bool warn)
    {
        Assert.Equal(warn, Router.UsesUnicodeSensitiveClass(pattern));
        var rule = RegexRule(pattern);
        Assert.Equal(warn ? RuleProblem.UnportablePattern : null, Router.Diagnose(rule, new HashSet<string> { "work" }));
        Assert.True(Router.IsValidPattern(pattern));
        // A warning only: the rule matches exactly as its pattern does.
        foreach (var address in new[] { "https://jira.example/browse/A-12", "http://café.example/acme/repo", "https://example.com/issues?q=1", @"https://x.example/a\1" })
        {
            var expected = new Regex(pattern, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant).IsMatch(address);
            Assert.Equal(expected, Router.Route(address, null, [rule], new HashSet<string> { "work" }, FallbackKind.MiniWindow).RuleId == "r");
        }
    }

    [Fact]
    public void Only_a_regex_rule_is_read_as_a_pattern()
    {
        Assert.Null(Router.Diagnose(RegexRule(@"\d", MatchType.Contains), new HashSet<string> { "work" }));
    }

    [Fact]
    public void A_more_serious_problem_is_reported_before_the_warning()
    {
        Assert.Equal(RuleProblem.SpaceMissing, Router.Diagnose(RegexRule(@"\d+"), new HashSet<string>()));
        Assert.Equal(RuleProblem.InvalidPattern, Router.Diagnose(RegexRule(@"(\d+"), new HashSet<string> { "work" }));
    }
}
