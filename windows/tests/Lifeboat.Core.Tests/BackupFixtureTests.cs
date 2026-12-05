using System.Text.Json;
using System.Text.Json.Nodes;
using Lifeboat.Core.Backup;
using Lifeboat.Core.Model;
using Lifeboat.Core.Store;

namespace Lifeboat.Tests;

/// <summary>Every file in shared/fixtures/backup, against expected-results.json and the Merge trio (F9).</summary>
public class BackupFixtureTests
{
    public static TheoryData<string> BackupFiles()
    {
        var data = new TheoryData<string>();
        foreach (var file in Fixtures.Files("backup", "*.lifeboat.json")) data.Add(file);
        return data;
    }

    private static JsonObject Expectation(string file) =>
        Fixtures.Json("backup", "expected-results.json")["files"]!.AsArray().Select(n => n!.AsObject()).Single(f => f["file"]!.GetValue<string>() == file);

    [Fact]
    public void Every_backup_file_in_the_folder_has_a_verdict_and_every_verdict_has_a_file()
    {
        var listed = Fixtures.Json("backup", "expected-results.json")["files"]!.AsArray().Select(f => f!["file"]!.GetValue<string>()).Order(StringComparer.Ordinal);
        Assert.Equal(Fixtures.Files("backup", "*.lifeboat.json"), listed);
    }

    [Theory, MemberData(nameof(BackupFiles))]
    public void The_reader_gives_the_expected_verdict(string file)
    {
        var expected = Expectation(file);
        var result = BackupReader.Default.Read(Fixtures.Bytes("backup", file));

        if (expected["result"]!.GetValue<string>() == "refused")
        {
            Assert.False(result.IsOk);
            var reason = expected["reason"]!.GetValue<string>();
            Assert.Equal(reason, JsonNamingPolicy.CamelCase.ConvertName(result.Reason!.Value.ToString()));
            Assert.Null(result.Document);
            Assert.False(string.IsNullOrWhiteSpace(result.Message));
            return;
        }

        Assert.True(result.IsOk, result.Detail);
        var counts = expected["counts"]!.AsObject();
        var actual = result.Counts!;
        Assert.Equal(counts["spaces"]!.GetValue<int>(), actual.Spaces);
        Assert.Equal(counts["favorites"]!.GetValue<int>(), actual.Favorites);
        Assert.Equal(counts["pins"]!.GetValue<int>(), actual.Pins);
        Assert.Equal(counts["folders"]!.GetValue<int>(), actual.Folders);
        Assert.Equal(counts["splitPairs"]!.GetValue<int>(), actual.SplitPairs);
        Assert.Equal(counts["rules"]!.GetValue<int>(), actual.Rules);
        Assert.Equal(counts["boosts"]!.GetValue<int>(), actual.Boosts);
        Assert.Equal(counts["archive"]!.GetValue<int>(), actual.Archive);
        Assert.Equal(counts["tombstones"]!.GetValue<int>(), actual.Tombstones);
        Assert.Equal(expected["javascriptTurnedOff"]!.AsArray().Select(n => n!.GetValue<string>()), result.JavascriptTurnedOff);
    }

    [Theory, MemberData(nameof(BackupFiles))]
    public void The_embedded_schema_agrees_with_schemaValid(string file)
    {
        var expected = Expectation(file)["schemaValid"];
        if (expected is null) return; // Not JSON at all.
        using var document = JsonDocument.Parse(Fixtures.Bytes("backup", file));
        var error = JsonSchemaLite.Backup.Validate(document.RootElement);
        Assert.Equal(expected.GetValue<bool>(), error is null);
    }

    [Fact]
    public void A_file_from_a_newer_version_is_refused_with_the_exact_message()
    {
        var message = Fixtures.Json("backup", "expected-results.json")["newerVersionMessage"]!.GetValue<string>();
        var result = BackupReader.Default.Read(Fixtures.Bytes("backup", "newer-version.lifeboat.json"));
        Assert.Equal(BackupRefusal.NewerVersion, result.Reason);
        Assert.Equal(message, result.Message);
        Assert.Equal(BackupReader.NewerVersionMessage, message);
    }

    [Theory, MemberData(nameof(BackupFiles))]
    public void A_file_that_reads_is_written_back_without_loss_including_unknown_properties(string file)
    {
        var result = BackupReader.Default.Read(Fixtures.Bytes("backup", file));
        if (!result.IsOk) return;
        var written = JsonNode.Parse(LifeboatJson.SerializeToUtf8(result.Document!));
        JsonAssert.Same(Fixtures.Json("backup", file), written);
        // And what was written reads again to the same thing.
        var again = BackupReader.Default.Read(LifeboatJson.SerializeToUtf8(result.Document!));
        Assert.True(again.IsOk, again.Detail);
        JsonAssert.Same(written, JsonNode.Parse(LifeboatJson.SerializeToUtf8(again.Document!)));
    }

