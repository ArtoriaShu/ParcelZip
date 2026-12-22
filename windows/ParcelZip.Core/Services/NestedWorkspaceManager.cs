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
            if (proc.HasExited) return false;
            return string.Equals(proc.ProcessName, "ParcelZip", StringComparison.OrdinalIgnoreCase);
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
        Func<string, bool, Func<string, CancellationToken, Task>, Task<string?>> passwordProvider,
        string? initialPassword = null,
        CodePageOption codePage = CodePageOption.Auto,
        bool skipMacJunk = true,
        ExtractConflictPolicy conflictPolicy = ExtractConflictPolicy.KeepBoth,
        int maxDepth = 8,
        ArchiveTaskHandle? taskHandle = null,
        Action<ArchiveTaskProgress>? onProgress = null,
        CancellationToken cancellationToken = default,
        ExtractMode? mode = null,
        Action<IReadOnlyList<string>, string>? onPasswordVerified = null)
    {
        var effectiveMode = mode ?? ExtractMode.Smart;
        var engine = SevenZipEngine.Shared;
        var smartExtract = SmartExtractService.Shared;
        var currentPath = Path.GetFullPath(archivePath);
        var layers = new List<string> { Path.GetFileName(currentPath) };
        string? sessionPassword = initialPassword;
        var entryPaths = new List<string>();
        var verified = new Dictionary<int, string>();
        var cleanupDirs = new List<string>();
        string? previousLayerScratch = null;

        async Task<(ArchiveMetadata Metadata, List<ArchiveEntry> Entries)> ListLayerAsync(string path, string name)
        {
            var listing = await RunWithPasswordRetryAsync(name, (password, token) =>
                engine.ListArchiveAsync(path, password, codePage, taskHandle: taskHandle, cancellationToken: token));

            SmartExtractService.ValidateEntryPaths(listing.Entries);
            var smallest = SmartExtractService.IncludedEntries(listing.Entries, skipMacJunk)
                .Where(e => !e.IsDirectory && e.IsEncrypted)
                .MinBy(e => (e.Size, e.PackedSize ?? 0));
            if (smallest is not null)
            {
                await RunWithPasswordRetryAsync(name, async (password, token) =>
                {
                    var verification = await FastZipExtractor.Shared.TryVerifyPasswordAsync(
                        path, password, codePage, skipMacJunk, taskHandle, token, listing.Metadata);
                    switch (verification)
                    {
                        case FastZipVerifyResult.PasswordRequired:
                            throw ArchiveEngineException.PasswordRequired();
                        case FastZipVerifyResult.WrongPassword:
                            throw ArchiveEngineException.WrongPassword();
                        case FastZipVerifyResult.FallbackToSevenZip:
                            if (string.IsNullOrEmpty(password))
                                throw ArchiveEngineException.PasswordRequired();
                            // Probe small entries (including solid archives whose per-file PackedSize is null)
                            // without decoding multi-hundred-MB entries twice inside the prompt.
                            if (smallest.Size <= 32UL * 1024 * 1024)
                                await engine.VerifyEntryPasswordAsync(path, smallest.Path, password, codePage, null, taskHandle, token);
                            break;
                    }
                    return true;
                });
            }

            return listing;
        }

        async Task<T> RunWithNonBlockingPasswordRetryAsync<T>(string layerName, Func<string?, CancellationToken, Task<T>> operation)
        {
            string? currentPassword = sessionPassword;
            bool isRetry = false;
            while (true)
            {
                SmartExtractService.CheckCancellation(taskHandle, cancellationToken);
                try
                {
                    var result = await operation(currentPassword, cancellationToken);
                    if (!string.IsNullOrEmpty(currentPassword))
                    {
                        sessionPassword = currentPassword;
                        verified[entryPaths.Count] = currentPassword;
                    }
                    return result;
                }
                catch (ArchiveEngineException ex) when (ArchivePasswordAttempt.IsPasswordError(ex))
                {
                    isRetry = ex.Kind == ArchiveEngineErrorKind.WrongPassword && !string.IsNullOrEmpty(currentPassword);
                }

                SmartExtractService.CheckCancellation(taskHandle, cancellationToken);
                var entered = await passwordProvider(layerName, isRetry, (candidate, _) =>
                {
                    if (string.IsNullOrEmpty(candidate))
                        throw ArchiveEngineException.PasswordRequired();
                    return Task.CompletedTask;
                });
                if (entered is null) throw ArchiveEngineException.Cancelled();
                currentPassword = entered;
            }
        }

        static void ClearScratchDirectory(string directory)
        {
            try
            {
                var longDir = WindowsPathSanitizer.ToLongPath(directory);
                if (!Directory.Exists(longDir)) return;
                foreach (var entryPath in Directory.EnumerateFileSystemEntries(longDir))
                {
                    if (Directory.Exists(entryPath)) WindowsPathSanitizer.SafeDeleteDirectory(entryPath);
                    else WindowsPathSanitizer.SafeDeleteFile(entryPath);
                }
            }
            catch { }
        }

        async Task<T> RunWithPasswordRetryAsync<T>(string layerName, Func<string?, CancellationToken, Task<T>> operation)
        {
            SmartExtractService.CheckCancellation(taskHandle, cancellationToken);
            try
            {
                return await operation(sessionPassword, cancellationToken);
            }
            catch (ArchiveEngineException ex) when (ArchivePasswordAttempt.IsPasswordError(ex))
            {
                // Previously cached credentials are tried quietly for each new layer.
                var (result, acceptedPassword) = await ArchivePasswordAttempt.RunAsync(
                    operation, verify => passwordProvider(layerName, false, verify));
                sessionPassword = acceptedPassword;
                verified[entryPaths.Count] = acceptedPassword;
                return result;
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
                    await RunWithNonBlockingPasswordRetryAsync(layers[^1], async (pwd, token) =>
                    {
                        ClearScratchDirectory(scratch);
                        await engine.ExtractEntriesAsync(
                            currentPath,
                            entries: splitGroup.Entries.Select(e => e.Path).ToList(),
                            destinationDirectory: scratch,
                            password: pwd, codePage: codePage, skipMacJunk: skipMacJunk,
                            keepDirectoryStructure: false, totalExpectedBytes: totalSize,
                            taskHandle: taskHandle,
                            onProgress: p => onProgress?.Invoke(new ArchiveTaskProgress(
                                title, p.FractionCompleted, primaryName, p.BytesPerSecond, p.EstimatedRemainingSeconds)),
                            cancellationToken: token,
                            propagateProvenance: false);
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
                        entryPaths.Add(splitGroup.PrimaryEntry.Path);
                        (metadata, entries) = await ListLayerAsync(primaryExtracted, primaryName);
                    }
                    catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.NotAnArchive)
                    {
                        entryPaths.RemoveAt(entryPaths.Count - 1);
                        break;
                    }

                    if (previousLayerScratch is not null)
                    {
                        ReleaseScratchDirectory(previousLayerScratch);
                        cleanupDirs.Remove(previousLayerScratch);
                    }
                    previousLayerScratch = scratch;
                    currentPath = primaryExtracted;
                    layers.Add(primaryName);
                    continue;
                }

                if (files.Count != 1 || !files[0].IsPotentiallyNestedArchive) break;

                var entry = files[0];
                var scratchDir = AllocateScratchDirectory(entry.Size);
                cleanupDirs.Add(scratchDir);

                var layerTitle = L10n.F("正在解压第 %d 层：%@", layers.Count, entry.Name);
                var layerMetaSnapshot = metadata;
                await RunWithNonBlockingPasswordRetryAsync(layers[^1], async (pwd, token) =>
                {
                    ClearScratchDirectory(scratchDir);
                    Action<ArchiveTaskProgress> progressBridge = p => onProgress?.Invoke(new ArchiveTaskProgress(
                        layerTitle, p.FractionCompleted, entry.Name, p.BytesPerSecond, p.EstimatedRemainingSeconds));
                    var destFile = Path.Combine(scratchDir, WindowsPathSanitizer.SanitizeSegment(entry.Name));
                    bool usedFast = await FastZipExtractor.Shared.TryExtractSingleFileAsync(
                        currentPath, entry.Path, destFile, pwd, codePage, layerMetaSnapshot,
                        propagateProvenance: false, taskHandle: taskHandle, onProgress: progressBridge, ct: token);
                    if (!usedFast)
                    {
                        await engine.ExtractEntriesAsync(
                            currentPath, entries: [entry.Path], destinationDirectory: scratchDir,
                            password: pwd, codePage: codePage, skipMacJunk: skipMacJunk,
                            keepDirectoryStructure: false, totalExpectedBytes: entry.Size,
                            taskHandle: taskHandle,
                            onProgress: progressBridge,
                            cancellationToken: token,
                            propagateProvenance: false);
                    }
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
                    entryPaths.Add(entry.Path);
                    (metadata, entries) = await ListLayerAsync(extracted, entry.Name);
                }
                catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.NotAnArchive)
                {
                    entryPaths.RemoveAt(entryPaths.Count - 1);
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

                if (previousLayerScratch is not null)
                {
                    ReleaseScratchDirectory(previousLayerScratch);
                    cleanupDirs.Remove(previousLayerScratch);
                }
                previousLayerScratch = scratchDir;
                currentPath = extracted;
                layers.Add(entry.Name);
            }

            var (outputPath, count) = await RunWithNonBlockingPasswordRetryAsync(layers[^1], (pwd, token) =>
                smartExtract.ExtractPayloadAsync(
                    currentPath, metadata, entries, effectiveMode, destinationParent,
                    pwd, codePage, skipMacJunk, conflictPolicy, taskHandle, onProgress, preparedFile, token,
                    namingArchivePath: archivePath));

            // Publish only after extraction succeeds. A display name alone cannot identify a layer.
            if (onPasswordVerified is not null)
                foreach (var (depth, password) in verified)
                    if (depth <= entryPaths.Count)
                        onPasswordVerified(entryPaths.GetRange(0, depth), password);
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
