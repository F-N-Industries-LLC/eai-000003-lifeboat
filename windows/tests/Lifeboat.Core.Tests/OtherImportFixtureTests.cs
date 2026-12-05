using System.Text.Json.Nodes;
using Lifeboat.Core.Import;
using Lifeboat.Core.Model;
using Lifeboat.Core.Sidebar;
using Lifeboat.Drivers;

namespace Lifeboat.Tests;

/// <summary>
/// X2: the bookmarks HTML and search-spaces importers against every shared fixture. Each sample is
/// a test; the expected files are compared key for key.
/// </summary>
public class BookmarksFixtureTests
{
    public static TheoryData<string> Samples()
    {
        var data = new TheoryData<string>();
        foreach (var file in Fixtures.Files("bookmarks-html", "*.html")) data.Add(Path.GetFileNameWithoutExtension(file));
        return data;
    }

    private static JsonObject Counts(ImportCounts c) => new() { ["folders"] = c.Folders, ["pinnedTabs"] = c.PinnedTabs };
    private static JsonObject Skipped(BookmarksSkipped s) => new() { ["duplicates"] = s.Duplicates, ["nonWeb"] = s.NonWeb };
    private static JsonArray Rows(IEnumerable<ImportRow> rows) => ImportJson.Rows(rows, withSpace: false, withId: false);

    [Fact]
    public void Every_sample_has_an_expected_file_and_the_set_is_the_one_this_suite_knows()
    {
        var samples = Fixtures.Files("bookmarks-html", "*.html").Select(Path.GetFileNameWithoutExtension).ToList();
        Assert.Equal(16, samples.Count);
        Assert.All(samples, s => Assert.True(File.Exists(Fixtures.Path_("bookmarks-html", s + ".expected.json")), s));
        // The one expected file without a sample of its own is the import into a Space that already holds items.
        Assert.Equal(["into-existing-space"], Fixtures.Files("bookmarks-html", "*.expected.json").Select(f => f[..^".expected.json".Length]).Except(samples!));
    }

    [Theory]
    [MemberData(nameof(Samples))]
    public void A_bookmarks_file_imports_exactly_as_its_expected_file_says(string name)
    {
        var expected = Fixtures.Json("bookmarks-html", name + ".expected.json").AsObject();
        var file = BookmarksImporter.Parse(Fixtures.Bytes("bookmarks-html", name + ".html"));

        if (expected["error"] is { } error)
        {
            Assert.StartsWith("damaged-", name);
            Assert.False(file.IsOk);
            Assert.Equal(error["part"]!.GetValue<string>(), file.RefusedPart!.Value.ToString().ToLowerInvariant());
            Assert.Contains("Nothing was changed", file.Message);
            Assert.Empty(file.Items);
            return;
        }
        Assert.DoesNotContain("damaged-", name);
        Assert.True(file.IsOk, file.Message);
        JsonAssert.Same(expected["counts"], Counts(file.Counts));
        JsonAssert.Same(expected["skipped"], Skipped(file.Skipped));
        JsonAssert.Same(expected["items"], Rows(file.Items));
        Assert.Empty(expected.Select(p => p.Key).Except(["description", "exportedBy", "counts", "skipped", "items"]));

        // Into an empty Space it lands exactly so, and a second import adds nothing (README, section 5).
        using var world = new World(FakeBrowserDriver.Chrome());
        var space = world.AddSpace("Chosen", "chrome");
        var plan = world.Session.PlanBookmarksImport(file, space.Id);
        JsonAssert.Same(expected["items"], Rows(plan.AddedRowsAsInFile));
        world.Session.ApplyBookmarksImport(plan);
        JsonAssert.Same(expected["items"], Rows(ImportRow.FromDocument(world.Session.Document).Select(r => r with { Space = null })));
        Assert.All(world.Session.Document.Items, i => Assert.Equal(space.Id, i.SpaceId));
        Assert.All(world.Session.Document.Items.Where(i => i.Kind == ItemKind.Folder), i => Assert.True(world.Session.Document.Level(i) <= SidebarRules.MaxFolderDepth));
        var again = world.Session.PlanBookmarksImport(file, space.Id);
        Assert.True(again.ChangesNothing);
        Assert.Equal(new ImportCounts(0, 0, 0, 0), again.Added);
    }

