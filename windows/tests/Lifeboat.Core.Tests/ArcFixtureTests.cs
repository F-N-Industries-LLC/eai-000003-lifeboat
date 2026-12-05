using System.Text.Json;
using System.Text.Json.Nodes;
using Lifeboat.Core.ArcImport;
using Lifeboat.Core.Import;
using Lifeboat.Core.Model;
using Lifeboat.Drivers;

namespace Lifeboat.Tests;

/// <summary>Every sample in shared/fixtures/arc against its expected file, and the F2 acceptance scenarios.</summary>
public class ArcFixtureTests
{
    public static TheoryData<string> Samples()
    {
        var data = new TheoryData<string>();
        foreach (var file in Fixtures.Files("arc", "*.json").Where(f => !f.EndsWith(".expected.json", StringComparison.Ordinal)))
            data.Add(Path.GetFileNameWithoutExtension(file));
        return data;
    }

    private static ArcParseOutcome Parse(string sample)
    {
        var expected = Fixtures.Json("arc", sample + ".expected.json");
        var boosts = expected["boostsFolder"]?.GetValue<string>();
        return ArcImporter.Parse(Fixtures.Bytes("arc", sample + ".json"), boosts is null ? null : Fixtures.Path_("arc", boosts));
    }

    private static JsonArray Rows(IEnumerable<ImportRow> rows) => ImportJson.Rows(rows, withSpace: true, withId: true);

    private static IReadOnlyList<ImportRow> RowsOf(LifeboatDocument document) => ImportRow.FromDocument(document, SourceIds.Arc);

    private static JsonObject Counts(ImportCounts c) => new()
    {
        ["spaces"] = c.Spaces, ["folders"] = c.Folders, ["pinnedTabs"] = c.PinnedTabs, ["favorites"] = c.Favorites,
    };

    private static JsonObject Skipped(ArcSkipped s) => new()
    {
        ["unpinnedTabs"] = s.UnpinnedTabs, ["easels"] = s.Easels, ["boosts"] = s.Boosts, ["splitViews"] = s.SplitViews,
        ["duplicates"] = s.Duplicates, ["orphans"] = s.Orphans, ["other"] = s.Other,
    };

    /// <summary>The Spaces in the shape of the expected file. Icons are compared with U+FE0F removed (X1 item 8).</summary>
    private static JsonArray Spaces(IEnumerable<ArcSpaceInfo> spaces) => new(spaces.Select(s => (JsonNode)new JsonObject
    {
        ["name"] = s.Name, ["color"] = s.Color, ["icon"] = Emoji.Comparable(s.Icon) is { } icon ? JsonValue.Create(icon) : null,
        ["arcProfile"] = s.ArcProfile, ["arcId"] = s.ArcId is null ? null : JsonValue.Create(s.ArcId),
        ["note"] = s.Note is null ? null : JsonValue.Create(s.Note),
    }).ToArray());

    [Fact]
    public void Every_sample_has_an_expected_file()
    {
        var samples = Fixtures.Files("arc", "*.json").Where(f => !f.EndsWith(".expected.json", StringComparison.Ordinal)).ToList();
        Assert.Equal(24, samples.Count);
        Assert.All(samples, s => Assert.True(File.Exists(Fixtures.Path_("arc", Path.GetFileNameWithoutExtension(s) + ".expected.json")), s));
    }

    [Theory, MemberData(nameof(Samples))]
    public void Importing_the_sample_gives_exactly_its_expected_file(string sample)
    {
        var expected = Fixtures.Json("arc", sample + ".expected.json").AsObject();
        var outcome = Parse(sample);

        if (expected["error"] is JsonObject error)
        {
            Assert.False(outcome.IsOk);
            Assert.Equal(error["part"]!.GetValue<string>(), outcome.RefusedPart!.Value.ToString().ToLowerInvariant());
            Assert.Contains("Nothing was changed", outcome.Message);
            return;
        }

        Assert.True(outcome.IsOk, outcome.Message);
        var result = outcome.Sidebar!.Resolve();
        JsonAssert.Same(expected["counts"], Counts(result.Counts));
        JsonAssert.Same(expected["skipped"], Skipped(result.Skipped));
        JsonAssert.Same(expected["spaces"], Spaces(result.Spaces));
        JsonAssert.Same(expected["items"], Rows(result.Items));
        // Every key of the expected file was compared: nothing in it is beyond what the importer reports.
        Assert.Equal(["boostsFolder", "counts", "description", "items", "skipped", "spaces"], expected.Select(p => p.Key).Order(StringComparer.Ordinal));
    }

