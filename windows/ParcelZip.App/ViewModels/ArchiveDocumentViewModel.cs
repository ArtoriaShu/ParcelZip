using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Runtime.CompilerServices;
using ParcelZip.Core.Localization;
using ParcelZip.Core.Models;
using ParcelZip.Core.Services;

namespace ParcelZip.App.ViewModels;

public enum ArchiveSortColumn
{
    Name,
    Size,
    Ratio,
    Kind,
    Modified
}

public sealed record BreadcrumbSegment(
    string Label,
    int FrameIndex,
    string DirectoryPath,
    bool IsArchiveFrame,
    bool IsDisguised);

public sealed class ArchiveDocumentViewModel : INotifyPropertyChanged, IDisposable
{
    private readonly List<NestedArchiveFrame> _archiveStack = new();
    private List<ArchiveEntry> _allEntries = new();
    private ArchiveMetadata? _metadata;
    private ArchiveDirectoryNode? _rootDirectory;
    private string _currentDirectoryPath = string.Empty;
    private string _searchQuery = string.Empty;
    private CodePageOption _codePage = CodePageOption.Auto;
    private ArchiveSortColumn _sortColumn = ArchiveSortColumn.Name;
    private bool _sortAscending = true;
    private ArchiveTaskProgress? _activeTask;
    private ArchiveTaskHandle? _activeHandle;
    private string? _toastMessage;
    private CancellationTokenSource? _toastCts;

    public event PropertyChangedEventHandler? PropertyChanged;
    public event Action? ArchiveStateChanged;

    public ObservableCollection<ArchiveEntry> VisibleEntries { get; } = new();
    public ObservableCollection<BreadcrumbSegment> Breadcrumbs { get; } = new();

    public Func<string, string, bool, Task<string?>>? PasswordPromptHandler { get; set; }

    public bool IsArchiveOpen => _archiveStack.Count > 0 && _metadata is not null;
    public ArchiveMetadata? Metadata => _metadata;
    public ArchiveDirectoryNode? RootDirectory => _rootDirectory;
    public IReadOnlyList<NestedArchiveFrame> ArchiveStack => _archiveStack;
    public NestedArchiveFrame? CurrentFrame => _archiveStack.Count > 0 ? _archiveStack[^1] : null;
    public bool IsEditable => _metadata?.IsEditable == true && _archiveStack.Count == 1;
    public bool CanNavigateUp => !string.IsNullOrEmpty(_currentDirectoryPath) || _archiveStack.Count > 1;
    public int NestedDepth => Math.Max(0, _archiveStack.Count - 1);

    public bool CanQuickRecursiveUnpack
    {
        get
        {
            if (!IsArchiveOpen) return false;
            var included = SmartExtractService.IncludedEntries(_allEntries, AppSettingsStore.Shared.SkipMacJunkOnExtract);
            var files = included.Where(e => !e.IsDirectory).ToList();
            return files.Count == 1 && files[0].IsPotentiallyNestedArchive;
        }
    }

    public string CurrentDirectoryPath
    {
        get => _currentDirectoryPath;
        set
        {
            if (_currentDirectoryPath == value) return;
            _currentDirectoryPath = value;
            OnPropertyChanged();
            OnPropertyChanged(nameof(CanNavigateUp));
            RefreshVisibleEntries();
            RebuildBreadcrumbs();
        }
    }

    public string SearchQuery
    {
        get => _searchQuery;
        set
        {
            if (_searchQuery == value) return;
            _searchQuery = value;
            OnPropertyChanged();
            RefreshVisibleEntries();
        }
    }

    public CodePageOption CodePage
    {
        get => _codePage;
        set
        {
            if (_codePage == value) return;
            _codePage = value;
            OnPropertyChanged();
        }
    }

    public ArchiveSortColumn SortColumn => _sortColumn;
    public bool SortAscending => _sortAscending;

    public ArchiveTaskProgress? ActiveTask
    {
        get => _activeTask;
        private set { _activeTask = value; OnPropertyChanged(); OnPropertyChanged(nameof(HasActiveTask)); }
    }
    public bool HasActiveTask => _activeTask is not null;

    public string? ToastMessage
    {
        get => _toastMessage;
        private set { _toastMessage = value; OnPropertyChanged(); OnPropertyChanged(nameof(HasToast)); }
    }
    public bool HasToast => !string.IsNullOrEmpty(_toastMessage);

    public string WindowTitle
    {
        get
        {
            if (!IsArchiveOpen) return "ParcelZip";
            var name = CurrentFrame!.DisplayName;
            return NestedDepth > 0
                ? L10n.F("%@（第 %d 层）", name, NestedDepth + 1) + " — ParcelZip"
                : $"{name} — ParcelZip";
        }
    }

