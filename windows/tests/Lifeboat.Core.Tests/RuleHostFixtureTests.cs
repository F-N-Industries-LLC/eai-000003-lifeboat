using System.Text.Json.Nodes;
using Lifeboat.Core.Model;
using Lifeboat.Core.Routing;
using Lifeboat.Core.Sidebar;

namespace Lifeboat.Tests;

/// <summary>
/// Every row of shared/fixtures/routing/rule-hosts.json: what a host typed into a hostIs or
/// hostEndsWith rule is saved as, and which addresses a saved (or an earlier version's stored) value
/// matches. Hosts are compared in ASCII form, lowercased, without user info or a port (routing rules 5 and 9).
/// </summary>
public class RuleHostFixtureTests
{
    private static readonly JsonObject Table = Fixtures.Json("routing", "rule-hosts.json").AsObject();

    private static IEnumerable<JsonObject> Rows(string list) => Table[list]!.AsArray().Select(r => r!.AsObject());

    private static string S(JsonObject row, string key) => row[key]!.GetValue<string>();

    public static TheoryData<int> Indexes(string list)
    {
        var data = new TheoryData<int>();
        for (var i = 0; i < Table[list]!.AsArray().Count; i++) data.Add(i);
        return data;
    }

    public static TheoryData<int> NormalizeRows() => Indexes("normalize");
    public static TheoryData<int> MatchRows() => Indexes("matches");
    public static TheoryData<int> StoredRows() => Indexes("stored");

    private static bool Routes(string matchType, string value, string url)
    {
        var rule = new Rule
        {
            Id = "rule",
            MatchType = LifeboatJson.Deserialize<MatchType>(JsonValue.Create(matchType)!),
            MatchValue = value,
            DestinationKind = DestinationKind.Space,
            DestinationValue = "work",
            Order = 1,
        };
        return Router.Route(url, null, [rule], new HashSet<string> { "work" }, FallbackKind.MiniWindow).RuleId == "rule";
    }

    [Fact]
    public void The_fixture_has_the_rows_this_suite_expects()
    {
        Assert.True(Table["normalize"]!.AsArray().Count >= 13);
        Assert.True(Table["matches"]!.AsArray().Count >= 19);
        Assert.True(Table["stored"]!.AsArray().Count >= 8);
    }

    [Theory, MemberData(nameof(NormalizeRows))]
    public void A_typed_host_is_saved_as_the_fixture_says(int index)
    {
        var row = Rows("normalize").ElementAt(index);
        Assert.Equal(S(row, "saved"), RuleEditing.NormalizeHost(S(row, "input")));
    }

    [Theory, MemberData(nameof(MatchRows))]
    public void A_saved_host_rule_matches_as_the_fixture_says(int index)
    {
        var row = Rows("matches").ElementAt(index);
        var saved = RuleEditing.NormalizeHost(S(row, "typed"));
        Assert.True(row["expect"]!.GetValue<bool>() == Routes(S(row, "matchType"), saved, S(row, "url")),
            $"{S(row, "matchType")} '{S(row, "typed")}' (saved '{saved}') on {S(row, "url")}");
    }

    [Theory, MemberData(nameof(StoredRows))]
    public void A_value_stored_by_an_earlier_version_matches_as_the_fixture_says(int index)
    {
        var row = Rows("stored").ElementAt(index);
        Assert.True(row["expect"]!.GetValue<bool>() == Routes(S(row, "matchType"), S(row, "value"), S(row, "url")),
            $"{S(row, "matchType")} stored '{S(row, "value")}' on {S(row, "url")}");
    }

    [Theory]
    [InlineData("https://café.example/path", "xn--caf-dma.example")]
    [InlineData("https://[::1]:8080/", "[::1]")]
    [InlineData("http://[2001:DB8::1]/", "[2001:db8::1]")]
    [InlineData("ftp://www.example.com/j/1", "www.example.com")]
    [InlineData("chrome-extension://abcdef/page.html", "abcdef")]
    [InlineData("https://user:pw@Example.com:8080/x", "example.com")]
    [InlineData("https://example.com./", "example.com.")]
    public void The_routing_host_of_an_address_is_its_ASCII_form(string address, string host)
    {
        Assert.Equal(host, Address.RoutingHost(address));
    }

    [Theory]
    [InlineData("mailto:someone@example.com")]
    [InlineData("https://[::1/")]
    [InlineData("https://[fe80::1%25en0]/")]
    [InlineData("https://exa mple.com/")]
    [InlineData("https://exa<mple.com/")]
    [InlineData("https:///path")]
    [InlineData("https://:8080/")]
    public void An_address_whose_host_cannot_be_read_has_no_routing_host(string address)
    {
        Assert.Null(Address.RoutingHost(address));
    }

    [Theory]
    [InlineData("café.example", "xn--caf-dma.example")]
    [InlineData("CAFÉ.example", "xn--caf-dma.example")]
    [InlineData("Example.COM.", "example.com.")]
    [InlineData("[2001:DB8::1]", "[2001:db8::1]")]
    [InlineData("例え.テスト", "xn--r8jz45g.xn--zckzah")]
    [InlineData("café.example.", "xn--caf-dma.example.")]
    public void The_ASCII_form_of_a_host_is_IDNA_ToASCII_lowercased(string host, string ascii)
    {
        Assert.Equal(ascii, Address.AsciiHost(host));
    }
}