    [Theory, MemberData(nameof(Samples))]
    public void Applying_the_sample_to_an_empty_Lifeboat_puts_exactly_its_expected_items_in_the_sidebar_and_opens_no_tabs(string sample)
    {
        var expected = Fixtures.Json("arc", sample + ".expected.json").AsObject();
        var outcome = Parse(sample);
        var chrome = FakeBrowserDriver.Chrome();
        using var world = new World(chrome);
        var before = LifeboatJson.Serialize(world.Session.Document);

        if (!outcome.IsOk)
        {
            // A failed import changes nothing (F2 requirement 9): there is no plan to apply.
            Assert.Equal(before, LifeboatJson.Serialize(world.Session.Document));
            return;
        }

        chrome.ResetCalls();
        var plan = world.Session.PlanArcImport(outcome.Sidebar!);
        Assert.Equal(before, LifeboatJson.Serialize(world.Session.Document)); // Planning changes nothing.
        world.Session.ApplyArcImport(plan);

        JsonAssert.Same(expected["items"], Rows(RowsOf(world.Session.Document)));
        Assert.Equal(expected["spaces"]!.AsArray().Select(s => s!["name"]!.GetValue<string>()), world.Session.Document.SpacesInOrder().Select(s => s.Name));
        Assert.DoesNotContain(chrome.Calls, c => c is FakeBrowserDriver.Call.Open);
        Assert.Empty(world.Session.Tabs);
        Assert.All(world.Session.BuildSidebar().Pinned.SelectMany(p => p.VisibleRows()), row => Assert.False(row.IsOpen));
        Assert.All(world.Session.Document.Items.Where(i => i.Kind != ItemKind.Favorite), i => Assert.True(world.Session.Document.Level(i) <= 3 || i.Kind != ItemKind.Folder));
    }

    // ---- F2 acceptance scenarios ----

    [Fact]
    public void Given_Arc_with_3_Spaces_and_40_pinned_tabs_when_import_starts_then_the_preview_reads_3_Spaces_40_pinned_tabs_and_after_confirming_the_sidebar_shows_the_same_Spaces_nesting_and_order()
    {
        var chrome = FakeBrowserDriver.Chrome();
        using var world = new World(chrome);
        var outcome = Parse("acceptance-3-spaces-40-pins");
        Assert.True(outcome.IsOk);

        var plan = world.Session.PlanArcImport(outcome.Sidebar!);
        Assert.StartsWith("3 Spaces, 40 pinned tabs", plan.Preview.Counts.PreviewText());
        Assert.Equal(3, plan.Preview.Counts.Spaces);
        Assert.Equal(40, plan.Preview.Counts.PinnedTabs);

        world.Session.ApplyArcImport(plan);
        var expected = Fixtures.Json("arc", "acceptance-3-spaces-40-pins.expected.json");
        JsonAssert.Same(expected["items"], Rows(RowsOf(world.Session.Document)));
        Assert.Equal(expected["spaces"]!.AsArray().Select(s => s!["name"]!.GetValue<string>()), world.Session.BuildSidebar().Spaces.Select(s => s.Name));
        Assert.Equal(40, world.Session.Document.Items.Count(i => i.Kind == ItemKind.Pin));
        // The home browser defaults to the first connected browser, or the first known one before setup.
        Assert.All(world.Session.Document.Spaces, s => Assert.Equal("chrome", s.HomeBrowser));
    }

