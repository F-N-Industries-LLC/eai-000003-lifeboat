using System.Collections.ObjectModel;
using Lifeboat.Core.ArcImport;
using Lifeboat.Core.Backup;
using Lifeboat.Core.Import;
using Lifeboat.Core.Session;

namespace Lifeboat.App.ViewModels;

/// <summary>A Space in the Arc import preview: a tick, and the home browser the user gives it.</summary>
public sealed class ArcSpaceRowViewModel : ObservableObject
{
    private readonly Action _changed;
    private bool _isTicked = true;
    private BrowserChoice? _home;

    internal ArcSpaceRowViewModel(ArcSpaceInfo info, IReadOnlyList<BrowserChoice> browsers, BrowserChoice? home, Action changed)
    {
        Info = info;
        Browsers = browsers;
        _home = home;
        _changed = changed;
    }

    public ArcSpaceInfo Info { get; }
    public string Name => Info.Name;
    public string Color => Info.Color;
    public string Icon => IconText.For(Info.Icon, Info.Name);
    public IReadOnlyList<BrowserChoice> Browsers { get; }

    /// <summary>Untick a Space to leave it out (F2 requirement 2).</summary>
    public bool IsTicked
    {
        get => _isTicked;
        set { if (Set(ref _isTicked, value)) _changed(); }
    }

    /// <summary>The Space's home browser (F2 requirement 4). The first connected browser unless the user chooses another.</summary>
    public BrowserChoice? Home
    {
        get => _home;
        set { if (value is not null && Set(ref _home, value)) _changed(); }
    }

    /// <summary>The Arc profile the Space was on, shown beside it (X1 item 5).</summary>
    public string ProfileText => $"Arc profile: {Info.ArcProfile}";
    /// <summary>Said when the file does not say where the Space's pinned tabs are, so it comes in empty (X1 item 2).</summary>
    public string? Note => Info.NoteText;
    public bool HasNote => Info.NoteText is not null;

    public string AutomationName =>
        $"Space {Name}, {ProfileText}, {(IsTicked ? "will be imported" : "left out")}{(HasNote ? ". " + Note : "")}";

    /// <summary>What UI Automation names the row's item container: without this a screen reader would read the type name.</summary>
    public override string ToString() => AutomationName;
}

public enum ArcImportStep
{
    /// <summary>Looking for the file, or waiting for the user to choose one.</summary>
    Locate,
    /// <summary>The file was read: counts, Spaces to tick, home browsers.</summary>
    Preview,
    /// <summary>Imported. The summary names what could not be brought in.</summary>
    Done,
    /// <summary>The file could not be imported. Nothing was changed.</summary>
    Failed,
}

/// <summary>
/// The Arc import wizard (F2): find the sidebar file or take one the user chooses, show what it
/// holds, let the user untick Spaces and pick home browsers, import, and say what was left out.
/// Nothing changes until the user confirms, and a file that cannot be read changes nothing.
/// </summary>
public sealed class ArcImportViewModel : ScreenViewModel
{
    private readonly AppServices _services;
    private readonly LifeboatSession _session;
    private ArcImportStep _step = ArcImportStep.Locate;
    private ArcSidebar? _sidebar;
    private ArcImportPlan? _plan;
    private (string Path, string? Boosts)? _pendingFile;
    private string? _filePath;
    private string? _error;
    private bool _arcIsRunning;

    public ArcImportViewModel(AppServices services)
    {
        _services = services;
        _session = services.Session;
        ChooseFileCommand = new RelayCommand(ChooseFile);
        UseFoundCommand = new RelayCommand(p => { if (p is ArcSidebarLocator.Found found) Read(found.SidebarPath, found.BoostsFolder); });
        RetryCommand = new RelayCommand(() => { if (_pendingFile is { } file) Read(file.Path, file.Boosts); });
        ImportAnywayCommand = new RelayCommand(() => { if (_pendingFile is { } file) Read(file.Path, file.Boosts, evenIfArcIsRunning: true); });
        ImportCommand = new RelayCommand(Import, () => _step == ArcImportStep.Preview && _plan is { ChangesNothing: false });
        BackCommand = new RelayCommand(() => Step = ArcImportStep.Locate);
        CloseCommand = new RelayCommand(RequestClose);
    }

