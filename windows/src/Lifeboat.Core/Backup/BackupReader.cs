using System.Text.Json;
using System.Text.Json.Nodes;
using Lifeboat.Core.Model;

namespace Lifeboat.Core.Backup;

/// <summary>Why a backup file was refused. Tested in this order; the first that applies is the answer.</summary>
public enum BackupRefusal
{
    /// <summary>The bytes are not a JSON document.</summary>
    NotJson,
    /// <summary>The document is not an object, or its format is not "lifeboat-backup".</summary>
    WrongFormat,
    /// <summary>The file was made by a newer version of Lifeboat.</summary>
    NewerVersion,
    /// <summary>Anything else the schema rejects.</summary>
    WrongShape,
    /// <summary>The file passes the schema, but an item names a Space or a folder that is not in it.</summary>
    DanglingReference,
}

/// <summary>How many records of each kind a backup file holds.</summary>
public sealed record BackupCounts(
    int Spaces, int Favorites, int Pins, int Folders, int SplitPairs, int Rules, int Boosts, int Archive, int Tombstones)
{
    public static BackupCounts Of(LifeboatDocument document) => new(
        document.Spaces.Count,
        document.Items.Count(i => i.Kind == ItemKind.Favorite),
        document.Items.Count(i => i.Kind == ItemKind.Pin),
        document.Items.Count(i => i.Kind == ItemKind.Folder),
        document.Items.Count(i => i.Kind == ItemKind.SplitPair),
        document.Rules.Count,
        document.Boosts?.Count ?? 0,
        document.Archive?.Count ?? 0,
        document.Tombstones?.Count ?? 0);
}

/// <summary>The verdict on a backup file: either a document, or a refusal that changes nothing.</summary>
public sealed class BackupReadResult
{
    private BackupReadResult() { }

    public bool IsOk => Document is not null;
    /// <summary>The file's contents, upgraded to the current version. Null when refused.</summary>
    public LifeboatDocument? Document { get; private init; }
    /// <summary>Null when the file is accepted.</summary>
    public BackupRefusal? Reason { get; private init; }
    /// <summary>What to tell the user when the file is refused.</summary>
    public string? Message { get; private init; }
    /// <summary>Where the file is wrong, for a log or a bug report. Not for the user.</summary>
    public string? Detail { get; private init; }
    public BackupCounts? Counts { get; private init; }
    /// <summary>The version the file was written with, when it could be read.</summary>
    public int? FileVersion { get; private init; }
    /// <summary>
    /// The sites of Boosts stored with their JavaScript turned on, in file order. After an import
    /// each of them has it turned off, and the user is told why.
    /// </summary>
    public IReadOnlyList<string> JavascriptTurnedOff { get; private init; } = [];

    internal static BackupReadResult Ok(LifeboatDocument document, int fileVersion) => new()
    {
        Document = document,
        Counts = BackupCounts.Of(document),
        FileVersion = fileVersion,
        JavascriptTurnedOff = document.Boosts?.Where(b => b.JavascriptEnabled == true).Select(b => b.Site).ToArray() ?? [],
    };

    internal static BackupReadResult Refused(BackupRefusal reason, string? detail = null) => new()
    {
        Reason = reason,
        Detail = detail,
        Message = reason switch
        {
            BackupRefusal.NewerVersion => BackupReader.NewerVersionMessage,
            BackupRefusal.NotJson => "This file is damaged: it is cut off or is not a Lifeboat file. Nothing was changed.",
            BackupRefusal.WrongFormat => "This is not a Lifeboat backup file. Nothing was changed.",
            BackupRefusal.WrongShape => "This Lifeboat backup file is damaged: part of it is missing or has the wrong form. Nothing was changed.",
            _ => "This Lifeboat backup file is damaged: an item in it belongs to a Space or folder that is not in the file. Nothing was changed.",
        },
    };
}

/// <summary>
/// Reads a backup and transfer file (F9): refuses what it must, upgrades an older version through
/// the migration pipeline, validates against the shared schema and checks the references the schema
/// cannot express.
/// </summary>
public sealed class BackupReader
{
    public const string NewerVersionMessage =
        "This file was made by a newer version of Lifeboat. Update Lifeboat and try again.";

    private readonly int _currentVersion;
    private readonly IReadOnlyDictionary<int, Func<JsonObject, JsonObject>> _migrations;
    private readonly JsonSchemaLite _schema;

    /// <param name="currentVersion">The newest version this reader knows.</param>
    /// <param name="migrations">
    /// The upgrade pipeline: the entry for version N turns a version N document into version N + 1.
    /// A file older than <paramref name="currentVersion"/> runs through every step from its own
    /// version up. Version 1 is the first version, so today the pipeline is empty.
    /// </param>
    /// <param name="schema">The schema of the current version. Null means the shared version 1 schema.</param>
    public BackupReader(
        int currentVersion = LifeboatDocument.CurrentVersion,
        IReadOnlyDictionary<int, Func<JsonObject, JsonObject>>? migrations = null,
        JsonSchemaLite? schema = null)
    {
        _currentVersion = currentVersion;
        _migrations = migrations ?? new Dictionary<int, Func<JsonObject, JsonObject>>();
        _schema = schema ?? JsonSchemaLite.Backup;
    }

    public static BackupReader Default { get; } = new();

