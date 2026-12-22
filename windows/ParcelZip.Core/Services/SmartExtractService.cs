using System.Text.RegularExpressions;
using ParcelZip.Core.Localization;
using ParcelZip.Core.Models;

namespace ParcelZip.Core.Services;

public sealed partial class SmartExtractService
{
    public static readonly SmartExtractService Shared = new();

    public async Task<string> ExtractAsync(
        string archivePath,
        ExtractMode mode,
        string? destinationOverrideParent = null,
        string? password = null,
        CodePageOption codePage = CodePageOption.Auto,
        bool skipMacJunk = true,
        ExtractConflictPolicy conflictPolicy = ExtractConflictPolicy.KeepBoth,
        ArchiveTaskHandle? taskHandle = null,
        Action<ArchiveTaskProgress>? onProgress = null,
        CancellationToken cancellationToken = default)
    {
        var (metadata, entries) = await SevenZipEngine.Shared.ListArchiveAsync(
            archivePath, password, codePage, explicitType: null, taskHandle: taskHandle, cancellationToken: cancellationToken);
        var (outputPath, _) = await ExtractPayloadAsync(
            archivePath, metadata, entries, mode, destinationOverrideParent, password, codePage,
            skipMacJunk, conflictPolicy, taskHandle, onProgress, preparedFile: null, cancellationToken: cancellationToken);
        return outputPath;
    }