    public override string Title => "Import from Arc";

    public ArcImportStep Step
    {
        get => _step;
        private set
        {
            if (!Set(ref _step, value)) return;
            Raise(nameof(IsLocating));
            Raise(nameof(IsPreviewing));
            Raise(nameof(IsDone));
            Raise(nameof(IsFailed));
            ImportCommand.RaiseCanExecuteChanged();
        }
    }

    public bool IsLocating => _step == ArcImportStep.Locate;
    public bool IsPreviewing => _step == ArcImportStep.Preview;
    public bool IsDone => _step == ArcImportStep.Done;
    public bool IsFailed => _step == ArcImportStep.Failed;

    /// <summary>Arc sidebar files found on this PC, most recently written first.</summary>
    public ObservableCollection<ArcSidebarLocator.Found> Found { get; } = [];
    public bool HasFound => Found.Count > 0;
    public string LocateText => HasFound
        ? "Lifeboat found Arc's sidebar on this PC."
        : "Lifeboat did not find Arc's sidebar on this PC. If you have a copy of StorableSidebar.json, choose it.";

    public string? FilePath { get => _filePath; private set => Set(ref _filePath, value); }

    /// <summary>F2 requirement 7: Arc must be quit first, because it may be writing the file.</summary>
    public bool ArcIsRunning { get => _arcIsRunning; private set => Set(ref _arcIsRunning, value); }
    public string ArcRunningMessage => ArcRunningCheck.Message;
    /// <summary>X1 item 10: Import Anyway is offered, with a note that the copy may be a few seconds old.</summary>
    public string ImportAnywayNote => ArcRunningCheck.ImportAnywayNote;

    public ObservableCollection<ArcSpaceRowViewModel> Spaces { get; } = [];
    /// <summary>What the file holds with the ticked Spaces: "3 Spaces, 40 pinned tabs".</summary>
    public string PreviewText => _plan?.Preview.Counts.PreviewText() ?? "";

    /// <summary>What this import would add to what is already here.</summary>
    public string AddedText
    {
        get
        {
            if (_plan is null) return "";
            var added = _plan.Added;
            if (_plan.ChangesNothing) return "Everything in this file is already in Lifeboat. There is nothing to import.";
            if (_plan.AddedIds.Count == 0) return "Everything in this file is already in Lifeboat. Importing only notes which items came from Arc, so a later import finds them again.";
            var already = _plan.Preview.Counts.PinnedTabs + _plan.Preview.Counts.Favorites + _plan.Preview.Counts.Folders - added.PinnedTabs - added.Favorites - added.Folders;
            var text = $"This import adds {added.PreviewText()}.";
            return already > 0 ? $"{text} The rest is already in Lifeboat and is left as it is." : text;
        }
    }

    public string NoTabsNote => "Importing opens no tabs. Imported items appear closed until you click them.";

    /// <summary>What was imported, then what could not be (F2 requirement 8).</summary>
    public ObservableCollection<string> Summary { get; } = [];
    public string? Error { get => _error; private set => Set(ref _error, value); }

    public RelayCommand ChooseFileCommand { get; }
    public RelayCommand UseFoundCommand { get; }
    public RelayCommand RetryCommand { get; }
    public RelayCommand ImportAnywayCommand { get; }
    public RelayCommand ImportCommand { get; }
    public RelayCommand BackCommand { get; }
    public RelayCommand CloseCommand { get; }

    /// <summary>Look for Arc's sidebar. When exactly one is found it is read straight away.</summary>
    public Task LoadAsync()
    {
        Found.Clear();
        foreach (var found in _services.FindArcSidebars()) Found.Add(found);
        Raise(nameof(HasFound));
        Raise(nameof(LocateText));
        if (Found.Count == 1) Read(Found[0].SidebarPath, Found[0].BoostsFolder);
        return Task.CompletedTask;
    }

    private void ChooseFile()
    {
        var path = _services.Dialogs.PickFileToOpen("Choose Arc's sidebar file", "Arc sidebar (StorableSidebar.json)", "*.json");
        if (path is null) return;
        var folder = Path.GetDirectoryName(path);
        Read(path, folder is null ? null : ArcSidebarLocator.BoostsBeside(folder));
    }

