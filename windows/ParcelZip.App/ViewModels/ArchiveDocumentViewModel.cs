using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Runtime.CompilerServices;
using ParcelZip.Core.Constants;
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

public sealed partial class ArchiveDocumentViewModel : INotifyPropertyChanged, IDisposable
{
    private readonly IExtractionSettings _settings;

    public ArchiveDocumentViewModel() : this(AppSettingsStore.Shared) { }

    internal ArchiveDocumentViewModel(IExtractionSettings settings) => _settings = settings;

    private readonly List<NestedArchiveFrame> _archiveStack = new();
    private readonly Dictionary<string, string> _nestedPasswords = new(StringComparer.Ordinal);
    private List<ArchiveEntry> _allEntries = new();
    private ILookup<string, ArchiveEntry> _entriesByParent = Array.Empty<ArchiveEntry>().ToLookup(e => e.ParentPath);
    private Dictionary<string, int> _visiblePositions = new(StringComparer.Ordinal);
    private int _fileCount;
    private ulong? _totalFileSize;
    public ulong? LogicalSize => _totalFileSize;
    private ulong? _includedSize;
    public ulong? IncludedSize => _settings.SkipMacJunkOnExtract ? _includedSize : _totalFileSize;
    public bool LastExtractionCancelled { get; set; }
    private bool _recursiveCandidateWithJunk;
    private bool _recursiveCandidateWithoutJunk;
    private ArchiveMetadata? _metadata;
    private ArchiveDirectoryNode? _rootDirectory;
    private string _currentDirectoryPath = string.Empty;
    private string _searchQuery = string.Empty;
    private CodePageOption _codePage = CodePageOption.Auto;
    private ArchiveSortColumn _sortColumn = ArchiveSortColumn.Name;
    private bool _sortAscending = true;
    private readonly object _taskLock = new();
    private long _activeTaskId;
    private long _loadGeneration;
    private ArchiveTaskProgress? _activeTask;
    private ArchiveTaskHandle? _activeHandle;
    private CancellationTokenSource? _activeTaskCts;
    private string? _toastMessage;
    private readonly object _toastLock = new();
    private CancellationTokenSource? _toastCts;

    public event PropertyChangedEventHandler? PropertyChanged;
    public event Action? ArchiveStateChanged;

    public IReadOnlyList<ArchiveEntry> VisibleEntries { get; private set; } = Array.Empty<ArchiveEntry>();
    public long VisibleEntriesRevision { get; private set; }
    public string? RestoredEntryId { get; private set; }
    public ObservableCollection<BreadcrumbSegment> Breadcrumbs { get; } = new();

    public delegate Task<string?> PasswordPrompt(
        string title, string subtitle, bool isRetry,
        Func<string, CancellationToken, Task> verify, CancellationToken cancellationToken);

    public PasswordPrompt? PasswordPromptHandler { get; set; }

    public bool IsArchiveOpen => _archiveStack.Count > 0 && _metadata is not null;
    public ArchiveMetadata? Metadata => _metadata;
    public ArchiveDirectoryNode? RootDirectory => _rootDirectory;
    public IReadOnlyList<NestedArchiveFrame> ArchiveStack => _archiveStack;
    public NestedArchiveFrame? CurrentFrame => _archiveStack.Count > 0 ? _archiveStack[^1] : null;
    public bool IsEditable => _metadata?.IsEditable == true && _archiveStack.Count == 1;
    public bool CanNavigateUp => !string.IsNullOrEmpty(_currentDirectoryPath) || _archiveStack.Count > 1;
    public int NestedDepth => Math.Max(0, _archiveStack.Count - 1);

    public bool CanQuickRecursiveUnpack => IsArchiveOpen && (_settings.SkipMacJunkOnExtract
        ? _recursiveCandidateWithoutJunk : _recursiveCandidateWithJunk);

    public string CurrentDirectoryPath
    {
        get => _currentDirectoryPath;
        set
        {
            if (_currentDirectoryPath == value) return;
            ImageScope = 0;
            _currentDirectoryPath = value;
            OnPropertyChanged();
            OnPropertyChanged(nameof(CanNavigateUp));
            RefreshVisibleEntries();
            RebuildBreadcrumbs();
        }
    }

