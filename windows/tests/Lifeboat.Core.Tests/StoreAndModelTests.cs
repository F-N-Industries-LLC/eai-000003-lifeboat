using System.Text.Json.Nodes;
using Lifeboat.Core.Archive;
using Lifeboat.Core.Backup;
using Lifeboat.Core.Model;
using Lifeboat.Core.Search;
using Lifeboat.Core.Sidebar;
using Lifeboat.Core.Store;

namespace Lifeboat.Tests;

public class DocumentStoreTests
{
    [Fact]
    public void A_new_store_starts_empty_and_writes_nothing_until_something_changes()
    {
        using var temp = new TempDirectory();
        var store = new DocumentStore(temp.Path, new ManualClock());
        Assert.Equal(StoreLoadOutcome.CreatedNew, store.LoadResult.Outcome);
        Assert.Empty(store.Document.Spaces);
        Assert.Equal(LifeboatDocument.FormatName, store.Document.Format);
        Assert.Equal(1, store.Document.Version);
    }

    [Fact]
    public void An_edit_is_on_disk_when_Update_returns_and_a_second_store_reads_it()
    {
        using var temp = new TempDirectory();
        var clock = new ManualClock();
        var store = new DocumentStore(temp.Path, clock);
        var space = store.Update(e => SpaceEditing.Create(e, "Work", "chrome"));

        var reopened = new DocumentStore(temp.Path, clock);
        Assert.Equal(StoreLoadOutcome.Loaded, reopened.LoadResult.Outcome);
        Assert.Equal("Work", reopened.Document.Space(space.Id)!.Name);
        Assert.Equal(clock.GetUtcNow(), reopened.Document.Space(space.Id)!.UpdatedAt);
        // The file on disk is itself a valid backup file: the same data file everywhere.
        Assert.True(BackupReader.Default.Read(File.ReadAllBytes(store.DocumentPath)).IsOk);
    }

    [Fact]
    public void An_edit_that_throws_changes_nothing_in_memory_or_on_disk()
    {
        using var temp = new TempDirectory();
        var store = new DocumentStore(temp.Path, new ManualClock());
        store.Update(e => SpaceEditing.Create(e, "Work", "chrome"));
        var before = File.ReadAllText(store.DocumentPath);
        var raised = 0;
        store.Changed += _ => raised++;

        Assert.Throws<EditException>(() => store.Update(e =>
        {
            SpaceEditing.Create(e, "Second", "chrome");
            SpaceEditing.Create(e, "work", "chrome"); // The name is taken: the whole edit is refused.
        }));

        Assert.Equal(["Work"], store.Document.Spaces.Select(s => s.Name));
        Assert.Equal(before, File.ReadAllText(store.DocumentPath));
        Assert.Equal(0, raised);
    }

    [Fact]
    public void A_write_never_leaves_a_half_written_file_and_keeps_the_previous_good_copy()
    {
        using var temp = new TempDirectory();
        var store = new DocumentStore(temp.Path, new ManualClock());
        store.Update(e => SpaceEditing.Create(e, "One", "chrome"));
        store.Update(e => SpaceEditing.Create(e, "Two", "chrome"));

        Assert.True(File.Exists(store.LastGoodPath));
        var previous = BackupReader.Default.Read(File.ReadAllBytes(store.LastGoodPath));
        Assert.True(previous.IsOk);
        Assert.Equal(["One"], previous.Document!.Spaces.Select(s => s.Name));
        // Nothing but the document, its previous copy and no temporary files.
        Assert.Equal([DocumentStore.FileName, DocumentStore.FileName + ".bak"], Directory.EnumerateFiles(temp.Path).Select(Path.GetFileName).Order());
    }

