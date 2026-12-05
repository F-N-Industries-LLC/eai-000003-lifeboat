using System.Text.Json;
using System.Text.Json.Nodes;
using Lifeboat.Core.ArcImport;
using Lifeboat.Core.Import;
using Lifeboat.Core.Model;
using Lifeboat.Core.Sidebar;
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

    // ---- X1: imperfect files ----

    [Fact]
    public void Given_edits_made_in_Lifeboat_between_two_imports_when_the_user_imports_again_then_every_record_is_found_by_its_Arc_id_and_exactly_the_same_2_pins_are_added()
    {
        var scenario = Fixtures.Json("arc", "reimport-after-edits.expected.json");
        var first = Path.GetFileNameWithoutExtension(scenario["first"]!.GetValue<string>());
        var second = Path.GetFileNameWithoutExtension(scenario["second"]!.GetValue<string>());
        using var world = new World(FakeBrowserDriver.Chrome());
        world.Session.ApplyArcImport(world.Session.PlanArcImport(Parse(first).Sidebar!));

        foreach (var edit in scenario["edits"]!.AsArray())
        {
            var arcId = edit!["arcId"]!.GetValue<string>();
            if (edit["what"]!.GetValue<string>() == "space")
            {
                var space = world.Session.Document.Spaces.Single(s => SourceIds.Of(s, SourceIds.Arc) == arcId);
                world.Session.Edit(e => SpaceEditing.Rename(e, space.Id, edit["set"]!["name"]!.GetValue<string>()));
                continue;
            }
            var item = world.Session.Document.Items.Single(i => SourceIds.Of(i, SourceIds.Arc) == arcId);
            if (edit["moveTo"] is JsonObject move)
            {
                var target = world.Session.Document.Spaces.Single(s => s.Name == move["space"]!.GetValue<string>());
                Assert.Empty(move["folderPath"]!.AsArray());
                world.Session.MoveItem(item.Id, target.Id, null, null);
                continue;
            }
            var set = edit["set"]!.AsObject();
            if (set["title"] is { } title) world.Session.Edit(e => ItemEditing.Rename(e, item.Id, title.GetValue<string>()));
            if (set["url"] is { } url) world.Session.Edit(e => ItemEditing.SetAddress(e, item.Id, url.GetValue<string>()));
            if (set["customTitle"] is { } custom) world.Session.Edit(e => ItemEditing.Rename(e, item.Id, custom.GetValue<string>()));
        }
        var edited = LifeboatJson.Serialize(world.Session.Document.Items.OrderBy(i => i.Id, StringComparer.Ordinal).ToList());
        var spacesBefore = world.Session.Document.Spaces.Select(s => (s.Id, s.Name)).ToList();

        var plan = world.Session.PlanArcImport(Parse(second).Sidebar!);
        JsonAssert.Same(scenario["addedCounts"], Counts(plan.Added));
        JsonAssert.Same(scenario["added"], Rows(plan.AddedRows));
        Assert.Empty(plan.Adopted);
        world.Session.ApplyArcImport(plan);

        // Every edit still holds: nothing that matched was touched.
        Assert.Equal(spacesBefore, world.Session.Document.Spaces.Select(s => (s.Id, s.Name)));
        var addedIds = plan.AddedIds.ToHashSet();
        Assert.Equal(edited, LifeboatJson.Serialize(world.Session.Document.Items.Where(i => !addedIds.Contains(i.Id)).OrderBy(i => i.Id, StringComparer.Ordinal).ToList()));
        Assert.Equal(new ImportCounts(0, 0, 0, 0), world.Session.PlanArcImport(Parse(second).Sidebar!).Added);
    }

    [Fact]
    public void Given_a_file_over_64_MB_when_import_runs_then_it_is_refused_before_parsing_and_a_file_of_exactly_64_MB_is_read()
    {
        var recipe = Fixtures.Json("arc", "damaged-too-large.expected.json");
        var generate = recipe["generate"]!;
        Assert.Equal(ImportLimits.MaxBytes, recipe["limitBytes"]!.GetValue<long>());
        var source = Fixtures.Bytes("arc", generate["from"]!.GetValue<string>());
        var pad = (byte)generate["padByte"]!.GetValue<int>();

        var tooLarge = new byte[generate["refusedAtBytes"]!.GetValue<int>()];
        Array.Fill(tooLarge, pad);
        source.CopyTo(tooLarge, 0);
        var refused = ArcImporter.Parse(tooLarge.AsMemory());
        Assert.False(refused.IsOk);
        Assert.Equal(recipe["error"]!["part"]!.GetValue<string>(), refused.RefusedPart!.Value.ToString().ToLowerInvariant());
        Assert.Contains("64 MB", refused.Message);
        Assert.Contains("Nothing was changed", refused.Message);

        var atLimit = tooLarge.AsMemory(0, generate["acceptedAtBytes"]!.GetValue<int>());
        var accepted = ArcImporter.Parse(atLimit);
        Assert.True(accepted.IsOk, accepted.Message);
        var expected = Fixtures.Json("arc", generate["acceptedExpected"]!.GetValue<string>());
        JsonAssert.Same(expected["items"], Rows(accepted.Sidebar!.Resolve().Items));

        // A reader that is given a file applies the limit to its length, before reading it.
        using var temp = new TempDirectory();
        var path = temp.File("StorableSidebar.json");
        using (var stream = new FileStream(path, FileMode.CreateNew))
        {
            stream.Write(source);
            stream.SetLength(ImportLimits.MaxBytes + 1);
        }
        Assert.Equal(ArcRefusalPart.Size, ArcImporter.ReadFile(path).RefusedPart);
    }

    [Fact]
    public void Reading_never_changes_Arcs_file_and_works_while_another_program_holds_it_open_for_writing()
    {
        using var temp = new TempDirectory();
        var path = temp.File("StorableSidebar.json");
        File.Copy(Fixtures.Path_("arc", "simple.json"), path);
        var stamp = new DateTime(2026, 3, 1, 12, 0, 0, DateTimeKind.Utc);
        File.SetLastWriteTimeUtc(path, stamp);
        var before = File.ReadAllBytes(path);

        using (new FileStream(path, FileMode.Open, FileAccess.ReadWrite, FileShare.ReadWrite))
            Assert.True(ArcImporter.ReadFile(path).IsOk);

        Assert.Equal(before, File.ReadAllBytes(path));
        Assert.Equal(stamp, File.GetLastWriteTimeUtc(path));
        Assert.Equal([path], Directory.GetFiles(temp.Path));
    }

    [Fact]
    public async Task An_imported_Space_and_item_keep_their_Arc_id_through_a_backup_file_and_back()
    {
        using var world = new World(FakeBrowserDriver.Chrome());
        world.Session.ApplyArcImport(world.Session.PlanArcImport(Parse("simple").Sidebar!));
        var expected = Fixtures.Json("arc", "simple.expected.json");
        var backup = world.Session.ExportBackupBytes();

        using var other = new World(FakeBrowserDriver.Chrome());
        var preview = other.Session.PreviewImport(backup, merge: false);
        Assert.True(preview.IsOk, preview.Message);
        await other.Session.ApplyImportAsync(preview.Plan!);

        JsonAssert.Same(expected["items"], Rows(RowsOf(other.Session.Document)));
        Assert.Equal(expected["spaces"]![0]!["arcId"]!.GetValue<string>(), SourceIds.Of(other.Session.Document.Spaces.Single(), SourceIds.Arc));
        // Importing the same sidebar on the second device adds nothing.
        Assert.True(other.Session.PlanArcImport(Parse("simple").Sidebar!).ChangesNothing);
    }

    [Fact]
    public async Task A_record_matched_by_name_or_address_takes_the_incoming_Arc_id_and_one_Undo_gives_it_back()
    {
        using var world = new World(FakeBrowserDriver.Chrome());
        var expected = Fixtures.Json("arc", "simple.expected.json");
        var spaceName = expected["spaces"]![0]!["name"]!.GetValue<string>();
        var pinRow = expected["items"]!.AsArray().First(i => i!["kind"]!.GetValue<string>() == "pin" && i["folderPath"]!.AsArray().Count == 0)!;
        var mine = world.AddSpace(spaceName.ToUpperInvariant(), "chrome");
        var pin = world.AddPin(mine, "My own name for it", pinRow["url"]!.GetValue<string>());
        var before = LifeboatJson.Serialize(world.Session.Document.Item(pin.Id)!);

        var plan = world.Session.PlanArcImport(Parse("simple").Sidebar!);
        Assert.Equal(0, plan.Added.Spaces);
        Assert.Contains(plan.Adopted, a => a.IsSpace && a.RecordId == mine.Id);
        Assert.Contains(plan.Adopted, a => !a.IsSpace && a.RecordId == pin.Id && a.SourceId == pinRow["arcId"]!.GetValue<string>());
        var undo = world.Session.ApplyArcImport(plan);

        var after = world.Session.Document.Item(pin.Id)!;
        Assert.Equal(pinRow["arcId"]!.GetValue<string>(), SourceIds.Of(after, SourceIds.Arc));
        Assert.Equal(("My own name for it", pin.UpdatedAt, pin.Order), (after.Title, after.UpdatedAt, after.Order));
        Assert.Equal(spaceName.ToUpperInvariant(), world.Session.Document.Space(mine.Id)!.Name);

        Assert.True(await world.Session.Undo.UndoAsync(undo!.Id));
        Assert.Equal(before, LifeboatJson.Serialize(world.Session.Document.Item(pin.Id)!));
        Assert.Null(SourceIds.Of(world.Session.Document.Space(mine.Id)!, SourceIds.Arc));
        Assert.Equal([pin.Id], world.Session.Document.Items.Select(i => i.Id));
    }

    [Fact]
    public void When_a_Space_is_unticked_a_profiles_extra_favorites_go_to_its_first_ticked_Space_or_failing_that_the_first_ticked_Space()
    {
        var sidebar = Parse("favorites-overflow").Sidebar!;
        var all = sidebar.Resolve();
        var favoriteIds = sidebar.Resolve(sidebar.Spaces.Select(s => s.Name).ToHashSet()).Items.Select(i => i.SourceId).ToHashSet();
        Assert.Equal(12, favoriteIds.Count);

        // Every Space ticked: an extra sits at the end of a Space of its own Arc profile.
        var pinsOfFavorites = all.Items.Where(i => i.Kind == ItemKind.Pin && i.FolderPath.Count == 0).ToList();
        Assert.NotEmpty(pinsOfFavorites);

        // Untick the Space the "Profile 1" extras went to: they move to the first Space that is left.
        var profileSpace = sidebar.Spaces.First(s => s.ArcProfile != ArcSpaceInfo.DefaultProfile);
        var without = sidebar.Resolve(new HashSet<string> { profileSpace.Name });
        Assert.DoesNotContain(without.Spaces, s => s.Name == profileSpace.Name);
        Assert.All(without.Items.Where(i => i.Kind != ItemKind.Favorite), i => Assert.Equal(without.Spaces[0].Name, i.Space));
        Assert.Equal(0, without.FavoritesNotPlaced);

        // Nothing ticked: the extras have nowhere to go, and the result says how many.
        var none = sidebar.Resolve(sidebar.Spaces.Select(s => s.Name).ToHashSet());
        Assert.Equal(12, none.Counts.Favorites);
        Assert.True(none.FavoritesNotPlaced > 0);
        Assert.Equal(0, none.Counts.PinnedTabs);
    }

    [Fact]
    public void The_preview_names_each_Spaces_Arc_profile_and_says_when_a_Space_is_imported_empty()
    {
        var spaces = Parse("lenient-space-without-sections").Sidebar!.Spaces;
        Assert.Contains(spaces, s => s.Note == ArcSpaceInfo.NoPinnedSection && s.NoteText!.Contains("imported empty"));
        Assert.Contains(spaces, s => s.Note is null && s.NoteText is null);
        Assert.Contains(Parse("favorites-two-profiles").Sidebar!.Spaces, s => s.ArcProfile == "Profile 3");
        Assert.Contains(Parse("favorites-two-profiles").Sidebar!.Spaces, s => s.ArcProfile == "Default");
    }

    [Fact]
    public void The_summary_counts_tabs_and_folders_whose_parent_is_missing_instead_of_refusing_the_file()
    {
        var result = Parse("lenient-missing-parent").Sidebar!.Resolve();
        Assert.Equal(3, result.Skipped.Orphans);
        Assert.True(result.Counts.PinnedTabs > 0);
    }

    [Theory]
    [InlineData("https://sam:hunter2@intranet.example.com/wiki", "https://intranet.example.com/wiki")]
    [InlineData("https://a@b@example.com:8443/x?y=@z#@w", "https://example.com:8443/x?y=@z#@w")]
    [InlineData("HTTPS://example.com/@handle", "HTTPS://example.com/@handle")]
    [InlineData("https://example.com?next=user@host", "https://example.com?next=user@host")]
    [InlineData("https://@example.com", "https://example.com")]
    [InlineData("https://", "https://")]
    [InlineData("no scheme@here", "no scheme@here")]
    public void A_user_name_and_password_inside_an_address_are_removed_and_nothing_else_changes(string stored, string kept)
    {
        Assert.Equal(kept, ImportAddresses.StripCredentials(stored));
    }

    [Fact]
    public void Emoji_are_the_same_with_or_without_the_variation_selector()
    {
        Assert.True(Emoji.Same("\u2764\uFE0F", "\u2764"));
        Assert.False(Emoji.Same("\u2764", "\u2665"));
        Assert.True(Emoji.Same(null, null));
        // The emoji is stored as Arc wrote it.
        var heart = Parse("space-appearance").Sidebar!.Spaces.First(s => s.Name == "Heart");
        Assert.Contains('\uFE0F', heart.Icon!);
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
        // X1 item 10: Import Anyway is offered too, with a note about how fresh the copy is.
        Assert.Contains("a few seconds old", ArcRunningCheck.ImportAnywayNote);
        Assert.Contains("never changes it", ArcRunningCheck.ImportAnywayNote);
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