    internal async Task<(string OutputPath, int ExtractedFileCount)> ExtractPayloadAsync(
        string archivePath,
        ArchiveMetadata metadata,
        IReadOnlyList<ArchiveEntry> entries,
        ExtractMode mode,
        string? destinationOverrideParent,
        string? password,
        CodePageOption codePage,
        bool skipMacJunk,
        ExtractConflictPolicy conflictPolicy,
        ArchiveTaskHandle? taskHandle,
        Action<ArchiveTaskProgress>? onProgress,
        (string FilePath, ArchiveEntry Entry)? preparedFile = null,
        CancellationToken cancellationToken = default,
        string? namingArchivePath = null)
    {
        CheckCancellation(taskHandle, cancellationToken);
        ValidateEntryPaths(entries);
        var included = IncludedEntries(entries, skipMacJunk);
        if (preparedFile is null && string.IsNullOrEmpty(password) && included.Any(e => !e.IsDirectory && e.IsEncrypted))
        {
            throw ArchiveEngineException.PasswordRequired();
        }

        var effectiveArchivePath = namingArchivePath ?? archivePath;
        var parent = destinationOverrideParent ?? Path.GetDirectoryName(Path.GetFullPath(effectiveArchivePath)) ?? Environment.CurrentDirectory;
        var plan = BuildPlan(effectiveArchivePath, included, mode, parent);

        ulong expectedBytes = 0;
        foreach (var entry in included)
        {
            if (entry.IsDirectory) continue;
            expectedBytes = ulong.MaxValue - expectedBytes < entry.Size ? ulong.MaxValue : expectedBytes + entry.Size;
        }

        var targetParent = Path.GetFullPath(plan.Parent);
        Directory.CreateDirectory(WindowsPathSanitizer.ToLongPath(targetParent));
        bool sameVolumePreparedMove = preparedFile is { } prepFile &&
            string.Equals(Path.GetPathRoot(Path.GetFullPath(prepFile.FilePath)), Path.GetPathRoot(targetParent), StringComparison.OrdinalIgnoreCase);
        if (expectedBytes > 0 && !sameVolumePreparedMove)
        {
            var space = NestedWorkspaceManager.Shared.CheckDiskSpace(expectedBytes, targetParent);
            if (!space.IsSufficient)
            {
                throw ArchiveEngineException.InsufficientDiskSpace(space.RequiredBytes, space.AvailableBytes);
            }
        }

        var staging = Path.Combine(targetParent, $".ParcelZip-stage-{Guid.NewGuid():N}");
        Directory.CreateDirectory(WindowsPathSanitizer.ToLongPath(staging));
        try
        {
            var di = new DirectoryInfo(WindowsPathSanitizer.ToLongPath(staging));
            di.Attributes |= FileAttributes.Hidden;
        }
        catch { }

        bool removeStaging = true;
        try
        {
            var payload = Path.Combine(staging, "payload");
            Directory.CreateDirectory(WindowsPathSanitizer.ToLongPath(payload));

            if (preparedFile is { } prep)
            {
                var relPath = WindowsPathSanitizer.SanitizeRelativePath(prep.Entry.Path);
                var dest = Path.Combine(payload, relPath);
                Directory.CreateDirectory(WindowsPathSanitizer.ToLongPath(Path.GetDirectoryName(dest)!));
                File.Move(WindowsPathSanitizer.ToLongPath(prep.FilePath), WindowsPathSanitizer.ToLongPath(dest));
            }
            else if (!await FastZipExtractor.Shared.TryExtractAllAsync(
                archivePath, payload, password, codePage, skipMacJunk,
                expectedBytes, taskHandle, onProgress, cancellationToken, metadata))
            {
                await SevenZipEngine.Shared.ExtractEntriesAsync(
                    archivePath, entries: null, destinationDirectory: payload,
                    password: password, codePage: codePage,
                    explicitType: !metadata.IsSplitVolume && metadata.PolyglotDetection is { } det && (det.PayloadOffset > 0 || det.IsDisguised)
                        ? det.ArchiveType
                        : null,
                    skipMacJunk: skipMacJunk,
                    totalExpectedBytes: expectedBytes, taskHandle: taskHandle, onProgress: onProgress,
                    cancellationToken: cancellationToken, propagateProvenance: false);
            }

            CheckCancellation(taskHandle, cancellationToken);

            var items = new List<PublicationItem>();
            if (!string.IsNullOrEmpty(plan.Folder))
            {
                items.Add(new PublicationItem(payload, WindowsPathSanitizer.SanitizeSegment(plan.Folder), true));
            }
            else
            {
                var longPayload = WindowsPathSanitizer.ToLongPath(payload);
                var children = Directory.GetFileSystemEntries(longPayload)
                    .OrderBy(Path.GetFileName, StringComparer.OrdinalIgnoreCase);
                foreach (var child in children)
                {
                    bool isDir = Directory.Exists(child);
                    var rawName = Path.GetFileName(child);
                    items.Add(new PublicationItem(child, WindowsPathSanitizer.SanitizeSegment(rawName), isDir));
                }
            }

            var counts = ValidateStagedItems(items, taskHandle, cancellationToken);
            CheckCancellation(taskHandle, cancellationToken);

            var fullArchivePath = Path.GetFullPath(effectiveArchivePath);
            var published = Publish(items, targetParent, conflictPolicy, fullArchivePath, taskHandle, ref removeStaging);
            var outputPath = plan.RevealSingleItem && published.Count == 1
                ? published[0].Destination
                : targetParent;
            int extractedCount = published.Sum(p => p.Skipped ? 0 : counts.GetValueOrDefault(p.Source, 0));
            return (WindowsPathSanitizer.StripLongPathPrefix(outputPath), extractedCount);
        }
        finally
        {
            if (removeStaging) WindowsPathSanitizer.SafeDeleteDirectory(staging);
        }
    }

    public string PreviewDestinationName(
        string archivePath,
        IReadOnlyList<ArchiveEntry> entries,
        ExtractMode mode,
        string destinationParent,
        bool skipMacJunk = true)
    {
        var included = IncludedEntries(entries, skipMacJunk);
        var plan = BuildPlan(archivePath, included, mode, destinationParent);
        if (!string.IsNullOrEmpty(plan.Folder)) return L10n.F("新建文件夹「%@」", plan.Folder);
        if (!string.IsNullOrEmpty(plan.RootDirectory)) return L10n.F("当前目录（%@/）", plan.RootDirectory);
        if (!string.Equals(Path.GetFullPath(plan.Parent), Path.GetFullPath(destinationParent), StringComparison.OrdinalIgnoreCase))
            return L10n.F("「%@」", Path.GetFileName(plan.Parent));
        return L10n.S("当前目录");
    }