    /// <summary>
    /// Read a sidebar file and show its preview. Changes nothing, and never writes to Arc's file. While
    /// Arc is running the user is asked to quit it first, and may choose Import Anyway instead.
    /// </summary>
    public void Read(string path, string? boostsFolder, bool evenIfArcIsRunning = false)
    {
        FilePath = path;
        _pendingFile = (path, boostsFolder);
        ArcIsRunning = _services.IsArcRunning();
        if (ArcIsRunning && !evenIfArcIsRunning)
        {
            Step = ArcImportStep.Locate;
            return;
        }

        ArcParseOutcome outcome;
        try
        {
            outcome = ArcImporter.ReadFile(path, boostsFolder);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            Fail($"Arc's sidebar file could not be opened. {e.Message} Nothing was changed.");
            return;
        }
        if (!outcome.IsOk)
        {
            Fail(outcome.Message ?? "Arc's sidebar file could not be imported. Nothing was changed.");
            return;
        }

        _sidebar = outcome.Sidebar;
        var browsers = _session.Drivers.Select(d => new BrowserChoice(d.Descriptor.Id.Value, d.Descriptor.DisplayName, true)).ToList();
        var defaultHome = browsers.FirstOrDefault(b => b.Id == _session.DefaultHomeBrowser()) ?? browsers.FirstOrDefault();
        Spaces.Clear();
        foreach (var space in _sidebar!.Spaces) Spaces.Add(new ArcSpaceRowViewModel(space, browsers, defaultHome, Replan));
        Error = null;
        Replan();
        Step = ArcImportStep.Preview;
    }

    private void Fail(string message)
    {
        _sidebar = null;
        _plan = null;
        Error = message;
        Step = ArcImportStep.Failed;
    }

    private void Replan()
    {
        if (_sidebar is null) return;
        var unticked = Spaces.Where(s => !s.IsTicked).Select(s => s.Name).ToHashSet(StringComparer.Ordinal);
        var homes = Spaces.Where(s => s.Home is not null).ToDictionary(s => s.Name, s => new SpaceHome(s.Home!.Id), StringComparer.Ordinal);
        _plan = _session.PlanArcImport(_sidebar, unticked, homes);
        Raise(nameof(PreviewText));
        Raise(nameof(AddedText));
        ImportCommand.RaiseCanExecuteChanged();
    }

    private void Import()
    {
        if (_plan is not { } plan) return;
        // Plan again against the document as it is now, in case something changed while the preview was open.
        Replan();
        plan = _plan!;
        _session.ApplyArcImport(plan);

        Summary.Clear();
        Summary.Add($"Imported {plan.Added.PreviewText()}.");
        var skipped = plan.Preview.Skipped;
        void Skipped(int count, string one, string many)
        {
            if (count > 0) Summary.Add($"Not imported: {count} {(count == 1 ? one : many)}.");
        }
        Skipped(skipped.UnpinnedTabs, "unpinned tab", "unpinned tabs");
        Skipped(skipped.Easels, "Easel", "Easels");
        Skipped(skipped.Boosts, "Boost", "Boosts");
        Skipped(skipped.SplitViews, "split view", "split views");
        Skipped(skipped.Duplicates, "duplicate of an item already imported", "duplicates of items already imported");
        Skipped(skipped.Orphans, "tab or folder whose own folder is missing from Arc's file", "tabs or folders whose own folder is missing from Arc's file");
        Skipped(skipped.Other, "other entry (a note, a live folder or a page that is not a web address)", "other entries (notes, live folders and pages that are not web addresses)");
        foreach (var empty in plan.Preview.Spaces.Where(s => s.NoteText is not null))
            Summary.Add($"The Space “{empty.Name}” was imported empty: Arc's file does not say where its pinned tabs are.");
        if (plan.FavoritesNotPlaced > 0)
            Summary.Add($"{plan.FavoritesNotPlaced} favorites beyond the first 12 had no Space to go to and were left out.");
        Summary.Add("You can undo the whole import with Undo.");
        Step = ArcImportStep.Done;
    }
}

public enum BackupStep { Choose, Preview, Done }