    [Theory]
    [InlineData("{ \"format\": \"lifeboat-backup\", \"version\": 1, \"spa")]
    [InlineData("")]
    [InlineData("not json at all")]
    [InlineData("{\"format\":\"lifeboat-backup\",\"version\":1,\"exportedAt\":\"2026-01-01T00:00:00Z\",\"spaces\":{},\"rules\":[],\"routingFallback\":{\"kind\":\"miniWindow\"},\"settings\":{}}")]
    public void A_damaged_document_falls_back_to_the_last_good_copy_and_the_damaged_file_is_set_aside_not_deleted(string damage)
    {
        using var temp = new TempDirectory();
        var clock = new ManualClock();
        var store = new DocumentStore(temp.Path, clock);
        store.Update(e => SpaceEditing.Create(e, "One", "chrome"));
        store.Update(e => SpaceEditing.Create(e, "Two", "chrome"));
        File.WriteAllText(store.DocumentPath, damage);

        var reopened = new DocumentStore(temp.Path, clock);

        Assert.Equal(StoreLoadOutcome.RecoveredFromLastGoodCopy, reopened.LoadResult.Outcome);
        Assert.Equal(["One"], reopened.Document.Spaces.Select(s => s.Name));
        var setAside = Assert.Single(reopened.LoadResult.SetAsidePaths);
        Assert.Contains(".damaged-", setAside);
        Assert.Equal(damage, File.ReadAllText(setAside));
        // And the store works again.
        reopened.Update(e => SpaceEditing.Create(e, "Three", "chrome"));
        Assert.Equal(["One", "Three"], new DocumentStore(temp.Path, clock).Document.Spaces.Select(s => s.Name));
    }

    [Fact]
    public void When_both_copies_are_damaged_the_store_starts_empty_and_keeps_both_files_for_the_user()
    {
        using var temp = new TempDirectory();
        var clock = new ManualClock();
        var store = new DocumentStore(temp.Path, clock);
        store.Update(e => SpaceEditing.Create(e, "One", "chrome"));
        store.Update(e => SpaceEditing.Create(e, "Two", "chrome"));
        File.WriteAllText(store.DocumentPath, "{");
        File.WriteAllText(store.LastGoodPath, "[");

        var reopened = new DocumentStore(temp.Path, clock);

        Assert.Equal(StoreLoadOutcome.StartedEmptyAfterDamage, reopened.LoadResult.Outcome);
        Assert.Empty(reopened.Document.Spaces);
        Assert.Equal(2, reopened.LoadResult.SetAsidePaths.Count);
        Assert.All(reopened.LoadResult.SetAsidePaths, p => Assert.True(File.Exists(p)));
    }

    [Fact]
    public void A_document_written_by_a_newer_version_is_not_opened_and_not_touched()
    {
        using var temp = new TempDirectory();
        Directory.CreateDirectory(temp.Path);
        var newer = Fixtures.Bytes("backup", "newer-version.lifeboat.json");
        File.WriteAllBytes(temp.File(DocumentStore.FileName), newer);

        var error = Assert.Throws<StoreFromNewerVersionException>(() => new DocumentStore(temp.Path, new ManualClock()));

        Assert.Equal(BackupReader.NewerVersionMessage, error.Message);
        Assert.Equal(newer, File.ReadAllBytes(temp.File(DocumentStore.FileName)));
        Assert.Equal([DocumentStore.FileName], Directory.EnumerateFiles(temp.Path).Select(Path.GetFileName));
    }

    [Fact]
    public void Unknown_properties_survive_edits_made_by_this_version()
    {
        using var temp = new TempDirectory();
        var clock = new ManualClock();
        File.WriteAllBytes(temp.File(DocumentStore.FileName), Fixtures.Bytes("backup", "valid-v1-unknown-properties.lifeboat.json"));
        var store = new DocumentStore(temp.Path, clock);
        var original = Fixtures.Json("backup", "valid-v1-unknown-properties.lifeboat.json").AsObject();

        var spaceId = store.Document.Spaces[0].Id;
        store.Update(e => SpaceEditing.Rename(e, spaceId, "Renamed"));

        var written = JsonNode.Parse(File.ReadAllBytes(store.DocumentPath))!.AsObject();
        var unknownTop = original.Select(p => p.Key).Except(["format", "version", "exportedAt", "app", "spaces", "items", "rules", "routingFallback", "boosts", "settings", "archive", "tombstones"]).ToList();
        Assert.NotEmpty(unknownTop);
        foreach (var key in unknownTop) JsonAssert.Same(original[key], written[key], "$." + key);
        var unknownOnSpace = original["spaces"]![0]!.AsObject().Select(p => p.Key).Where(k => written["spaces"]![0]![k] is not null).ToList();
        Assert.Equal(original["spaces"]![0]!.AsObject().Count, unknownOnSpace.Count + (original["spaces"]![0]!.AsObject().Count(p => p.Value is null)));
        Assert.Equal("Renamed", written["spaces"]![0]!["name"]!.GetValue<string>());
        Assert.Equal("orion", written["spaces"]![0]!["homeBrowser"]!.GetValue<string>());
        JsonAssert.Same(original["settings"], written["settings"]);
        JsonAssert.Same(original["routingFallback"], written["routingFallback"]);
    }