    public string StatusSummary
    {
        get
        {
            if (!IsArchiveOpen || _metadata is null) return string.Empty;
            int fileCount = _allEntries.Count(e => !e.IsDirectory);
            int dirCount = _allEntries.Count(e => e.IsDirectory);
            ulong totalSize = 0;
            foreach (var e in _allEntries)
            {
                if (!e.IsDirectory) totalSize += e.Size;
            }
            var fmt = _metadata.ArchiveType.ToUpperInvariant() + (_metadata.IsZip64 ? " · ZIP64" : "");
            return $"{fileCount} {L10n.S("个文件")} · {dirCount} {L10n.S("个文件夹")} · {ByteCountFormatter.Format(totalSize)} · {fmt}";
        }
    }

    public string? PolyglotBadgeText => _metadata?.PolyglotDetection?.StatusBadgeText;

    public void ShowToast(string message, int durationMs = 3000)
    {
        var previous = _toastCts;
        previous?.Cancel();
        previous?.Dispose();
        _toastCts = new CancellationTokenSource();
        var token = _toastCts.Token;
        ToastMessage = message;
        _ = Task.Run(async () =>
        {
            try
            {
                await Task.Delay(durationMs, token);
                if (!token.IsCancellationRequested)
                {
                    ToastMessage = null;
                }
            }
            catch { }
        });
    }

    public void CancelActiveTask()
    {
        _activeHandle?.Cancel();
    }

    public void ToggleSort(ArchiveSortColumn column)
    {
        if (_sortColumn == column) _sortAscending = !_sortAscending;
        else { _sortColumn = column; _sortAscending = true; }
        OnPropertyChanged(nameof(SortColumn));
        OnPropertyChanged(nameof(SortAscending));
        RefreshVisibleEntries();
    }

    public async Task<bool> OpenArchiveAsync(string archivePath, string? initialPassword = null)
    {
        var fullPath = Path.GetFullPath(archivePath);
        if (!File.Exists(fullPath))
        {
            ShowToast(L10n.F("无法将「%@」识别为有效的压缩包或伪装压缩包。", Path.GetFileName(fullPath)));
            return false;
        }

        var loaded = await LoadArchiveWithPasswordAsync(fullPath, Path.GetFileName(fullPath), initialPassword);
        if (loaded is null) return false;

        ReleaseAllNestedScratch();
        _archiveStack.Clear();

        var (meta, entries, usedPassword) = loaded.Value;
        var frame = new NestedArchiveFrame(
            displayName: Path.GetFileName(fullPath),
            archivePath: fullPath,
            password: usedPassword,
            isDisguised: meta.PolyglotDetection?.IsDisguised == true,
            isZip64: meta.IsZip64,
            formatLabel: meta.ArchiveType.ToUpperInvariant());
        _archiveStack.Add(frame);

        ApplyLoadedFrame(meta, entries, string.Empty);
        return true;
    }

    public async Task ReloadCurrentArchiveAsync()
    {
        if (CurrentFrame is null) return;
        var savedDir = _currentDirectoryPath;
        var loaded = await LoadArchiveWithPasswordAsync(CurrentFrame.ArchivePath, CurrentFrame.DisplayName, CurrentFrame.Password);
        if (loaded is null) return;
        CurrentFrame.Password = loaded.Value.UsedPassword;
        ApplyLoadedFrame(loaded.Value.Metadata, loaded.Value.Entries, savedDir);
    }

    /// <summary>
    /// Runs an archive operation with automatic password prompting and session caching on PasswordRequired / WrongPassword.
    /// Crucial for standard encrypted ZIP archives where filenames are unencrypted so listing succeeds with Password == null.
    /// </summary>
    public async Task<T> ExecuteWithPasswordRetryAsync<T>(string displayName, Func<string?, Task<T>> operation)
    {
        var frame = CurrentFrame;
        string? pwd = frame?.Password;
        bool prompted = false;
        while (true)
        {
            try
            {
                var result = await operation(pwd);
                if (frame is not null && pwd is not null)
                {
                    frame.Password = pwd;
                }
                return result;
            }
            catch (ArchiveEngineException ex) when (ex.Kind is ArchiveEngineErrorKind.PasswordRequired or ArchiveEngineErrorKind.WrongPassword)
            {
                if (PasswordPromptHandler is null) throw;
                bool isRetry = prompted || (ex.Kind == ArchiveEngineErrorKind.WrongPassword && !string.IsNullOrEmpty(pwd));
                var entered = await PasswordPromptHandler(
                    isRetry ? L10n.S("密码错误，请重试") : L10n.S("输入加密压缩包密码"),
                    L10n.F("正在处理「%@」", displayName),
                    isRetry);
                if (entered is null) throw ArchiveEngineException.Cancelled();
                pwd = entered;
                prompted = true;
            }
        }
    }