/// <summary>
/// Backup and transfer (F9): export everything to one file, and import one with Merge or Replace,
/// previewing the result before anything changes. Also lists the automatic daily copies.
/// </summary>
public sealed class BackupViewModel : ScreenViewModel
{
    private readonly AppServices _services;
    private readonly LifeboatSession _session;
    private bool _includeArchive;
    private bool _merge = true;
    private BackupStep _step = BackupStep.Choose;
    private byte[]? _file;
    private ImportPreview? _preview;
    private string? _importPath;
    private string? _error;
    private string? _exportedTo;

    public BackupViewModel(AppServices services)
    {
        _services = services;
        _session = services.Session;
        ExportCommand = new RelayCommand(Export);
        ChooseImportFileCommand = new RelayCommand(ChooseImportFile);
        ApplyCommand = new AsyncCommand(ApplyAsync, () => _preview is { IsOk: true } && _step == BackupStep.Preview, services.Report);
        BackCommand = new RelayCommand(() => Step = BackupStep.Choose);
        OpenBackupFolderCommand = new RelayCommand(() => services.Opener.Open(_session.DailyBackups.Directory));
        CloseCommand = new RelayCommand(RequestClose);
    }

    public override string Title => "Backup and transfer";

    public BackupStep Step
    {
        get => _step;
        private set
        {
            if (!Set(ref _step, value)) return;
            Raise(nameof(IsChoosing));
            Raise(nameof(IsPreviewing));
            Raise(nameof(IsDone));
            ApplyCommand.RaiseCanExecuteChanged();
        }
    }

    public bool IsChoosing => _step == BackupStep.Choose;
    public bool IsPreviewing => _step == BackupStep.Preview;
    public bool IsDone => _step == BackupStep.Done;

    /// <summary>The archive is written only when the user asks for it (F9 requirement 1).</summary>
    public bool IncludeArchive { get => _includeArchive; set => Set(ref _includeArchive, value); }
    public string? ExportedTo { get => _exportedTo; private set { if (Set(ref _exportedTo, value)) Raise(nameof(HasExported)); } }
    public bool HasExported => _exportedTo is not null;
    public string ExportExplanation => "One file with your Spaces, favorites, pinned items, folders, routing rules, Boosts and settings. The same file opens in Lifeboat for Mac and in the Lifeboat extension.";

    /// <summary>Merge keeps what is here and adds what is new; Replace makes this PC match the file (F9 requirement 2).</summary>
    public bool Merge
    {
        get => _merge;
        set
        {
            if (!Set(ref _merge, value)) return;
            Raise(nameof(Replace));
            if (_file is not null) BuildPreview();
        }
    }

    public bool Replace { get => !_merge; set => Merge = !value; }
    public string? ImportPath { get => _importPath; private set => Set(ref _importPath, value); }
    public string? Error { get => _error; private set { if (Set(ref _error, value)) Raise(nameof(HasError)); } }
    public bool HasError => _error is not null;
    /// <summary>What the import will do, line by line. Shown before anything is applied.</summary>
    public ObservableCollection<string> PreviewLines { get; } = [];
    public string ApplyLabel => _merge ? "Merge into this PC" : "Replace what is on this PC";

    /// <summary>The automatic daily copies, newest first (F9 requirement 4: one a day, the last 7 kept).</summary>
    public IReadOnlyList<string> DailyBackups => _session.DailyBackups.Files().Reverse().Select(Path.GetFileName).OfType<string>().ToArray();
    public string DailyBackupsText => DailyBackups.Count == 0
        ? $"Lifeboat keeps a copy of your data every day and the last {Core.Backup.DailyBackups.Kept} copies. The first one is written within a minute of starting."
        : $"Lifeboat keeps a copy of your data every day and the last {Core.Backup.DailyBackups.Kept} copies. Newest: {DailyBackups[0]}.";

    public RelayCommand ExportCommand { get; }
    public RelayCommand ChooseImportFileCommand { get; }
    public AsyncCommand ApplyCommand { get; }
    public RelayCommand BackCommand { get; }
    public RelayCommand OpenBackupFolderCommand { get; }
    public RelayCommand CloseCommand { get; }

    private void Export()
    {
        var name = BackupExporter.FileName(_session.Clock.GetLocalNow());
        var path = _services.Dialogs.PickFileToSave("Export a backup file", name, "Lifeboat backup", "*" + BackupExporter.Extension);
        if (path is null) return;
        try
        {
            _session.ExportBackup(path, IncludeArchive);
            ExportedTo = path;
            Error = null;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            Error = $"The backup could not be written. {e.Message}";
        }
    }

