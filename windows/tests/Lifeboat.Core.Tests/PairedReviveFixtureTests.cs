using System.Text;
using System.Text.Json.Nodes;
using Lifeboat.Core.Backup;
using Lifeboat.Core.Model;

namespace Lifeboat.Tests;

/// <summary>
/// Every case of shared/fixtures/backup/paired-revive.json: one side deleted a Space and the other
/// later changed something in it. A child changed after the Space's tombstone brings the Space back
/// (in both directions), stamped with that child's time, and the Space's tombstone goes; children
/// older than the tombstone go with it and are tombstoned (pairing-protocol.md, Data).
/// </summary>
public class PairedReviveFixtureTests
{
    private static readonly JsonArray Cases = Fixtures.Json("backup", "paired-revive.json")["cases"]!.AsArray();

    public static TheoryData<string> Names()
    {
        var data = new TheoryData<string>();
        foreach (var c in Cases) data.Add(c!["name"]!.GetValue<string>());
        return data;
    }

    private static LifeboatDocument Read(JsonNode node)
    {
        var result = BackupReader.Default.Read(Encoding.UTF8.GetBytes(node.ToJsonString()));
        Assert.True(result.IsOk, result.Detail);
        return result.Document!;
    }

    private static List<string> Ids(JsonNode? list) => list!.AsArray().Select(n => n!.GetValue<string>()).ToList();

    [Fact]
    public void The_fixture_has_the_cases_this_suite_expects() => Assert.True(Cases.Count >= 5);

    [Theory, MemberData(nameof(Names))]
    public void A_paired_merge_keeps_and_deletes_exactly_what_the_case_says(string name)
    {
        var testCase = Cases.Single(c => c!["name"]!.GetValue<string>() == name)!.AsObject();
        var plan = BackupMerger.PlanMerge(Read(testCase["device"]!), Read(testCase["incoming"]!), MergeMode.PairedSync);
        var document = plan.Document;
        var expect = testCase["expect"]!.AsObject();

        Assert.Equal(Ids(expect["spaces"]).Order(StringComparer.Ordinal), document.Spaces.Select(s => s.Id).Order(StringComparer.Ordinal));
        Assert.Equal(Ids(expect["items"]).Order(StringComparer.Ordinal), document.Items.Select(i => i.Id).Order(StringComparer.Ordinal));
        var tombstoned = (document.Tombstones ?? []).Select(t => t.Id).ToHashSet(StringComparer.Ordinal);
        foreach (var id in Ids(expect["tombstones"])) Assert.Contains(id, tombstoned);
        foreach (var id in Ids(expect["spaces"])) Assert.DoesNotContain(id, tombstoned);
        if (expect["spaceUpdatedAt"] is { } stamp)
        {
            var space = Assert.Single(document.Spaces);
            Assert.Equal(DateTimeOffset.Parse(stamp.GetValue<string>(), System.Globalization.CultureInfo.InvariantCulture), space.UpdatedAt);
        }
        // Every item left points at a Space and a parent that exist.
        foreach (var item in document.Items.Where(i => i.SpaceId is not null))
        {
            Assert.NotNull(document.Space(item.SpaceId));
            if (item.ParentId is not null) Assert.NotNull(document.Item(item.ParentId));
        }
    }

    [Fact]
    public void A_revived_Space_is_reported_and_not_counted_as_deleted()
    {
        var testCase = Cases.First(c => c!["name"]!.GetValue<string>().StartsWith("tombstone in the file; a pin", StringComparison.Ordinal))!;
        var plan = BackupMerger.PlanMerge(Read(testCase["device"]!), Read(testCase["incoming"]!), MergeMode.PairedSync);
        var space = Assert.Single(plan.Document.Spaces);
        Assert.Equal([space.Id], plan.RevivedSpaceIds);
        Assert.Empty(plan.DeletedSpaces);
        Assert.DoesNotContain(space.Id, plan.DeletedDeviceIds);
    }

    [Fact]
    public void A_Space_kept_out_by_this_device_that_comes_back_takes_only_the_newer_child_and_tombstones_the_older()
    {
        // Built from case 2 (tombstone on the device, newer pin incoming) plus an older pin beside it.
        var testCase = Cases.First(c => c!["name"]!.GetValue<string>().StartsWith("tombstone on the device; the incoming pin", StringComparison.Ordinal))!;
        var incoming = testCase["incoming"]!.DeepClone();
        var older = incoming["items"]![0]!.DeepClone();
        older["id"] = "eeeeeeee-0002-4000-8000-0000000000ff";
        older["url"] = "https://older.example.com/";
        older["updatedAt"] = "2026-12-01T00:20:00Z";
        incoming["items"]!.AsArray().Add(older);

        var plan = BackupMerger.PlanMerge(Read(testCase["device"]!), Read(incoming), MergeMode.PairedSync);
        Assert.Equal(["eeeeeeee-0002-4000-8000-000000000001"], plan.Document.Items.Select(i => i.Id));
        Assert.Contains("eeeeeeee-0002-4000-8000-0000000000ff", (plan.Document.Tombstones ?? []).Select(t => t.Id));
        Assert.Equal(["eeeeeeee-0001-4000-8000-000000000001"], plan.RevivedSpaceIds);
    }
}
