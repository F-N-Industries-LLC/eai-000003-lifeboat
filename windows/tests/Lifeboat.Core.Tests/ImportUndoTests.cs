using Lifeboat.Core.Backup;
using Lifeboat.Core.Model;
using Lifeboat.Core.Routing;
using Lifeboat.Core.Session;
using Lifeboat.Core.Sidebar;
using Lifeboat.Drivers;
using Lifeboat.Pairing;

namespace Lifeboat.Tests;

/// <summary>
/// F9 and constitution principle 8: Undo of a backup import takes back what the import did and
/// nothing else. Whatever the user (or a paired extension) changed after the import stays, and the
/// Undo is offered only for a short while.
/// </summary>
public class Import_undo
{
    /// <summary>A first PC with a Work Space holding a pin, a rule, and a setting; its backup file.</summary>
    private static async Task<(byte[] File, string WorkId, string PinId, string RuleId)> SourceFileAsync()
    {
        using var first = World.WithChromeAndEdge(out _, out _);
        await first.SetUpAsync();
        var work = first.AddSpace("Work", "chrome");
        var pin = first.AddPin(work, "Tracker", "https://tracker.example.com/");
        var rule = first.Session.Edit(e => RuleEditing.Add(e, MatchType.HostIs, "zoom.example.com", null, DestinationKind.Space, work.Id));
        first.Session.UpdateSettings(s => s.ArchiveRetentionDays = 90);
        return (first.Session.ExportBackupBytes(), work.Id, pin.Id, rule.Id);
    }

    /// <summary>The review probe W1: Merge import, wait, add a pin, Undo. The pin stays; what the import added goes.</summary>
    [Fact]
    public async Task Undoing_a_Merge_import_keeps_a_pin_made_after_it_and_removes_what_the_import_added()
    {
        var (file, workId, pinId, ruleId) = await SourceFileAsync();
        using var second = World.WithChromeAndEdge(out _, out _);
        await second.SetUpAsync();
        var home = second.AddSpace("Home", "chrome");
        await second.Session.ApplyImportAsync(second.Session.PreviewImport(file, merge: true).Plan!);
        Assert.NotNull(second.Session.Document.Space(workId));

        second.Clock.Advance(TimeSpan.FromMinutes(5));
        var pin = second.AddPin(home, "Made after", "https://after.example.com/");
        Assert.Equal("Import (Merge)", second.Session.Undo.Latest?.Label);
        Assert.True(await second.Session.Undo.UndoAsync());

        var document = second.Session.Document;
        Assert.NotNull(document.Item(pin.Id));
        Assert.NotNull(document.Space(home.Id));
        Assert.Null(document.Space(workId));
        Assert.Null(document.Item(pinId));
        Assert.Null(document.Rule(ruleId));
        Assert.Equal(30, document.Settings.ArchiveRetentionDays); // The default again: the key the import set is unset.
        Assert.False(document.Settings.Has("archiveRetentionDays"));
        // What the Undo removed is tombstoned, so a paired extension's copy does not bring it back.
        Assert.Contains(document.Tombstones ?? [], t => t.Id == workId);
        Assert.Contains(document.Tombstones ?? [], t => t.Id == pinId);
    }

    [Fact]
    public async Task Changes_made_after_the_import_survive_its_Undo()
    {
        var (file, workId, pinId, ruleId) = await SourceFileAsync();
        using var second = World.WithChromeAndEdge(out _, out _);
        await second.SetUpAsync();
        var home = second.AddSpace("Home", "chrome");
        var own = second.AddPin(home, "Own", "https://own.example.com/");
        await second.Session.ApplyImportAsync(second.Session.PreviewImport(file, merge: true).Plan!);

        // After the import: a record deleted, an imported record changed, a new pin in an imported
        // Space, an imported setting changed again, and a new rule.
        second.Session.Edit(e => ItemEditing.Delete(e, own.Id));
        second.Session.Edit(e => ItemEditing.Rename(e, pinId, "Board"));
        var later = second.AddPin(second.Session.Document.Space(workId)!, "Later", "https://later.example.com/");
        second.Session.UpdateSettings(s => s.ArchiveRetentionDays = 30);
        var newRule = second.Session.Edit(e => RuleEditing.Add(e, MatchType.HostIs, "new.example.com", null, DestinationKind.MiniWindow, null));

        Assert.True(await second.Session.Undo.UndoAsync());

        var document = second.Session.Document;
        Assert.Null(document.Item(own.Id)); // Deleted after the import: Undo does not bring it back.
        Assert.Equal("Board", document.Item(pinId)?.DisplayTitle); // Changed since: kept.
        Assert.NotNull(document.Item(later.Id));
        Assert.NotNull(document.Space(workId)); // It holds something the import did not add.
        Assert.Equal(30, document.Settings.ArchiveRetentionDays);
        Assert.NotNull(document.Rule(newRule.Id));
        Assert.Null(document.Rule(ruleId)); // Untouched since the import: taken back.
        Assert.Contains(document.Tombstones ?? [], t => t.Id == own.Id);
    }

