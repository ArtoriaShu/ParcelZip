using System.Runtime.InteropServices;
using ParcelZip.Core.Constants;
using ParcelZip.Core.Localization;
using ParcelZip.Core.Models;

namespace ParcelZip.Core.Services;

public sealed class NestedWorkspaceManager
{
    public static readonly NestedWorkspaceManager Shared = new();

    public string RootDirectory { get; } = Path.Combine(Path.GetTempPath(), "ParcelZipNestedCache");
    private readonly object _lock = new();
    private readonly HashSet<string> _activeDirectories = new(StringComparer.OrdinalIgnoreCase);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetDiskFreeSpaceExW(
        string lpDirectoryName,
        out ulong lpFreeBytesAvailableToCaller,
        out ulong lpTotalNumberOfBytes,
        out ulong lpTotalNumberOfFreeBytes);

    public DiskSpaceInfo CheckDiskSpace(ulong requiredBytes, string? directory = null)
    {
        var target = Path.GetFullPath(directory ?? RootDirectory);
        while (!Directory.Exists(target))
        {
            var parent = Path.GetDirectoryName(target);
            if (string.IsNullOrEmpty(parent) || parent == target) break;
            target = parent;
        }

        ulong available = 0;
        var root = Path.GetPathRoot(target) ?? target;
        if (OperatingSystem.IsWindows() && GetDiskFreeSpaceExW(target, out var freeCaller, out _, out _))
        {
            available = freeCaller;
        }
        else
        {
            try
            {
                available = (ulong)Math.Max(0, new DriveInfo(root).AvailableFreeSpace);
            }
            catch { }
        }

        return new DiskSpaceInfo(requiredBytes, available, root);
    }

    public string AllocateScratchDirectory(ulong requiredBytes = 0)
    {
        lock (_lock)
        {
            if (requiredBytes > 0)
            {
                var space = CheckDiskSpace(requiredBytes, RootDirectory);
                if (!space.IsSufficient)
                {
                    throw ArchiveEngineException.InsufficientDiskSpace(space.RequiredBytes, space.AvailableBytes);
                }
            }
            Directory.CreateDirectory(RootDirectory);
            var dir = Path.Combine(RootDirectory, $"p{Environment.ProcessId}-{Guid.NewGuid():N}");
            Directory.CreateDirectory(dir);
            _activeDirectories.Add(Path.GetFullPath(dir));
            return dir;
        }
    }

    public void ReleaseScratchDirectory(string path)
    {
        if (string.IsNullOrWhiteSpace(path)) return;
        var full = Path.GetFullPath(path);
        var rootFull = Path.GetFullPath(RootDirectory);
        if (!string.Equals(Path.GetDirectoryName(full), rootFull, StringComparison.OrdinalIgnoreCase)) return;

        lock (_lock)
        {
            _activeDirectories.Remove(full);
        }
        WindowsPathSanitizer.SafeDeleteDirectory(full);
    }

    /// <summary>
    /// Releases all scratch directories owned by this process (called on exit).
    /// </summary>
    public void ReleaseAllScratchDirectories()
    {
        List<string> dirs;
        lock (_lock)
        {
            dirs = _activeDirectories.ToList();
            _activeDirectories.Clear();
        }
        foreach (var dir in dirs)
        {
            WindowsPathSanitizer.SafeDeleteDirectory(dir);
        }
    }

    /// <summary>
    /// Cleans up only inactive / orphaned scratch directories so currently open nested archives remain intact.
    /// </summary>
    public void ClearInactiveScratchDirectories()
    {
        if (!Directory.Exists(RootDirectory)) return;
        HashSet<string> activeSnapshot;
        lock (_lock)
        {
            activeSnapshot = new HashSet<string>(_activeDirectories, StringComparer.OrdinalIgnoreCase);
        }

        try
        {
            foreach (var dir in Directory.EnumerateDirectories(RootDirectory))
            {
                var full = Path.GetFullPath(dir);
                if (activeSnapshot.Contains(full)) continue;
                if (IsOwnedByRunningProcess(Path.GetFileName(full))) continue;
                WindowsPathSanitizer.SafeDeleteDirectory(full);
            }
        }
        catch { }
    }

    public void SweepAbandonedWorkspacesOnLaunch()
    {
        ClearInactiveScratchDirectories();
    }