    [Fact]
    public async Task Given_a_Space_that_already_holds_items_when_a_bookmarks_file_is_imported_into_it_then_only_what_is_missing_is_added_and_nothing_there_changes()
    {
        var scenario = Fixtures.Json("bookmarks-html", "into-existing-space.expected.json");
        using var world = new World(FakeBrowserDriver.Chrome());
        var chosen = world.AddSpace("Chosen", "chrome");
        var elsewhere = world.AddSpace("Elsewhere", "chrome");
        var folders = new Dictionary<string, string>();
        foreach (var row in scenario["existing"]!.AsArray())
        {
            var path = string.Join("/", row!["folderPath"]!.AsArray().Select(p => p!.GetValue<string>()));
            var parent = path.Length == 0 ? null : folders[path];
            var title = row["title"]!.GetValue<string>();
            if (row["kind"]!.GetValue<string>() == "folder") folders[path.Length == 0 ? title : path + "/" + title] = world.AddFolder(chosen, title, parent).Id;
            else world.AddPin(chosen, title, row["url"]!.GetValue<string>(), parent);
        }
        // Favorites are never touched by this import, and a pin in another Space is not a duplicate.
        var file = BookmarksImporter.Parse(Fixtures.Bytes("bookmarks-html", scenario["sample"]!.GetValue<string>()));
        var firstLink = file.Items.First(i => i.Kind == ItemKind.Pin);
        world.AddFavorite("A favorite", firstLink.Url!);
        world.AddPin(elsewhere, "Same page, other Space", firstLink.Url!);
        var before = LifeboatJson.Serialize(world.Session.Document.Items);

        var plan = world.Session.PlanBookmarksImport(file, chosen.Id);

        JsonAssert.Same(scenario["addedCounts"], new JsonObject { ["folders"] = plan.Added.Folders, ["pinnedTabs"] = plan.Added.PinnedTabs });
        JsonAssert.Same(scenario["added"], Rows(plan.AddedRowsAsInFile));
        JsonAssert.Same(scenario["skipped"], new JsonObject { ["duplicates"] = plan.Skipped.Duplicates, ["nonWeb"] = plan.Skipped.NonWeb });
        Assert.Equal(before, LifeboatJson.Serialize(world.Session.Document.Items)); // A plan changes nothing.

        var undo = world.Session.ApplyBookmarksImport(plan);
        var added = plan.AddedIds.ToHashSet();
        Assert.Equal(before, LifeboatJson.Serialize(world.Session.Document.Items.Where(i => !added.Contains(i.Id)).ToList()));
        Assert.All(world.Session.Document.Items.Where(i => added.Contains(i.Id)), i => Assert.Equal(chosen.Id, i.SpaceId));
        // The file's "Work" entries went into the existing "work".
        Assert.Single(world.Session.Document.Items, i => i.Kind == ItemKind.Folder && i.Title.Equals("work", StringComparison.OrdinalIgnoreCase));
        Assert.True(world.Session.PlanBookmarksImport(file, chosen.Id).ChangesNothing);

        // One Undo removes everything the import added.
        Assert.True(await world.Session.Undo.UndoAsync(undo!.Id));
        Assert.Equal(before, LifeboatJson.Serialize(world.Session.Document.Items));
    }

    [Fact]
    public void A_bookmarks_file_over_64_MB_is_refused_before_it_is_read_and_one_of_exactly_64_MB_is_imported()
    {
        var source = Fixtures.Bytes("bookmarks-html", "chrome.html");
        var padded = new byte[ImportLimits.MaxBytes + 1];
        Array.Fill(padded, (byte)' ');
        source.CopyTo(padded, 0);
        Assert.Equal(BookmarksRefusalPart.Size, BookmarksImporter.Parse(padded).RefusedPart);
        var atLimit = BookmarksImporter.Parse(padded.AsSpan(0, (int)ImportLimits.MaxBytes));
        Assert.True(atLimit.IsOk);
        JsonAssert.Same(Fixtures.Json("bookmarks-html", "chrome.expected.json")["items"], Rows(atLimit.Items));
    }