    [Fact]
    public void Deleting_leaves_a_tombstone_and_tombstones_older_than_90_days_are_pruned()
    {
        using var temp = new TempDirectory();
        var clock = new ManualClock();
        var store = new DocumentStore(temp.Path, clock);
        var space = store.Update(e => SpaceEditing.Create(e, "Work", "chrome"));
        var pin = store.Update(e => ItemEditing.AddPin(e, space.Id, "https://example.com/", "Example"));
        store.Update(e => ItemEditing.Delete(e, pin.Id));

        var tombstone = Assert.Single(store.Document.Tombstones!);
        Assert.Equal(pin.Id, tombstone.Id);
        Assert.Equal(clock.GetUtcNow(), tombstone.DeletedAt);

        clock.Advance(TimeSpan.FromDays(91));
        store.Update(e => SpaceEditing.Rename(e, space.Id, "Work 2"));
        Assert.Empty(store.Document.Tombstones ?? []);
    }

    [Fact]
    public void Every_change_is_stamped_with_the_time_it_was_made_to_the_millisecond()
    {
        using var temp = new TempDirectory();
        var clock = new ManualClock(new DateTimeOffset(2026, 11, 20, 9, 0, 0, 123, TimeSpan.Zero).AddTicks(4567));
        var store = new DocumentStore(temp.Path, clock);
        var space = store.Update(e => SpaceEditing.Create(e, "Work", "chrome"));
        Assert.Equal(new DateTimeOffset(2026, 11, 20, 9, 0, 0, 123, TimeSpan.Zero), space.UpdatedAt);
        Assert.Contains("\"updatedAt\": \"2026-11-20T09:00:00.123Z\"", File.ReadAllText(store.DocumentPath));
    }

    [Fact]
    public async Task Undo_entries_expire_and_the_latest_is_undone_first()
    {
        var clock = new ManualClock();
        var undo = new UndoStack(clock);
        var log = new List<string>();
        undo.Push("first", () => { log.Add("first"); return Task.CompletedTask; });
        var timed = undo.Push("timed", () => { log.Add("timed"); return Task.CompletedTask; }, TimeSpan.FromSeconds(10));

        clock.Advance(TimeSpan.FromSeconds(9.9));
        Assert.Equal("timed", undo.Latest!.Label);
        clock.Advance(TimeSpan.FromSeconds(0.1));
        Assert.Equal("first", undo.Latest!.Label);
        Assert.False(await undo.UndoAsync(timed.Id));
        Assert.True(await undo.UndoAsync());
        Assert.False(await undo.UndoAsync());
        Assert.Equal(["first"], log);
    }
}

public class ModelTests
{
    [Theory]
    [InlineData("https://WWW.Mail.Example.com/#inbox", "https://mail.example.com")]
    [InlineData("https://mail.example.com/", "https://mail.example.com")]
    [InlineData("HTTPS://Example.com/Path/?q=A#frag", "https://example.com/Path?q=A")]
    [InlineData("https://docs.example.com/handbook/", "https://docs.example.com/handbook")]
    [InlineData("http://papers.example.org/a", "http://papers.example.org/a")]
    [InlineData("https://tracker.example.com/board?view=list#top", "https://tracker.example.com/board?view=list")]
    public void Addresses_are_compared_in_the_normal_form_the_schema_gives(string address, string normal) =>
        Assert.Equal(normal, Address.Normalize(address));