    public async Task<bool> DrillIntoNestedEntryAsync(ArchiveEntry entry)
    {
        if (CurrentFrame is null || entry.IsDirectory) return false;

        string? scratch = null;
        try
        {
            scratch = NestedWorkspaceManager.Shared.AllocateScratchDirectory(entry.Size);
            var handle = new ArchiveTaskHandle();
            _activeHandle = handle;
            ActiveTask = new ArchiveTaskProgress(L10n.F("正在进入嵌套压缩包：%@", entry.Name), 0, entry.Name);

            var currentArchivePath = CurrentFrame.ArchivePath;
            await ExecuteWithPasswordRetryAsync(entry.Name, async pwd =>
            {
                await SevenZipEngine.Shared.ExtractEntriesAsync(
                    currentArchivePath,
                    entries: [entry.Path],
                    destinationDirectory: scratch,
                    password: pwd,
                    codePage: _codePage,
                    skipMacJunk: false,
                    keepDirectoryStructure: false,
                    totalExpectedBytes: entry.Size,
                    taskHandle: handle,
                    onProgress: p => ActiveTask = p);
                return true;
            });

            var extractedFiles = Directory.GetFiles(scratch);
            if (extractedFiles.Length != 1)
            {
                NestedWorkspaceManager.Shared.ReleaseScratchDirectory(scratch);
                return false;
            }

            var innerPath = extractedFiles[0];
            // Security: reject symlinks/reparse points extracted from untrusted nested entries
            if ((File.GetAttributes(WindowsPathSanitizer.ToLongPath(innerPath)) & FileAttributes.ReparsePoint) != 0)
            {
                NestedWorkspaceManager.Shared.ReleaseScratchDirectory(scratch);
                ShowToast(L10n.F("压缩包包含不安全的路径或链接「%@」。", entry.Name));
                return false;
            }
            ActiveTask = null;
            _activeHandle = null;

            var loaded = await LoadArchiveWithPasswordAsync(innerPath, entry.Name, CurrentFrame.Password);
            if (loaded is null)
            {
                NestedWorkspaceManager.Shared.ReleaseScratchDirectory(scratch);
                return false;
            }

            CurrentFrame.SavedDirectoryPath = _currentDirectoryPath;
            var (meta, entries, usedPwd) = loaded.Value;
            _archiveStack.Add(new NestedArchiveFrame(
                displayName: entry.Name,
                archivePath: innerPath,
                sourceEntryPath: entry.Path,
                password: usedPwd,
                ownedScratchDirectory: scratch,
                isDisguised: meta.PolyglotDetection?.IsDisguised == true,
                isZip64: meta.IsZip64,
                formatLabel: meta.ArchiveType.ToUpperInvariant()));

            ApplyLoadedFrame(meta, entries, string.Empty);
            return true;
        }
        catch (ArchiveEngineException ex) when (ex.Kind is ArchiveEngineErrorKind.NotAnArchive or ArchiveEngineErrorKind.Cancelled)
        {
            if (scratch is not null) NestedWorkspaceManager.Shared.ReleaseScratchDirectory(scratch);
            return false;
        }
        catch (Exception ex)
        {
            if (scratch is not null) NestedWorkspaceManager.Shared.ReleaseScratchDirectory(scratch);
            ShowToast(ex.Message);
            return false;
        }
        finally
        {
            ActiveTask = null;
            _activeHandle = null;
        }
    }

    public async Task NavigateToBreadcrumbAsync(BreadcrumbSegment segment)
    {
        if (segment.FrameIndex < 0 || segment.FrameIndex >= _archiveStack.Count) return;

        if (segment.FrameIndex == _archiveStack.Count - 1)
        {
            CurrentDirectoryPath = segment.DirectoryPath;
            return;
        }

        // Pop frames above target and free their temporary scratch workspaces
        while (_archiveStack.Count - 1 > segment.FrameIndex)
        {
            var top = _archiveStack[^1];
            _archiveStack.RemoveAt(_archiveStack.Count - 1);
            if (!string.IsNullOrEmpty(top.OwnedScratchDirectory))
            {
                NestedWorkspaceManager.Shared.ReleaseScratchDirectory(top.OwnedScratchDirectory);
            }
        }

        var target = _archiveStack[segment.FrameIndex];
        var loaded = await LoadArchiveWithPasswordAsync(target.ArchivePath, target.DisplayName, target.Password);
        if (loaded is not null)
        {
            ApplyLoadedFrame(loaded.Value.Metadata, loaded.Value.Entries, segment.DirectoryPath);
        }
    }

    public async Task NavigateUpAsync()
    {
        if (!string.IsNullOrEmpty(_currentDirectoryPath))
        {
            var idx = _currentDirectoryPath.LastIndexOf('/');
            CurrentDirectoryPath = idx > 0 ? _currentDirectoryPath[..idx] : string.Empty;
            return;
        }
        if (_archiveStack.Count > 1)
        {
            var parentIndex = _archiveStack.Count - 2;
            await NavigateToBreadcrumbAsync(new BreadcrumbSegment(
                _archiveStack[parentIndex].DisplayName,
                parentIndex,
                _archiveStack[parentIndex].SavedDirectoryPath,
                true,
                _archiveStack[parentIndex].IsDisguised));
        }
    }