    public BackupReadResult Read(ReadOnlySpan<byte> bytes)
    {
        JsonNode? root;
        try
        {
            root = JsonNode.Parse(LifeboatJson.WithoutBom(bytes), documentOptions: new JsonDocumentOptions
            {
                AllowTrailingCommas = false,
                CommentHandling = JsonCommentHandling.Disallow,
            });
        }
        catch (JsonException e)
        {
            return BackupReadResult.Refused(BackupRefusal.NotJson, e.Message);
        }

        if (root is not JsonObject document ||
            document["format"] is not JsonValue format || format.GetValueKind() != JsonValueKind.String ||
            format.GetValue<string>() != LifeboatDocument.FormatName)
            return BackupReadResult.Refused(BackupRefusal.WrongFormat, "format is not lifeboat-backup");

        // The version is looked at before the shape, so a newer file with a layout this reader cannot
        // follow is still called newer, not damaged.
        int? fileVersion = null;
        if (document["version"] is JsonValue versionValue && versionValue.GetValueKind() == JsonValueKind.Number)
        {
            using var parsed = JsonDocument.Parse(versionValue.ToJsonString());
            if (JsonSchemaLite.IsInteger(parsed.RootElement))
            {
                var number = parsed.RootElement.GetDouble();
                if (number > _currentVersion) return BackupReadResult.Refused(BackupRefusal.NewerVersion, $"version {number}");
                fileVersion = (int)number;
            }
        }

        if (fileVersion is { } from and >= 1 && from < _currentVersion)
        {
            for (var version = from; version < _currentVersion; version++)
            {
                if (!_migrations.TryGetValue(version, out var upgrade))
                    return BackupReadResult.Refused(BackupRefusal.WrongShape, $"no upgrade from version {version}");
                try
                {
                    document = upgrade(document);
                }
                catch (Exception e) when (e is InvalidOperationException or JsonException or KeyNotFoundException or FormatException)
                {
                    return BackupReadResult.Refused(BackupRefusal.WrongShape, $"upgrade from version {version} failed: {e.Message}");
                }
                document["version"] = version + 1;
            }
        }

        using (var element = JsonDocument.Parse(document.ToJsonString()))
        {
            var error = _schema.Validate(element.RootElement);
            if (error is not null) return BackupReadResult.Refused(BackupRefusal.WrongShape, error);
        }

        LifeboatDocument result;
        try
        {
            result = LifeboatJson.Deserialize<LifeboatDocument>(document);
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException or FormatException)
        {
            return BackupReadResult.Refused(BackupRefusal.WrongShape, e.Message);
        }

        var (reason, detail) = CheckIntegrity(result);
        return reason is { } refusal
            ? BackupReadResult.Refused(refusal, detail)
            : BackupReadResult.Ok(result, fileVersion ?? _currentVersion);
    }

    /// <summary>
    /// The rules the schema states only in prose. A file that breaks one is refused whole, because
    /// importing the rest would silently lose or misplace what the user still has.
    /// </summary>
    internal static (BackupRefusal? Reason, string? Detail) CheckIntegrity(LifeboatDocument document)
    {
        var spaceIds = document.Spaces.Select(s => s.Id).ToHashSet(StringComparer.Ordinal);
        if (spaceIds.Count != document.Spaces.Count) return (BackupRefusal.WrongShape, "two Spaces share an id");

        var items = new Dictionary<string, Item>(StringComparer.Ordinal);
        foreach (var item in document.Items)
            if (!items.TryAdd(item.Id, item)) return (BackupRefusal.WrongShape, $"two items share the id {item.Id}");

        foreach (var item in document.Items)
        {
            if (item.Kind == ItemKind.Favorite)
            {
                if (item.SpaceId is not null) return (BackupRefusal.WrongShape, $"favorite {item.Id} names a Space");
                if (item.ParentId is not null) return (BackupRefusal.DanglingReference, $"favorite {item.Id} names a folder");
            }
            else
            {
                if (item.SpaceId is null || !spaceIds.Contains(item.SpaceId))
                    return (BackupRefusal.DanglingReference, $"item {item.Id} names a Space that is not in the file");
                if (item.ParentId is not null &&
                    (!items.TryGetValue(item.ParentId, out var parent) || parent.Kind != ItemKind.Folder || parent.SpaceId != item.SpaceId))
                    return (BackupRefusal.DanglingReference, $"item {item.Id} names a folder that is not in its Space");
            }

            if (item.Kind != ItemKind.Folder && string.IsNullOrWhiteSpace(item.Url))
                return (BackupRefusal.WrongShape, $"item {item.Id} has no address");
            if (item.Kind == ItemKind.SplitPair && string.IsNullOrWhiteSpace(item.SecondUrl))
                return (BackupRefusal.WrongShape, $"split pair {item.Id} has no second address");
        }

        foreach (var item in document.Items)
        {
            // Walk up to the top. More steps than there are items means a loop.
            var depth = 0;
            for (var current = item; current.ParentId is not null; current = items[current.ParentId])
                if (++depth > items.Count) return (BackupRefusal.WrongShape, $"item {item.Id} is inside itself");
            var allowed = item.Kind == ItemKind.Folder ? Sidebar.SidebarRules.MaxFolderDepth - 1 : Sidebar.SidebarRules.MaxFolderDepth;
            if (depth > allowed) return (BackupRefusal.WrongShape, $"item {item.Id} is nested too deep");
        }
        return (null, null);
    }
}