    [Fact]
    public async Task Undoing_a_Replace_import_brings_back_what_it_removed_and_keeps_what_was_made_after_it()
    {
        var (file, workId, _, _) = await SourceFileAsync();
        using var second = World.WithChromeAndEdge(out _, out _);
        await second.SetUpAsync();
        var old = second.AddSpace("Old", "chrome");
        var oldPin = second.AddPin(old, "Old pin", "https://old.example.com/");
        await second.Session.ApplyImportAsync(second.Session.PreviewImport(file, merge: false).Plan!);
        Assert.Null(second.Session.Document.Space(old.Id));

        var made = second.Session.CreateSpace("Made after", "edge");
        Assert.True(await second.Session.Undo.UndoAsync());

        var document = second.Session.Document;
        Assert.NotNull(document.Space(old.Id));
        Assert.NotNull(document.Item(oldPin.Id));
        Assert.DoesNotContain(document.Tombstones ?? [], t => t.Id == old.Id || t.Id == oldPin.Id);
        Assert.NotNull(document.Space(made.Id));
        Assert.Null(document.Space(workId));
    }

    [Fact]
    public async Task Undoing_a_Replace_import_puts_back_the_tabs_that_were_waiting_for_their_Space()
    {
        var (file, _, _, _) = await SourceFileAsync();
        using var second = World.WithChromeAndEdge(out _, out var edge);
        await second.SetUpAsync();
        var old = second.AddSpace("Old", "edge");
        await second.Session.ActivateSpaceAsync(old.Id);
        edge.SimOpenWindow([("Waiting", "https://waiting.example.com/")]);
        edge.SimQuit();
        Assert.Single(second.Session.DormantTabs);

        await second.Session.ApplyImportAsync(second.Session.PreviewImport(file, merge: false).Plan!);
        Assert.Empty(second.Session.DormantTabs);
        Assert.Contains(second.Archive.All(), e => e.Url == "https://waiting.example.com/");

        Assert.True(await second.Session.Undo.UndoAsync());

        Assert.Equal(["https://waiting.example.com/"], second.Session.DormantTabs.Where(d => d.SpaceId == old.Id).Select(d => d.Url));
        Assert.Empty(second.Archive.All());
    }

    [Fact]
    public async Task The_Undo_of_an_import_is_offered_only_for_a_short_while()
    {
        var (file, workId, _, _) = await SourceFileAsync();
        using var second = World.WithChromeAndEdge(out _, out _);
        await second.SetUpAsync();
        var undo = await second.Session.ApplyImportAsync(second.Session.PreviewImport(file, merge: true).Plan!);

        Assert.Equal(undo.CreatedAt + LifeboatSession.ImportUndoLifetime, undo.ExpiresAt);
        second.Clock.Advance(LifeboatSession.ImportUndoLifetime);

        Assert.Null(second.Session.Undo.Latest);
        Assert.False(await second.Session.Undo.UndoAsync(undo.Id));
        Assert.NotNull(second.Session.Document.Space(workId));
    }