    public async Task<string?> ExtractCurrentArchiveAsync(ExtractMode mode)
    {
        if (CurrentFrame is null) return null;
        var rootArchiveDir = Path.GetDirectoryName(_archiveStack[0].ArchivePath) ?? Environment.CurrentDirectory;
        var archivePath = CurrentFrame.ArchivePath;
        var displayName = CurrentFrame.DisplayName;
        var handle = new ArchiveTaskHandle();
        _activeHandle = handle;
        try
        {
            ActiveTask = new ArchiveTaskProgress(L10n.S("正在解压"), 0);
            var destinationParent = mode.Kind == ExtractModeKind.ToCustom && !string.IsNullOrEmpty(mode.CustomDirectory)
                ? mode.CustomDirectory!
                : rootArchiveDir;
            var report = await NestedWorkspaceManager.Shared.RecursiveExtractAsync(
                archivePath,
                destinationParent,
                passwordProvider: async (layerName, isRetry) =>
                {
                    if (PasswordPromptHandler is null) return null;
                    var entered = await PasswordPromptHandler(
                        isRetry ? L10n.S("密码错误，请重试") : L10n.S("输入解压密码"),
                        L10n.F("「%@」需要密码。", layerName),
                        isRetry);
                    if (!string.IsNullOrEmpty(entered) && CurrentFrame is not null &&
                        string.Equals(layerName, displayName, StringComparison.OrdinalIgnoreCase))
                    {
                        CurrentFrame.Password = entered;
                    }
                    return entered;
                },
                initialPassword: CurrentFrame.Password,
                codePage: _codePage,
                skipMacJunk: AppSettingsStore.Shared.SkipMacJunkOnExtract,
                conflictPolicy: AppSettingsStore.Shared.ExtractConflictPolicy,
                taskHandle: handle,
                onProgress: p => ActiveTask = p,
                mode: mode);

            var outPath = report.OutputPath;
            if (report.LayersTraversed.Count > 1)
                ShowToast(L10n.F("穿透解压完成（%d 层 · %d 个文件）：%@", report.LayersTraversed.Count, report.ExtractedFileCount, Path.GetFileName(outPath)));
            else
                ShowToast(L10n.F("已解压至「%@」", Path.GetFileName(outPath)));
            if (AppSettingsStore.Shared.RevealInExplorerAfterExtract)
            {
                ShellIntegrationService.RevealInExplorer(outPath);
            }
            return outPath;
        }
        catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.Cancelled)
        {
            ShowToast(L10n.S("操作已取消。"));
            return null;
        }
        catch (Exception ex)
        {
            ShowToast(ex.Message);
            return null;
        }
        finally
        {
            ActiveTask = null;
            _activeHandle = null;
        }
    }

    public async Task<string?> ExtractSelectedEntriesAsync(IReadOnlyList<ArchiveEntry> selected, string destinationDirectory)
    {
        if (CurrentFrame is null || selected.Count == 0) return null;
        var archivePath = CurrentFrame.ArchivePath;
        var displayName = CurrentFrame.DisplayName;

        // Expand directories into their full entry list so SmartExtractService validates every path safely
        var expandedPaths = new HashSet<string>(ExpandSelectedPaths(selected), StringComparer.Ordinal);
        var entriesToExtract = _allEntries.Where(e => expandedPaths.Contains(e.Path)).ToList();
        if (entriesToExtract.Count == 0) entriesToExtract = selected.ToList();

        var handle = new ArchiveTaskHandle();
        _activeHandle = handle;
        try
        {
            ActiveTask = new ArchiveTaskProgress(L10n.S("正在解压"), 0);
            var outPath = await ExecuteWithPasswordRetryAsync(displayName, pwd =>
                SmartExtractService.Shared.ExtractSelectedEntriesAsync(
                    archivePath,
                    entriesToExtract,
                    destinationDirectory,
                    password: pwd,
                    codePage: _codePage,
                    skipMacJunk: AppSettingsStore.Shared.SkipMacJunkOnExtract,
                    conflictPolicy: AppSettingsStore.Shared.ExtractConflictPolicy,
                    taskHandle: handle,
                    onProgress: p => ActiveTask = p));

            ShowToast(L10n.F("已解压 %d 项到「%@」", selected.Count, Path.GetFileName(destinationDirectory)));
            if (AppSettingsStore.Shared.RevealInExplorerAfterExtract)
            {
                ShellIntegrationService.RevealInExplorer(outPath);
            }
            return outPath;
        }
        catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.Cancelled)
        {
            ShowToast(L10n.S("操作已取消。"));
            return null;
        }
        catch (Exception ex)
        {
            ShowToast(ex.Message);
            return null;
        }
        finally
        {
            ActiveTask = null;
            _activeHandle = null;
        }
    }

    public async Task<(string? ScratchDir, IReadOnlyList<string> StagedPaths)> StageEntriesForDragOutAsync(IReadOnlyList<ArchiveEntry> selected)
    {
        if (CurrentFrame is null || selected.Count == 0) return (null, Array.Empty<string>());
        var archivePath = CurrentFrame.ArchivePath;
        var displayName = CurrentFrame.DisplayName;
        var paths = ExpandSelectedPaths(selected);
        var pathSet = new HashSet<string>(paths, StringComparer.Ordinal);
        var expandedEntries = _allEntries.Where(e => pathSet.Contains(e.Path)).ToList();
        if (expandedEntries.Count == 0) expandedEntries = selected.ToList();

        string? scratch = null;
        try
        {
            SmartExtractService.ValidateEntryPaths(expandedEntries);
            ulong totalBytes = 0;
            foreach (var e in expandedEntries)
            {
                if (!e.IsDirectory) totalBytes = totalBytes > ulong.MaxValue - e.Size ? ulong.MaxValue : totalBytes + e.Size;
            }
            scratch = NestedWorkspaceManager.Shared.AllocateScratchDirectory(requiredBytes: totalBytes);

            await ExecuteWithPasswordRetryAsync(displayName, async pwd =>
            {
                await SevenZipEngine.Shared.ExtractEntriesAsync(
                    archivePath,
                    entries: paths,
                    destinationDirectory: scratch,
                    password: pwd,
                    codePage: _codePage,
                    skipMacJunk: AppSettingsStore.Shared.SkipMacJunkOnExtract,
                    keepDirectoryStructure: selected.Any(e => e.IsDirectory));
                return true;
            });
            SmartExtractService.ValidateStagedDirectory(scratch);
            return (scratch, Directory.GetFileSystemEntries(scratch).ToList());
        }
        catch (Exception ex)
        {
            if (scratch is not null) NestedWorkspaceManager.Shared.ReleaseScratchDirectory(scratch);
            ShowToast(ex.Message);
            return (null, Array.Empty<string>());
        }
    }

    public async Task<RecursiveExtractReport?> RecursiveExtractToBottomAsync(string? destinationParent = null)
    {
        if (CurrentFrame is null) return null;
        var targetDir = destinationParent ?? Path.GetDirectoryName(_archiveStack[0].ArchivePath) ?? Environment.CurrentDirectory;
        var handle = new ArchiveTaskHandle();
        _activeHandle = handle;

        try
        {
            ActiveTask = new ArchiveTaskProgress(L10n.S("正在一键穿透解压到底"), 0);
            var report = await NestedWorkspaceManager.Shared.RecursiveExtractAsync(
                CurrentFrame.ArchivePath,
                targetDir,
                passwordProvider: async (name, isRetry) =>
                {
                    if (PasswordPromptHandler is null) return null;
                    return await PasswordPromptHandler(
                        isRetry ? L10n.S("密码错误，请重试") : L10n.S("输入加密压缩包密码"),
                        L10n.F("正在穿透解压「%@」", name),
                        isRetry);
                },
                initialPassword: CurrentFrame.Password,
                codePage: _codePage,
                skipMacJunk: AppSettingsStore.Shared.SkipMacJunkOnExtract,
                conflictPolicy: AppSettingsStore.Shared.ExtractConflictPolicy,
                taskHandle: handle,
                onProgress: p => ActiveTask = p);

            ShowToast(L10n.F("已穿透 %d 层，解压 %d 个文件至「%@」",
                report.LayersTraversed.Count, report.ExtractedFileCount, Path.GetFileName(report.OutputPath)));

            if (AppSettingsStore.Shared.RevealInExplorerAfterExtract)
            {
                ShellIntegrationService.RevealInExplorer(report.OutputPath);
            }
            return report;
        }
        catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.Cancelled)
        {
            ShowToast(L10n.S("操作已取消。"));
            return null;
        }
        catch (Exception ex)
        {
            ShowToast(ex.Message);
            return null;
        }
        finally
        {
            ActiveTask = null;
            _activeHandle = null;
        }
    }

    public async Task<IntegrityTestReport?> TestIntegrityAsync()
    {
        if (CurrentFrame is null) return null;
        var archivePath = CurrentFrame.ArchivePath;
        var displayName = CurrentFrame.DisplayName;
        var handle = new ArchiveTaskHandle();
        _activeHandle = handle;
        try
        {
            ulong total = 0;
            foreach (var e in _allEntries)
            {
                if (!e.IsDirectory) total = total > ulong.MaxValue - e.Size ? ulong.MaxValue : total + e.Size;
            }
            ActiveTask = new ArchiveTaskProgress(L10n.S("正在验证压缩包"), 0);
            var report = await ExecuteWithPasswordRetryAsync(displayName, pwd =>
                SevenZipEngine.Shared.TestIntegrityAsync(
                    archivePath, pwd, totalExpectedBytes: total,
                    taskHandle: handle, onProgress: p => ActiveTask = p));

            ShowToast(report.Passed
                ? L10n.F("完整性校验通过（%d 个文件，耗时 %.2f 秒）", report.TestedFilesCount, report.DurationSeconds)
                : L10n.F("完整性校验发现 %d 项错误", report.Errors.Count));
            return report;
        }
        catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.Cancelled)
        {
            ShowToast(L10n.S("操作已取消。"));
            return null;
        }
        catch (Exception ex)
        {
            ShowToast(ex.Message);
            return null;
        }
        finally
        {
            ActiveTask = null;
            _activeHandle = null;
        }
    }

    public async Task AddFilesToCurrentArchiveAsync(IReadOnlyList<string> filePaths)
    {
        if (!IsEditable || CurrentFrame is null || filePaths.Count == 0) return;
        var archivePath = CurrentFrame.ArchivePath;
        var displayName = CurrentFrame.DisplayName;
        var handle = new ArchiveTaskHandle();
        _activeHandle = handle;
        try
        {
            ActiveTask = new ArchiveTaskProgress(L10n.S("正在添加文件"), 0);
            await ExecuteWithPasswordRetryAsync(displayName, async pwd =>
            {
                await SevenZipEngine.Shared.AddFilesAsync(
                    archivePath, filePaths, _currentDirectoryPath, pwd,
                    taskHandle: handle, onProgress: p => ActiveTask = p);
                return true;
            });
            await ReloadCurrentArchiveAsync();
            ShowToast(L10n.F("已添加 %d 项到压缩包", filePaths.Count));
        }
        catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.Cancelled)
        {
            ShowToast(L10n.S("操作已取消。"));
        }
        catch (Exception ex)
        {
            ShowToast(ex.Message);
        }
        finally
        {
            ActiveTask = null;
            _activeHandle = null;
        }
    }

    public async Task DeleteEntriesAsync(IReadOnlyList<ArchiveEntry> entries)
    {
        if (!IsEditable || CurrentFrame is null || entries.Count == 0) return;
        var archivePath = CurrentFrame.ArchivePath;
        var displayName = CurrentFrame.DisplayName;
        var handle = new ArchiveTaskHandle();
        _activeHandle = handle;
        try
        {
            ActiveTask = new ArchiveTaskProgress(L10n.S("正在删除条目"), -1);
            var paths = ExpandSelectedPaths(entries);
            await ExecuteWithPasswordRetryAsync(displayName, async pwd =>
            {
                await SevenZipEngine.Shared.DeleteEntriesAsync(archivePath, paths, pwd, taskHandle: handle);
                return true;
            });
            await ReloadCurrentArchiveAsync();
            ShowToast(L10n.F("已删除 %d 项", entries.Count));
        }
        catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.Cancelled)
        {
            ShowToast(L10n.S("操作已取消。"));
        }
        catch (Exception ex)
        {
            ShowToast(ex.Message);
        }
        finally
        {
            ActiveTask = null;
            _activeHandle = null;
        }
    }

    public async Task RenameEntryAsync(ArchiveEntry entry, string newName)
    {
        if (!IsEditable || CurrentFrame is null || string.IsNullOrWhiteSpace(newName)) return;
        var trimmed = newName.Trim();
        if (trimmed is "." or ".." || trimmed.Contains('/') || trimmed.Contains('\\') || trimmed.Contains(':') || trimmed.Contains('\0'))
        {
            ShowToast(L10n.F("无效的名称「%@」。", trimmed));
            return;
        }
        var newPath = string.IsNullOrEmpty(entry.ParentPath) ? trimmed : $"{entry.ParentPath}/{trimmed}";
        if (string.Equals(newPath, entry.NormalizedPath, StringComparison.Ordinal)) return;

        var archivePath = CurrentFrame.ArchivePath;
        var displayName = CurrentFrame.DisplayName;
        var handle = new ArchiveTaskHandle();
        _activeHandle = handle;
        try
        {
            ActiveTask = new ArchiveTaskProgress(L10n.S("正在重命名"), -1);
            await ExecuteWithPasswordRetryAsync(displayName, async pwd =>
            {
                await SevenZipEngine.Shared.RenameEntryAsync(archivePath, entry.Path, newPath, pwd, taskHandle: handle);
                return true;
            });
            await ReloadCurrentArchiveAsync();
            ShowToast(L10n.F("已重命名为「%@」", trimmed));
        }
        catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.Cancelled)
        {
            ShowToast(L10n.S("操作已取消。"));
        }
        catch (Exception ex)
        {
            ShowToast(ex.Message);
        }
        finally
        {
            ActiveTask = null;
            _activeHandle = null;
        }
    }

    public List<ArchiveEntry> GetPreviewableSiblings(ArchiveEntry current)
    {
        return VisibleEntries.Where(e => !e.IsDirectory && (e.IsImageFile || e.IsVideoFile || e.IsAudioFile || e.IsPdfFile || e.IsTextLikeFile)).ToList();
    }

    public List<ArchiveEntry> GetAdjacentImageEntries(ArchiveEntry current, int radius = 2)
    {
        var images = VisibleEntries.Where(e => !e.IsDirectory && e.IsImageFile).ToList();
        int idx = images.IndexOf(current);
        if (idx < 0) return new List<ArchiveEntry>();
        var result = new List<ArchiveEntry>();
        for (int delta = 1; delta <= radius; delta++)
        {
            if (idx + delta < images.Count) result.Add(images[idx + delta]);
            if (idx - delta >= 0) result.Add(images[idx - delta]);
        }
        return result;
    }

    // --- Internals ---

    private List<string> ExpandSelectedPaths(IReadOnlyList<ArchiveEntry> selected)
    {
        var paths = new HashSet<string>(StringComparer.Ordinal);
        foreach (var item in selected)
        {
            if (item.IsDirectory)
            {
                var prefix = item.NormalizedPath + "/";
                bool matchedAny = false;
                foreach (var e in _allEntries)
                {
                    if (e.NormalizedPath == item.NormalizedPath || e.NormalizedPath.StartsWith(prefix, StringComparison.Ordinal))
                    {
                        paths.Add(e.Path);
                        matchedAny = true;
                    }
                }
                if (!matchedAny) paths.Add(item.Path);
            }
            else
            {
                paths.Add(item.Path);
            }
        }
        return paths.ToList();
    }

    private async Task<(ArchiveMetadata Metadata, List<ArchiveEntry> Entries, string? UsedPassword)?> LoadArchiveWithPasswordAsync(
        string archivePath, string displayName, string? initialPassword)
    {
        string? password = initialPassword;
        bool isRetry = false;
        while (true)
        {
            try
            {
                ActiveTask = new ArchiveTaskProgress(L10n.F("正在打开「%@」", displayName), -1);
                var (meta, entries) = await SevenZipEngine.Shared.ListArchiveAsync(archivePath, password, _codePage);
                ActiveTask = null;
                return (meta, entries, password);
            }
            catch (ArchiveEngineException ex) when (ex.Kind is ArchiveEngineErrorKind.PasswordRequired or ArchiveEngineErrorKind.WrongPassword)
            {
                ActiveTask = null;
                isRetry = ex.Kind == ArchiveEngineErrorKind.WrongPassword;
                if (PasswordPromptHandler is null) return null;
                var supplied = await PasswordPromptHandler(
                    isRetry ? L10n.S("密码错误，请重试") : L10n.S("输入加密压缩包密码"),
                    L10n.F("正在打开「%@」", displayName),
                    isRetry);
                if (supplied is null) return null;
                password = supplied;
            }
            catch (Exception ex)
            {
                ActiveTask = null;
                ShowToast(ex.Message);
                return null;
            }
        }
    }

    private void ApplyLoadedFrame(ArchiveMetadata meta, List<ArchiveEntry> entries, string targetDirectory)
    {
        _metadata = meta;
        _allEntries = entries;
        _rootDirectory = ArchiveDirectoryNode.BuildTree(entries, CurrentFrame?.DisplayName ?? Path.GetFileName(meta.FilePath));
        _currentDirectoryPath = targetDirectory;

        RefreshVisibleEntries();
        RebuildBreadcrumbs();
        NotifyAllHeaderProperties();
        ArchiveStateChanged?.Invoke();
    }

    private void RefreshVisibleEntries()
    {
        VisibleEntries.Clear();
        if (!IsArchiveOpen) return;

        bool skipMacJunk = AppSettingsStore.Shared.SkipMacJunkOnExtract;
        var query = _searchQuery.Trim();
        var items = new List<ArchiveEntry>();

        if (!string.IsNullOrEmpty(query))
        {
            foreach (var entry in _allEntries)
            {
                if (skipMacJunk && IsMacJunk(entry)) continue;
                if (entry.Name.Contains(query, StringComparison.OrdinalIgnoreCase) ||
                    entry.NormalizedPath.Contains(query, StringComparison.OrdinalIgnoreCase))
                {
                    items.Add(entry);
                }
            }
        }
        else
        {
            var explicitDirs = new HashSet<string>(StringComparer.Ordinal);
            foreach (var entry in _allEntries)
            {
                if (skipMacJunk && IsMacJunk(entry)) continue;
                if (string.Equals(entry.ParentPath, _currentDirectoryPath, StringComparison.Ordinal))
                {
                    items.Add(entry);
                    if (entry.IsDirectory) explicitDirs.Add(entry.NormalizedPath);
                }
            }

            // Synthesize implicit subdirectories if archive omits explicit directory entries
            var currentNode = FindDirectoryNode(_rootDirectory, _currentDirectoryPath);
            if (currentNode is not null)
            {
                foreach (var child in currentNode.Children)
                {
                    if (skipMacJunk && child.Name is "__MACOSX" or ".DS_Store") continue;
                    if (!explicitDirs.Contains(child.FullPath))
                    {
                        items.Add(new ArchiveEntry(
                            path: child.FullPath + "/",
                            isDirectory: true,
                            size: child.TotalSize,
                            packedSize: 0,
                            modifiedDate: null,
                            isEncrypted: false));
                    }
                }
            }
        }

        items.Sort((a, b) =>
        {
            if (a.IsDirectory != b.IsDirectory) return a.IsDirectory ? -1 : 1;
            int cmp = _sortColumn switch
            {
                ArchiveSortColumn.Size => a.Size.CompareTo(b.Size),
                ArchiveSortColumn.Ratio => (a.CompressionRatio ?? 0).CompareTo(b.CompressionRatio ?? 0),
                ArchiveSortColumn.Kind => string.Compare(a.KindLabel, b.KindLabel, StringComparison.CurrentCultureIgnoreCase),
                ArchiveSortColumn.Modified => Nullable.Compare(a.ModifiedDate, b.ModifiedDate),
                _ => NaturalStringComparer.Instance.Compare(a.Name, b.Name)
            };
            return _sortAscending ? cmp : -cmp;
        });

        foreach (var item in items) VisibleEntries.Add(item);
    }

    private void RebuildBreadcrumbs()
    {
        Breadcrumbs.Clear();
        for (int i = 0; i < _archiveStack.Count; i++)
        {
            var f = _archiveStack[i];
            Breadcrumbs.Add(new BreadcrumbSegment(f.DisplayName, i, string.Empty, IsArchiveFrame: true, IsDisguised: f.IsDisguised));
        }

        if (!string.IsNullOrEmpty(_currentDirectoryPath) && _archiveStack.Count > 0)
        {
            var parts = _currentDirectoryPath.Split('/', StringSplitOptions.RemoveEmptyEntries);
            var running = string.Empty;
            int topIdx = _archiveStack.Count - 1;
            foreach (var part in parts)
            {
                running = string.IsNullOrEmpty(running) ? part : $"{running}/{part}";
                Breadcrumbs.Add(new BreadcrumbSegment(part, topIdx, running, IsArchiveFrame: false, IsDisguised: false));
            }
        }
    }

    private static ArchiveDirectoryNode? FindDirectoryNode(ArchiveDirectoryNode? root, string path)
    {
        if (root is null) return null;
        if (string.IsNullOrEmpty(path)) return root;
        var current = root;
        foreach (var part in path.Split('/', StringSplitOptions.RemoveEmptyEntries))
        {
            current = current.Children.FirstOrDefault(c => string.Equals(c.Name, part, StringComparison.Ordinal));
            if (current is null) return null;
        }
        return current;
    }

    private static bool IsMacJunk(ArchiveEntry entry)
    {
        var segs = WindowsPathSanitizer.SplitArchiveSegments(entry.Path);
        return segs.Any(s => s is "__MACOSX" or ".DS_Store");
    }

    private void NotifyAllHeaderProperties()
    {
        OnPropertyChanged(nameof(IsArchiveOpen));
        OnPropertyChanged(nameof(Metadata));
        OnPropertyChanged(nameof(RootDirectory));
        OnPropertyChanged(nameof(CurrentFrame));
        OnPropertyChanged(nameof(IsEditable));
        OnPropertyChanged(nameof(CanNavigateUp));
        OnPropertyChanged(nameof(NestedDepth));
        OnPropertyChanged(nameof(CanQuickRecursiveUnpack));
        OnPropertyChanged(nameof(WindowTitle));
        OnPropertyChanged(nameof(StatusSummary));
        OnPropertyChanged(nameof(PolyglotBadgeText));
    }

    private void ReleaseAllNestedScratch()
    {
        foreach (var frame in _archiveStack)
        {
            if (!string.IsNullOrEmpty(frame.OwnedScratchDirectory))
            {
                NestedWorkspaceManager.Shared.ReleaseScratchDirectory(frame.OwnedScratchDirectory);
            }
        }
    }

    public void Dispose()
    {
        _activeHandle?.Cancel();
        _toastCts?.Cancel();
        _toastCts?.Dispose();
        ReleaseAllNestedScratch();
    }

    private void OnPropertyChanged([CallerMemberName] string? name = null) =>
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
}
