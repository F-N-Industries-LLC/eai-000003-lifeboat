using System.Text.Json;
using System.Text.Json.Nodes;
using Lifeboat.Core.Model;
using Lifeboat.Core.Routing;

namespace Lifeboat.Tests;

/// <summary>Every case in shared/fixtures/routing/routing-table.json (F6).</summary>
public class RoutingFixtureTests
{
    private static readonly JsonObject Table = Fixtures.Json("routing", "routing-table.json").AsObject();

    private static List<Rule> Rules() => Table["rules"]!.AsArray().Select(r => LifeboatJson.Deserialize<Rule>(r!)).ToList();
    private static HashSet<string> SpaceIds() => Table["spaces"]!.AsArray().Select(s => s!["id"]!.GetValue<string>()).ToHashSet();

    public static TheoryData<string> Cases(string list)
    {
        var data = new TheoryData<string>();
        foreach (var c in Table[list]!.AsArray()) data.Add(c!["name"]!.GetValue<string>());
        return data;
    }

    public static TheoryData<string> RuleCases() => Cases("cases");
    public static TheoryData<string> FallbackCases() => Cases("fallbackCases");

    private static void Check(JsonObject testCase, RoutingFallback fallback)
    {
        var decision = Router.Route(
            testCase["url"]!.GetValue<string>(), SourceApp.FromSingle(testCase["sourceApp"]?.GetValue<string>()), Rules(), SpaceIds(), fallback.Kind);
        var expect = testCase["expect"]!.AsObject();
        Assert.Equal(expect["ruleId"]?.GetValue<string>(), decision.RuleId);
        Assert.Equal(expect["kind"]!.GetValue<string>(), JsonNamingPolicy.CamelCase.ConvertName(decision.Kind.ToString()));
        Assert.Equal(expect["value"]?.GetValue<string>(), decision.Value);
    }

    [Fact]
    public void The_table_has_the_cases_this_suite_expects()
    {
        Assert.Equal(26, Table["cases"]!.AsArray().Count);
        Assert.Single(Table["fallbackCases"]!.AsArray());
        Assert.Equal(12, Table["rules"]!.AsArray().Count);
    }

    [Theory, MemberData(nameof(RuleCases))]
    public void The_router_decides_the_case_as_the_table_says(string name)
    {
        var testCase = Table["cases"]!.AsArray().Select(c => c!.AsObject()).Single(c => c["name"]!.GetValue<string>() == name);
        Check(testCase, LifeboatJson.Deserialize<RoutingFallback>(Table["fallback"]!));
    }

    [Theory, MemberData(nameof(FallbackCases))]
    public void The_router_decides_the_fallback_case_as_the_table_says(string name)
    {
        var testCase = Table["fallbackCases"]!.AsArray().Select(c => c!.AsObject()).Single(c => c["name"]!.GetValue<string>() == name);
        Check(testCase, LifeboatJson.Deserialize<RoutingFallback>(testCase["fallback"]!));
    }

    [Fact]
    public void The_source_app_matches_by_identifier_or_by_display_name_without_case()
    {
        var rule = new Rule { Id = "r", MatchType = MatchType.Contains, MatchValue = "", SourceApp = "Slack.exe", DestinationKind = DestinationKind.MiniWindow };
        Assert.True(Router.Matches(rule, "https://example.com/", new SourceApp("slack.exe", "Slack")));
        rule.SourceApp = "slack";
        Assert.True(Router.Matches(rule, "https://example.com/", new SourceApp("slack.exe", "Slack")));
        Assert.False(Router.Matches(rule, "https://example.com/", new SourceApp("teams.exe", "Microsoft Teams")));
        Assert.False(Router.Matches(rule, "https://example.com/", null));
    }

    [Fact]
    public void A_regular_expression_that_cannot_be_compiled_never_matches_and_is_reported()
    {
        var rule = new Rule { Id = "r", MatchType = MatchType.Regex, MatchValue = "([unclosed", DestinationKind = DestinationKind.MiniWindow };
        Assert.False(Router.Matches(rule, "https://example.com/([unclosed", null));
        Assert.False(Router.IsValidPattern("([unclosed"));
        Assert.True(Router.IsValidPattern(@"^https://[a-z]+\.example\.com/"));
        Assert.NotNull(Router.Diagnose(rule, new HashSet<string>()));
    }

    [Fact]
    public void A_rule_whose_Space_is_gone_or_whose_browser_is_missing_is_diagnosed()
    {
        var toSpace = new Rule { Id = "a", MatchType = MatchType.HostIs, MatchValue = "example.com", DestinationKind = DestinationKind.Space, DestinationValue = "gone" };
        Assert.NotNull(Router.Diagnose(toSpace, new HashSet<string> { "here" }));
        toSpace.DestinationValue = "here";
        Assert.Null(Router.Diagnose(toSpace, new HashSet<string> { "here" }));
        var toBrowser = new Rule { Id = "b", MatchType = MatchType.HostIs, MatchValue = "example.com", DestinationKind = DestinationKind.Browser, DestinationValue = "safari" };
        Assert.NotNull(Router.Diagnose(toBrowser, new HashSet<string>(), id => id != "safari"));
        Assert.Null(Router.Diagnose(toBrowser, new HashSet<string>(), _ => true));
    }

    [Theory]
    [InlineData("mailto:someone@example.com")]
    [InlineData("news:comp.example.com")]
    [InlineData("example.com/no-scheme")]
    public void An_address_without_an_authority_has_no_host_and_never_matches_a_host_rule(string address)
    {
        // Found by shared/integration: .NET reads a host out of a mail link, the Mac app and the extension do not.
        Assert.Null(Address.Host(address));
        foreach (var type in new[] { MatchType.HostIs, MatchType.HostEndsWith })
        {
            var rule = new Rule { Id = "h", MatchType = type, MatchValue = "example.com", DestinationKind = DestinationKind.MiniWindow };
            Assert.False(Router.Matches(rule, address, null));
        }
        Assert.Equal("example.com", Address.Host("https://user:pw@Example.com:8080/x"));
    }
}