    [Theory, MemberData(nameof(BackupFiles))]
    public void After_Replace_no_Boost_arrives_with_its_JavaScript_running_and_the_script_text_is_kept(string file)
    {
        var result = BackupReader.Default.Read(Fixtures.Bytes("backup", file));
        if (!result.IsOk) return;
        var plan = BackupMerger.PlanReplace(LifeboatDocument.Empty(DateTimeOffset.UnixEpoch), result.Document!);
        Assert.All(plan.Document.Boosts ?? [], b => Assert.NotEqual(true, b.JavascriptEnabled));
        Assert.Equal(result.JavascriptTurnedOff, plan.Summary.JavascriptTurnedOff);
        foreach (var boost in result.Document!.Boosts ?? [])
            Assert.Equal(boost.Javascript, plan.Document.Boost(boost.Id)!.Javascript);
    }

    [Fact]
    public void A_refused_import_changes_nothing_on_the_device()
    {
        using var world = new World();
        world.AddSpace("Kept", "chrome");
        var before = LifeboatJson.Serialize(world.Session.Document);
        foreach (var file in Fixtures.Files("backup", "*.lifeboat.json"))
        {
            if (Expectation(file)["result"]!.GetValue<string>() != "refused") continue;
            foreach (var merge in new[] { true, false })
            {
                var preview = world.Session.PreviewImport(Fixtures.Bytes("backup", file), merge);
                Assert.False(preview.IsOk);
                Assert.Null(preview.Plan);
                Assert.False(string.IsNullOrWhiteSpace(preview.Message));
            }
        }
        Assert.Equal(before, LifeboatJson.Serialize(world.Session.Document));
    }

    // ---- The Merge trio ----

    private static LifeboatDocument Read(string file)
    {
        var result = BackupReader.Default.Read(Fixtures.Bytes("backup", file));
        Assert.True(result.IsOk, result.Detail);
        return result.Document!;
    }

    private static ImportPlan MergeTrio(out LifeboatDocument device)
    {
        device = BackupMerger.PlanReplace(LifeboatDocument.Empty(DateTimeOffset.UnixEpoch), Read("merge-device.lifeboat.json")).Document;
        return BackupMerger.PlanMerge(device, Read("merge-incoming.lifeboat.json"));
    }

    private static JsonNode? Str(string? value) => value is null ? null : JsonValue.Create(value);

    [Fact]
    public void Merge_gives_exactly_the_Spaces_in_merge_expected()
    {
        var plan = MergeTrio(out var device);
        var expected = Fixtures.Json("backup", "merge.expected.json")["spaces"]!.AsArray();
        var actual = new JsonArray(plan.Document.SpacesInOrder().Select(s => (JsonNode)new JsonObject
        {
            ["deviceId"] = device.Space(s.Id) is not null ? s.Id : null,
            ["name"] = s.Name, ["color"] = s.Color, ["icon"] = Str(s.Icon), ["homeBrowser"] = s.HomeBrowser, ["profile"] = Str(s.Profile),
            ["profileName"] = Str(s.ProfileName),
            ["archivePeriod"] = JsonSerializer.SerializeToNode(s.ArchivePeriod, LifeboatJson.Options),
        }).ToArray());
        JsonAssert.Same(expected, actual);
    }

    [Fact]
    public void Merge_gives_exactly_the_items_in_merge_expected_in_their_final_order()
    {
        var plan = MergeTrio(out var device);
        var document = plan.Document;
        var expected = Fixtures.Json("backup", "merge.expected.json")["items"]!.AsArray();
        var actual = new JsonArray(BackupMerger.InTreeOrder(document).Select(i => (JsonNode)new JsonObject
        {
            ["deviceId"] = device.Item(i.Id) is not null ? i.Id : null,
            ["space"] = Str(document.Space(i.SpaceId)?.Name),
            ["kind"] = JsonSerializer.SerializeToNode(i.Kind, LifeboatJson.Options),
            ["title"] = i.Title, ["customTitle"] = Str(i.CustomTitle), ["url"] = Str(i.Url), ["secondUrl"] = Str(i.SecondUrl),
            ["folderPath"] = new JsonArray(document.FolderPath(i).Select(p => (JsonNode)JsonValue.Create(p)!).ToArray()),
        }).ToArray());
        JsonAssert.Same(expected, actual);
        Assert.Equal(document.Items.Count, expected.Count);
    }