    private void ChooseImportFile()
    {
        var path = _services.Dialogs.PickFileToOpen("Import a backup file", "Lifeboat backup", "*" + BackupExporter.Extension);
        if (path is not null) ReadImportFile(path);
    }

    /// <summary>Read a backup file and show what importing it would do. Changes nothing.</summary>
    public void ReadImportFile(string path)
    {
        ImportPath = path;
        try
        {
            _file = File.ReadAllBytes(path);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            _file = null;
            _preview = null;
            Error = $"The file could not be opened. {e.Message} Nothing was changed.";
            return;
        }
        BuildPreview();
    }

    private void BuildPreview()
    {
        PreviewLines.Clear();
        _preview = _session.PreviewImport(_file, _merge);
        Raise(nameof(ApplyLabel));
        if (!_preview.IsOk)
        {
            // A newer file, a damaged file: refused with the reason, and nothing changes (F9 requirement 5).
            Error = (_preview.Message ?? "This file cannot be imported.") + " Nothing was changed.";
            Step = BackupStep.Choose;
            return;
        }
        Error = null;
        var summary = _preview.Plan!.Summary;
        var file = _preview.Read.Counts!;
        PreviewLines.Add($"The file holds {Count(file.Spaces, "Space", "Spaces")}, {Count(file.Favorites, "favorite", "favorites")}, " +
                         $"{Count(file.Pins + file.SplitPairs, "pinned item", "pinned items")}, {Count(file.Folders, "folder", "folders")}, " +
                         $"{Count(file.Rules, "routing rule", "routing rules")} and {Count(file.Boosts, "Boost", "Boosts")}.");
        if (summary.ChangesNothing) PreviewLines.Add("Everything in it is already on this PC. Importing changes nothing.");
        else
        {
            Line(summary.SpacesAdded, summary.SpacesUpdated, "Space", "Spaces");
            Line(summary.ItemsAdded, summary.ItemsUpdated, "item", "items");
            Line(summary.RulesAdded, summary.RulesUpdated, "routing rule", "routing rules");
            Line(summary.BoostsAdded, summary.BoostsUpdated, "Boost", "Boosts");
            if (summary.Removed > 0) PreviewLines.Add($"Removed from this PC: {Count(summary.Removed, "record", "records")}. Open tabs of a removed Space are archived first.");
            if (summary.ArchiveEntriesAdded > 0) PreviewLines.Add($"Added to the archive: {Count(summary.ArchiveEntriesAdded, "page", "pages")}.");
        }
        var after = summary.After;
        PreviewLines.Add($"Afterwards this PC has {Count(after.Spaces, "Space", "Spaces")}, {Count(after.Favorites, "favorite", "favorites")}, " +
                         $"{Count(after.Pins + after.SplitPairs, "pinned item", "pinned items")}, {Count(after.Folders, "folder", "folders")} and {Count(after.Rules, "routing rule", "routing rules")}.");
        if (summary.JavascriptTurnedOff.Count > 0)
            PreviewLines.Add($"Scripts are switched off in imported Boosts for: {string.Join(", ", summary.JavascriptTurnedOff)}. An imported script never runs until you turn it on yourself.");
        PreviewLines.Add("You can undo the import with Undo.");
        Step = BackupStep.Preview;

        void Line(int added, int updated, string one, string many)
        {
            if (added > 0) PreviewLines.Add($"Added: {Count(added, one, many)}.");
            if (updated > 0) PreviewLines.Add($"Updated: {Count(updated, one, many)}.");
        }

        static string Count(int count, string one, string many) => $"{count} {(count == 1 ? one : many)}";
    }

    private async Task ApplyAsync()
    {
        if (_file is null) return;
        // Plan against the document as it is now: it may have changed while the preview was open.
        var preview = _session.PreviewImport(_file, _merge);
        if (!preview.IsOk)
        {
            Error = (preview.Message ?? "This file cannot be imported.") + " Nothing was changed.";
            Step = BackupStep.Choose;
            return;
        }
        await _session.ApplyImportAsync(preview.Plan!).ConfigureAwait(true);
        Step = BackupStep.Done;
    }
}