    [Theory]
    [InlineData("Fish &amp; Chips", "Fish & Chips")]
    [InlineData("&AMP;&Lt;&gT;&quot;&apos;", "&<>\"'")]
    [InlineData("&#39;&#x27;&#X41;", "''A")]
    [InlineData("&amp;amp;", "&amp;")]
    [InlineData("&copy; &amp &#; &#x; &#0; &#xD800; &#1114112; &#99999999999999999999;", "&copy; &amp &#; &#x; &#0; &#xD800; &#1114112; &#99999999999999999999;")]
    [InlineData("&#128512;", "\U0001F600")]
    public void Entities_are_decoded_in_one_pass_and_anything_else_stays_as_written(string written, string read)
    {
        Assert.Equal(read, BookmarksImporter.DecodeEntities(written));
    }
}

public class SearchSpacesFixtureTests
{
    public static TheoryData<string> Samples()
    {
        var data = new TheoryData<string>();
        foreach (var file in Fixtures.Files("search-spaces", "*.json").Where(f => !f.EndsWith(".expected.json", StringComparison.Ordinal)))
            data.Add(Path.GetFileNameWithoutExtension(file));
        return data;
    }

    private static JsonObject Counts(ImportCounts c) => new()
    {
        ["spaces"] = c.Spaces, ["folders"] = c.Folders, ["pinnedTabs"] = c.PinnedTabs, ["favorites"] = c.Favorites,
    };

    private static JsonObject Skipped(SearchSkipped s) => new() { ["openTabs"] = s.OpenTabs, ["duplicates"] = s.Duplicates, ["other"] = s.Other };

    private static JsonArray Spaces(IEnumerable<SearchSpaceInfo> spaces) => new(spaces.Select(s => (JsonNode)new JsonObject
    {
        ["name"] = s.Name, ["color"] = s.Color, ["icon"] = s.Icon is null ? null : JsonValue.Create(s.Icon), ["searchProfile"] = s.SearchProfile,
    }).ToArray());

    private static JsonArray Rows(IEnumerable<ImportRow> rows) => ImportJson.Rows(rows, withSpace: true, withId: false);

    [Fact]
    public void Every_sample_has_an_expected_file_and_the_set_is_the_one_this_suite_knows()
    {
        var samples = Fixtures.Files("search-spaces", "*.json").Where(f => !f.EndsWith(".expected.json", StringComparison.Ordinal))
            .Select(Path.GetFileNameWithoutExtension).ToList();
        Assert.Equal(12, samples.Count);
        Assert.All(samples, s => Assert.True(File.Exists(Fixtures.Path_("search-spaces", s + ".expected.json")), s));
    }

    [Theory]
    [MemberData(nameof(Samples))]
    public void A_search_spaces_file_imports_exactly_as_its_expected_file_says(string name)
    {
        var expected = Fixtures.Json("search-spaces", name + ".expected.json").AsObject();
        var file = SearchSpacesImporter.Parse(Fixtures.Bytes("search-spaces", name + ".json"));

        if (expected["error"] is { } error)
        {
            Assert.StartsWith("damaged-", name);
            Assert.False(file.IsOk);
            Assert.Equal(error["part"]!.GetValue<string>(), file.RefusedPart!.Value.ToString().ToLowerInvariant());
            Assert.Contains("Nothing was changed", file.Message);
            return;
        }
        Assert.DoesNotContain("damaged-", name);
        Assert.True(file.IsOk, file.Message);
        var result = file.Resolve();
        JsonAssert.Same(expected["counts"], Counts(result.Counts));
        JsonAssert.Same(expected["skipped"], Skipped(result.Skipped));
        JsonAssert.Same(expected["spaces"], Spaces(result.Spaces));
        JsonAssert.Same(expected["items"], Rows(result.Items));
        Assert.Empty(expected.Select(p => p.Key).Except(["description", "counts", "skipped", "spaces", "items"]));

        // Applied to an empty device the sidebar holds exactly those rows, no tab is opened, and a second import adds nothing.
        var chrome = FakeBrowserDriver.Chrome();
        using var world = new World(chrome);
        var plan = world.Session.PlanSearchImport(file);
        JsonAssert.Same(expected["counts"], Counts(plan.Added));
        world.Session.ApplySearchImport(plan);
        JsonAssert.Same(expected["items"], Rows(ImportRow.FromDocument(world.Session.Document)));
        Assert.Equal(result.Spaces.Select(s => s.Name), world.Session.Document.SpacesInOrder().Select(s => s.Name));
        Assert.Empty(chrome.Calls);
        Assert.True(world.Session.PlanSearchImport(file).ChangesNothing);
    }