    [Fact]
    public void Merge_gives_exactly_the_rules_Boosts_fallback_and_settings_in_merge_expected()
    {
        var plan = MergeTrio(out var device);
        var document = plan.Document;
        var expected = Fixtures.Json("backup", "merge.expected.json");

        var rules = new JsonArray(document.RulesInOrder().Select(r => (JsonNode)new JsonObject
        {
            ["deviceId"] = device.Rule(r.Id) is not null ? r.Id : null,
            ["matchType"] = JsonSerializer.SerializeToNode(r.MatchType, LifeboatJson.Options),
            ["matchValue"] = r.MatchValue, ["sourceApp"] = Str(r.SourceApp),
            ["destinationKind"] = JsonSerializer.SerializeToNode(r.DestinationKind, LifeboatJson.Options),
            ["destinationSpace"] = r.DestinationKind == DestinationKind.Space ? Str(document.Space(r.DestinationValue)?.Name) : null,
            ["destinationValue"] = r.DestinationKind == DestinationKind.Space ? null : Str(r.DestinationValue),
            ["enabled"] = r.Enabled,
        }).ToArray());
        JsonAssert.Same(expected["rules"], rules);

        var boosts = new JsonArray((document.Boosts ?? []).Select(b => (JsonNode)new JsonObject
        {
            ["deviceId"] = device.Boost(b.Id) is not null ? b.Id : null,
            ["site"] = b.Site, ["enabled"] = b.Enabled, ["tint"] = Str(b.Tint), ["css"] = Str(b.Css),
            ["javascriptEnabled"] = b.JavascriptEnabled ?? false,
        }).ToArray());
        // The expected file writes "" for a Boost with no CSS.
        foreach (var boost in boosts) boost!["css"] ??= "";
        JsonAssert.Same(expected["boosts"], boosts);

        JsonAssert.Same(expected["routingFallback"], LifeboatJson.ToNode(document.RoutingFallback));
        JsonAssert.Same(expected["settings"], document.Settings.Raw.DeepClone());
    }

    [Fact]
    public void Merge_deletes_exactly_the_device_records_named_in_deletedDeviceIds()
    {
        var plan = MergeTrio(out var device);
        var expected = Fixtures.Json("backup", "merge.expected.json")["deletedDeviceIds"]!.AsArray().Select(n => n!.GetValue<string>()).Order();
        Assert.Equal(expected, plan.DeletedDeviceIds.Order());
        foreach (var id in plan.DeletedDeviceIds)
        {
            Assert.Null(plan.Document.Item(id));
            Assert.Null(plan.Document.Rule(id));
        }
        // Everything else the device had is still there under its own id.
        foreach (var item in device.Items.Where(i => !plan.DeletedDeviceIds.Contains(i.Id))) Assert.NotNull(plan.Document.Item(item.Id));
        foreach (var space in device.Spaces) Assert.NotNull(plan.Document.Space(space.Id));
    }

    [Fact]
    public void Merging_the_same_file_twice_changes_nothing_the_second_time()
    {
        var plan = MergeTrio(out _);
        var again = BackupMerger.PlanMerge(plan.Document, Read("merge-incoming.lifeboat.json"));
        Assert.True(again.Summary.ChangesNothing, LifeboatJson.Serialize(again.Summary));
        Assert.Equal(plan.Document.Items.Count, again.Document.Items.Count);
        Assert.Equal(plan.Document.Spaces.Count, again.Document.Spaces.Count);
        Assert.Equal(plan.Document.Rules.Count, again.Document.Rules.Count);
    }

    [Fact]
    public void The_merged_document_is_itself_a_valid_backup_file()
    {
        var plan = MergeTrio(out _);
        var bytes = BackupExporter.ToBytes(BackupExporter.Build(plan.Document, DateTimeOffset.UtcNow));
        var read = BackupReader.Default.Read(bytes);
        Assert.True(read.IsOk, read.Detail);
    }

    // ---- Versions and upgrades ----