    [GeneratedRegex(@"\.(tar\.(gz|bz2|xz|zst|lz4|lzma|br)|part\d+\.rar|(7z|zip|rar|tar\.(gz|bz2|xz|zst|lz4|lzma|br))\.\d{3})$", RegexOptions.IgnoreCase)]
    private static partial Regex CompoundArchiveSuffixRegex();

    public string CleanArchiveStem(string archivePath)
    {
        var name = Path.GetFileName(archivePath);
        var m = CompoundArchiveSuffixRegex().Match(name);
        string stem;
        if (m.Success && m.Index > 0)
        {
            stem = name[..m.Index];
        }
        else
        {
            stem = Path.GetFileNameWithoutExtension(name);
        }
        stem = WindowsPathSanitizer.SanitizeSegment(stem);
        return string.IsNullOrEmpty(stem) || stem is "." or ".." ? "Archive" : stem;
    }

    public static List<ArchiveEntry> IncludedEntries(IReadOnlyList<ArchiveEntry> entries, bool skipMacJunk)
    {
        if (!skipMacJunk) return entries.ToList();
        return entries.Where(e => !IsMacJunk(e.Path)).ToList();
    }

    internal static bool IsMacJunk(string path) =>
        WindowsPathSanitizer.SplitArchiveSegments(path)
            .Any(s => s is "__MACOSX" or ".DS_Store" || s.StartsWith("._", StringComparison.Ordinal));

    public static void ValidateEntryPaths(IReadOnlyList<ArchiveEntry> entries)
    {
        foreach (var entry in entries)
        {
            if (!WindowsPathSanitizer.IsSafeArchiveRelativePath(entry.Path, entry.IsDirectory))
            {
                throw UnsafePath(entry.Path);
            }
        }
    }

    private sealed record ExtractionPlan(string Parent, string? Folder = null, string? RootDirectory = null, bool RevealSingleItem = false);

    private ExtractionPlan BuildPlan(string archivePath, IReadOnlyList<ArchiveEntry> entries, ExtractMode mode, string parent)
    {
        return mode.Kind switch
        {
            ExtractModeKind.Smart => BuildSmartPlan(archivePath, entries, parent),
            ExtractModeKind.Here => new ExtractionPlan(parent),
            ExtractModeKind.ToNamedFolder => new ExtractionPlan(parent, Folder: CleanArchiveStem(archivePath), RevealSingleItem: true),
            ExtractModeKind.ToCustom => new ExtractionPlan(mode.CustomDirectory ?? parent),
            _ => new ExtractionPlan(parent)
        };
    }

    private ExtractionPlan BuildSmartPlan(string archivePath, IReadOnlyList<ArchiveEntry> entries, string parent)
    {
        var roots = new Dictionary<string, bool>(StringComparer.OrdinalIgnoreCase);
        foreach (var entry in entries)
        {
            var segments = WindowsPathSanitizer.SplitArchiveSegments(entry.Path);
            if (segments.Length == 0) continue;
            var root = segments[0];
            bool isDir = entry.IsDirectory || segments.Length > 1 || roots.GetValueOrDefault(root);
            roots[root] = isDir;
        }
        if (roots.Count == 1)
        {
            var only = roots.First();
            if (only.Key != "..")
            {
                return new ExtractionPlan(parent, RootDirectory: only.Value ? only.Key : null, RevealSingleItem: true);
            }
        }
        return new ExtractionPlan(parent, Folder: CleanArchiveStem(archivePath), RevealSingleItem: true);
    }

    private sealed record PublicationItem(string Source, string Name, bool IsDirectory);

    private sealed class Publication
    {
        public required string Source { get; init; }
        public required string Destination { get; init; }
        public string? BackupPath { get; init; }
        public bool Skipped { get; init; }
    }

    private static Dictionary<string, int> ValidateStagedItems(
        List<PublicationItem> items, ArchiveTaskHandle? taskHandle, CancellationToken cancellationToken)
    {
        var counts = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);