    private static bool IsOwnedByRunningProcess(string folderName)
    {
        if (!folderName.StartsWith('p')) return false;
        var dash = folderName.IndexOf('-');
        if (dash <= 1) return false;
        if (!int.TryParse(folderName.AsSpan(1, dash - 1), out int pid) || pid <= 0) return false;
        if (pid == Environment.ProcessId) return true;
        try
        {
            using var proc = System.Diagnostics.Process.GetProcessById(pid);
            return !proc.HasExited;
        }
        catch (ArgumentException)
        {
            return false;
        }
        catch (InvalidOperationException)
        {
            return false;
        }
        catch (System.ComponentModel.Win32Exception)
        {
            // Access denied implies the process still exists (e.g. elevated or another user session).
            return true;
        }
        catch
        {
            return false;
        }
    }

    private static (List<ArchiveEntry> Entries, ArchiveEntry PrimaryEntry)? FindNestedSplitVolumeGroup(List<ArchiveEntry> files)
    {
        if (files.Count < 2) return null;
        if (!files.Any(f => SharedConstants.IsSplitArchiveFilename(f.Name))) return null;
        var firstParent = files[0].ParentPath;
        if (files.Any(f => !string.Equals(f.ParentPath, firstParent, StringComparison.OrdinalIgnoreCase)))
            return null;
        var byName = new Dictionary<string, ArchiveEntry>(StringComparer.OrdinalIgnoreCase);
        var virtualPaths = new List<string>(files.Count);
        foreach (var f in files)
        {
            byName.TryAdd(f.Name, f);
            virtualPaths.Add(Path.Combine("virtual-split", f.Name));
        }
        var primaries = SharedConstants.PrimaryVolumes(virtualPaths);
        if (primaries.Count != 1) return null;
        var primaryName = Path.GetFileName(primaries[0]);
        return byName.TryGetValue(primaryName, out var primaryEntry) ? (files, primaryEntry) : null;
    }