    public int ImageScope { get; private set; }
    public void SetImageScope(int scope)
    {
        ImageScope = Math.Clamp(scope, 0, 2);
        RefreshVisibleEntries();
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
            // macOS status bar: "共 N 个文件 · size"; format, ZIP64 and package size live in the sidebar footer.
            return L10n.F("共 %d 个文件 · %@", _fileCount,
                _totalFileSize is { } size ? ByteCountFormatter.Format(size) : "—");
        }
    }

    public string ArchiveTypeLabel => _metadata?.ArchiveType.ToUpperInvariant() ?? string.Empty;
    public bool IsZip64Archive => _metadata?.IsZip64 == true;
    public string PhysicalSizeText => _metadata is null ? string.Empty : ByteCountFormatter.Format(_metadata.PhysicalSize);
    public bool IsInsideNestedArchive => _archiveStack.Count > 1;

    public string? PolyglotBadgeText => _metadata?.PolyglotDetection?.StatusBadgeText;

    /// <summary>Archive comment of the current layer (ZIP / RAR), if any.</summary>
    public string? ArchiveComment => _metadata?.Comment;

    /// <summary>Only plain ZIP archives outside nested scratch layers can have their comment rewritten.</summary>
    public bool CanEditArchiveComment => _metadata?.SupportsCommentEditing == true && _archiveStack.Count == 1;

    public void ShowToast(string message, int durationMs = 3000)
    {
        CancellationToken token;
        lock (_toastLock)
        {
            var previous = _toastCts;
            previous?.Cancel();
            previous?.Dispose();
            _toastCts = new CancellationTokenSource();
            token = _toastCts.Token;
        }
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
        ArchiveTaskHandle? handle;
        CancellationTokenSource? cts;
        lock (_taskLock)
        {
            handle = _activeHandle;
            cts = _activeTaskCts;
        }
        handle?.Cancel();
        try { cts?.Cancel(); } catch (ObjectDisposedException) { }
    }

    private bool TryBeginTask(string title, double initialFraction, string currentItem, out ArchiveTaskHandle handle, out long taskId) =>
        TryBeginTask(title, initialFraction, currentItem, out handle, out _, out taskId);

    private bool TryBeginTask(
        string title, double initialFraction, string currentItem,
        out ArchiveTaskHandle handle, out CancellationToken taskToken, out long taskId)
    {
        lock (_taskLock)
        {
            if (_activeHandle is not null)
            {
                handle = null!;
                taskToken = CancellationToken.None;
                taskId = 0;
                return false;
            }
            handle = new ArchiveTaskHandle();
            _activeHandle = handle;
            _activeTaskCts = new CancellationTokenSource();
            taskToken = _activeTaskCts.Token;
            taskId = ++_activeTaskId;
        }
        ActiveTask = new ArchiveTaskProgress(title, initialFraction, currentItem);
        return true;
    }

    private void ReportTaskProgress(long taskId, ArchiveTaskProgress progress)
    {
        lock (_taskLock)
        {
            if (taskId != _activeTaskId || _activeHandle is null) return;
        }
        ActiveTask = progress;
    }

    private void EndTask(long taskId)
    {
        CancellationTokenSource? toDispose = null;
        lock (_taskLock)
        {
            if (taskId != _activeTaskId) return;
            _activeTaskId++;
            _activeHandle = null;
            toDispose = _activeTaskCts;
            _activeTaskCts = null;
        }
        try { toDispose?.Dispose(); } catch { }
        ActiveTask = null;
    }

    public void RefreshForSettingsChange()
    {
        if (!IsArchiveOpen) return;
        RefreshVisibleEntries();
        OnPropertyChanged(nameof(CanQuickRecursiveUnpack));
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

        long gen = Interlocked.Increment(ref _loadGeneration);
        var loaded = await LoadArchiveWithPasswordAsync(fullPath, Path.GetFileName(fullPath), initialPassword);
        if (loaded is null || gen != Volatile.Read(ref _loadGeneration)) return false;

        ReleaseAllNestedScratch();
        _archiveStack.Clear();
        _nestedPasswords.Clear();
        _searchQuery = string.Empty;

        var (meta, entries, usedPassword) = loaded.Value;
        var frame = new NestedArchiveFrame(
            displayName: Path.GetFileName(fullPath),
            archivePath: fullPath,
            password: usedPassword,
            isDisguised: meta.PolyglotDetection?.IsDisguised == true,
            isZip64: meta.IsZip64,
            formatLabel: meta.ArchiveType.ToUpperInvariant());
        _archiveStack.Add(frame);

        ApplyLoadedFrame(meta, entries, null);
        return true;
    }

    public async Task ReloadCurrentArchiveAsync()
    {
        var originalFrame = CurrentFrame;
        if (originalFrame is null) return;
        var savedDir = _currentDirectoryPath;
        long gen = Interlocked.Increment(ref _loadGeneration);
        var loaded = await LoadArchiveWithPasswordAsync(originalFrame.ArchivePath, originalFrame.DisplayName, originalFrame.Password);
        if (loaded is null || gen != Volatile.Read(ref _loadGeneration) || !ReferenceEquals(CurrentFrame, originalFrame)) return;
        originalFrame.Password = loaded.Value.UsedPassword;
        ApplyLoadedFrame(loaded.Value.Metadata, loaded.Value.Entries, savedDir);
    }

    // Keep path components distinct across archive boundaries, even for repeated filenames.
    private string LayerKey(IEnumerable<string> descendants) =>
        string.Join('\0', _archiveStack.Skip(1).Select(f => f.SourceEntryPath!).Concat(descendants));

    private void RememberPassword(NestedArchiveFrame frame, IReadOnlyList<string> descendants, string password)
    {
        if (!ReferenceEquals(frame, CurrentFrame)) return;
        if (descendants.Count == 0) frame.Password = password;
        if (_archiveStack.Count > 1 || descendants.Count > 0)
            _nestedPasswords[LayerKey(descendants)] = password;
    }

    /// <summary>
    /// Passwords already entered for the outer layers, innermost first. Nested sets usually share one
    /// password, so these are tried quietly before asking (a wrong guess is never shown as "wrong password").
    /// </summary>
    private List<string> OuterLayerPasswords(NestedArchiveFrame? exclude)
    {
        var list = new List<string>();
        for (int i = _archiveStack.Count - 1; i >= 0; i--)
        {
            var f = _archiveStack[i];
            if (ReferenceEquals(f, exclude) || string.IsNullOrEmpty(f.Password) || list.Contains(f.Password)) continue;
            list.Add(f.Password);
        }
        return list;
    }

    public async Task<T> ExecuteWithPasswordRetryAsync<T>(
        string displayName, Func<string?, CancellationToken, Task<T>> operation,
        PasswordPrompt? passwordPrompt = null, CancellationToken cancellationToken = default, bool allowPrompt = true)
    {
        var frame = CurrentFrame;
        string? password = frame?.Password;
        var candidates = string.IsNullOrEmpty(password) ? OuterLayerPasswords(frame) : new List<string>();
        bool triedOuterPassword = false;
        T result;
        while (true)
        {
            try
            {
                result = await operation(password, cancellationToken);
                break;
            }
            catch (ArchiveEngineException ex) when (ArchivePasswordAttempt.IsPasswordError(ex))
            {
                if (candidates.Count > 0)
                {
                    password = candidates[0];
                    candidates.RemoveAt(0);
                    triedOuterPassword = true;
                    continue;
                }
                if (!allowPrompt) throw;
                var prompt = passwordPrompt ?? PasswordPromptHandler;
                if (prompt is null) throw;
                bool isRetry = ex.Kind == ArchiveEngineErrorKind.WrongPassword && !triedOuterPassword && !string.IsNullOrEmpty(password);
                (result, password) = await ArchivePasswordAttempt.RunAsync(operation, verify => prompt(
                    isRetry ? L10n.S("密码错误，请重试") : L10n.S("输入加密压缩包密码"),
                    L10n.F("正在处理「%@」", displayName), isRetry, verify, cancellationToken));
                break;
            }
        }
        if (frame is not null && password is not null) RememberPassword(frame, [], password);
        return result;
    }

    /// <summary>
    /// Runs a potentially long operation outside the password dialog, using only a bounded fast probe
    /// (FastZip header check or &lt;= 32 MiB 7-Zip probe) inside the prompt so multi-GB work never
    /// stalls behind "正在验证密码…" without a visible progress bar.
    /// </summary>
    private async Task<T> ExecuteLongOperationWithPasswordAsync<T>(
        string archivePath,
        string displayName,
        IReadOnlyList<ArchiveEntry> targetEntries,
        CodePageOption codePage,
        ArchiveMetadata? listedArchive,
        ArchiveTaskHandle? taskHandle,
        Func<string?, CancellationToken, Task<T>> operation,
        PasswordPrompt? passwordPrompt = null,
        CancellationToken cancellationToken = default)
    {
        var frame = CurrentFrame;
        string? password = frame?.Password;
        var candidates = string.IsNullOrEmpty(password) ? OuterLayerPasswords(frame) : new List<string>();
        bool triedOuterPassword = false;

        var encryptedFiles = targetEntries.Where(e => !e.IsDirectory && e.IsEncrypted).ToList();
        var smallest = encryptedFiles.MinBy(e => (e.Size, e.PackedSize ?? 0));
        var targetPaths = encryptedFiles.Count > 0 ? encryptedFiles.Select(e => e.Path).ToList() : null;

        async Task BoundedProbeAsync(string? candidate, CancellationToken token)
        {
            if (smallest is null) return;
            var fast = await FastZipExtractor.Shared.TryVerifyPasswordAsync(
                archivePath, candidate, codePage, skipMacJunk: false, taskHandle, token, listedArchive, targetPaths);
            switch (fast)
            {
                case FastZipVerifyResult.Verified:
                    return;
                case FastZipVerifyResult.PasswordRequired:
                    throw ArchiveEngineException.PasswordRequired();
                case FastZipVerifyResult.WrongPassword:
                    throw ArchiveEngineException.WrongPassword();
                case FastZipVerifyResult.FallbackToSevenZip:
                    if (string.IsNullOrEmpty(candidate))
                        throw ArchiveEngineException.PasswordRequired();
                    if (smallest.Size <= 32UL * 1024 * 1024)
                    {
                        await SevenZipEngine.Shared.VerifyEntryPasswordAsync(
                            archivePath, smallest.Path, candidate, codePage, null, taskHandle, token);
                    }
                    return;
            }
        }

        async Task<string> PromptAsync(bool isRetry, bool allowProbe)
        {
            var prompt = passwordPrompt ?? PasswordPromptHandler;
            if (prompt is null) throw ArchiveEngineException.PasswordRequired();
            var entered = await prompt(
                isRetry ? L10n.S("密码错误，请重试") : L10n.S("输入加密压缩包密码"),
                L10n.F("正在处理「%@」", displayName),
                isRetry,
                async (candidate, token) =>
                {
                    if (string.IsNullOrEmpty(candidate)) throw ArchiveEngineException.PasswordRequired();
                    if (allowProbe) await BoundedProbeAsync(candidate, token);
                },
                cancellationToken);
            if (entered is null) throw ArchiveEngineException.Cancelled();
            return entered;
        }

        // Fast upfront probe avoids spawning a full extraction just to discover missing/wrong password.
        if (smallest is not null)
        {
            while (true)
            {
                try
                {
                    await BoundedProbeAsync(password, cancellationToken);
                    break;
                }
                catch (ArchiveEngineException ex) when (ArchivePasswordAttempt.IsPasswordError(ex))
                {
                    if (candidates.Count > 0)
                    {
                        password = candidates[0];
                        candidates.RemoveAt(0);
                        triedOuterPassword = true;
                        continue;
                    }
                    bool isRetry = ex.Kind == ArchiveEngineErrorKind.WrongPassword && !triedOuterPassword && !string.IsNullOrEmpty(password);
                    password = await PromptAsync(isRetry, allowProbe: true);
                    break;
                }
            }
        }

        bool hadUnverifiedFallback = false;
        while (true)
        {
            if (cancellationToken.IsCancellationRequested) throw ArchiveEngineException.Cancelled();
            taskHandle?.CheckCancellation();
            try
            {
                var result = await operation(password, cancellationToken);
                if (frame is not null && !string.IsNullOrEmpty(password)) RememberPassword(frame, [], password);
                return result;
            }
            catch (ArchiveEngineException ex) when (ArchivePasswordAttempt.IsPasswordError(ex))
            {
                if (candidates.Count > 0)
                {
                    password = candidates[0];
                    candidates.RemoveAt(0);
                    triedOuterPassword = true;
                    continue;
                }
                if (ex.Kind == ArchiveEngineErrorKind.WrongPassword) hadUnverifiedFallback = true;
                bool isRetry = ex.Kind == ArchiveEngineErrorKind.WrongPassword && !triedOuterPassword && !string.IsNullOrEmpty(password);
                password = await PromptAsync(isRetry, allowProbe: !hadUnverifiedFallback);
            }
        }
    }

    private static void ClearDirectoryContents(string directory)
    {
        try
        {
            var longDir = WindowsPathSanitizer.ToLongPath(directory);
            if (!Directory.Exists(longDir)) return;
            foreach (var item in Directory.EnumerateFileSystemEntries(longDir))
            {
                if (Directory.Exists(item)) WindowsPathSanitizer.SafeDeleteDirectory(item);
                else WindowsPathSanitizer.SafeDeleteFile(item);
            }
        }
        catch { }
    }

    public enum DrillOutcome { Entered, NotArchive, Failed }

    public async Task<DrillOutcome> DrillIntoNestedEntryAsync(ArchiveEntry entry)
    {
        var originalFrame = CurrentFrame;
        if (originalFrame is null || entry.IsDirectory) return DrillOutcome.Failed;
        if (!TryBeginTask(L10n.F("正在进入嵌套压缩包：%@", entry.Name), -1, entry.Name, out var handle, out var taskId))
        {
            return DrillOutcome.Failed;
        }

        long gen = Interlocked.Increment(ref _loadGeneration);
        string? scratch = null;
        try
        {
            scratch = NestedWorkspaceManager.Shared.AllocateScratchDirectory(entry.Size);
            var currentArchivePath = originalFrame.ArchivePath;
            var frameMetadata = _metadata;
            await ExecuteLongOperationWithPasswordAsync(
                currentArchivePath, entry.Name, [entry], _codePage, frameMetadata, handle,
                async (pwd, token) =>
                {
                    // Clear any leftover file from a failed password attempt so provenance marks new files cleanly.
                    ClearDirectoryContents(scratch);
                    var destFile = Path.Combine(scratch, WindowsPathSanitizer.SanitizeSegment(entry.Name));
                    bool usedFast = await FastZipExtractor.Shared.TryExtractSingleFileAsync(
                        currentArchivePath, entry.Path, destFile, pwd, _codePage, frameMetadata,
                        propagateProvenance: true, taskHandle: handle,
                        onProgress: p => ReportTaskProgress(taskId, p), ct: token);
                    if (!usedFast)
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
                            onProgress: p => ReportTaskProgress(taskId, p), cancellationToken: token);
                    }
                    return true;
                });

            var extractedFiles = Directory.GetFiles(scratch);
            if (extractedFiles.Length != 1)
            {
                NestedWorkspaceManager.Shared.ReleaseScratchDirectory(scratch);
                return DrillOutcome.Failed;
            }

            var innerPath = extractedFiles[0];
            // Security: reject symlinks/reparse points extracted from untrusted nested entries
            if ((File.GetAttributes(WindowsPathSanitizer.ToLongPath(innerPath)) & FileAttributes.ReparsePoint) != 0)
            {
                NestedWorkspaceManager.Shared.ReleaseScratchDirectory(scratch);
                ShowToast(L10n.F("压缩包包含不安全的路径或链接「%@」。", entry.Name));
                return DrillOutcome.Failed;
            }

            // Only open it as an archive when it really is one (macOS drillIntoNestedArchive runs
            // PolyglotDetector first). An ordinary photo or video goes to the preview instead of
            // failing with "cannot be recognised as a valid archive".
            var detection = await Task.Run(() => PolyglotDetector.Detect(innerPath));
            if (detection is null && !SharedConstants.IsKnownArchivePath(innerPath))
            {
                NestedWorkspaceManager.Shared.ReleaseScratchDirectory(scratch);
                return DrillOutcome.NotArchive;
            }
            EndTask(taskId);

            if (gen != Volatile.Read(ref _loadGeneration) || !ReferenceEquals(CurrentFrame, originalFrame))
            {
                NestedWorkspaceManager.Shared.ReleaseScratchDirectory(scratch);
                return DrillOutcome.Failed;
            }

            _nestedPasswords.TryGetValue(LayerKey([entry.Path]), out var remembered);
            var loaded = await LoadArchiveWithPasswordAsync(innerPath, entry.Name, remembered, OuterLayerPasswords(null));
            if (loaded is null || gen != Volatile.Read(ref _loadGeneration) || !ReferenceEquals(CurrentFrame, originalFrame))
            {
                NestedWorkspaceManager.Shared.ReleaseScratchDirectory(scratch);
                return DrillOutcome.Failed;
            }

            // A search result can be below the directory from which the search started.
            originalFrame.SavedDirectoryPath = entry.ParentPath;
            _searchQuery = string.Empty;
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

            ApplyLoadedFrame(meta, entries, null);
            return DrillOutcome.Entered;
        }
        catch (ArchiveEngineException ex) when (ex.Kind is ArchiveEngineErrorKind.NotAnArchive or ArchiveEngineErrorKind.Cancelled)
        {
            if (scratch is not null) NestedWorkspaceManager.Shared.ReleaseScratchDirectory(scratch);
            return DrillOutcome.Failed;
        }
        catch (Exception ex)
        {
            if (scratch is not null) NestedWorkspaceManager.Shared.ReleaseScratchDirectory(scratch);
            ShowToast(ex.Message);
            return DrillOutcome.Failed;
        }
        finally
        {
            EndTask(taskId);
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

        var target = _archiveStack[segment.FrameIndex];
        long gen = Interlocked.Increment(ref _loadGeneration);
        var loaded = await LoadArchiveWithPasswordAsync(target.ArchivePath, target.DisplayName, target.Password);
        if (loaded is null || gen != Volatile.Read(ref _loadGeneration)) return;
        if (segment.FrameIndex >= _archiveStack.Count || !ReferenceEquals(_archiveStack[segment.FrameIndex], target)) return;

        var sourcePath = _archiveStack[segment.FrameIndex + 1].SourceEntryPath;
        // Pop frames above target and free their temporary scratch workspaces only after reload succeeds
        while (_archiveStack.Count - 1 > segment.FrameIndex)
        {
            var top = _archiveStack[^1];
            _archiveStack.RemoveAt(_archiveStack.Count - 1);
            if (!string.IsNullOrEmpty(top.OwnedScratchDirectory))
            {
                NestedWorkspaceManager.Shared.ReleaseScratchDirectory(top.OwnedScratchDirectory);
            }
        }

        _searchQuery = string.Empty;
        ApplyLoadedFrame(loaded.Value.Metadata, loaded.Value.Entries, target.SavedDirectoryPath, sourcePath);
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
        if (!TryBeginTask(L10n.S("正在解压"), 0, string.Empty, out var handle, out var taskToken, out var taskId)) return null;
        var rootArchiveDir = Path.GetDirectoryName(_archiveStack[0].ArchivePath) ?? Environment.CurrentDirectory;
        var archivePath = CurrentFrame.ArchivePath;
        var frame = CurrentFrame;
        var initialPassword = CurrentFrame.Password;
        try
        {
            var destinationParent = mode.Kind == ExtractModeKind.ToCustom && !string.IsNullOrEmpty(mode.CustomDirectory)
                ? mode.CustomDirectory!
                : rootArchiveDir;
            var report = await NestedWorkspaceManager.Shared.RecursiveExtractAsync(
                archivePath,
                destinationParent,
                passwordProvider: async (layerName, isRetry, verify) =>
                {
                    if (PasswordPromptHandler is null || handle.IsCancelled || taskToken.IsCancellationRequested) return null;
                    return await PasswordPromptHandler(
                        isRetry ? L10n.S("密码错误，请重试") : L10n.S("输入解压密码"),
                        L10n.F("「%@」需要密码。", layerName),
                        isRetry, verify, taskToken);
                },
                initialPassword: initialPassword,
                codePage: _codePage,
                skipMacJunk: _settings.SkipMacJunkOnExtract,
                conflictPolicy: _settings.ExtractConflictPolicy,
                taskHandle: handle,
                onProgress: p => ReportTaskProgress(taskId, p),
                cancellationToken: taskToken,
                mode: mode,
                onPasswordVerified: (path, password) => RememberPassword(frame, path, password));

            var outPath = report.OutputPath;
            if (report.LayersTraversed.Count > 1)
                ShowToast(L10n.F("逐层解压完成（%d 层 · %d 个文件）：%@", report.LayersTraversed.Count, report.ExtractedFileCount, Path.GetFileName(outPath)));
            else
                ShowToast(L10n.F("已解压至「%@」", Path.GetFileName(outPath)));
            if (_settings.RevealInExplorerAfterExtract)
            {
                ShellIntegrationService.RevealInExplorer(outPath);
            }
            return outPath;
        }
        catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.Cancelled)
        {
            LastExtractionCancelled = true;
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
            EndTask(taskId);
        }
    }

    public async Task<string?> ExtractSelectedEntriesAsync(IReadOnlyList<ArchiveEntry> selected, string destinationDirectory)
    {
        if (CurrentFrame is null || selected.Count == 0) return null;
        if (!TryBeginTask(L10n.S("正在解压"), -1, string.Empty, out var handle, out var taskId)) return null;
        var archivePath = CurrentFrame.ArchivePath;
        var displayName = CurrentFrame.DisplayName;
        var frameMetadata = _metadata;

        // Expand directories into their full entry list so SmartExtractService validates every path safely
        var expandedPaths = new HashSet<string>(ExpandSelectedPaths(selected), StringComparer.Ordinal);
        var entriesToExtract = _allEntries.Where(e => expandedPaths.Contains(e.Path)).ToList();
        if (entriesToExtract.Count == 0) entriesToExtract = selected.ToList();

        try
        {
            var outPath = await ExecuteLongOperationWithPasswordAsync(
                archivePath, displayName, entriesToExtract, _codePage, frameMetadata, handle,
                (pwd, token) => SmartExtractService.Shared.ExtractSelectedEntriesAsync(
                    archivePath,
                    entriesToExtract,
                    destinationDirectory,
                    password: pwd,
                    codePage: _codePage,
                    skipMacJunk: _settings.SkipMacJunkOnExtract,
                    conflictPolicy: _settings.ExtractConflictPolicy,
                    taskHandle: handle,
                    onProgress: p => ReportTaskProgress(taskId, p), cancellationToken: token));

            ShowToast(L10n.F("已解压 %d 项到「%@」", selected.Count, Path.GetFileName(destinationDirectory)));
            if (_settings.RevealInExplorerAfterExtract)
            {
                ShellIntegrationService.RevealInExplorer(outPath);
            }
            return outPath;
        }
        catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.Cancelled)
        {
            LastExtractionCancelled = true;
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
            EndTask(taskId);
        }
    }

    public sealed record DragOutSnapshot(
        string ArchivePath,
        string DisplayName,
        IReadOnlyList<ArchiveEntry> SelectedEntries,
        IReadOnlyList<string> ExpandedPaths,
        IReadOnlyList<ArchiveEntry> ExpandedEntries,
        CodePageOption CodePage,
        bool SkipMacJunk,
        ulong TotalBytes,
        string Label,
        bool IsDirectory,
        string? RepresentativeExtension);

    public IReadOnlyList<ArchiveEntry> ResolveDirectoryEntriesForDrag(string directoryPath)
    {
        if (CurrentFrame is null) return Array.Empty<ArchiveEntry>();
        var normalized = (directoryPath ?? string.Empty).Replace('\\', '/').Trim('/');
        if (string.IsNullOrEmpty(normalized))
        {
            // Root directory: drag all top-level files and folders in the current archive frame.
            var results = new List<ArchiveEntry>();
            var seenDirs = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var entry in _allEntries)
            {
                if (_settings.SkipMacJunkOnExtract && IsMacJunkPath(entry.NormalizedPath)) continue;
                if (string.IsNullOrEmpty(entry.NormalizedPath)) continue;
                int slash = entry.NormalizedPath.IndexOf('/');
                if (slash < 0)
                {
                    if (entry.IsDirectory)
                    {
                        if (seenDirs.Add(entry.NormalizedPath)) results.Add(entry);
                    }
                    else
                    {
                        results.Add(entry);
                    }
                }
                else
                {
                    var topDir = entry.NormalizedPath[..slash];
                    if (seenDirs.Add(topDir))
                    {
                        var explicitDir = _allEntries.FirstOrDefault(e =>
                            e.IsDirectory && string.Equals(e.NormalizedPath, topDir, StringComparison.OrdinalIgnoreCase));
                        results.Add(explicitDir ?? new ArchiveEntry(topDir, isDirectory: true, size: null, packedSize: null, modifiedDate: null, isEncrypted: entry.IsEncrypted));
                    }
                }
            }
            return results;
        }

        var existingDir = _allEntries.FirstOrDefault(e =>
            e.IsDirectory && string.Equals(e.NormalizedPath, normalized, StringComparison.OrdinalIgnoreCase));
        if (existingDir is not null)
        {
            return [existingDir];
        }

        // Synthesize an entry for implicit directories that only exist as path prefixes of child files.
        string prefix = normalized + "/";
        var firstChild = _allEntries.FirstOrDefault(e =>
            e.NormalizedPath.StartsWith(prefix, StringComparison.OrdinalIgnoreCase));
        if (firstChild is null) return Array.Empty<ArchiveEntry>();

        return [new ArchiveEntry(normalized, isDirectory: true, size: null, packedSize: null, modifiedDate: firstChild.ModifiedDate, isEncrypted: firstChild.IsEncrypted)];
    }

    public DragOutSnapshot? CaptureDragOutSnapshot(IReadOnlyList<ArchiveEntry> selected, string? overrideLabel = null)
    {
        if (CurrentFrame is null || selected.Count == 0) return null;
        var archivePath = CurrentFrame.ArchivePath;
        var displayName = CurrentFrame.DisplayName;
        var paths = ExpandSelectedPaths(selected);
        var pathSet = new HashSet<string>(paths, StringComparer.Ordinal);
        var expandedEntries = _allEntries.Where(e => pathSet.Contains(e.Path)).ToList();
        if (expandedEntries.Count == 0) expandedEntries = selected.ToList();

        ulong totalBytes = 0;
        foreach (var e in expandedEntries)
        {
            if (!e.IsDirectory) totalBytes = totalBytes > ulong.MaxValue - e.Size ? ulong.MaxValue : totalBytes + e.Size;
        }

        var primary = selected[0];
        var label = !string.IsNullOrWhiteSpace(overrideLabel)
            ? overrideLabel
            : selected.Count == 1
                ? primary.Name
                : L10n.F("%@ 等 %d 项", primary.Name, selected.Count);

        return new DragOutSnapshot(
            archivePath,
            displayName,
            selected.ToList(),
            paths,
            expandedEntries,
            _codePage,
            _settings.SkipMacJunkOnExtract,
            totalBytes,
            label,
            selected.All(e => e.IsDirectory),
            primary.IsDirectory ? null : primary.FileExtension);
    }

    public async Task<(string? ScratchDir, IReadOnlyList<string> StagedPaths)> StageDragOutSnapshotAsync(DragOutSnapshot snapshot)
    {
        if (snapshot.SelectedEntries.Count == 0) return (null, Array.Empty<string>());
        if (!TryBeginTask(L10n.S("正在拖出提取"), -1, snapshot.Label, out var handle, out var taskToken, out var taskId))
        {
            return (null, Array.Empty<string>());
        }

        string? scratch = null;
        var dragMetadata = string.Equals(CurrentFrame?.ArchivePath, snapshot.ArchivePath, StringComparison.OrdinalIgnoreCase)
            ? _metadata : null;
        try
        {
            SmartExtractService.ValidateEntryPaths(snapshot.ExpandedEntries);
            bool flatten = !snapshot.SelectedEntries.Any(e => e.IsDirectory);
            await ExecuteLongOperationWithPasswordAsync(
                snapshot.ArchivePath, snapshot.DisplayName, snapshot.ExpandedEntries, snapshot.CodePage, dragMetadata, handle,
                async (pwd, token) =>
                {
                    // A failed password attempt may have written some files. Never drag those out as duplicates.
                    if (scratch is not null) NestedWorkspaceManager.Shared.ReleaseScratchDirectory(scratch);
                    scratch = NestedWorkspaceManager.Shared.AllocateScratchDirectory(requiredBytes: snapshot.TotalBytes);

                    if (flatten)
                    {
                        await SevenZipEngine.Shared.ExtractEntriesAsync(
                            snapshot.ArchivePath,
                            entries: snapshot.ExpandedPaths,
                            destinationDirectory: scratch,
                            password: pwd,
                            codePage: snapshot.CodePage,
                            skipMacJunk: snapshot.SkipMacJunk,
                            keepDirectoryStructure: false,
                            totalExpectedBytes: snapshot.TotalBytes,
                            taskHandle: handle,
                            onProgress: p => ReportTaskProgress(taskId, p),
                            cancellationToken: token,
                            renameCollisions: snapshot.ExpandedPaths.Count > 1);
                    }
                    else
                    {
                        string stageRoot = Path.Combine(scratch, "_stage");
                        Directory.CreateDirectory(stageRoot);
                        if (snapshot.ExpandedPaths.Count > 0)
                        {
                            await SevenZipEngine.Shared.ExtractEntriesAsync(
                                snapshot.ArchivePath,
                                entries: snapshot.ExpandedPaths,
                                destinationDirectory: stageRoot,
                                password: pwd,
                                codePage: snapshot.CodePage,
                                skipMacJunk: snapshot.SkipMacJunk,
                                keepDirectoryStructure: true,
                                totalExpectedBytes: snapshot.TotalBytes,
                                taskHandle: handle,
                                onProgress: p => ReportTaskProgress(taskId, p),
                                cancellationToken: token);
                        }
                        SmartExtractService.ValidateStagedDirectory(stageRoot, handle);
                        PromoteSelectedEntriesToScratchRoot(snapshot, stageRoot, scratch, handle);
                        WindowsPathSanitizer.SafeDeleteDirectory(stageRoot);
                    }
                    return true;
                }, cancellationToken: taskToken);

            ArgumentNullException.ThrowIfNull(scratch);
            SmartExtractService.ValidateStagedDirectory(scratch, handle);
            var staged = Directory.GetFileSystemEntries(scratch).ToList();
            if (staged.Count > 0)
            {
                ShowToast(L10n.F("已拖出提取：%@", snapshot.Label));
            }
            return (scratch, staged);
        }
        catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.Cancelled)
        {
            if (scratch is not null) NestedWorkspaceManager.Shared.ReleaseScratchDirectory(scratch);
            ShowToast(L10n.S("操作已取消。"));
            return (null, Array.Empty<string>());
        }
        catch (OperationCanceledException)
        {
            if (scratch is not null) NestedWorkspaceManager.Shared.ReleaseScratchDirectory(scratch);
            ShowToast(L10n.S("操作已取消。"));
            return (null, Array.Empty<string>());
        }
        catch (Exception ex)
        {
            if (scratch is not null) NestedWorkspaceManager.Shared.ReleaseScratchDirectory(scratch);
            ShowToast(L10n.F("拖出提取失败：%@", ex.Message));
            return (null, Array.Empty<string>());
        }
        finally
        {
            EndTask(taskId);
        }
    }

    public async Task<(string? ScratchDir, IReadOnlyList<string> StagedPaths)> StageEntriesForDragOutAsync(IReadOnlyList<ArchiveEntry> selected)
    {
        var snapshot = CaptureDragOutSnapshot(selected);
        if (snapshot is null) return (null, Array.Empty<string>());
        return await StageDragOutSnapshotAsync(snapshot);
    }

    private static void PromoteSelectedEntriesToScratchRoot(
        DragOutSnapshot snapshot,
        string stageRoot,
        string scratchRoot,
        ArchiveTaskHandle handle)
    {
        // Drop any selected item that is already nested inside another selected folder.
        var selectedFolders = snapshot.SelectedEntries
            .Where(e => e.IsDirectory && !string.IsNullOrEmpty(e.NormalizedPath))
            .Select(e => e.NormalizedPath)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);

        var topSelected = snapshot.SelectedEntries.Where(entry =>
        {
            var parent = entry.ParentPath;
            while (!string.IsNullOrEmpty(parent))
            {
                if (selectedFolders.Contains(parent)) return false;
                int slash = parent.LastIndexOf('/');
                parent = slash < 0 ? string.Empty : parent[..slash];
            }
            return true;
        }).ToList();

        var usedNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var entry in topSelected)
        {
            if (handle.IsCancelled) throw ArchiveEngineException.Cancelled();
            var rel = WindowsPathSanitizer.SanitizeRelativePath(entry.NormalizedPath);
            if (string.IsNullOrEmpty(rel)) continue;

            string sourcePath = Path.Combine(stageRoot, rel);
            string baseName = WindowsPathSanitizer.SanitizeSegment(entry.Name);
            if (string.IsNullOrEmpty(baseName)) continue;

            string targetName = AllocateUniqueName(baseName, entry.IsDirectory, usedNames);
            string targetPath = Path.Combine(scratchRoot, targetName);

            if (entry.IsDirectory)
            {
                if (Directory.Exists(sourcePath))
                {
                    Directory.Move(sourcePath, targetPath);
                }
                else
                {
                    // Empty directory entry that 7-Zip may omit when extracting children only.
                    Directory.CreateDirectory(targetPath);
                    DownloadProvenance.Propagate(snapshot.ArchivePath, [targetPath], handle);
                }
            }
            else if (File.Exists(sourcePath))
            {
                File.Move(sourcePath, targetPath);
            }
        }
    }

    private static string AllocateUniqueName(string baseName, bool isDirectory, HashSet<string> usedNames)
    {
        if (usedNames.Add(baseName)) return baseName;
        string stem = isDirectory ? baseName : Path.GetFileNameWithoutExtension(baseName);
        string ext = isDirectory ? string.Empty : Path.GetExtension(baseName);
        for (int i = 2; ; i++)
        {
            string candidate = $"{stem} ({i}){ext}";
            if (usedNames.Add(candidate)) return candidate;
        }
    }

    private static bool IsMacJunkPath(string normalizedPath)
    {
        if (string.IsNullOrEmpty(normalizedPath)) return false;
        var parts = normalizedPath.Split('/', StringSplitOptions.RemoveEmptyEntries);
        foreach (var part in parts)
        {
            if (part.Equals("__MACOSX", StringComparison.OrdinalIgnoreCase) ||
                part.Equals(".DS_Store", StringComparison.OrdinalIgnoreCase) ||
                part.StartsWith("._", StringComparison.Ordinal))
            {
                return true;
            }
        }
        return false;
    }

    public async Task<RecursiveExtractReport?> RecursiveExtractToBottomAsync(string? destinationParent = null)
    {
        if (CurrentFrame is null) return null;
        if (!TryBeginTask(L10n.S("正在逐层解压全部内容"), 0, string.Empty, out var handle, out var taskToken, out var taskId)) return null;
        var targetDir = destinationParent ?? Path.GetDirectoryName(_archiveStack[0].ArchivePath) ?? Environment.CurrentDirectory;
        var frame = CurrentFrame;
        var archivePath = CurrentFrame.ArchivePath;
        var initialPassword = CurrentFrame.Password;

        try
        {
            var report = await NestedWorkspaceManager.Shared.RecursiveExtractAsync(
                archivePath,
                targetDir,
                passwordProvider: async (name, isRetry, verify) =>
                {
                    if (PasswordPromptHandler is null || handle.IsCancelled || taskToken.IsCancellationRequested) return null;
                    return await PasswordPromptHandler(
                        isRetry ? L10n.S("密码错误，请重试") : L10n.S("输入加密压缩包密码"),
                        L10n.F("正在逐层解压「%@」", name),
                        isRetry, verify, taskToken);
                },
                initialPassword: initialPassword,
                codePage: _codePage,
                skipMacJunk: _settings.SkipMacJunkOnExtract,
                conflictPolicy: _settings.ExtractConflictPolicy,
                taskHandle: handle,
                onProgress: p => ReportTaskProgress(taskId, p),
                cancellationToken: taskToken,
                onPasswordVerified: (path, password) => RememberPassword(frame, path, password));

            ShowToast(L10n.F("已逐层解压 %d 层，共 %d 个文件至「%@」",
                report.LayersTraversed.Count, report.ExtractedFileCount, Path.GetFileName(report.OutputPath)));

            if (_settings.RevealInExplorerAfterExtract)
            {
                ShellIntegrationService.RevealInExplorer(report.OutputPath);
            }
            return report;
        }
        catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.Cancelled)
        {
            LastExtractionCancelled = true;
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
            EndTask(taskId);
        }
    }

    public async Task<IntegrityTestReport?> TestIntegrityAsync()
    {
        if (CurrentFrame is null) return null;
        if (!TryBeginTask(L10n.S("正在验证压缩包"), -1, string.Empty, out var handle, out var taskId)) return null;
        var archivePath = CurrentFrame.ArchivePath;
        var displayName = CurrentFrame.DisplayName;
        var frameMetadata = _metadata;
        var entriesSnapshot = _allEntries.ToList();
        try
        {
            ulong total = 0;
            foreach (var e in entriesSnapshot)
            {
                if (!e.IsDirectory) total = total > ulong.MaxValue - e.Size ? ulong.MaxValue : total + e.Size;
            }
            var report = await ExecuteLongOperationWithPasswordAsync(
                archivePath, displayName, entriesSnapshot, _codePage, frameMetadata, handle,
                (pwd, token) => SevenZipEngine.Shared.TestIntegrityAsync(
                    archivePath, pwd, totalExpectedBytes: total,
                    taskHandle: handle, onProgress: p => ReportTaskProgress(taskId, p), cancellationToken: token));

            // The result dialog shows the outcome; a toast on top of it would only repeat it (as on macOS).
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
            EndTask(taskId);
        }
    }

    internal enum DropAction { Cancel, Create, Add }

    internal async Task HandleDroppedPathsAsync(IReadOnlyList<string> paths,
        Func<int, Task<DropAction>> chooseAction, Action<IReadOnlyList<string>> createArchive)
    {
        if (paths.Count == 0 || HasActiveTask) return;
        if (paths.Count == 1 && File.Exists(paths[0]) &&
            (SharedConstants.IsKnownArchivePath(paths[0]) || PolyglotDetector.QuickDetect(paths[0]) is not null))
        {
            await OpenArchiveAsync(paths[0]);
            return;
        }

        var target = CurrentFrame;
        var directory = CurrentDirectoryPath;
        var action = target is not null && IsEditable ? await chooseAction(paths.Count) : DropAction.Create;
        if (action == DropAction.Create)
        {
            createArchive(paths);
        }
        else if (action == DropAction.Add && ReferenceEquals(target, CurrentFrame) && directory == CurrentDirectoryPath)
        {
            // A delayed confirmation must never write to a different archive or folder.
            await AddFilesToCurrentArchiveAsync(paths);
        }
    }

    public async Task AddFilesToCurrentArchiveAsync(IReadOnlyList<string> filePaths)
    {
        if (!IsEditable || CurrentFrame is null || filePaths.Count == 0) return;
        if (!TryBeginTask(L10n.S("正在添加文件"), 0, string.Empty, out var handle, out var taskToken, out var taskId)) return;
        var archivePath = CurrentFrame.ArchivePath;
        var displayName = CurrentFrame.DisplayName;
        try
        {
            using var writer = await ArchiveWriter.AcquireAsync(handle, taskToken);
            AddFilesReport report = AddFilesReport.Empty;
            await ExecuteWithPasswordRetryAsync(displayName, async (pwd, token) =>
            {
                report = await SevenZipEngine.Shared.AddFilesAsync(
                    archivePath, filePaths, _currentDirectoryPath, pwd,
                    taskHandle: handle, onProgress: p => ReportTaskProgress(taskId, p), cancellationToken: token);
                return true;
            }, cancellationToken: taskToken);
            EndTask(taskId);
            await ReloadCurrentArchiveAsync();
            if (report.Skipped.Count > 0)
            {
                // Linked (junction/symlink) or overly deep folders are never followed; say so instead of losing them silently.
                var first = report.Skipped[0];
                var reason = first.Reason switch
                {
                    SkippedSourceReason.LinkedFolder => L10n.S("链接文件夹"),
                    SkippedSourceReason.TooDeep => L10n.S("层级过深"),
                    _ => L10n.S("无法读取")
                };
                ShowToast(L10n.F("已添加 %d 项到压缩包，跳过 %d 个文件夹（%@：%@）", filePaths.Count, report.Skipped.Count,
                    reason, Path.GetFileName(first.Path.TrimEnd(Path.DirectorySeparatorChar))), durationMs: 6000);
            }
            else
            {
                ShowToast(L10n.F("已添加 %d 项到压缩包", filePaths.Count));
            }
        }
        catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.Cancelled)
        {
            ShowToast(L10n.S("操作已取消。"));
        }
        catch (OperationCanceledException)
        {
            ShowToast(L10n.S("操作已取消。"));
        }
        catch (Exception ex)
        {
            ShowToast(ex.Message);
        }
        finally
        {
            EndTask(taskId);
        }
    }

    public async Task SaveArchiveCommentAsync(string comment)
    {
        if (!CanEditArchiveComment || CurrentFrame is null) return;
        if (!TryBeginTask(L10n.S("正在保存注释"), -1, string.Empty, out var handle, out var taskToken, out var taskId)) return;
        var archivePath = CurrentFrame.ArchivePath;
        var normalized = string.IsNullOrWhiteSpace(comment) ? string.Empty : comment;
        try
        {
            using var writer = await ArchiveWriter.AcquireAsync(handle, taskToken);
            await Task.Run(() => ArchiveCommentService.WriteZipComment(archivePath, normalized), taskToken);
            EndTask(taskId);
            await ReloadCurrentArchiveAsync();
            ShowToast(normalized.Length == 0 ? L10n.S("已删除压缩包注释") : L10n.S("已保存压缩包注释"));
        }
        catch (OperationCanceledException)
        {
            ShowToast(L10n.S("操作已取消。"));
        }
        catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.Cancelled)
        {
            ShowToast(L10n.S("操作已取消。"));
        }
        catch (Exception ex)
        {
            ShowToast(L10n.F("保存注释失败：%@", ex.Message));
        }
        finally
        {
            EndTask(taskId);
        }
    }

    public async Task DeleteEntriesAsync(IReadOnlyList<ArchiveEntry> entries)
    {
        if (!IsEditable || CurrentFrame is null || entries.Count == 0) return;
        if (!TryBeginTask(L10n.S("正在删除条目"), -1, string.Empty, out var handle, out var taskToken, out var taskId)) return;
        var archivePath = CurrentFrame.ArchivePath;
        var displayName = CurrentFrame.DisplayName;
        try
        {
            using var writer = await ArchiveWriter.AcquireAsync(handle, taskToken);
            var paths = ExpandSelectedPaths(entries);
            await ExecuteWithPasswordRetryAsync(displayName, async (pwd, token) =>
            {
                await SevenZipEngine.Shared.DeleteEntriesAsync(archivePath, paths, pwd, taskHandle: handle, cancellationToken: token);
                return true;
            }, cancellationToken: taskToken);
            EndTask(taskId);
            await ReloadCurrentArchiveAsync();
            ShowToast(L10n.F("已删除 %d 项", entries.Count));
        }
        catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.Cancelled)
        {
            ShowToast(L10n.S("操作已取消。"));
        }
        catch (OperationCanceledException)
        {
            ShowToast(L10n.S("操作已取消。"));
        }
        catch (Exception ex)
        {
            ShowToast(ex.Message);
        }
        finally
        {
            EndTask(taskId);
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

        if (!TryBeginTask(L10n.S("正在重命名"), -1, string.Empty, out var handle, out var taskToken, out var taskId)) return;
        var archivePath = CurrentFrame.ArchivePath;
        var displayName = CurrentFrame.DisplayName;
        try
        {
            using var writer = await ArchiveWriter.AcquireAsync(handle, taskToken);
            await ExecuteWithPasswordRetryAsync(displayName, async (pwd, token) =>
            {
                await SevenZipEngine.Shared.RenameEntryAsync(archivePath, entry.Path, newPath, pwd, taskHandle: handle, cancellationToken: token);
                return true;
            }, cancellationToken: taskToken);
            EndTask(taskId);
            await ReloadCurrentArchiveAsync();
            ShowToast(L10n.F("已重命名为「%@」", trimmed));
        }
        catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.Cancelled)
        {
            ShowToast(L10n.S("操作已取消。"));
        }
        catch (OperationCanceledException)
        {
            ShowToast(L10n.S("操作已取消。"));
        }
        catch (Exception ex)
        {
            ShowToast(ex.Message);
        }
        finally
        {
            EndTask(taskId);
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

    public Task<ulong?> EstimateSelectedSizeAsync(IReadOnlyList<ArchiveEntry> selected)
    {
        var entries = _allEntries;
        bool skipJunk = _settings.SkipMacJunkOnExtract;
        return Task.Run<ulong?>(() =>
        {
            var folders = selected.Where(e => e.IsDirectory).Select(e => e.NormalizedPath).ToHashSet(StringComparer.Ordinal);
            var ids = selected.Select(e => e.Id).ToHashSet(StringComparer.Ordinal);
            ulong sum = 0;
            foreach (var file in folders.Count == 0 ? selected : entries)
            {
                if (file.IsDirectory || skipJunk && IsMacJunk(file)) continue;
                if (!ids.Contains(file.Id))
                {
                    var parent = file.ParentPath;
                    while (parent.Length != 0 && !folders.Contains(parent))
                    {
                        var slash = parent.LastIndexOf('/');
                        parent = slash < 0 ? "" : parent[..slash];
                    }
                    if (parent.Length == 0) continue;
                }
                if (file.UncompressedSize is not { } size) return null;
                sum = ulong.MaxValue - sum < size ? ulong.MaxValue : sum + size;
            }
            return sum;
        });
    }

    private List<string> ExpandSelectedPaths(IReadOnlyList<ArchiveEntry> selected)
    {
        var paths = selected.Where(e => !e.IsDirectory).Select(e => e.Path).ToHashSet(StringComparer.Ordinal);
        var folders = selected.Where(e => e.IsDirectory).Select(e => e.NormalizedPath).ToHashSet(StringComparer.Ordinal);
        if (folders.Count != 0)
        {
            foreach (var entry in _allEntries)
            {
                var path = entry.NormalizedPath;
                while (path.Length > 0)
                {
                    if (folders.Contains(path)) { paths.Add(entry.Path); break; }
                    int slash = path.LastIndexOf('/');
                    if (slash < 0) break;
                    path = path[..slash];
                }
            }
        }
        return paths.ToList();
    }

    private async Task<(ArchiveMetadata Metadata, List<ArchiveEntry> Entries, string? UsedPassword)?> LoadArchiveWithPasswordAsync(
        string archivePath, string displayName, string? initialPassword, List<string>? quietCandidates = null)
    {
        string? password = initialPassword;
        var candidates = quietCandidates ?? new List<string>();
        var loadHandle = new ArchiveTaskHandle();
        using var loadCts = new CancellationTokenSource();
        long taskId = 0;
        bool ownedTask = false;
        lock (_taskLock)
        {
            if (_activeHandle is null)
            {
                _activeHandle = loadHandle;
                _activeTaskCts = loadCts;
                taskId = ++_activeTaskId;
                ownedTask = true;
            }
        }
        Task<(ArchiveMetadata Metadata, List<ArchiveEntry> Entries)> ListAsync(string? pwd, CancellationToken token) =>
            SevenZipEngine.Shared.ListArchiveAsync(archivePath, pwd, _codePage, taskHandle: loadHandle, cancellationToken: token);

        try
        {
            while (true)
            {
                ActiveTask = new ArchiveTaskProgress(L10n.F("正在打开「%@」", displayName), -1);
                try
                {
                    var (metadata, entries) = await ListAsync(password, loadCts.Token);
                    return (metadata, entries, password);
                }
                catch (ArchiveEngineException ex) when (ArchivePasswordAttempt.IsPasswordError(ex))
                {
                    if (candidates.Count > 0)
                    {
                        password = candidates[0];
                        candidates.RemoveAt(0);
                        continue;
                    }
                    ActiveTask = null;
                    var prompt = PasswordPromptHandler;
                    if (prompt is null) return null;
                    bool isRetry = ex.Kind == ArchiveEngineErrorKind.WrongPassword &&
                        !string.IsNullOrEmpty(initialPassword) && password == initialPassword;
                    var (listing, acceptedPassword) = await ArchivePasswordAttempt.RunAsync(ListAsync, verify => prompt(
                        isRetry ? L10n.S("密码错误，请重试") : L10n.S("输入加密压缩包密码"),
                        L10n.F("正在打开「%@」", displayName), isRetry, verify, loadCts.Token));
                    return (listing.Metadata, listing.Entries, acceptedPassword);
                }
            }
        }
        catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.Cancelled) { return null; }
        catch (OperationCanceledException) { return null; }
        catch (Exception ex)
        {
            ShowToast(ex.Message);
            return null;
        }
        finally
        {
            if (ownedTask)
            {
                lock (_taskLock)
                {
                    if (taskId == _activeTaskId)
                    {
                        _activeTaskId++;
                        _activeHandle = null;
                        _activeTaskCts = null;
                    }
                }
            }
            ActiveTask = null;
        }
    }

    private static bool IsRecursiveUnpackCandidate(List<ArchiveEntry> entries)
    {
        var files = entries.Where(e => !e.IsDirectory).ToList();
        if (files.Count == 1) return files[0].IsPotentiallyNestedArchive;
        if (files.Count < 2) return false;
        if (!files.Any(f => SharedConstants.IsSplitArchiveFilename(f.Name))) return false;
        var firstParent = files[0].ParentPath;
        if (files.Any(f => !string.Equals(f.ParentPath, firstParent, StringComparison.OrdinalIgnoreCase))) return false;
        var virtualPaths = files.Select(f => Path.Combine("virtual-split", f.Name));
        return SharedConstants.PrimaryVolumes(virtualPaths).Count == 1;
    }

    /// <param name="targetDirectory">Folder to show, or null for a freshly opened archive (see <see cref="InitialDirectoryPath"/>).</param>
    private void ApplyLoadedFrame(ArchiveMetadata meta, List<ArchiveEntry> entries, string? targetDirectory,
        string? restorePath = null)
    {
        _searchResults = null;
        _metadata = meta;
        ImageScope = 0;
        _allEntries = entries;
        _entriesByParent = entries.ToLookup(e => e.ParentPath, StringComparer.Ordinal);
        _fileCount = 0;
        _totalFileSize = 0;
        foreach (var entry in entries)
        {
            if (entry.IsDirectory) continue;
            _fileCount++;
            if (_totalFileSize is { } total && entry.UncompressedSize is { } size)
                _totalFileSize = ulong.MaxValue - total < size ? ulong.MaxValue : total + size;
            else
                _totalFileSize = null;
        }
        _recursiveCandidateWithJunk = IsRecursiveUnpackCandidate(entries);
        var included = SmartExtractService.IncludedEntries(entries, skipMacJunk: true);
        _includedSize = 0;
        foreach (var item in included)
        {
            if (item.IsDirectory) continue;
            if (item.UncompressedSize is not { } size) { _includedSize = null; break; }
            var sum = _includedSize.Value;
            _includedSize = ulong.MaxValue - sum < size ? ulong.MaxValue : sum + size;
        }
        _recursiveCandidateWithoutJunk = IsRecursiveUnpackCandidate(included);
        _rootDirectory = ArchiveDirectoryNode.BuildTree(entries, CurrentFrame?.DisplayName ?? Path.GetFileName(meta.FilePath));
        _currentDirectoryPath = targetDirectory ?? InitialDirectoryPath();

        RefreshVisibleEntries();
        if (restorePath is not null)
            RestoredEntryId = VisibleEntries.FirstOrDefault(e => e.Path == restorePath)?.Id;
        RebuildBreadcrumbs();
        NotifyAllHeaderProperties();
        ArchiveStateChanged?.Invoke();
    }

    private void RefreshVisibleEntries()
    {
        if (!IsArchiveOpen)
        {
            SetVisibleEntries(Array.Empty<ArchiveEntry>());
            return;
        }

        bool skipMacJunk = _settings.SkipMacJunkOnExtract;
        var query = _searchQuery.Trim();
        var items = new List<ArchiveEntry>();

        if (!string.IsNullOrEmpty(query) || ImageScope == 2)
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
            foreach (var entry in _entriesByParent[_currentDirectoryPath])
            {
                if (skipMacJunk && IsMacJunk(entry)) continue;
                items.Add(entry);
                if (entry.IsDirectory) explicitDirs.Add(entry.NormalizedPath);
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

        if (ImageScope != 0)
            items.RemoveAll(e => e.IsDirectory || !e.IsImageFile || (ImageScope == 1 && e.ParentPath != _currentDirectoryPath));

        int CompareEntries(ArchiveEntry a, ArchiveEntry b)
        {
            if (a.IsDirectory != b.IsDirectory) return a.IsDirectory ? -1 : 1;
            int cmp = _sortColumn switch
            {
                ArchiveSortColumn.Size => Nullable.Compare(a.UncompressedSize, b.UncompressedSize),
                // Unknown ratios group together instead of mixing with real 0% values.
                ArchiveSortColumn.Ratio => (a.CompressionRatio ?? -1).CompareTo(b.CompressionRatio ?? -1),
                ArchiveSortColumn.Kind => string.Compare(a.KindLabel, b.KindLabel, StringComparison.CurrentCultureIgnoreCase),
                ArchiveSortColumn.Modified => Nullable.Compare(a.ModifiedDate, b.ModifiedDate),
                _ => NaturalStringComparer.Instance.Compare(a.Name, b.Name)
            };
            if (cmp == 0 && _sortColumn == ArchiveSortColumn.Ratio) cmp = NaturalStringComparer.Instance.Compare(a.Name, b.Name);
            return _sortAscending ? cmp : -cmp;
        }

        // Archives often arrive in natural filename order. Avoid a full sort on
        // the UI thread for strictly ordered runs, including a descending toggle.
        // Mixed runs and ties still use the normal comparer and tie handling.
        if (items.Count < 4096 || _sortColumn != ArchiveSortColumn.Name ||
            !TryUseOrderedRun(items, CompareEntries))
            items.Sort(CompareEntries);

        SetVisibleEntries(items);
    }

    private static bool TryUseOrderedRun(List<ArchiveEntry> items, Comparison<ArchiveEntry> compare)
    {
        int direction = Math.Sign(compare(items[0], items[1]));
        if (direction == 0) return false;
        for (int i = 2; i < items.Count; i++)
            if (Math.Sign(compare(items[i - 1], items[i])) != direction) return false;
        if (direction > 0) items.Reverse();
        return true;
    }

    private void SetVisibleEntries(IReadOnlyList<ArchiveEntry> entries)
    {
        var positions = new Dictionary<string, int>(entries.Count, StringComparer.Ordinal);
        for (int i = 0; i < entries.Count; i++) positions.TryAdd(entries[i].Id, i);
        _visiblePositions = positions;
        RestoredEntryId = null;
        VisibleEntries = entries;
        VisibleEntriesRevision++;
    }

    public ArchiveEntry? FindVisibleEntry(string? id) =>
        id is not null && _visiblePositions.TryGetValue(id, out var position) ? VisibleEntries[position] : null;

    public List<ArchiveEntry> FindVisibleEntries(IReadOnlyList<string> ids)
    {
        if (_visiblePositions.Count != VisibleEntries.Count)
        {
            var lookup = ids.ToHashSet(StringComparer.Ordinal);
            return VisibleEntries.Where(entry => lookup.Contains(entry.Id)).ToList();
        }
        var positions = new SortedSet<int>();
        foreach (var id in ids)
            if (_visiblePositions.TryGetValue(id, out var position)) positions.Add(position);
        return positions.Select(position => VisibleEntries[position]).ToList();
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

    /// <summary>
    /// Matches macOS: when the visible top level is exactly one folder and no files, a newly opened
    /// archive starts inside that folder (one level only). Otherwise it starts at the root.
    /// </summary>
    private string InitialDirectoryPath()
    {
        if (_rootDirectory is null) return string.Empty;
        bool skipMacJunk = _settings.SkipMacJunkOnExtract;
        string? onlyFolder = null;
        foreach (var child in _rootDirectory.Children)
        {
            if (skipMacJunk && child.Name is "__MACOSX" or ".DS_Store") continue;
            if (onlyFolder is not null) return string.Empty;
            onlyFolder = child.FullPath;
        }
        if (onlyFolder is null) return string.Empty;
        foreach (var entry in _entriesByParent[string.Empty])
        {
            if (entry.IsDirectory || (skipMacJunk && IsMacJunk(entry))) continue;
            return string.Empty;
        }
        return onlyFolder;
    }

    private static bool IsMacJunk(ArchiveEntry entry)
    {
        var segs = WindowsPathSanitizer.SplitArchiveSegments(entry.Path);
        return segs.Any(s => s is "__MACOSX" or ".DS_Store" || s.StartsWith("._", StringComparison.Ordinal));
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
        OnPropertyChanged(nameof(ArchiveComment));
        OnPropertyChanged(nameof(CanEditArchiveComment));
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
        _nestedPasswords.Clear();
    }

    private void OnPropertyChanged([CallerMemberName] string? name = null) =>
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
}