    [Fact]
    public void Times_are_written_in_UTC_with_Z_and_read_back_exactly()
    {
        var time = new DateTimeOffset(2026, 11, 25, 9, 15, 30, 250, TimeSpan.FromHours(1));
        Assert.Equal("2026-11-25T08:15:30.250Z", LifeboatJson.FormatTime(time));
        Assert.Equal("2026-11-25T08:15:30Z", LifeboatJson.FormatTime(new DateTimeOffset(2026, 11, 25, 8, 15, 30, TimeSpan.Zero)));
        Assert.True(LifeboatJson.TryParseTime("2026-11-25T08:15:30.250Z", out var parsed));
        Assert.Equal(time, parsed);
        Assert.True(LifeboatJson.TryParseTime("2026-11-25T09:15:30+01:00", out var offset));
        Assert.Equal(new DateTimeOffset(2026, 11, 25, 8, 15, 30, TimeSpan.Zero), offset);
        Assert.False(LifeboatJson.TryParseTime("2026-11-25", out _));
        Assert.False(LifeboatJson.TryParseTime("2026-11-25T08:15:30", out _));
        Assert.False(LifeboatJson.TryParseTime("yesterday", out _));
    }

    [Fact]
    public void A_setting_that_was_never_set_is_not_written_and_reads_as_its_default()
    {
        var settings = new Settings();
        Assert.Equal("system", settings.Appearance);
        Assert.True(settings.MiniWindowEnabled);
        Assert.Equal(6, settings.MiniWindowIdleHours);
        Assert.Equal(30, settings.ArchiveRetentionDays);
        Assert.Equal(Settings.DefaultSearchEngine, settings.SearchEngine);
        Assert.True(settings.IsModuleEnabled(Modules.Boosts));
        Assert.Equal("{}", settings.Raw.ToJsonString());

        settings.ArchiveRetentionDays = null; // Forever.
        settings.SetModuleEnabled(Modules.Boosts, false);
        settings.SetShortcut("commandBar.open", "Ctrl+Alt+K");
        Assert.Null(settings.ArchiveRetentionDays);
        Assert.False(settings.IsModuleEnabled(Modules.Boosts));
        Assert.True(settings.Has("archiveRetentionDays"));
        Assert.Equal("Ctrl+Alt+K", settings.Shortcuts["commandBar.open"]);
        settings.SetShortcut("commandBar.open", null);
        Assert.Empty(settings.Shortcuts);
    }

    [Fact]
    public void Every_feature_the_schema_names_is_a_module_that_can_be_switched_off()
    {
        Assert.Equal(
            ["spaces", "sidebar", "miniWindow", "routing", "commandBar", "quickKeys", "autoArchive", "arcImport", "backup", "peek", "splitView", "boosts", "media", "pairing",
                // Build document section X: the ids the three products share for the additions.
                "recentTabs", "multiSelect", "otherImports", "openInBrowser", "guide", "diagnostics"],
            Modules.All);
    }
}

public class ArchiveStoreTests
{
    private static ArchiveEntry Entry(string title, string url, DateTimeOffset closedAt, string? spaceId = null, ArchiveReason reason = ArchiveReason.Auto) => new()
    {
        Id = LifeboatJson.NewId(), Title = title, Url = url, SpaceId = spaceId, SpaceName = spaceId is null ? null : "Space " + spaceId,
        Browser = "chrome", ClosedAt = closedAt, Reason = reason,
    };

    private static readonly DateTimeOffset T0 = new(2026, 11, 20, 9, 0, 0, TimeSpan.Zero);