    [Fact]
    public void Given_an_earlier_import_when_the_user_imports_again_after_adding_2_pins_in_Arc_then_exactly_2_new_items_appear_and_nothing_is_duplicated()
    {
        var scenario = Fixtures.Json("arc", "acceptance-reimport.expected.json");
        var first = Path.GetFileNameWithoutExtension(scenario["first"]!.GetValue<string>());
        var second = Path.GetFileNameWithoutExtension(scenario["second"]!.GetValue<string>());
        using var world = new World(FakeBrowserDriver.Chrome());

        world.Session.ApplyArcImport(world.Session.PlanArcImport(Parse(first).Sidebar!));
        var idsAfterFirst = world.Session.Document.Items.Select(i => i.Id).ToHashSet();

        var plan = world.Session.PlanArcImport(Parse(second).Sidebar!);
        JsonAssert.Same(scenario["addedCounts"], Counts(plan.Added));
        JsonAssert.Same(scenario["added"], Rows(plan.AddedRows));
        world.Session.ApplyArcImport(plan);

        Assert.Equal(2, world.Session.Document.Items.Count(i => !idsAfterFirst.Contains(i.Id)));
        Assert.All(idsAfterFirst, id => Assert.NotNull(world.Session.Document.Item(id)));
        var after = Fixtures.Json("arc", scenario["afterSecondImport"]!.GetValue<string>());
        JsonAssert.Same(after["items"], Rows(RowsOf(world.Session.Document)));

        // A third time adds nothing.
        var third = world.Session.PlanArcImport(Parse(second).Sidebar!);
        Assert.Equal(new ImportCounts(0, 0, 0, 0), third.Added);
        Assert.Empty(third.AddedIds);
        Assert.Null(world.Session.ApplyArcImport(third));
    }

    [Theory]
    [InlineData("damaged-truncated", "damaged or cut off")]
    [InlineData("damaged-wrong-shape", "sidebar part is missing")]
    [InlineData("damaged-no-spaces", "list of Spaces")]
    public void Given_a_damaged_file_when_import_runs_then_existing_data_is_unchanged_and_the_message_names_the_part_that_failed(string sample, string names)
    {
        using var world = new World(FakeBrowserDriver.Chrome());
        world.Session.ApplyArcImport(world.Session.PlanArcImport(Parse("simple").Sidebar!));
        var before = LifeboatJson.Serialize(world.Session.Document);

        var outcome = Parse(sample);

        Assert.False(outcome.IsOk);
        Assert.Null(outcome.Sidebar);
        Assert.Contains(names, outcome.Message);
        Assert.Equal(before, LifeboatJson.Serialize(world.Session.Document));
        Assert.Equal(before, LifeboatJson.Serialize(new Lifeboat.Core.Store.DocumentStore(world.Directory.Path, world.Clock).Document));
    }

    // ---- Requirements beyond the samples ----

    [Fact]
    public void The_user_can_untick_a_Space_and_choose_a_home_browser_for_each_one()
    {
        var chrome = FakeBrowserDriver.Chrome();
        var edge = FakeBrowserDriver.Edge();
        using var world = new World(chrome, edge);
        var sidebar = Parse("acceptance-3-spaces-40-pins").Sidebar!;
        var names = sidebar.Spaces.Select(s => s.Name).ToList();

        var plan = world.Session.PlanArcImport(sidebar, untickedSpaces: new HashSet<string> { names[1] },
            homes: new Dictionary<string, SpaceHome> { [names[0]] = new SpaceHome("edge", "Profile 1", "Company") });
        Assert.Equal(2, plan.Preview.Counts.Spaces);
        world.Session.ApplyArcImport(plan);

        Assert.Equal([names[0], names[2]], world.Session.Document.SpacesInOrder().Select(s => s.Name));
        var first = world.Session.Document.SpacesInOrder().First();
        Assert.Equal(("edge", "Profile 1", "Company"), (first.HomeBrowser, first.Profile, first.ProfileName));
        Assert.Equal("chrome", world.Session.Document.SpacesInOrder().Last().HomeBrowser);
        Assert.DoesNotContain(world.Session.Document.Items, i => world.Session.Document.Space(i.SpaceId)?.Name == names[1]);
    }