    [Fact]
    public void A_file_from_an_older_version_is_upgraded_step_by_step_through_the_migration_pipeline()
    {
        // A reader for a future version 3, with the two upgrades that lead to it.
        var steps = new List<int>();
        var reader = new BackupReader(3, new Dictionary<int, Func<JsonObject, JsonObject>>
        {
            [1] = document =>
            {
                steps.Add(1);
                foreach (var space in document["spaces"]!.AsArray()) space!["name"] = space["name"]!.GetValue<string>() + " (v2)";
                return document;
            },
            [2] = document =>
            {
                steps.Add(2);
                document["upgradedBy"] = "test";
                return document;
            },
        }, JsonSchemaLite.Backup);

        var result = reader.Read(Fixtures.Bytes("backup", "valid-v1.lifeboat.json"));
        Assert.True(result.IsOk, result.Detail);
        Assert.Equal([1, 2], steps);
        Assert.Equal(1, result.FileVersion);
        Assert.Equal(3, result.Document!.Version);
        Assert.All(result.Document.Spaces, s => Assert.EndsWith(" (v2)", s.Name));
        Assert.True(result.Document.Extra!.ContainsKey("upgradedBy"));
    }

    [Fact]
    public void An_older_file_with_no_upgrade_step_is_refused_rather_than_guessed_at()
    {
        var reader = new BackupReader(2, new Dictionary<int, Func<JsonObject, JsonObject>>(), JsonSchemaLite.Backup);
        var result = reader.Read(Fixtures.Bytes("backup", "valid-v1.lifeboat.json"));
        Assert.Equal(BackupRefusal.WrongShape, result.Reason);
    }

    // ---- Export ----

    [Fact]
    public void Export_writes_Spaces_items_rules_and_settings_and_the_archive_only_on_request()
    {
        using var world = new World();
        world.Store.Replace(BackupMerger.PlanReplace(world.Session.Document, Read("valid-v1.lifeboat.json")).Document);
        world.Archive.Add(new ArchiveEntry { Id = LifeboatJson.NewId(), Title = "Old", Url = "https://example.com/old", ClosedAt = world.Clock.GetUtcNow(), Reason = ArchiveReason.Manual });

        var without = BackupReader.Default.Read(world.Session.ExportBackupBytes());
        Assert.True(without.IsOk, without.Detail);
        Assert.Null(without.Document!.Archive);
        Assert.Equal(4, without.Counts!.Spaces);
        Assert.Equal(7, without.Counts.Rules);
        Assert.Equal("windows", without.Document.App!.Product);
        Assert.Equal(world.Clock.GetUtcNow(), without.Document.ExportedAt);
        JsonAssert.Same(world.Session.Document.Settings.Raw.DeepClone(), without.Document.Settings.Raw.DeepClone());

        var with = BackupReader.Default.Read(world.Session.ExportBackupBytes(includeArchive: true));
        Assert.Equal(1, with.Counts!.Archive);

        var bytes = world.Session.ExportBackupBytes();
        Assert.False(bytes.AsSpan().StartsWith(System.Text.Encoding.UTF8.Preamble), "no byte-order mark");
    }

    [Fact]
    public void The_automatic_daily_backup_writes_one_file_a_day_and_keeps_the_last_seven()
    {
        using var world = new World();
        world.AddSpace("Work", "chrome");
        var backups = world.Session.DailyBackups;
        var written = new List<string>();
        for (var day = 0; day < 10; day++)
        {
            var first = backups.RunIfDue(world.Session.Document);
            Assert.NotNull(first);
            written.Add(Path.GetFileName(first));
            Assert.Null(backups.RunIfDue(world.Session.Document)); // Once a day only.
            world.Clock.Advance(TimeSpan.FromHours(5));
            Assert.Null(backups.RunIfDue(world.Session.Document));
            world.Clock.Advance(TimeSpan.FromHours(19));
        }
        var kept = backups.Files().Select(Path.GetFileName).ToList();
        Assert.Equal(DailyBackups.Kept, kept.Count);
        Assert.Equal(written.TakeLast(7).Order(), kept.Order());
        Assert.All(backups.Files(), f => Assert.True(BackupReader.Default.Read(File.ReadAllBytes(f)).IsOk));
        Assert.All(kept, name => Assert.Matches(@"^Lifeboat-\d{4}-\d{2}-\d{2}\.lifeboat\.json$", name!));
    }

    [Fact]
    public async Task Maintenance_writes_the_daily_backup_and_not_when_the_backup_feature_is_off()
    {
        using var world = new World();
        world.AddSpace("Work", "chrome");
        var report = await world.Session.RunMaintenanceAsync();
        Assert.NotNull(report.DailyBackupWritten);
        world.Clock.Advance(TimeSpan.FromDays(1));
        world.Session.SetModuleEnabled(Modules.Backup, false);
        Assert.Null((await world.Session.RunMaintenanceAsync()).DailyBackupWritten);
    }
}
