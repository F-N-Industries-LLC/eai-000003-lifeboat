using System.Text;
using System.Text.Json.Nodes;
using Lifeboat.Core.Model;

namespace Lifeboat.Tests;

/// <summary>
/// Review finding 23. shared/schema/README.md, Import: Replace: settings.settingsUpdatedAt is taken
/// from the file as it is (and is absent when the file has none); an import stamps no setting and no record.
/// </summary>
public class Replace_import_keeps_the_files_setting_stamps
{
    private const string FileStamps = """{"archiveRetentionDays":"2026-03-04T05:06:07Z","sidebarTextSize":"2026-02-01T00:00:00Z"}""";

    /// <summary>A backup file with two settings, and the given settingsUpdatedAt (null: none).</summary>
    private static async Task<byte[]> FileAsync(string? stamps)
    {
        using var source = World.WithChromeAndEdge(out _, out _);
        await source.SetUpAsync();
        source.AddSpace("Work", "chrome");
        source.Session.UpdateSettings(s => s.ArchiveRetentionDays = 90);
        var node = JsonNode.Parse(source.Session.ExportBackupBytes())!;
        var settings = node["settings"]!.AsObject();
        settings["sidebarTextSize"] = "large";
        settings.Remove("settingsUpdatedAt");
        if (stamps is not null) settings["settingsUpdatedAt"] = JsonNode.Parse(stamps);
        return Encoding.UTF8.GetBytes(node.ToJsonString());
    }

    /// <summary>A device that changed its own settings after a while, so it holds stamps of its own, later than the file's.</summary>
    private static async Task<World> DeviceAsync()
    {
        var device = World.WithChromeAndEdge(out _, out _);
        await device.SetUpAsync();
        device.Clock.Advance(TimeSpan.FromDays(400));
        device.Session.UpdateSettings(s => s.ArchiveRetentionDays = 7);
        Assert.True(device.Session.Document.Settings.Raw["settingsUpdatedAt"] is JsonObject { Count: > 0 });
        return device;
    }

    [Fact]
    public async Task A_Replace_import_keeps_settingsUpdatedAt_exactly_as_in_the_file()
    {
        var file = await FileAsync(FileStamps);
        using var device = await DeviceAsync();
        device.Clock.Advance(TimeSpan.FromHours(1));

        await device.Session.ApplyImportAsync(device.Session.PreviewImport(file, merge: false).Plan!);

        var settings = device.Session.Document.Settings;
        Assert.Equal(90, settings.ArchiveRetentionDays);
        JsonAssert.Same(JsonNode.Parse(FileStamps), settings.Raw["settingsUpdatedAt"]);
        // And as it is written to disk.
        var saved = JsonNode.Parse(File.ReadAllBytes(device.Directory.File(Lifeboat.Core.Store.DocumentStore.FileName)));
        JsonAssert.Same(JsonNode.Parse(FileStamps), saved!["settings"]!["settingsUpdatedAt"]);
    }

    [Fact]
    public async Task A_Replace_import_of_a_file_without_settingsUpdatedAt_leaves_none()
    {
        var file = await FileAsync(null);
        using var device = await DeviceAsync();
        device.Clock.Advance(TimeSpan.FromHours(1));

        await device.Session.ApplyImportAsync(device.Session.PreviewImport(file, merge: false).Plan!);

        var settings = device.Session.Document.Settings;
        Assert.Equal(90, settings.ArchiveRetentionDays);
        Assert.False(settings.Raw.ContainsKey("settingsUpdatedAt"));
    }
}