    [Fact]
    public void The_cached_list_stays_what_reading_the_file_gives_through_adds_removes_pruning_and_clearing()
    {
        using var temp = new TempDirectory();
        using var archive = new ArchiveStore(temp.File("archive.sqlite"));
        string Shape(IEnumerable<ArchiveEntry> entries) => string.Join("\n", entries.Select(e =>
            $"{e.Id}|{e.Title}|{e.Url}|{e.SpaceId}|{e.SpaceName}|{e.Browser}|{e.ClosedAt.ToUnixTimeMilliseconds()}|{e.ClosedAt.Offset}|{e.Reason}|{e.Extra?.Count}"));
        void SameAsTheFile()
        {
            using var fresh = new ArchiveStore(temp.File("archive.sqlite"));
            Assert.Equal(Shape(fresh.All()), Shape(archive.All()));
        }

        archive.AddRange(Enumerable.Range(0, 20).Select(i => Entry($"Old {i}", $"https://old.example.com/{i}", T0.AddMinutes(i % 7))));
        Assert.Equal(20, archive.All().Count); // Cached from here on.
        var before = archive.All();

        // Same moments as entries already there, an older one, a sub-millisecond time in another offset, one with extra fields.
        var odd = Entry("Odd", "https://odd.example.com/", new DateTimeOffset(2026, 11, 20, 11, 3, 0, TimeSpan.FromHours(2)).AddTicks(12345));
        odd.Extra = new Dictionary<string, System.Text.Json.JsonElement> { ["x"] = System.Text.Json.JsonDocument.Parse("1").RootElement.Clone() };
        var same = Entry("Same moment", "https://same.example.com/", T0.AddMinutes(3));
        Assert.Equal(4, archive.AddRange([same, Entry("Older", "https://older.example.com/", T0.AddDays(-1)), odd, Entry("Same moment 2", "https://same2.example.com/", T0.AddMinutes(3)), same]));
        same.Title = "Changed by the caller afterwards";
        SameAsTheFile();
        Assert.Equal(20, before.Count); // A list already handed out does not change under its holder.

        Assert.Equal(1, archive.Add(Entry("Newest", "https://new.example.com/", T0.AddDays(1))) ? 1 : 0);
        Assert.Equal(2, archive.RemoveRange([archive.All()[3].Id, archive.All()[10].Id, "not-there"]));
        SameAsTheFile();

        Assert.True(archive.Prune(T0.AddDays(1), retentionDays: 1 - 4.0 / (24 * 60)) > 0);
        SameAsTheFile();
        Assert.NotEmpty(archive.All());

        archive.Clear();
        SameAsTheFile();
        Assert.Empty(archive.All());
        archive.Add(Entry("After clearing", "https://after.example.com/", T0));
        SameAsTheFile();
    }

    [Fact]
    public void An_entry_holds_title_address_Space_browser_and_time_closed_and_survives_reopening_the_file()
    {
        using var temp = new TempDirectory();
        var entry = Entry("Quarterly report", "https://docs.example.com/q3", T0, "s1", ArchiveReason.Clear);
        entry.Extra = new Dictionary<string, System.Text.Json.JsonElement> { ["futureField"] = System.Text.Json.JsonDocument.Parse("{\"a\":1}").RootElement.Clone() };
        using (var archive = new ArchiveStore(temp.File("archive.sqlite")))
        {
            Assert.True(archive.Add(entry));
            Assert.False(archive.Add(entry)); // The same id twice is one entry.
        }
        using var reopened = new ArchiveStore(temp.File("archive.sqlite"));
        var read = Assert.Single(reopened.All());
        Assert.Equal((entry.Id, "Quarterly report", "https://docs.example.com/q3", "s1", "Space s1", "chrome", T0, ArchiveReason.Clear),
            (read.Id, read.Title, read.Url, read.SpaceId, read.SpaceName, read.Browser, read.ClosedAt, read.Reason));
        Assert.True(read.Extra!.ContainsKey("futureField"));
    }

    [Fact]
    public void Search_finds_words_in_title_or_address_newest_first_and_filters_by_Space()
    {
        using var archive = new ArchiveStore();
        archive.AddRange(
        [
            Entry("Q3 budget review", "https://sheets.example.com/budget", T0, "work"),
            Entry("Holiday budget", "https://notes.example.org/holiday", T0.AddHours(1), "home"),
            Entry("Recipes", "https://food.example.net/budget-meals", T0.AddHours(2), "home"),
            Entry("Unrelated", "https://example.com/", T0.AddHours(3), "work"),
        ]);

        Assert.Equal(["Recipes", "Holiday budget", "Q3 budget review"], archive.Search("budget").Select(e => e.Title));
        Assert.Equal(["Recipes", "Holiday budget"], archive.Search("budget", "home").Select(e => e.Title));
        Assert.Equal(["Q3 budget review"], archive.Search("bud q3").Select(e => e.Title));
        Assert.Equal(["Holiday budget"], archive.Search("HOLI").Select(e => e.Title));
        Assert.Empty(archive.Search("nothing-like-this"));
        Assert.Equal(["Unrelated", "Q3 budget review"], archive.Search(null, "work").Select(e => e.Title));
        Assert.Equal(4, archive.Search().Count);
        Assert.Equal(["Holiday budget"], archive.Search("budget", limit: 1, offset: 1).Select(e => e.Title));
        Assert.Equal((4, 2), (archive.Count(), archive.Count("home")));
    }

