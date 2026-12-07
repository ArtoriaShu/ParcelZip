using System.Runtime.InteropServices;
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
            WindowsPathSanitizer.SafeDeleteDirectory(full);
            _activeDirectories.Remove(full);
        }
    }

    /// <summary>
    /// Releases all scratch directories owned by this process (called on exit).
    /// </summary>
    public void ReleaseAllScratchDirectories()
    {
        lock (_lock)
        {
            foreach (var dir in _activeDirectories.ToList())
            {
                WindowsPathSanitizer.SafeDeleteDirectory(dir);
            }
            _activeDirectories.Clear();
        }
    }

    /// <summary>
    /// Cleans up only inactive / orphaned scratch directories so currently open nested archives remain intact.
    /// </summary>
    public void ClearInactiveScratchDirectories()
    {
        lock (_lock)
        {
            if (!Directory.Exists(RootDirectory)) return;
            foreach (var dir in Directory.EnumerateDirectories(RootDirectory))
            {
                var full = Path.GetFullPath(dir);
                if (_activeDirectories.Contains(full)) continue;
                if (IsOwnedByRunningProcess(Path.GetFileName(full))) continue;
                WindowsPathSanitizer.SafeDeleteDirectory(full);
            }
        }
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
        catch
        {
            return false;
        }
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
        CancellationToken cancellationToken = default)
    {
        var engine = SevenZipEngine.Shared;
        var smartExtract = SmartExtractService.Shared;
        var currentPath = Path.GetFullPath(archivePath);
        var layers = new List<string> { Path.GetFileName(currentPath) };
        string? sessionPassword = initialPassword;
        var cleanupDirs = new List<string>();

        async Task<T> WithPasswordAsync<T>(string name, Func<string?, Task<T>> perform)
        {
            bool promptedThisLayer = false;
            while (true)
            {
                SmartExtractService.CheckCancellation(taskHandle, cancellationToken);
                bool retry;
                try
                {
                    return await perform(sessionPassword);
                }
                catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.PasswordRequired)
                {
                    retry = false;
                }
                catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.WrongPassword)
                {
                    retry = promptedThisLayer;
                }

                var supplied = await passwordProvider(name, retry);
                if (supplied is null) throw ArchiveEngineException.Cancelled();
                sessionPassword = supplied;
                promptedThisLayer = true;
            }
        }

        try
        {
            var entries = await WithPasswordAsync(layers[0], async pwd =>
                (await engine.ListArchiveAsync(currentPath, pwd, codePage, explicitType: null, taskHandle: taskHandle, cancellationToken: cancellationToken)).Entries);

            (string FilePath, ArchiveEntry Entry)? preparedFile = null;

            while (layers.Count - 1 < maxDepth)
            {
                SmartExtractService.CheckCancellation(taskHandle, cancellationToken);
                var included = SmartExtractService.IncludedEntries(entries, skipMacJunk);
                var files = included.Where(e => !e.IsDirectory).ToList();
                if (files.Count != 1 || !files[0].IsPotentiallyNestedArchive) break;

                var entry = files[0];
                SmartExtractService.ValidateEntryPaths(entries);
                var scratch = AllocateScratchDirectory(entry.Size);
                cleanupDirs.Add(scratch);

                var title = L10n.F("正在穿透第 %d 层：%@", layers.Count, entry.Name);
                onProgress?.Invoke(new ArchiveTaskProgress(title, 0, entry.Name));

                await WithPasswordAsync(layers[^1], async pwd =>
                {
                    await engine.ExtractEntriesAsync(
                        currentPath, entries: [entry.Path], destinationDirectory: scratch,
                        password: pwd, codePage: codePage, skipMacJunk: skipMacJunk,
                        keepDirectoryStructure: false, totalExpectedBytes: entry.Size,
                        taskHandle: taskHandle,
                        onProgress: p => onProgress?.Invoke(new ArchiveTaskProgress(
                            title, p.FractionCompleted, entry.Name, p.BytesPerSecond, p.EstimatedRemainingSeconds)),
                        cancellationToken: cancellationToken);
                    return true;
                });

                SmartExtractService.CheckCancellation(taskHandle, cancellationToken);
                var contents = Directory.GetFileSystemEntries(scratch);
                if (contents.Length != 1) break;
                var extracted = contents[0];
                if (!File.Exists(extracted)) break;
                var attrs = File.GetAttributes(extracted);
                if ((attrs & FileAttributes.ReparsePoint) != 0) break;

                try
                {
                    entries = await WithPasswordAsync(entry.Name, async pwd =>
                        (await engine.ListArchiveAsync(extracted, pwd, codePage, explicitType: null, taskHandle: taskHandle, cancellationToken: cancellationToken)).Entries);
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

            var (outputPath, count) = await WithPasswordAsync(layers[^1], pwd =>
                smartExtract.ExtractPayloadAsync(
                    currentPath, entries, ExtractMode.Smart, destinationParent,
                    pwd, codePage, skipMacJunk, conflictPolicy, taskHandle, onProgress, preparedFile, cancellationToken));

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