        foreach (var item in items)
        {
            var scopeFull = Path.GetFullPath(WindowsPathSanitizer.StripLongPathPrefix(item.Source));
            var stack = new Stack<string>();

            void Inspect(string entryPath)
            {
                CheckCancellation(taskHandle, cancellationToken);
                var attrs = File.GetAttributes(entryPath);
                bool isReparse = (attrs & FileAttributes.ReparsePoint) != 0;
                if (isReparse)
                {
                    ValidateReparsePoint(entryPath, attrs, scopeFull, item.IsDirectory);
                    return;
                }
                if ((attrs & FileAttributes.Directory) != 0)
                {
                    stack.Push(entryPath);
                }
                else
                {
                    counts[item.Source] = counts.GetValueOrDefault(item.Source) + 1;
                }
            }

            Inspect(WindowsPathSanitizer.ToLongPath(item.Source));
            while (stack.Count > 0)
            {
                var dir = stack.Pop();
                foreach (var child in Directory.EnumerateFileSystemEntries(dir))
                {
                    Inspect(child);
                }
            }
        }

        return counts;
    }

    /// <summary>
    /// Validates every file, directory, and reparse point inside an already-staged directory (e.g. drag-out staging)
    /// to ensure no symlinks/junctions escape the staging boundary.
    /// </summary>
    public static void ValidateStagedDirectory(
        string directoryPath,
        ArchiveTaskHandle? taskHandle = null,
        CancellationToken cancellationToken = default)
    {
        var fullDir = Path.GetFullPath(WindowsPathSanitizer.StripLongPathPrefix(directoryPath));
        var item = new PublicationItem(fullDir, Path.GetFileName(fullDir), IsDirectory: true);
        _ = ValidateStagedItems([item], taskHandle, cancellationToken);
    }

    private static void ValidateReparsePoint(string entryPath, FileAttributes attrs, string scopeFull, bool rootIsDirectory)
    {
        var stripped = WindowsPathSanitizer.StripLongPathPrefix(entryPath);
        if (!rootIsDirectory || string.Equals(Path.GetFullPath(stripped), scopeFull, StringComparison.OrdinalIgnoreCase))
        {
            throw UnsafePath(Path.GetFileName(stripped));
        }

        FileSystemInfo info = (attrs & FileAttributes.Directory) != 0 ? new DirectoryInfo(entryPath) : new FileInfo(entryPath);
        var linkTarget = info.LinkTarget;
        if (string.IsNullOrEmpty(linkTarget) || Path.IsPathRooted(linkTarget))
        {
            throw UnsafePath(Path.GetFileName(stripped));
        }

        var parentDir = Path.GetDirectoryName(stripped) ?? scopeFull;
        var resolvedTarget = Path.GetFullPath(Path.Combine(parentDir, linkTarget));
        var normalizedScope = scopeFull.TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
        if (!string.Equals(resolvedTarget, scopeFull, StringComparison.OrdinalIgnoreCase) &&
            !resolvedTarget.StartsWith(normalizedScope, StringComparison.OrdinalIgnoreCase))
        {
            throw UnsafePath(Path.GetFileName(stripped));
        }

        // Also reject chained symlinks where the resolved target itself is a reparse point escaping scope
        try
        {
            var finalTarget = info.ResolveLinkTarget(returnFinalTarget: true);
            if (finalTarget is not null)
            {
                var finalFull = Path.GetFullPath(WindowsPathSanitizer.StripLongPathPrefix(finalTarget.FullName));
                if (!string.Equals(finalFull, scopeFull, StringComparison.OrdinalIgnoreCase) &&
                    !finalFull.StartsWith(normalizedScope, StringComparison.OrdinalIgnoreCase))
                {
                    throw UnsafePath(Path.GetFileName(stripped));
                }
            }
        }
        catch (ArchiveEngineException)
        {
            throw;
        }
        catch
        {
            // Target may not exist yet or cannot be opened; lexical check above already verified immediate containment.
        }
    }

    /// <summary>
    /// Safely extracts selected archive entries through a staging folder with Zip Slip / reparse-point validation
    /// and user conflict-policy publication (never blindly overwriting existing files).
    /// </summary>
    public async Task<string> ExtractSelectedEntriesAsync(
        string archivePath,
        IReadOnlyList<ArchiveEntry> selectedEntries,
        string destinationDirectory,
        string? password = null,
        CodePageOption codePage = CodePageOption.Auto,
        DetectedArchiveType? explicitType = null,
        bool skipMacJunk = true,
        ExtractConflictPolicy conflictPolicy = ExtractConflictPolicy.KeepBoth,
        ArchiveTaskHandle? taskHandle = null,
        Action<ArchiveTaskProgress>? onProgress = null,
        CancellationToken cancellationToken = default)
    {
        if (selectedEntries.Count == 0)
            throw ArchiveEngineException.UnsupportedOperation(L10n.S("没有可提取的条目。"));

        ValidateEntryPaths(selectedEntries);
        if (string.IsNullOrEmpty(password) && selectedEntries.Any(e => !e.IsDirectory && e.IsEncrypted))
        {
            throw ArchiveEngineException.PasswordRequired();
        }
        var totalBytes = selectedEntries.Aggregate(0UL, (acc, e) => acc > ulong.MaxValue - e.Size ? ulong.MaxValue : acc + e.Size);
        var fullDest = Path.GetFullPath(destinationDirectory);
        Directory.CreateDirectory(WindowsPathSanitizer.ToLongPath(fullDest));

        var space = NestedWorkspaceManager.Shared.CheckDiskSpace(totalBytes, fullDest);
        if (!space.IsSufficient)
            throw ArchiveEngineException.InsufficientDiskSpace(space.RequiredBytes, space.AvailableBytes);

        var staging = Path.Combine(fullDest, $".ParcelZip-sel-{Guid.NewGuid():N}");
        var payload = Path.Combine(staging, "payload");
        bool removeStaging = true;
        Directory.CreateDirectory(WindowsPathSanitizer.ToLongPath(payload));
        try
        {
            await SevenZipEngine.Shared.ExtractEntriesAsync(
                archivePath,
                selectedEntries.Select(e => e.Path).ToList(),
                payload,
                password,
                codePage,
                explicitType,
                skipMacJunk,
                keepDirectoryStructure: true,
                totalExpectedBytes: totalBytes,
                taskHandle: taskHandle,
                onProgress: onProgress,
                cancellationToken: cancellationToken,
                propagateProvenance: false);

            CheckCancellation(taskHandle, cancellationToken);

            var topEntries = Directory.EnumerateFileSystemEntries(WindowsPathSanitizer.ToLongPath(payload))
                .Select(p =>
                {
                    var strippedPath = WindowsPathSanitizer.StripLongPathPrefix(p);
                    var rawName = Path.GetFileName(strippedPath);
                    return new PublicationItem(
                        strippedPath,
                        WindowsPathSanitizer.SanitizeSegment(rawName),
                        Directory.Exists(p));
                })
                .ToList();

            _ = ValidateStagedItems(topEntries, taskHandle, cancellationToken);
            var fullArchivePath = Path.GetFullPath(archivePath);
            var published = Publish(topEntries, fullDest, conflictPolicy, fullArchivePath, taskHandle, ref removeStaging);
            var firstOut = published.FirstOrDefault(p => !p.Skipped)?.Destination ?? fullDest;
            return WindowsPathSanitizer.StripLongPathPrefix(firstOut);
        }
        finally
        {
            if (removeStaging) WindowsPathSanitizer.SafeDeleteDirectory(staging);
        }
    }

    private static List<Publication> Publish(
        List<PublicationItem> items, string parent, ExtractConflictPolicy policy, string? protectedSourcePath,
        ArchiveTaskHandle? taskHandle, ref bool removeStaging)
    {
        // Extracted items inherit the downloaded archive's Mark-of-the-Web so SmartScreen / Protected View still apply.
        DownloadProvenance.Propagate(protectedSourcePath, items.Select(i => i.Source), taskHandle);
        taskHandle?.CheckCancellation();
        var published = new List<Publication>();
        try
        {
            foreach (var item in items)
            {
                published.Add(PublishSingle(item, parent, policy, protectedSourcePath));
            }
            // Clean up overwrite backups after full success
            foreach (var p in published)
            {
                if (!string.IsNullOrEmpty(p.BackupPath))
                {
                    if (Directory.Exists(p.BackupPath)) WindowsPathSanitizer.SafeDeleteDirectory(p.BackupPath);
                    else WindowsPathSanitizer.SafeDeleteFile(p.BackupPath);
                }
            }
            return published;
        }
        catch (Exception ex)
        {
            for (int i = published.Count - 1; i >= 0; i--)
            {
                var p = published[i];
                if (p.Skipped) continue;
                try
                {
                    MoveEntry(p.Destination, p.Source);
                    if (!string.IsNullOrEmpty(p.BackupPath))
                    {
                        MoveEntry(p.BackupPath, p.Destination);
                    }
                }
                catch
                {
                    removeStaging = false;
                }
            }
            if (!removeStaging)
            {
                throw ArchiveEngineException.UnsupportedOperation(
                    L10n.F("发布失败，已保留暂存目录以便恢复。\n%@", ex.Message));
            }
            throw;
        }
    }

    private static Publication PublishSingle(
        PublicationItem item, string parent, ExtractConflictPolicy policy, string? protectedSourcePath)
    {
        var ext = item.IsDirectory ? string.Empty : Path.GetExtension(item.Name);
        string stem;
        if (string.IsNullOrEmpty(ext) || (!item.IsDirectory && item.Name.StartsWith('.') && item.Name.IndexOf('.', 1) < 0))
        {
            ext = string.Empty;
            stem = item.Name;
        }
        else
        {
            stem = Path.GetFileNameWithoutExtension(item.Name);
        }
        var name = item.Name;
        int index = 2;

        while (true)
        {
            var dest = Path.Combine(parent, name);
            var longDest = WindowsPathSanitizer.ToLongPath(dest);
            var longSrc = WindowsPathSanitizer.ToLongPath(item.Source);

            bool exists = File.Exists(longDest) || Directory.Exists(longDest);
            if (!exists)
            {
                MoveEntry(longSrc, longDest);
                return new Publication { Source = longSrc, Destination = longDest };
            }

            // Never destroy the source archive itself even when Overwrite is selected
            bool isProtectedSource = !string.IsNullOrEmpty(protectedSourcePath) &&
                string.Equals(Path.GetFullPath(dest), protectedSourcePath, StringComparison.OrdinalIgnoreCase);
            var effectivePolicy = isProtectedSource && policy == ExtractConflictPolicy.Overwrite
                ? ExtractConflictPolicy.KeepBoth
                : policy;

            switch (effectivePolicy)
            {
                case ExtractConflictPolicy.KeepBoth:
                    name = $"{stem} ({index}){ext}";
                    index++;
                    break;
                case ExtractConflictPolicy.Skip:
                    return new Publication { Source = longSrc, Destination = longDest, Skipped = true };
                case ExtractConflictPolicy.Overwrite:
                    var backup = Path.Combine(parent, $".ParcelZip-bak-{Guid.NewGuid():N}");
                    var longBackup = WindowsPathSanitizer.ToLongPath(backup);
                    MoveEntry(longDest, longBackup);
                    try
                    {
                        MoveEntry(longSrc, longDest);
                    }
                    catch
                    {
                        // Restore user's original file immediately if moving staged entry into place fails!
                        try { MoveEntry(longBackup, longDest); } catch { }
                        throw;
                    }
                    return new Publication { Source = longSrc, Destination = longDest, BackupPath = longBackup };
            }
        }
    }

    private static void MoveEntry(string source, string destination)
    {
        if (Directory.Exists(source))
        {
            Directory.Move(source, destination);
        }
        else
        {
            File.Move(source, destination);
        }
    }

    internal static void CheckCancellation(ArchiveTaskHandle? handle, CancellationToken cancellationToken)
    {
        if (cancellationToken.IsCancellationRequested) throw ArchiveEngineException.Cancelled();
        handle?.CheckCancellation();
    }

    internal static ArchiveEngineException UnsafePath(string path) =>
        ArchiveEngineException.UnsupportedOperation(L10n.F("压缩包包含不安全的路径或链接「%@」。", path));
}