    [Fact]
    public async Task One_Undo_removes_everything_an_import_added_and_nothing_else()
    {
        using var world = new World(FakeBrowserDriver.Chrome());
        var mine = world.AddSpace("Mine", "chrome");
        var pin = world.AddPin(mine, "Kept", "https://example.com/kept");

        var undo = world.Session.ApplyArcImport(world.Session.PlanArcImport(Parse("nested-folders").Sidebar!));
        Assert.NotNull(undo);
        Assert.True(world.Session.Document.Items.Count > 1);

        Assert.True(await world.Session.Undo.UndoAsync(undo.Id));
        Assert.Equal([pin.Id], world.Session.Document.Items.Select(i => i.Id));
        Assert.Equal(["Mine"], world.Session.Document.Spaces.Select(s => s.Name));
    }

    [Fact]
    public void The_summary_names_what_could_not_be_imported()
    {
        var result = Parse("skipped-kinds").Sidebar!.Resolve();
        Assert.Equal(new ArcSkipped(UnpinnedTabs: 6, Easels: 4, Boosts: 2, SplitViews: 3, Duplicates: 0, Orphans: 0, Other: 7), result.Skipped);
    }

    [Fact]
    public void The_sidebar_file_is_found_under_the_Windows_package_folder_without_the_user_searching_and_the_newest_wins()
    {
        using var temp = new TempDirectory();
        var older = Path.Combine(temp.Path, "Packages", "TheBrowserCompany.Arc_abc123", "LocalCache", "Local", "Arc");
        var newer = Path.Combine(temp.Path, "Packages", "TheBrowserCompany.ArcBeta_xyz", "LocalCache", "Local", "Arc");
        Directory.CreateDirectory(older);
        Directory.CreateDirectory(Path.Combine(newer, "boosts"));
        Directory.CreateDirectory(Path.Combine(temp.Path, "Packages", "SomeoneElse.Browser", "LocalCache", "Local", "Arc"));
        File.Copy(Fixtures.Path_("arc", "simple.json"), Path.Combine(older, ArcSidebarLocator.FileName));
        File.Copy(Fixtures.Path_("arc", "simple.json"), Path.Combine(newer, ArcSidebarLocator.FileName));
        File.SetLastWriteTimeUtc(Path.Combine(older, ArcSidebarLocator.FileName), new DateTime(2026, 1, 1, 0, 0, 0, DateTimeKind.Utc));
        File.SetLastWriteTimeUtc(Path.Combine(newer, ArcSidebarLocator.FileName), new DateTime(2026, 6, 1, 0, 0, 0, DateTimeKind.Utc));

        var found = new ArcSidebarLocator(temp.Path).Find();

        Assert.Equal(2, found.Count);
        Assert.Equal(Path.Combine(newer, ArcSidebarLocator.FileName), found[0].SidebarPath);
        Assert.Equal(Path.Combine(newer, "boosts"), found[0].BoostsFolder);
        Assert.Null(found[1].BoostsFolder);
        Assert.True(ArcImporter.Parse(File.ReadAllBytes(found[0].SidebarPath), found[0].BoostsFolder).IsOk);
        Assert.Empty(new ArcSidebarLocator(Path.Combine(temp.Path, "nowhere")).Find());
    }

    [Fact]
    public void If_Arc_is_running_the_user_is_asked_to_quit_it_first()
    {
        Assert.True(ArcRunningCheck.IsArcRunning(name => name == "Arc"));
        Assert.False(ArcRunningCheck.IsArcRunning(_ => false));
        Assert.Contains("Quit Arc", ArcRunningCheck.Message);
    }

    [Fact]
    public void Import_is_a_feature_that_can_be_switched_off()
    {
        using var world = new World(FakeBrowserDriver.Chrome());
        world.Session.SetModuleEnabled(Modules.ArcImport, false);
        Assert.False(world.Commands.IsAvailable(Lifeboat.Core.Commands.CommandIds.ArcImportStart));
        Assert.DoesNotContain(world.Commands.Actions(), a => a.Id == Lifeboat.Core.Commands.CommandIds.ArcImportStart);
    }
}