    [Theory]
    [InlineData("\"quoted")]
    [InlineData("a AND OR NOT b")]
    [InlineData("100%")]
    [InlineData("c++ *")]
    [InlineData("(((")]
    [InlineData("https://example.com/a?b=c&d=e")]
    public void Search_text_is_never_read_as_query_syntax(string text)
    {
        using var archive = new ArchiveStore();
        archive.Add(Entry("Plain", "https://example.com/a?b=c&d=e", T0));
        var found = archive.Search(text); // Must not throw.
        Assert.True(found.Count <= 1);
    }

    [Fact]
    public void Entries_are_kept_for_the_retention_period_and_forever_when_it_is_null()
    {
        using var archive = new ArchiveStore();
        archive.AddRange([Entry("Old", "https://example.com/old", T0), Entry("Recent", "https://example.com/recent", T0.AddDays(20))]);

        Assert.Equal(0, archive.Prune(T0.AddDays(29), 30));
        Assert.Equal(0, archive.Prune(T0.AddDays(400), null));
        Assert.Equal(1, archive.Prune(T0.AddDays(31), 30));
        Assert.Equal(["Recent"], archive.All().Select(e => e.Title));
        Assert.Empty(archive.Search("Old"));
    }

    [Fact]
    public void Clearing_returns_what_was_there_so_that_it_can_be_undone()
    {
        using var archive = new ArchiveStore();
        archive.AddRange([Entry("A", "https://example.com/a", T0), Entry("B", "https://example.com/b", T0.AddMinutes(1))]);
        var version = archive.Version;
        var removed = archive.Clear();
        Assert.Equal(2, removed.Count);
        Assert.Empty(archive.All());
        Assert.True(archive.Version > version);
        archive.AddRange(removed);
        Assert.Equal(["B", "A"], archive.All().Select(e => e.Title));
    }
}

public class FuzzyTests
{
    [Fact]
    public void Every_word_of_the_query_must_be_a_subsequence_of_the_title_or_the_address()
    {
        Assert.True(Fuzzy.Score("q3 bud", "Q3 budget", "https://sheets.example.com/1") > 0);
        Assert.True(Fuzzy.Score("q3 sheets", "Q3 budget", "https://sheets.example.com/1") > 0);
        Assert.Equal(0, Fuzzy.Score("q3 zebra", "Q3 budget", "https://sheets.example.com/1"));
        Assert.Equal(0, Fuzzy.Score("", "Q3 budget", "https://sheets.example.com/1"));
        Assert.True(Fuzzy.Score("qbt", "Q3 budget", "") > 0);
    }

    [Fact]
    public void A_query_found_in_order_ranks_above_one_that_only_matches_scattered_letters()
    {
        var inOrder = Fuzzy.Score("q3 bud", "Q3 budget", "https://sheets.example.com/1");
        var scattered = Fuzzy.Score("q3 bud", "Quite 3 big unused dusty", "https://example.com/");
        Assert.True(scattered > 0);
        Assert.True(inOrder > scattered);
    }

    [Fact]
    public void An_exact_substring_ranks_above_a_scattered_subsequence()
    {
        Assert.True(Fuzzy.Score("budget", "Annual budget", "") > Fuzzy.Score("budget", "Bundle gadget", ""));
    }

    [Fact]
    public void A_match_at_a_word_start_ranks_above_one_in_the_middle_of_a_word()
    {
        Assert.True(Fuzzy.Score("port", "Portfolio", "") > Fuzzy.Score("port", "Report", ""));
        Assert.True(Fuzzy.Score("port", "My Portfolio", "") > Fuzzy.Score("port", "My Report", ""));
    }

    [Fact]
    public void Matching_ignores_case_and_a_title_match_ranks_above_the_same_match_in_the_address()
    {
        Assert.Equal(Fuzzy.Score("BUDGET", "budget", ""), Fuzzy.Score("budget", "BUDGET", ""));
        Assert.True(Fuzzy.Score("budget", "Budget", "") > Fuzzy.Score("budget", "", "budget"));
    }
}