    [Fact]
    public void A_search_spaces_file_over_64_MB_is_refused_and_one_of_exactly_64_MB_is_imported()
    {
        var source = Fixtures.Bytes("search-spaces", "simple.json");
        var padded = new byte[ImportLimits.MaxBytes + 1];
        Array.Fill(padded, (byte)' ');
        source.CopyTo(padded, 0);
        Assert.Equal(SearchRefusalPart.Size, SearchSpacesImporter.Parse(padded).RefusedPart);
        var atLimit = SearchSpacesImporter.Parse(padded.AsMemory(0, (int)ImportLimits.MaxBytes));
        Assert.True(atLimit.IsOk, atLimit.Message);
        JsonAssert.Same(Fixtures.Json("search-spaces", "simple.expected.json")["items"], Rows(atLimit.Resolve().Items));
    }

    [Fact]
    public async Task Importing_into_a_device_that_has_some_of_it_matches_by_name_and_address_and_one_Undo_removes_what_was_added()
    {
        var file = SearchSpacesImporter.Parse(Fixtures.Bytes("search-spaces", "simple.json"));
        var preview = file.Resolve();
        using var world = new World(FakeBrowserDriver.Chrome());
        var mine = world.AddSpace(preview.Spaces[0].Name.ToUpperInvariant(), "chrome");
        var pinRow = preview.Items.First(i => i.Kind == ItemKind.Pin);
        var favoriteRow = preview.Items.First(i => i.Kind == ItemKind.Favorite);
        world.AddPin(mine, "Mine", pinRow.Url!);
        world.AddFavorite("Mine too", favoriteRow.Url!);
        var before = LifeboatJson.Serialize(world.Session.Document);

        var plan = world.Session.PlanSearchImport(file);
        Assert.Equal(0, plan.Added.Spaces);
        Assert.Equal(preview.Counts.PinnedTabs - 1, plan.Added.PinnedTabs);
        Assert.Equal(preview.Counts.Favorites - 1, plan.Added.Favorites);
        var undo = world.Session.ApplySearchImport(plan);
        Assert.Single(world.Session.Document.Spaces);
        Assert.Equal("Mine", world.Session.Document.Items.Single(i => i.Kind == ItemKind.Pin && Address.Same(i.Url, pinRow.Url)).Title);

        Assert.True(await world.Session.Undo.UndoAsync(undo!.Id));
        Assert.Equal(LifeboatJson.Serialize(JsonNode.Parse(before)!["items"]), LifeboatJson.Serialize(JsonNode.Parse(LifeboatJson.Serialize(world.Session.Document))!["items"]));
    }

    [Fact]
    public void Unticking_a_Space_leaves_it_out_and_its_profiles_extra_favorites_go_to_the_first_Space_that_is_left()
    {
        var file = SearchSpacesImporter.Parse(Fixtures.Bytes("search-spaces", "two-profiles.json"));
        var all = file.Resolve();
        var without = file.Resolve(new HashSet<string> { all.Spaces[0].Name });
        Assert.Equal(all.Spaces.Skip(1).Select(s => s.Name), without.Spaces.Select(s => s.Name));
        Assert.DoesNotContain(without.Items, i => i.Space == all.Spaces[0].Name);
        Assert.Equal(12, without.Counts.Favorites);
        var none = file.Resolve(all.Spaces.Select(s => s.Name).ToHashSet());
        Assert.Empty(none.Spaces);
        Assert.Equal(0, none.Counts.PinnedTabs);
    }
}