    public async Task<RecursiveExtractReport> RecursiveExtractAsync(
        string archivePath,
        string destinationParent,
        Func<string, bool, Task<string?>> passwordProvider,
        string? initialPassword = null,
        CodePageOption codePage = CodePageOption.Auto,
        bool skipMacJunk = true,
        ExtractConflictPolicy conflictPolicy = ExtractConflictPolicy.KeepBoth,
        int maxDepth = 8,
        ArchiveTaskHandle? taskHandle = null,
        Action<ArchiveTaskProgress>? onProgress = null,
        CancellationToken cancellationToken = default,
        ExtractMode? mode = null)
    {
        var effectiveMode = mode ?? ExtractMode.Smart;
        var engine = SevenZipEngine.Shared;
        var smartExtract = SmartExtractService.Shared;
        var currentPath = Path.GetFullPath(archivePath);
        var layers = new List<string> { Path.GetFileName(currentPath) };
        string? sessionPassword = initialPassword;
        var cleanupDirs = new List<string>();

        async Task<(ArchiveMetadata Metadata, List<ArchiveEntry> Entries)> ListLayerAsync(string path, string name)
        {
            (ArchiveMetadata Metadata, List<ArchiveEntry> Entries) listing;
            string? layerPassword = sessionPassword;
            var promptedThisLayer = false;
            while (true)
            {
                SmartExtractService.CheckCancellation(taskHandle, cancellationToken);
                try
                {
                    listing = await engine.ListArchiveAsync(
                        path, layerPassword, codePage, taskHandle: taskHandle, cancellationToken: cancellationToken);
                    break;
                }
                catch (ArchiveEngineException ex) when (ex.Kind is ArchiveEngineErrorKind.PasswordRequired or ArchiveEngineErrorKind.WrongPassword)
                {
                    layerPassword = await PromptAsync(name, retry: ex.Kind == ArchiveEngineErrorKind.WrongPassword && promptedThisLayer);
                    promptedThisLayer = true;
                }
            }

            SmartExtractService.ValidateEntryPaths(listing.Entries);
            var smallest = SmartExtractService.IncludedEntries(listing.Entries, skipMacJunk)
                .Where(e => !e.IsDirectory && e.IsEncrypted)
                .MinBy(e => (e.Size, e.PackedSize ?? 0));
            if (smallest is not null)
            {
                if (string.IsNullOrEmpty(layerPassword))
                {
                    layerPassword = await PromptAsync(name, retry: false);
                    promptedThisLayer = true;
                }

                while (true)
                {
                    SmartExtractService.CheckCancellation(taskHandle, cancellationToken);
                    var verification = await FastZipExtractor.Shared.TryVerifyPasswordAsync(
                        path, layerPassword, codePage, skipMacJunk, taskHandle, cancellationToken, listing.Metadata);
                    if (verification == FastZipVerifyResult.Verified) break;
                    if (verification == FastZipVerifyResult.FallbackToSevenZip)
                    {
                        // Extraction checks the password itself. A shared solid block can exceed the work implied by this entry's size.
                        if (smallest.PackedSize is not { } packedSize || Math.Max(smallest.Size, packedSize) > 32UL * 1024 * 1024) break;
                        try
                        {
                            await engine.VerifyEntryPasswordAsync(
                                path, smallest.Path, layerPassword, codePage, null, taskHandle, cancellationToken);
                            break;
                        }
                        catch (ArchiveEngineException ex) when (ex.Kind is ArchiveEngineErrorKind.PasswordRequired or ArchiveEngineErrorKind.WrongPassword)
                        {
                            verification = ex.Kind == ArchiveEngineErrorKind.WrongPassword
                                ? FastZipVerifyResult.WrongPassword
                                : FastZipVerifyResult.PasswordRequired;
                        }
                    }
                    layerPassword = await PromptAsync(name, retry: verification == FastZipVerifyResult.WrongPassword && promptedThisLayer);
                    promptedThisLayer = true;
                }
            }

            sessionPassword = layerPassword;
            return listing;
        }

        async Task<string> PromptAsync(string name, bool retry)
        {
            SmartExtractService.CheckCancellation(taskHandle, cancellationToken);
            return await passwordProvider(name, retry) ?? throw ArchiveEngineException.Cancelled();
        }

        async Task<T> RunWithPasswordRetryAsync<T>(string layerName, Func<string?, Task<T>> operation)
        {
            bool prompted = false;
            while (true)
            {
                SmartExtractService.CheckCancellation(taskHandle, cancellationToken);
                try
                {
                    return await operation(sessionPassword);
                }
                catch (ArchiveEngineException ex) when (ex.Kind is ArchiveEngineErrorKind.PasswordRequired or ArchiveEngineErrorKind.WrongPassword)
                {
                    bool isRetry = ex.Kind == ArchiveEngineErrorKind.WrongPassword && (prompted || !string.IsNullOrEmpty(sessionPassword));
                    sessionPassword = await PromptAsync(layerName, retry: isRetry);
                    prompted = true;
                }
            }
        }

        try
        {
            var (metadata, entries) = await ListLayerAsync(currentPath, layers[0]);

            (string FilePath, ArchiveEntry Entry)? preparedFile = null;

            while (layers.Count - 1 < maxDepth)
            {
                SmartExtractService.CheckCancellation(taskHandle, cancellationToken);
                var included = SmartExtractService.IncludedEntries(entries, skipMacJunk);
                var files = included.Where(e => !e.IsDirectory).ToList();

                if (FindNestedSplitVolumeGroup(files) is { } splitGroup)
                {
                    ulong totalSize = 0;
                    foreach (var item in splitGroup.Entries)
                        totalSize = ulong.MaxValue - totalSize < item.Size ? ulong.MaxValue : totalSize + item.Size;
                    var scratch = AllocateScratchDirectory(totalSize);
                    cleanupDirs.Add(scratch);

                    var primaryName = splitGroup.PrimaryEntry.Name;
                    var title = L10n.F("正在解压第 %d 层：%@", layers.Count, primaryName);
                    await RunWithPasswordRetryAsync(layers[^1], async pwd =>
                    {
                        await engine.ExtractEntriesAsync(
                            currentPath,
                            entries: splitGroup.Entries.Select(e => e.Path).ToList(),
                            destinationDirectory: scratch,
                            password: pwd, codePage: codePage, skipMacJunk: skipMacJunk,
                            keepDirectoryStructure: false, totalExpectedBytes: totalSize,
                            taskHandle: taskHandle,
                            onProgress: p => onProgress?.Invoke(new ArchiveTaskProgress(
                                title, p.FractionCompleted, primaryName, p.BytesPerSecond, p.EstimatedRemainingSeconds)),
                            cancellationToken: cancellationToken);
                        return true;
                    });

                    SmartExtractService.CheckCancellation(taskHandle, cancellationToken);
                    var allEntries = Directory.GetFileSystemEntries(scratch);
                    var expectedNames = new HashSet<string>(splitGroup.Entries.Select(e => e.Name), StringComparer.OrdinalIgnoreCase);
                    if (allEntries.Length != expectedNames.Count) break;
                    var allValidRegular = allEntries.All(p =>
                        File.Exists(p) &&
                        (File.GetAttributes(p) & FileAttributes.ReparsePoint) == 0 &&
                        expectedNames.Contains(Path.GetFileName(p)));
                    if (!allValidRegular) break;
                    var primaryExtracted = SharedConstants.PrimaryVolumes(allEntries).FirstOrDefault();
                    if (string.IsNullOrEmpty(primaryExtracted)) break;

                    try
                    {
                        (metadata, entries) = await ListLayerAsync(primaryExtracted, primaryName);
                    }
                    catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.NotAnArchive)
                    {
                        break;
                    }

                    currentPath = primaryExtracted;
                    layers.Add(primaryName);
                    continue;
                }

                if (files.Count != 1 || !files[0].IsPotentiallyNestedArchive) break;

                var entry = files[0];
                var scratchDir = AllocateScratchDirectory(entry.Size);
                cleanupDirs.Add(scratchDir);

                var layerTitle = L10n.F("正在解压第 %d 层：%@", layers.Count, entry.Name);
                await RunWithPasswordRetryAsync(layers[^1], async pwd =>
                {
                    await engine.ExtractEntriesAsync(
                        currentPath, entries: [entry.Path], destinationDirectory: scratchDir,
                        password: pwd, codePage: codePage, skipMacJunk: skipMacJunk,
                        keepDirectoryStructure: false, totalExpectedBytes: entry.Size,
                        taskHandle: taskHandle,
                        onProgress: p => onProgress?.Invoke(new ArchiveTaskProgress(
                            layerTitle, p.FractionCompleted, entry.Name, p.BytesPerSecond, p.EstimatedRemainingSeconds)),
                        cancellationToken: cancellationToken);
                    return true;
                });

                SmartExtractService.CheckCancellation(taskHandle, cancellationToken);
                var contents = Directory.GetFileSystemEntries(scratchDir);
                if (contents.Length != 1) break;
                var extracted = contents[0];
                if (!File.Exists(extracted)) break;
                var attrs = File.GetAttributes(extracted);
                if ((attrs & FileAttributes.ReparsePoint) != 0) break;

                try
                {
                    (metadata, entries) = await ListLayerAsync(extracted, entry.Name);
                }
                catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.NotAnArchive)
                {
                    var pathSegments = WindowsPathSanitizer.SplitArchiveSegments(entry.Path);
                    bool allParentDirsMatch = included.All(item =>
                    {
                        if (!item.IsDirectory) return true;
                        var dirSegs = WindowsPathSanitizer.SplitArchiveSegments(item.Path);
                        if (dirSegs.Length >= pathSegments.Length) return false;
                        for (int i = 0; i < dirSegs.Length; i++)
                        {
                            if (!string.Equals(dirSegs[i], pathSegments[i], StringComparison.OrdinalIgnoreCase))
                                return false;
                        }
                        return true;
                    });
                    if (string.Equals(Path.GetFileName(extracted), WindowsPathSanitizer.SanitizeSegment(entry.Name), StringComparison.OrdinalIgnoreCase) &&
                        allParentDirsMatch)
                    {
                        preparedFile = (extracted, entry);
                    }
                    break;
                }

                currentPath = extracted;
                layers.Add(entry.Name);
            }

            var (outputPath, count) = await RunWithPasswordRetryAsync(layers[^1], pwd =>
                smartExtract.ExtractPayloadAsync(
                    currentPath, metadata, entries, effectiveMode, destinationParent,
                    pwd, codePage, skipMacJunk, conflictPolicy, taskHandle, onProgress, preparedFile, cancellationToken,
                    namingArchivePath: archivePath));

            return new RecursiveExtractReport(layers, outputPath, count);
        }
        finally
        {
            for (int i = cleanupDirs.Count - 1; i >= 0; i--)
            {
                ReleaseScratchDirectory(cleanupDirs[i]);
            }
        }
    }
}