    /// <summary>
    /// Review finding 13. Undoing an import while paired is a new change (pairing-protocol.md, Data):
    /// what it restores is stamped now and what it removes is tombstoned now, so the extension's
    /// copy, which still holds the import, cannot bring the import back through the paired merge.
    /// </summary>
    [Fact]
    public async Task Undoing_an_import_while_paired_sticks_when_the_extension_sends_back_its_copy_of_the_import()
    {
        await using var paired = new PairedWorld();
        await paired.Session.CompleteSetupAsync([BrowserId.Chrome]);
        var work = paired.World.AddSpace("Work", "chrome");
        var p1 = paired.World.AddPin(work, "Tracker", "https://tracker.example.com/");
        await using var extension = await paired.PairedExtensionAsync();
        await extension.SendDocumentAsync(paired.Session.Document); // First exchange: both descend from the same document.
        await extension.WaitForAsync(MessageTypes.DataReplace);

        // A file, made later elsewhere, in which P1 was deleted and P2 added.
        paired.World.Clock.Advance(TimeSpan.FromMinutes(5));
        var fileDocument = paired.Session.Document.Clone();
        fileDocument.Items.RemoveAll(i => i.Id == p1.Id);
        fileDocument.Tombstones = [.. fileDocument.Tombstones ?? [], new Tombstone { Id = p1.Id, DeletedAt = paired.World.Clock.GetUtcNow() }];
        var p2 = new Item
        {
            Id = LifeboatJson.NewId(), Kind = ItemKind.Pin, SpaceId = work.Id, Title = "Roadmap", Url = "https://roadmap.example.com/",
            Order = 50, UpdatedAt = paired.World.Clock.GetUtcNow(),
        };
        fileDocument.Items.Add(p2);
        var file = BackupExporter.ToBytes(BackupExporter.Build(fileDocument, paired.World.Clock.GetUtcNow(), null));

        paired.World.Clock.Advance(TimeSpan.FromMinutes(1));
        var replaces = extension.Of(MessageTypes.DataReplace).Count();
        await paired.Session.ApplyImportAsync(paired.Session.PreviewImport(file, merge: true).Plan!);
        await extension.WaitForAsync(MessageTypes.DataReplace, replaces + 1);
        // What the extension now holds: the import, P1 tombstoned and P2 there.
        var extensionCopy = extension.LatestDocument!;
        Assert.Null(extensionCopy.Item(p1.Id));
        Assert.Contains(extensionCopy.Tombstones ?? [], t => t.Id == p1.Id);
        Assert.NotNull(extensionCopy.Item(p2.Id));

        paired.World.Clock.Advance(TimeSpan.FromMinutes(1));
        Assert.True(await paired.Session.Undo.UndoAsync());
        Assert.NotNull(paired.Session.Document.Item(p1.Id));
        Assert.Null(paired.Session.Document.Item(p2.Id));

        // The extension's merge keeps its own copy (its tombstone for P1, its P2), older than the Undo, and sends it back.
        paired.World.Clock.Advance(TimeSpan.FromMinutes(1));
        replaces = extension.Of(MessageTypes.DataReplace).Count();
        await extension.SendDocumentAsync(extensionCopy);
        await extension.WaitForAsync(MessageTypes.DataReplace, replaces + 1);

        var document = paired.Session.Document;
        Assert.NotNull(document.Item(p1.Id));
        Assert.DoesNotContain(document.Tombstones ?? [], t => t.Id == p1.Id);
        Assert.Null(document.Item(p2.Id));
        Assert.Contains(document.Tombstones ?? [], t => t.Id == p2.Id);
        var merged = extension.LatestDocument!;
        Assert.NotNull(merged.Item(p1.Id));
        Assert.Null(merged.Item(p2.Id));
    }

    // ---- ImportChanges on its own ----

    [Fact]
    public void Boosts_the_fallback_and_changed_records_get_their_earlier_values_back()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        var space = world.AddSpace("Home", "chrome");
        world.Store.Update(e => (e.Document.Boosts ??= []).Add(new Boost { Id = "boost-1", Site = "a.example.com", Enabled = true }));
        var before = world.Store.Document.Clone();

        var after = before.Clone();
        after.Boosts!.Single().Enabled = false;
        after.Boosts!.Add(new Boost { Id = "boost-2", Site = "b.example.com", Enabled = true });
        after.RoutingFallback.Kind = FallbackKind.ActiveSpace;
        after.Spaces.Single().Name = "Imported name";
        var changes = ImportChanges.Between(before, after);
        Assert.False(changes.IsEmpty);
        Assert.True(ImportChanges.Between(before, before.Clone()).IsEmpty);
        world.Store.Replace(after);

        world.Store.Update(changes.Revert);

        var document = world.Store.Document;
        Assert.Equal(["boost-1"], document.Boosts!.Select(b => b.Id));
        Assert.True(document.Boost("boost-1")!.Enabled);
        Assert.Equal(before.RoutingFallback.Kind, document.RoutingFallback.Kind);
        Assert.Equal("Home", document.Space(space.Id)!.Name);
        Assert.Contains(document.Tombstones!, t => t.Id == "boost-2");
    }

    [Fact]
    public void A_folder_the_import_added_stays_while_it_holds_something_put_there_since()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        var space = world.AddSpace("Home", "chrome");
        var before = world.Store.Document.Clone();
        var folder = world.AddFolder(space, "Imported folder");
        var importedPin = world.AddPin(space, "Imported pin", "https://imported.example.com/", folder.Id);
        var changes = ImportChanges.Between(before, world.Store.Document);
        var later = world.AddPin(space, "Later", "https://later.example.com/", folder.Id);

        world.Store.Update(changes.Revert);

        var document = world.Store.Document;
        Assert.NotNull(document.Item(folder.Id));
        Assert.NotNull(document.Item(later.Id));
        Assert.Null(document.Item(importedPin.Id));
    }
}
