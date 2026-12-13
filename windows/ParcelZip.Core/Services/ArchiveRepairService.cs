using System.Buffers.Binary;
using System.Text;
using ParcelZip.Core.Localization;
using ParcelZip.Core.Models;

namespace ParcelZip.Core.Services;

/// <summary>
/// Dual-mode Archive Repair Engine:
/// - Mode 1: Strip prepended disguise (MP4/JPG/PNG/etc.) and trailing garbage, normalize ZIP/ZIP64 CD offsets,
///   with pure-C# Local File Header scan reconstruction fallback (no external /usr/bin/zip dependency!).
/// - Mode 2: Salvage intact files from truncated or CRC-damaged archives and build damaged entries report.
/// </summary>
public sealed class ArchiveRepairService
{
    public static readonly ArchiveRepairService Shared = new();

    private static readonly HashSet<string> ZipLikeExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        "zip", "zipx", "cbz", "jar", "war", "ear", "apk", "ipa", "epub", "xpi"
    };

    public Task<RepairReport> StripDisguiseAndRepairAsync(
        string sourcePath,
        string destinationPath,
        ArchiveTaskHandle? taskHandle = null,
        Action<ArchiveTaskProgress>? onProgress = null,
        CancellationToken cancellationToken = default)
    {
        return SevenZipEngine.RunAsync(taskHandle, cancellationToken, handle =>
        {
            var fullSource = Path.GetFullPath(sourcePath);
            var fullDest = Path.GetFullPath(destinationPath);
            if (string.Equals(fullSource, fullDest, StringComparison.OrdinalIgnoreCase))
            {
                throw ArchiveEngineException.RepairFailed(L10n.S("请选择不同于原压缩包的保存位置。"));
            }

            var destParent = Path.GetDirectoryName(fullDest) ?? Environment.CurrentDirectory;
            Directory.CreateDirectory(WindowsPathSanitizer.ToLongPath(destParent));
            var workspace = Path.Combine(destParent, $".ParcelZip-repair-{Guid.NewGuid():N}");
            Directory.CreateDirectory(WindowsPathSanitizer.ToLongPath(workspace));

            try
            {
                var detection = PolyglotDetector.Detect(fullSource, maxForwardScanBytes: 64 * 1024 * 1024);
                bool isZip = IsZip(fullSource, detection);
                if (detection is null && !isZip)
                {
                    throw ArchiveEngineException.NotAnArchive(Path.GetFileName(fullSource));
                }

                ulong size;
                using (var fs = new FileStream(WindowsPathSanitizer.ToLongPath(fullSource), FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
                {
                    size = (ulong)fs.Length;
                }

                ulong prefix = detection?.PayloadOffset ?? 0;
                ulong tail = detection?.TrailingGarbageBytes ?? 0;
                var repaired = Path.Combine(workspace, isZip ? "repaired.zip" : Path.GetFileName(fullDest));
                bool adjustedOffsets = false;
                bool reconstructed = false;

                try
                {
                    ulong end;
                    using (var srcStream = new FileStream(WindowsPathSanitizer.ToLongPath(fullSource), FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
                    {
                        end = isZip
                            ? ZipDirectoryHelper.Read(srcStream, size, prefix, isStripped: false).EndOffset
                            : detection?.ArchiveEndOffset ?? size;
                        if (prefix >= end || end > size)
                        {
                            throw ArchiveEngineException.RepairFailed(L10n.S("压缩包数据范围无效。"));
                        }
                        tail = size - end;
                        CopyPayload(srcStream, prefix, end - prefix, repaired, handle, onProgress);
                    }

                    if (isZip)
                    {
                        using var outStream = new FileStream(WindowsPathSanitizer.ToLongPath(repaired), FileMode.Open, FileAccess.ReadWrite, FileShare.None);
                        var dir = ZipDirectoryHelper.Read(outStream, end - prefix, prefix, isStripped: true);
                        adjustedOffsets = dir.Normalize(outStream, prefix, handle);
                    }

                    VerifyRepaired(repaired, isZip, handle);
                }
                catch (ArchiveEngineException ex) when (isZip && ex.Kind == ArchiveEngineErrorKind.RepairFailed)
                {
                    handle.CheckCancellation();
                    WindowsPathSanitizer.SafeDeleteFile(repaired);
                    PureZipReconstructor.Reconstruct(fullSource, repaired, handle, onProgress);
                    VerifyRepaired(repaired, isZip: true, handle);
                    adjustedOffsets = false;
                    reconstructed = true;
                }

                handle.CheckCancellation();
                File.Move(WindowsPathSanitizer.ToLongPath(repaired), WindowsPathSanitizer.ToLongPath(fullDest), overwrite: true);
                DownloadProvenance.Propagate(fullSource, [fullDest], handle);
                onProgress?.Invoke(new ArchiveTaskProgress(L10n.S("正在修复压缩包"), 1.0));

                var summary = reconstructed
                    ? L10n.S("已通过本地文件头扫描重建 ZIP 中央目录并验证修复结果。")
                    : adjustedOffsets
                        ? L10n.F("已剥离 %llu 字节前缀及 %llu 字节尾部数据。已校正 ZIP 中央目录偏移。", prefix, tail)
                        : L10n.F("已剥离 %llu 字节前缀及 %llu 字节尾部数据。", prefix, tail);

                return new RepairReport(
                    Mode: RepairMode.StripDisguiseAndFixStructure,
                    Succeeded: true,
                    OutputPath: fullDest,
                    Summary: summary,
                    StrippedPrefixBytes: prefix,
                    StrippedTrailingBytes: tail,
                    AdjustedOffsets: adjustedOffsets);
            }
            finally
            {
                WindowsPathSanitizer.SafeDeleteDirectory(workspace);
            }
        });
    }

    public Task<RepairReport> SalvageDamagedArchiveAsync(
        string sourcePath,
        string destinationDirectory,
        string? password = null,
        CodePageOption codePage = CodePageOption.Auto,
        ArchiveTaskHandle? taskHandle = null,
        Action<ArchiveTaskProgress>? onProgress = null,
        CancellationToken cancellationToken = default)
    {
        return SevenZipEngine.RunAsync(taskHandle, cancellationToken, handle =>
        {
            var fullSource = Path.GetFullPath(sourcePath);
            var fullDestDir = Path.GetFullPath(destinationDirectory);
            var progress = new ArchiveProgressReporter(L10n.S("正在抢救文件"), 0, 0, 1, onProgress);
            var engine = SevenZipEngine.Shared;

            // Validate archive listing paths upfront when readable so malicious traversal entries cannot escape fullDestDir
            try
            {
                var (_, listed) = engine.ListArchiveAsync(fullSource, password, codePage, null, handle, cancellationToken).GetAwaiter().GetResult();
                SmartExtractService.ValidateEntryPaths(listed);
            }
            catch (ArchiveEngineException ex) when (ex.Kind is ArchiveEngineErrorKind.UnsupportedOperation
                or ArchiveEngineErrorKind.Cancelled
                or ArchiveEngineErrorKind.PasswordRequired
                or ArchiveEngineErrorKind.WrongPassword)
            {
                throw;
            }
            catch (OperationCanceledException)
            {
                throw ArchiveEngineException.Cancelled();
            }
            catch
            {
                // Damaged archives may fail listing; continue salvage extraction below and validate output afterwards
            }

            // Stage salvage extraction in a private directory under fullDestDir so escaping reparse points
            // or collisions with the source archive can be stripped/avoided before publishing files out.
            Directory.CreateDirectory(WindowsPathSanitizer.ToLongPath(fullDestDir));
            var stageDir = Path.Combine(fullDestDir, $".ParcelZip-salvage-{Guid.NewGuid():N}");
            Directory.CreateDirectory(WindowsPathSanitizer.ToLongPath(stageDir));
            try
            {
                var result = engine.ExtractSync(
                    fullSource, stageDir, password, codePage, explicitType: null,
                    command: "x", skipMacJunk: false, listFile: null, logEntries: true,
                    handle: handle, progress: progress);
                result.CheckPassword(password);
                RemoveEscapingReparsePoints(stageDir);

                var archiveName = Path.GetFileName(fullSource);
                var damaged = ParseDamagedEntries(result, archiveName);
                var intact = CollectIntactFiles(stageDir, result, damaged, handle);

                if (intact.Count == 0 && !result.Succeeded)
                {
                    var detection = PolyglotDetector.Detect(fullSource);
                    if (IsZip(fullSource, detection))
                    {
                        bool hasValidCd = false;
                        try
                        {
                            using var fs = new FileStream(WindowsPathSanitizer.ToLongPath(fullSource), FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
                            _ = ZipDirectoryHelper.Read(fs, (ulong)fs.Length, detection?.PayloadOffset ?? 0, isStripped: false);
                            hasValidCd = true;
                        }
                        catch { }

                        if (!hasValidCd)
                        {
                            var tempDir = SevenZipEngine.MakeTempDirectory();
                            try
                            {
                                var recoveredZip = Path.Combine(tempDir, "recovered.zip");
                                PureZipReconstructor.Reconstruct(fullSource, recoveredZip, handle, onProgress);
                                ClearDirectoryContents(stageDir, handle);
                                var recoveredRes = engine.ExtractSync(
                                    recoveredZip, stageDir, password, codePage, explicitType: DetectedArchiveType.Zip,
                                    command: "x", skipMacJunk: false, listFile: null, logEntries: true,
                                    handle: handle, progress: progress);
                                recoveredRes.CheckPassword(password);
                                RemoveEscapingReparsePoints(stageDir);
                                var remainingDamage = ParseDamagedEntries(recoveredRes, archiveName);
                                intact = CollectIntactFiles(stageDir, recoveredRes, remainingDamage, handle);
                                damaged.RemoveAll(d => intact.Contains(d.Path));
                                foreach (var d in remainingDamage)
                                {
                                    if (!damaged.Any(x => x.Path == d.Path && x.Reason == d.Reason))
                                        damaged.Add(d);
                                }
                            }
                            catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.RepairFailed)
                            {
                                damaged.Add(new DamagedEntryInfo(archiveName, ex.Message));
                            }
                            finally
                            {
                                WindowsPathSanitizer.SafeDeleteDirectory(tempDir);
                            }
                        }
                    }
                }

                // Remove any damaged/corrupt files from staging before publishing intact items
                PruneDamagedStagedFiles(stageDir, intact, damaged, result.Succeeded, handle);

                // Publish sanitized salvaged items out of stageDir into fullDestDir without ever overwriting fullSource
                var published = PublishSalvagedDirectory(stageDir, fullDestDir, fullSource, handle);
                if (published.Count > 0)
                {
                    DownloadProvenance.Propagate(fullSource, published, handle);
                }

                if (!result.Succeeded && damaged.Count == 0 && intact.Count == 0)
                {
                    damaged.Add(new DamagedEntryInfo(archiveName, result.FailureMessage));
                }

                handle.CheckCancellation();
                progress.Finish();
                bool succeeded = result.Succeeded || intact.Count > 0;
                var summary = succeeded
                    ? L10n.F("已抢救 %d 个完好文件，记录 %d 项损坏。", intact.Count, damaged.Count)
                    : L10n.F("未能抢救出完好文件，记录 %d 项损坏。", damaged.Count);

                return new RepairReport(
                    Mode: RepairMode.SalvageDamagedArchive,
                    Succeeded: succeeded,
                    OutputPath: fullDestDir,
                    Summary: summary,
                    SalvagedFileCount: intact.Count,
                    DamagedEntries: damaged);
            }
            finally
            {
                WindowsPathSanitizer.SafeDeleteDirectory(stageDir);
            }
        });
    }

    private static bool IsZip(string path, PolyglotDetectionResult? detection)
    {
        if (detection is not null) return detection.ArchiveType == DetectedArchiveType.Zip;
        return ZipLikeExtensions.Contains(Path.GetExtension(path).TrimStart('.'));
    }

    private static void CopyPayload(
        FileStream input, ulong start, ulong count, string destination,
        ArchiveTaskHandle handle, Action<ArchiveTaskProgress>? onProgress)
    {
        CheckOutputSpace(count, destination);
        var progress = new ArchiveProgressReporter(L10n.S("正在剥离伪装数据"), count, 0, 0.99, onProgress);
        using var output = new FileStream(WindowsPathSanitizer.ToLongPath(destination), FileMode.CreateNew, FileAccess.Write, FileShare.None);
        input.Seek((long)start, SeekOrigin.Begin);
        var buffer = new byte[4 * 1024 * 1024];
        ulong copied = 0;
        while (copied < count)
        {
            handle.CheckCancellation();
            int toRead = (int)Math.Min((ulong)buffer.Length, count - copied);
            int read = input.Read(buffer, 0, toRead);
            if (read <= 0) throw ArchiveEngineException.RepairFailed(L10n.S("复制时原压缩包提前结束。"));
            output.Write(buffer, 0, read);
            copied += (ulong)read;
            progress.Emit((double)copied / count);
        }
    }

    private static void VerifyRepaired(string path, bool isZip, ArchiveTaskHandle handle)
    {
        var result = SevenZipEngine.Shared.RunSevenZip(["l", "-slt", "-p", "--", path], handle);
        if (!isZip && result.PasswordFailure) return;
        if (!result.Succeeded) throw ArchiveEngineException.RepairFailed(result.FailureMessage);
        if (isZip)
        {
            var lines = result.Stdout.Split('\n').Select(l => l.TrimEnd('\r')).TakeWhile(l => l != "----------").ToList();
            bool hasOffset = lines.Any(l => l.StartsWith("Offset = ", StringComparison.Ordinal) &&
                                            ulong.TryParse(l[9..], out var off) && off != 0);
            if (!lines.Contains("Type = zip") || hasOffset)
            {
                throw ArchiveEngineException.RepairFailed(L10n.S("修复的 ZIP 仍包含前置数据或无法读取中央目录。"));
            }
        }
    }

    private static void RemoveEscapingReparsePoints(string rootDir)
    {
        var longRoot = WindowsPathSanitizer.ToLongPath(rootDir);
        if (!Directory.Exists(longRoot)) return;
        var scopeFull = Path.GetFullPath(rootDir);
        var normalizedScope = scopeFull.TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
        var stack = new Stack<string>();
        stack.Push(longRoot);
        while (stack.Count > 0)
        {
            var dir = stack.Pop();
            IEnumerable<string> children;
            try { children = Directory.EnumerateFileSystemEntries(dir); } catch { continue; }
            foreach (var child in children)
            {
                try
                {
                    var attrs = File.GetAttributes(child);
                    if ((attrs & FileAttributes.ReparsePoint) != 0)
                    {
                        var stripped = WindowsPathSanitizer.StripLongPathPrefix(child);
                        FileSystemInfo info = (attrs & FileAttributes.Directory) != 0 ? new DirectoryInfo(child) : new FileInfo(child);
                        var target = info.LinkTarget;
                        bool unsafeLink = string.IsNullOrEmpty(target) || Path.IsPathRooted(target);
                        if (!unsafeLink && target is not null)
                        {
                            var resolved = Path.GetFullPath(Path.Combine(Path.GetDirectoryName(stripped) ?? scopeFull, target));
                            unsafeLink = !string.Equals(resolved, scopeFull, StringComparison.OrdinalIgnoreCase) &&
                                         !resolved.StartsWith(normalizedScope, StringComparison.OrdinalIgnoreCase);
                        }
                        if (!unsafeLink)
                        {
                            try
                            {
                                var finalTarget = info.ResolveLinkTarget(returnFinalTarget: true);
                                if (finalTarget is not null)
                                {
                                    var finalFull = Path.GetFullPath(WindowsPathSanitizer.StripLongPathPrefix(finalTarget.FullName));
                                    unsafeLink = !string.Equals(finalFull, scopeFull, StringComparison.OrdinalIgnoreCase) &&
                                                 !finalFull.StartsWith(normalizedScope, StringComparison.OrdinalIgnoreCase);
                                }
                            }
                            catch { }
                        }
                        if (unsafeLink)
                        {
                            try
                            {
                                if ((attrs & FileAttributes.ReadOnly) != 0)
                                    File.SetAttributes(child, attrs & ~FileAttributes.ReadOnly);
                                if ((attrs & FileAttributes.Directory) != 0) Directory.Delete(child, recursive: false);
                                else File.Delete(child);
                            }
                            catch
                            {
                                throw SmartExtractService.UnsafePath(Path.GetFileName(stripped));
                            }
                        }
                    }
                    else if ((attrs & FileAttributes.Directory) != 0)
                    {
                        stack.Push(child);
                    }
                }
                catch (ArchiveEngineException)
                {
                    throw;
                }
                catch { }
            }
        }
    }

    private static void PruneDamagedStagedFiles(
        string stageDir, HashSet<string> intact, List<DamagedEntryInfo> damaged, bool allSucceeded, ArchiveTaskHandle handle)
    {
        var longStage = WindowsPathSanitizer.ToLongPath(stageDir);
        if (!Directory.Exists(longStage)) return;

        if (!allSucceeded && intact.Count == 0)
        {
            foreach (var child in Directory.EnumerateFileSystemEntries(longStage))
            {
                handle.CheckCancellation();
                if (Directory.Exists(child))
                    WindowsPathSanitizer.SafeDeleteDirectory(WindowsPathSanitizer.StripLongPathPrefix(child));
                else
                    try { File.Delete(child); } catch { }
            }
            return;
        }

        var damagedPaths = new HashSet<string>(damaged.Select(d => d.Path.Replace('\\', '/')), StringComparer.OrdinalIgnoreCase);
        if (damagedPaths.Count == 0) return;

        var fullRoot = Path.GetFullPath(stageDir);
        var enumOpts = new EnumerationOptions
        {
            RecurseSubdirectories = true,
            AttributesToSkip = FileAttributes.ReparsePoint,
            IgnoreInaccessible = true
        };
        bool removedAny = false;
        foreach (var file in Directory.EnumerateFiles(longStage, "*", enumOpts).ToArray())
        {
            handle.CheckCancellation();
            var rel = Path.GetRelativePath(fullRoot, WindowsPathSanitizer.StripLongPathPrefix(file)).Replace('\\', '/');
            if (damagedPaths.Contains(rel))
            {
                try
                {
                    File.Delete(file);
                    removedAny = true;
                }
                catch { }
            }
        }

        if (!removedAny) return;
        foreach (var dir in Directory.EnumerateDirectories(longStage, "*", enumOpts)
            .OrderByDescending(d => d.Length).ToArray())
        {
            handle.CheckCancellation();
            try
            {
                if (!Directory.EnumerateFileSystemEntries(dir).Any())
                    Directory.Delete(dir);
            }
            catch { }
        }
    }

    private static void ClearDirectoryContents(string directory, ArchiveTaskHandle handle)
    {
        var longDir = WindowsPathSanitizer.ToLongPath(directory);
        if (!Directory.Exists(longDir)) return;
        foreach (var child in Directory.EnumerateFileSystemEntries(longDir).ToArray())
        {
            handle.CheckCancellation();
            if (Directory.Exists(child))
                WindowsPathSanitizer.SafeDeleteDirectory(WindowsPathSanitizer.StripLongPathPrefix(child));
            else
                WindowsPathSanitizer.SafeDeleteFile(WindowsPathSanitizer.StripLongPathPrefix(child));
        }
    }

    private static List<string> PublishSalvagedDirectory(
        string stageDir, string fullDestDir, string fullSource, ArchiveTaskHandle handle)
    {
        var published = new List<string>();
        var longStage = WindowsPathSanitizer.ToLongPath(stageDir);
        if (!Directory.Exists(longStage)) return published;

        foreach (var child in Directory.EnumerateFileSystemEntries(longStage))
        {
            handle.CheckCancellation();
            var rawName = Path.GetFileName(WindowsPathSanitizer.StripLongPathPrefix(child));
            var safeName = WindowsPathSanitizer.SanitizeSegment(rawName);
            if (string.IsNullOrEmpty(safeName) || safeName is "." or "..") continue;

            bool isDir = Directory.Exists(child);
            var ext = isDir ? string.Empty : Path.GetExtension(safeName);
            var stem = string.IsNullOrEmpty(ext) ? safeName : Path.GetFileNameWithoutExtension(safeName);
            var candidateName = safeName;
            int idx = 2;

            while (true)
            {
                var dest = Path.Combine(fullDestDir, candidateName);
                var longDest = WindowsPathSanitizer.ToLongPath(dest);
                bool collidesWithSource = string.Equals(Path.GetFullPath(dest), fullSource, StringComparison.OrdinalIgnoreCase);
                bool exists = File.Exists(longDest) || Directory.Exists(longDest);
                if (!collidesWithSource && !exists)
                {
                    if (isDir) Directory.Move(child, longDest);
                    else File.Move(child, longDest);
                    published.Add(dest);
                    break;
                }
                candidateName = $"{stem} ({idx}){ext}";
                idx++;
            }
        }
        return published;
    }

    internal static void CheckOutputSpace(ulong requiredBytes, string destinationPath)
    {
        var dir = Path.GetDirectoryName(Path.GetFullPath(destinationPath)) ?? Environment.CurrentDirectory;
        var space = NestedWorkspaceManager.Shared.CheckDiskSpace(requiredBytes, dir);
        if (!space.IsSufficient)
        {
            throw ArchiveEngineException.InsufficientDiskSpace(space.RequiredBytes, space.AvailableBytes);
        }
    }

    private static List<DamagedEntryInfo> ParseDamagedEntries(ArchiveProcessResult result, string archiveName)
    {
        var list = new List<DamagedEntryInfo>();
        foreach (var line in result.Diagnostics)
        {
            var reason = line.StartsWith("ERROR: ", StringComparison.Ordinal) ? line[7..] : line;
            var sep = reason.IndexOf(" : ", StringComparison.Ordinal);
            if (sep > 0)
            {
                list.Add(new DamagedEntryInfo(reason[(sep + 3)..].Replace('\\', '/'), reason[..sep]));
            }
            else
            {
                list.Add(new DamagedEntryInfo(archiveName, reason));
            }
        }
        return list;
    }

    private static HashSet<string> CollectIntactFiles(
        string directory, ArchiveProcessResult result, List<DamagedEntryInfo> damaged, ArchiveTaskHandle handle)
    {
        var emitted = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var rawLine in result.Stdout.Split('\n'))
        {
            var line = rawLine.TrimEnd('\r');
            if (line.StartsWith("- ", StringComparison.Ordinal) && !line.EndsWith('/') && !line.EndsWith('\\'))
            {
                emitted.Add(line[2..].Replace('\\', '/'));
            }
        }
        if (emitted.Count == 0 || !Directory.Exists(directory)) return new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        var damagedPaths = new HashSet<string>(damaged.Select(d => d.Path), StringComparer.OrdinalIgnoreCase);
        var intact = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var fullRoot = Path.GetFullPath(directory);

        var enumOpts = new EnumerationOptions
        {
            RecurseSubdirectories = true,
            AttributesToSkip = FileAttributes.ReparsePoint,
            IgnoreInaccessible = true
        };
        foreach (var file in Directory.EnumerateFiles(WindowsPathSanitizer.ToLongPath(fullRoot), "*", enumOpts))
        {
            handle.CheckCancellation();
            var rel = Path.GetRelativePath(fullRoot, WindowsPathSanitizer.StripLongPathPrefix(file)).Replace('\\', '/');
            if (emitted.Contains(rel) && !damagedPaths.Contains(rel))
            {
                intact.Add(rel);
            }
        }
        return intact;
    }
}

/// <summary>
/// Reads and normalizes ZIP32 / ZIP64 Central Directory offsets in-place after stripping prepended disguise bytes.
/// </summary>
internal sealed class ZipDirectoryHelper
{
    private const uint LocalHeaderSig = 0x04034B50;
    private const uint CentralHeaderSig = 0x02014B50;
    private const uint EocdSig = 0x06054B50;
    private const uint Zip64EocdSig = 0x06064B50;
    private const uint Zip64LocatorSig = 0x07064B50;
    private const ulong Missing32 = 0xFFFF_FFFF;

    public ulong EndOffset { get; init; }
    public ulong EocdOffset { get; init; }
    public ulong DirectoryOffset { get; init; }
    public ulong DirectorySize { get; init; }
    public ulong EntryCount { get; init; }
    public ulong StoredOffset32 { get; init; }
    public ulong? Zip64Offset { get; init; }
    public ulong? StoredDirectoryOffset64 { get; init; }
    public ulong? StoredLocatorOffset { get; init; }

    public static ZipDirectoryHelper Read(FileStream file, ulong size, ulong prefix, bool isStripped)
    {
        if (size < 22) throw ArchiveEngineException.RepairFailed(L10n.S("找不到 ZIP 中央目录结束记录。"));
        int tailSize = (int)Math.Min(size, 1024UL * 1024UL);
        ulong tailStart = size - (ulong)tailSize;
        var tail = ReadBytes(file, tailStart, tailSize);

        for (int index = tail.Length - 22; index >= 0; index--)
        {
            if (tail[index] != 0x50) continue;
            if (BinaryPrimitives.ReadUInt32LittleEndian(tail.AsSpan(index, 4)) != EocdSig) continue;
            int commentSize = BinaryPrimitives.ReadUInt16LittleEndian(tail.AsSpan(index + 20, 2));
            if (index + 22 + commentSize > tail.Length) continue;

            var dir = TryReadRecord(file, tail, tailStart, index, commentSize, prefix, isStripped);
            if (dir is not null) return dir;
        }
        throw ArchiveEngineException.RepairFailed(L10n.S("ZIP 中央目录缺失或已损坏。"));
    }

    private static ZipDirectoryHelper? TryReadRecord(
        FileStream file, byte[] tail, ulong tailStart, int index, int commentSize, ulong prefix, bool isStripped)
    {
        ulong eocd = tailStart + (ulong)index;
        ulong minOffset = isStripped ? 0 : prefix;
        ushort diskNum = BinaryPrimitives.ReadUInt16LittleEndian(tail.AsSpan(index + 4, 2));
        ushort cdDiskNum = BinaryPrimitives.ReadUInt16LittleEndian(tail.AsSpan(index + 6, 2));
        bool validDiskFields = (diskNum == 0 && cdDiskNum == 0) || (diskNum == 0xFFFF && cdDiskNum == 0xFFFF);
        if (eocd < minOffset || !validDiskFields)
            return null;

        ulong end = eocd + (ulong)(22 + commentSize);
        ulong offset32 = BinaryPrimitives.ReadUInt32LittleEndian(tail.AsSpan(index + 16, 4));
        ulong centralSize = BinaryPrimitives.ReadUInt32LittleEndian(tail.AsSpan(index + 12, 4));
        ulong entries = BinaryPrimitives.ReadUInt16LittleEndian(tail.AsSpan(index + 10, 2));
        ulong anchor = eocd;
        ulong? zip64 = null;
        ulong? fullOffset = null;
        ulong? locatorOffset = null;

        if (index >= 20 && BinaryPrimitives.ReadUInt32LittleEndian(tail.AsSpan(index - 20, 4)) == Zip64LocatorSig)
        {
            ulong locator = eocd - 20;
            if (BinaryPrimitives.ReadUInt32LittleEndian(tail.AsSpan(index - 16, 4)) != 0 ||
                BinaryPrimitives.ReadUInt32LittleEndian(tail.AsSpan(index - 4, 4)) > 1)
                return null;

            ulong stored = BinaryPrimitives.ReadUInt64LittleEndian(tail.AsSpan(index - 12, 8));
            var record = FindZip64Record(file, tail, tailStart, locator, stored, prefix);
            if (record is null) return null;

            zip64 = record.Value.Offset;
            fullOffset = BinaryPrimitives.ReadUInt64LittleEndian(record.Value.Bytes.AsSpan(48, 8));
            locatorOffset = stored;
            centralSize = BinaryPrimitives.ReadUInt64LittleEndian(record.Value.Bytes.AsSpan(40, 8));
            entries = BinaryPrimitives.ReadUInt64LittleEndian(record.Value.Bytes.AsSpan(32, 8));
            anchor = record.Value.Offset;
        }
        else if (diskNum != 0 || cdDiskNum != 0 || centralSize == Missing32 || offset32 == Missing32 || entries == 0xFFFF)
        {
            return null;
        }

        if (anchor < minOffset || centralSize > anchor - minOffset || entries > centralSize / 46) return null;
        ulong directory = anchor - centralSize;
        if (entries > 0 && ReadUInt32(file, directory) != CentralHeaderSig) return null;
        if (entries == 0)
        {
            ulong recorded = fullOffset ?? offset32;
            bool matches = recorded == directory ||
                           (recorded >= prefix && recorded - prefix == directory) ||
                           (directory >= prefix && directory - prefix == recorded);
            if (centralSize != 0 || !matches) return null;
        }

        return new ZipDirectoryHelper
        {
            EndOffset = end,
            EocdOffset = eocd,
            DirectoryOffset = directory,
            DirectorySize = centralSize,
            EntryCount = entries,
            StoredOffset32 = offset32,
            Zip64Offset = zip64,
            StoredDirectoryOffset64 = fullOffset,
            StoredLocatorOffset = locatorOffset
        };
    }

    private static (ulong Offset, byte[] Bytes)? FindZip64Record(
        FileStream file, byte[] tail, ulong tailStart, ulong locator, ulong stored, ulong prefix)
    {
        if (locator < 56) return null;
        var candidates = new List<ulong> { locator - 56, stored };
        if (ulong.MaxValue - stored >= prefix) candidates.Add(stored + prefix);
        if (stored >= prefix) candidates.Add(stored - prefix);

        foreach (var off in candidates)
        {
            if (off > locator - 56) continue;
            var rec = ReadBytes(file, off, 56);
            if (BinaryPrimitives.ReadUInt32LittleEndian(rec.AsSpan(0, 4)) == Zip64EocdSig &&
                BinaryPrimitives.ReadUInt64LittleEndian(rec.AsSpan(4, 8)) == locator - off - 12 &&
                BinaryPrimitives.ReadUInt64LittleEndian(rec.AsSpan(16, 8)) == 0)
            {
                return (off, rec);
            }
        }

        if (locator >= tailStart + 56)
        {
            int lastIndex = (int)(locator - tailStart - 56);
            for (int index = lastIndex; index >= 0; index--)
            {
                if (tail[index] != 0x50) continue;
                ulong off = tailStart + (ulong)index;
                if (BinaryPrimitives.ReadUInt32LittleEndian(tail.AsSpan(index, 4)) == Zip64EocdSig &&
                    BinaryPrimitives.ReadUInt64LittleEndian(tail.AsSpan(index + 4, 8)) == locator - off - 12 &&
                    BinaryPrimitives.ReadUInt64LittleEndian(tail.AsSpan(index + 16, 8)) == 0)
                {
                    return (off, tail[index..(index + 56)]);
                }
            }
        }
        return null;
    }

    public bool Normalize(FileStream file, ulong prefix, ArchiveTaskHandle handle)
    {
        bool changed = false;
        ulong recordedDir = StoredDirectoryOffset64 ?? StoredOffset32;
        bool preferShifted = recordedDir != DirectoryOffset && prefix > 0;
        ulong dirEnd = DirectoryOffset + DirectorySize;
        ulong pos = DirectoryOffset;

        for (ulong i = 0; i < EntryCount; i++)
        {
            handle.CheckCancellation();
            if (dirEnd - pos < 46) throw ArchiveEngineException.RepairFailed(L10n.S("ZIP 中央目录记录不完整。"));
            var header = ReadBytes(file, pos, 46);
            if (BinaryPrimitives.ReadUInt32LittleEndian(header.AsSpan(0, 4)) != CentralHeaderSig)
                throw ArchiveEngineException.RepairFailed(L10n.S("ZIP 中央目录记录无效。"));

            int nameSize = BinaryPrimitives.ReadUInt16LittleEndian(header.AsSpan(28, 2));
            int extraSize = BinaryPrimitives.ReadUInt16LittleEndian(header.AsSpan(30, 2));
            ulong commentSize = BinaryPrimitives.ReadUInt16LittleEndian(header.AsSpan(32, 2));
            ulong recordSize = (ulong)(46 + nameSize + extraSize) + commentSize;
            if (recordSize > dirEnd - pos) throw ArchiveEngineException.RepairFailed(L10n.S("ZIP 中央目录记录越界。"));

            var fields = ReadBytes(file, pos + 46, nameSize + extraSize);
            ulong stored = BinaryPrimitives.ReadUInt32LittleEndian(header.AsSpan(42, 4));
            ulong offsetLocation;
            int offsetWidth;
            ulong relOrAbs;

            if (stored == Missing32)
            {
                int idx = FindZip64LocalOffsetIndex(header, fields, nameSize);
                relOrAbs = BinaryPrimitives.ReadUInt64LittleEndian(fields.AsSpan(idx, 8));
                offsetLocation = pos + 46 + (ulong)idx;
                offsetWidth = 8;
            }
            else
            {
                relOrAbs = stored;
                offsetLocation = pos + 42;
                offsetWidth = 4;
            }

            var candidates = new List<ulong> { relOrAbs };
            if (prefix > 0 && relOrAbs >= prefix)
            {
                ulong shifted = relOrAbs - prefix;
                if (preferShifted) candidates.Insert(0, shifted);
                else candidates.Add(shifted);
            }

            ulong? relative = null;
            foreach (var off in candidates)
            {
                if (DirectoryOffset < off || DirectoryOffset - off < (ulong)(30 + nameSize)) continue;
                var local = ReadBytes(file, off, 30);
                if (BinaryPrimitives.ReadUInt32LittleEndian(local.AsSpan(0, 4)) != LocalHeaderSig) continue;
                if (BinaryPrimitives.ReadUInt16LittleEndian(local.AsSpan(26, 2)) != nameSize) continue;
                var name = ReadBytes(file, off + 30, nameSize);
                if (fields.AsSpan(0, nameSize).SequenceEqual(name))
                {
                    relative = off;
                    break;
                }
            }

            if (relative is null) throw ArchiveEngineException.RepairFailed(L10n.S("ZIP 文件条目的本地头偏移无效。"));
            if (relative.Value != relOrAbs)
            {
                WriteLE(file, offsetLocation, relative.Value, offsetWidth);
                changed = true;
            }
            pos += recordSize;
        }

        if (StoredOffset32 != Missing32 && StoredOffset32 != DirectoryOffset)
        {
            if (DirectoryOffset >= Missing32) throw ArchiveEngineException.RepairFailed(L10n.S("ZIP 中央目录偏移超出 32 位范围。"));
            WriteLE(file, EocdOffset + 16, DirectoryOffset, 4);
            changed = true;
        }
        if (Zip64Offset is { } z64 && StoredDirectoryOffset64 is { } sDir64 && StoredLocatorOffset is { } sLoc)
        {
            if (sDir64 != DirectoryOffset)
            {
                WriteLE(file, z64 + 48, DirectoryOffset, 8);
                changed = true;
            }
            if (sLoc != z64)
            {
                WriteLE(file, EocdOffset - 12, z64, 8);
                changed = true;
            }
        }

        return changed;
    }

    private static int FindZip64LocalOffsetIndex(byte[] header, byte[] fields, int nameSize)
    {
        int start = nameSize;
        while (fields.Length - start >= 4)
        {
            ushort id = BinaryPrimitives.ReadUInt16LittleEndian(fields.AsSpan(start, 2));
            int size = BinaryPrimitives.ReadUInt16LittleEndian(fields.AsSpan(start + 2, 2));
            int dataStart = start + 4;
            if (size > fields.Length - dataStart) break;
            if (id == 1)
            {
                int offset = dataStart;
                if (BinaryPrimitives.ReadUInt32LittleEndian(header.AsSpan(24, 4)) == Missing32) offset += 8;
                if (BinaryPrimitives.ReadUInt32LittleEndian(header.AsSpan(20, 4)) == Missing32) offset += 8;
                if (offset + 8 <= dataStart + size) return offset;
                break;
            }
            start = dataStart + size;
        }
        throw ArchiveEngineException.RepairFailed(L10n.S("ZIP64 条目缺少本地头偏移。"));
    }

    private static uint ReadUInt32(FileStream file, ulong offset) =>
        BinaryPrimitives.ReadUInt32LittleEndian(ReadBytes(file, offset, 4));

    private static byte[] ReadBytes(FileStream file, ulong offset, int count)
    {
        if (count == 0) return Array.Empty<byte>();
        var buf = new byte[count];
        if (PolyglotDetector.ReadExactAtMost(file, (long)offset, buf) != count)
        {
            throw ArchiveEngineException.RepairFailed(L10n.S("ZIP 记录在文件结束处被截断。"));
        }
        return buf;
    }

    private static void WriteLE(FileStream file, ulong offset, ulong value, int width)
    {
        Span<byte> buf = stackalloc byte[8];
        BinaryPrimitives.WriteUInt64LittleEndian(buf, value);
        file.Seek((long)offset, SeekOrigin.Begin);
        file.Write(buf[..width]);
    }
}

/// <summary>
/// Pure-C# ZIP / ZIP64 Central Directory Reconstructor (zero external tool dependency).
/// Scans Local File Headers (PK\x03\x04), extracts valid entries (including data-descriptor streams),
/// writes a clean ZIP with freshly built Central Directory + ZIP64 EOCD when needed.
/// </summary>
internal static class PureZipReconstructor
{
    private static readonly byte[] LocalHeaderSig = { 0x50, 0x4B, 0x03, 0x04 };
    private static readonly byte[] DataDescSig = { 0x50, 0x4B, 0x07, 0x08 };
    private static readonly HashSet<ushort> ValidMethods = new() { 0, 1, 6, 8, 9, 12, 14, 93, 95, 96, 97, 98, 99 };

    private sealed class RebuiltEntry
    {
        public ushort VersionNeeded { get; init; }
        public ushort Flags { get; init; }
        public ushort Method { get; init; }
        public ushort ModTime { get; init; }
        public ushort ModDate { get; init; }
        public uint Crc32 { get; init; }
        public ulong CompSize { get; init; }
        public ulong UncompSize { get; init; }
        public byte[] NameBytes { get; init; } = Array.Empty<byte>();
        public byte[] PreservedExtra { get; init; } = Array.Empty<byte>();
        public ulong OutputLocalOffset { get; init; }
    }

    private static byte[] FilterNonZip64ExtraFields(byte[] extra)
    {
        if (extra.Length < 4) return Array.Empty<byte>();
        using var ms = new MemoryStream(extra.Length);
        int pos = 0;
        while (pos + 4 <= extra.Length)
        {
            ushort id = BinaryPrimitives.ReadUInt16LittleEndian(extra.AsSpan(pos, 2));
            int size = BinaryPrimitives.ReadUInt16LittleEndian(extra.AsSpan(pos + 2, 2));
            if (pos + 4 + size > extra.Length) break;
            if (id != 0x0001) // Strip old ZIP64 extra (we regenerate it); preserve AES-256 (0x9901), UTF-8 path (0x7075), timestamps, etc.
            {
                ms.Write(extra, pos, 4 + size);
            }
            pos += 4 + size;
        }
        return ms.ToArray();
    }

    public static void Reconstruct(
        string sourcePath, string destinationPath, ArchiveTaskHandle handle, Action<ArchiveTaskProgress>? onProgress)
    {
        using var input = new FileStream(WindowsPathSanitizer.ToLongPath(sourcePath), FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
        ulong fileSize = (ulong)input.Length;
        if (fileSize < 30) throw ArchiveEngineException.RepairFailed(L10n.S("ZIP 文件过小，无法重建。"));

        ArchiveRepairService.CheckOutputSpace(fileSize, destinationPath);
        onProgress?.Invoke(new ArchiveTaskProgress(L10n.S("正在重建 ZIP 中央目录"), -1));

        // 1. Scan all candidate Local File Header offsets
        var offsets = FindLocalHeaderOffsets(input, fileSize, handle);
        if (offsets.Count == 0)
        {
            throw ArchiveEngineException.RepairFailed(L10n.S("未在文件中找到任何有效的 ZIP 本地文件头。"));
        }

        // 2. Copy valid local headers + payloads into clean destination and collect CD metadata
        var rebuilt = new List<RebuiltEntry>();
        using var output = new FileStream(WindowsPathSanitizer.ToLongPath(destinationPath), FileMode.Create, FileAccess.Write, FileShare.None);
        Span<byte> lh = stackalloc byte[30];
        Span<byte> newLh = stackalloc byte[30];
        Span<byte> z64 = stackalloc byte[20];

        ulong coveredUntil = 0;
        for (int i = 0; i < offsets.Count; i++)
        {
            handle.CheckCancellation();
            ulong start = offsets[i];
            if (start < coveredUntil) continue; // Skip false PK\x03\x04 inside an earlier entry's payload (e.g. stored nested ZIP)
            ulong nextBoundary = i + 1 < offsets.Count ? offsets[i + 1] : fileSize;
            if (start > fileSize || fileSize - start < 30) continue;

            if (PolyglotDetector.ReadExactAtMost(input, (long)start, lh) != 30) continue;

            ushort versionNeeded = BinaryPrimitives.ReadUInt16LittleEndian(lh.Slice(4, 2));
            ushort flags = BinaryPrimitives.ReadUInt16LittleEndian(lh.Slice(6, 2));
            ushort method = BinaryPrimitives.ReadUInt16LittleEndian(lh.Slice(8, 2));
            ushort modTime = BinaryPrimitives.ReadUInt16LittleEndian(lh.Slice(10, 2));
            ushort modDate = BinaryPrimitives.ReadUInt16LittleEndian(lh.Slice(12, 2));
            uint crc32 = BinaryPrimitives.ReadUInt32LittleEndian(lh.Slice(14, 4));
            ulong compSize = BinaryPrimitives.ReadUInt32LittleEndian(lh.Slice(18, 4));
            ulong uncompSize = BinaryPrimitives.ReadUInt32LittleEndian(lh.Slice(22, 4));
            int nameLen = BinaryPrimitives.ReadUInt16LittleEndian(lh.Slice(26, 2));
            int extraLen = BinaryPrimitives.ReadUInt16LittleEndian(lh.Slice(28, 2));

            ulong headerBytes = 30UL + (ulong)nameLen + (ulong)extraLen;
            if (headerBytes > fileSize - start) continue;
            ulong dataStart = start + headerBytes;

            var nameBytes = new byte[nameLen];
            if (PolyglotDetector.ReadExactAtMost(input, (long)(start + 30), nameBytes) != nameLen) continue;
            var decodedName = Encoding.UTF8.GetString(nameBytes);
            if (!WindowsPathSanitizer.IsSafeArchiveRelativePath(decodedName, decodedName.EndsWith('/')))
            {
                // Skip unsafe traversal / absolute / ADS paths during reconstruction so salvaged ZIPs stay safe
                continue;
            }
            var extraBytes = extraLen > 0 ? new byte[extraLen] : Array.Empty<byte>();
            if (extraLen > 0 && PolyglotDetector.ReadExactAtMost(input, (long)(start + 30 + (ulong)nameLen), extraBytes) != extraLen)
                continue;

            // Check ZIP64 extra field inside local header if sizes are 0xFFFFFFFF
            if (compSize == 0xFFFF_FFFF || uncompSize == 0xFFFF_FFFF)
            {
                TryParseLocalZip64Extra(extraBytes, ref uncompSize, ref compSize);
            }

            // Preserve non-ZIP64 extra fields (critical for WinZip AES-256 0x9901, UTF-8 path 0x7075, timestamps 0x5455)
            var preservedExtra = FilterNonZip64ExtraFields(extraBytes);

            bool hasDataDescriptor = (flags & 0x0008) != 0;
            ulong maxFilePayload = fileSize - dataStart;
            ulong availableToNext = nextBoundary > dataStart ? nextBoundary - dataStart : 0;

            if (hasDataDescriptor && compSize == 0)
            {
                // Trim any Central Directory / trailing bytes before scanning for the Data Descriptor
                ulong ddSearchSpan = i == offsets.Count - 1
                    ? TrimCentralDirFromTail(input, dataStart, nextBoundary)
                    : availableToNext;
                ulong ddSearchEnd = dataStart + ddSearchSpan;

                if (TryFindDataDescriptor(input, dataStart, ddSearchEnd, out var ddCrc, out var ddComp, out var ddUncomp))
                {
                    crc32 = ddCrc;
                    compSize = ddComp;
                    uncompSize = ddUncomp;
                }
                else
                {
                    compSize = ddSearchSpan;
                    uncompSize = compSize;
                }
            }
            else if (compSize > maxFilePayload)
            {
                // Truncated before EOF — skip incomplete final entry so intact entries verify cleanly
                continue;
            }
            else if (compSize > 0 && compSize <= maxFilePayload)
            {
                // Explicit compSize fits inside file; trust it so stored nested ZIPs containing PK\x03\x04 aren't truncated!
                coveredUntil = dataStart + compSize;
            }

            if (compSize > 0 && dataStart + compSize > coveredUntil)
            {
                coveredUntil = dataStart + compSize;
            }

            ulong outLocalOffset = (ulong)output.Position;

            // Clear data-descriptor flag bit since we write resolved sizes/CRC directly into the header
            ushort cleanFlags = (ushort)(flags & ~0x0008);
            bool needZip64 = compSize >= 0xFFFF_FFFF || uncompSize >= 0xFFFF_FFFF;
            int localExtraLen = (needZip64 ? 20 : 0) + preservedExtra.Length;
            if (localExtraLen > ushort.MaxValue)
            {
                preservedExtra = Array.Empty<byte>();
                localExtraLen = needZip64 ? 20 : 0;
            }

            // Write clean Local File Header
            newLh.Clear();
            LocalHeaderSig.CopyTo(newLh);
            BinaryPrimitives.WriteUInt16LittleEndian(newLh.Slice(4, 2), needZip64 ? (ushort)Math.Max((int)versionNeeded, 45) : versionNeeded);
            BinaryPrimitives.WriteUInt16LittleEndian(newLh.Slice(6, 2), cleanFlags);
            BinaryPrimitives.WriteUInt16LittleEndian(newLh.Slice(8, 2), method);
            BinaryPrimitives.WriteUInt16LittleEndian(newLh.Slice(10, 2), modTime);
            BinaryPrimitives.WriteUInt16LittleEndian(newLh.Slice(12, 2), modDate);
            BinaryPrimitives.WriteUInt32LittleEndian(newLh.Slice(14, 4), crc32);
            BinaryPrimitives.WriteUInt32LittleEndian(newLh.Slice(18, 4), needZip64 ? 0xFFFF_FFFFu : (uint)compSize);
            BinaryPrimitives.WriteUInt32LittleEndian(newLh.Slice(22, 4), needZip64 ? 0xFFFF_FFFFu : (uint)uncompSize);
            BinaryPrimitives.WriteUInt16LittleEndian(newLh.Slice(26, 2), (ushort)nameBytes.Length);
            BinaryPrimitives.WriteUInt16LittleEndian(newLh.Slice(28, 2), (ushort)localExtraLen);

            output.Write(newLh);
            output.Write(nameBytes);
            if (needZip64)
            {
                BinaryPrimitives.WriteUInt16LittleEndian(z64.Slice(0, 2), 0x0001);
                BinaryPrimitives.WriteUInt16LittleEndian(z64.Slice(2, 2), 16);
                BinaryPrimitives.WriteUInt64LittleEndian(z64.Slice(4, 8), uncompSize);
                BinaryPrimitives.WriteUInt64LittleEndian(z64.Slice(12, 8), compSize);
                output.Write(z64);
            }
            if (preservedExtra.Length > 0)
            {
                output.Write(preservedExtra);
            }

            // Stream compressed payload
            CopyStreamBytes(input, dataStart, compSize, output, handle);

            rebuilt.Add(new RebuiltEntry
            {
                VersionNeeded = needZip64 ? (ushort)Math.Max((int)versionNeeded, 45) : versionNeeded,
                Flags = cleanFlags,
                Method = method,
                ModTime = modTime,
                ModDate = modDate,
                Crc32 = crc32,
                CompSize = compSize,
                UncompSize = uncompSize,
                NameBytes = nameBytes,
                PreservedExtra = preservedExtra,
                OutputLocalOffset = outLocalOffset
            });
        }

        if (rebuilt.Count == 0)
        {
            throw ArchiveEngineException.RepairFailed(L10n.S("未能从损坏的 ZIP 中恢复任何完整文件条目。"));
        }

        // 3. Write Central Directory
        ulong cdStart = (ulong)output.Position;
        Span<byte> tmp8 = stackalloc byte[8];
        Span<byte> cd = stackalloc byte[46];
        Span<byte> hdr = stackalloc byte[4];
        foreach (var e in rebuilt)
        {
            bool z64Uncomp = e.UncompSize >= 0xFFFF_FFFF;
            bool z64Comp = e.CompSize >= 0xFFFF_FFFF;
            bool z64Offset = e.OutputLocalOffset >= 0xFFFF_FFFF;
            bool needZ64Extra = z64Uncomp || z64Comp || z64Offset;

            var z64Extra = new MemoryStream();
            if (needZ64Extra)
            {
                if (z64Uncomp) { BinaryPrimitives.WriteUInt64LittleEndian(tmp8, e.UncompSize); z64Extra.Write(tmp8); }
                if (z64Comp) { BinaryPrimitives.WriteUInt64LittleEndian(tmp8, e.CompSize); z64Extra.Write(tmp8); }
                if (z64Offset) { BinaryPrimitives.WriteUInt64LittleEndian(tmp8, e.OutputLocalOffset); z64Extra.Write(tmp8); }
            }
            var extraPayload = z64Extra.ToArray();
            var cdPreserved = e.PreservedExtra;
            int totalCdExtra = (needZ64Extra ? 4 + extraPayload.Length : 0) + cdPreserved.Length;
            if (totalCdExtra > ushort.MaxValue)
            {
                cdPreserved = Array.Empty<byte>();
                totalCdExtra = needZ64Extra ? 4 + extraPayload.Length : 0;
            }
            ushort cdExtraLen = (ushort)totalCdExtra;

            cd.Clear();
            BinaryPrimitives.WriteUInt32LittleEndian(cd.Slice(0, 4), 0x02014B50);
            BinaryPrimitives.WriteUInt16LittleEndian(cd.Slice(4, 2), needZ64Extra ? (ushort)45 : (ushort)20);
            BinaryPrimitives.WriteUInt16LittleEndian(cd.Slice(6, 2), needZ64Extra ? (ushort)Math.Max((int)e.VersionNeeded, 45) : e.VersionNeeded);
            BinaryPrimitives.WriteUInt16LittleEndian(cd.Slice(8, 2), e.Flags);
            BinaryPrimitives.WriteUInt16LittleEndian(cd.Slice(10, 2), e.Method);
            BinaryPrimitives.WriteUInt16LittleEndian(cd.Slice(12, 2), e.ModTime);
            BinaryPrimitives.WriteUInt16LittleEndian(cd.Slice(14, 2), e.ModDate);
            BinaryPrimitives.WriteUInt32LittleEndian(cd.Slice(16, 4), e.Crc32);
            BinaryPrimitives.WriteUInt32LittleEndian(cd.Slice(20, 4), z64Comp ? 0xFFFF_FFFFu : (uint)e.CompSize);
            BinaryPrimitives.WriteUInt32LittleEndian(cd.Slice(24, 4), z64Uncomp ? 0xFFFF_FFFFu : (uint)e.UncompSize);
            BinaryPrimitives.WriteUInt16LittleEndian(cd.Slice(28, 2), (ushort)e.NameBytes.Length);
            BinaryPrimitives.WriteUInt16LittleEndian(cd.Slice(30, 2), cdExtraLen);
            BinaryPrimitives.WriteUInt16LittleEndian(cd.Slice(32, 2), 0); // comment len
            BinaryPrimitives.WriteUInt16LittleEndian(cd.Slice(34, 2), 0); // disk start
            BinaryPrimitives.WriteUInt16LittleEndian(cd.Slice(36, 2), 0); // internal attrs
            BinaryPrimitives.WriteUInt32LittleEndian(cd.Slice(38, 4), 0); // external attrs
            BinaryPrimitives.WriteUInt32LittleEndian(cd.Slice(42, 4), z64Offset ? 0xFFFF_FFFFu : (uint)e.OutputLocalOffset);
            output.Write(cd);
            output.Write(e.NameBytes);
            if (needZ64Extra)
            {
                BinaryPrimitives.WriteUInt16LittleEndian(hdr.Slice(0, 2), 0x0001);
                BinaryPrimitives.WriteUInt16LittleEndian(hdr.Slice(2, 2), (ushort)extraPayload.Length);
                output.Write(hdr);
                output.Write(extraPayload);
            }
            if (cdPreserved.Length > 0)
            {
                output.Write(cdPreserved);
            }
        }

        ulong cdEnd = (ulong)output.Position;
        ulong cdSize = cdEnd - cdStart;
        bool needZip64Eocd = rebuilt.Count >= 0xFFFF || cdSize >= 0xFFFF_FFFF || cdStart >= 0xFFFF_FFFF;

        if (needZip64Eocd)
        {
            ulong z64EocdPos = (ulong)output.Position;
            Span<byte> z64Eocd = stackalloc byte[56];
            BinaryPrimitives.WriteUInt32LittleEndian(z64Eocd.Slice(0, 4), 0x06064B50);
            BinaryPrimitives.WriteUInt64LittleEndian(z64Eocd.Slice(4, 8), 44);
            BinaryPrimitives.WriteUInt16LittleEndian(z64Eocd.Slice(12, 2), 45);
            BinaryPrimitives.WriteUInt16LittleEndian(z64Eocd.Slice(14, 2), 45);
            BinaryPrimitives.WriteUInt32LittleEndian(z64Eocd.Slice(16, 4), 0);
            BinaryPrimitives.WriteUInt32LittleEndian(z64Eocd.Slice(20, 4), 0);
            BinaryPrimitives.WriteUInt64LittleEndian(z64Eocd.Slice(24, 8), (ulong)rebuilt.Count);
            BinaryPrimitives.WriteUInt64LittleEndian(z64Eocd.Slice(32, 8), (ulong)rebuilt.Count);
            BinaryPrimitives.WriteUInt64LittleEndian(z64Eocd.Slice(40, 8), cdSize);
            BinaryPrimitives.WriteUInt64LittleEndian(z64Eocd.Slice(48, 8), cdStart);
            output.Write(z64Eocd);

            Span<byte> loc = stackalloc byte[20];
            BinaryPrimitives.WriteUInt32LittleEndian(loc.Slice(0, 4), 0x07064B50);
            BinaryPrimitives.WriteUInt32LittleEndian(loc.Slice(4, 4), 0);
            BinaryPrimitives.WriteUInt64LittleEndian(loc.Slice(8, 8), z64EocdPos);
            BinaryPrimitives.WriteUInt32LittleEndian(loc.Slice(16, 4), 1);
            output.Write(loc);
        }

        Span<byte> eocd = stackalloc byte[22];
        BinaryPrimitives.WriteUInt32LittleEndian(eocd.Slice(0, 4), 0x06054B50);
        BinaryPrimitives.WriteUInt16LittleEndian(eocd.Slice(4, 2), 0);
        BinaryPrimitives.WriteUInt16LittleEndian(eocd.Slice(6, 2), 0);
        BinaryPrimitives.WriteUInt16LittleEndian(eocd.Slice(8, 2), rebuilt.Count >= 0xFFFF ? (ushort)0xFFFF : (ushort)rebuilt.Count);
        BinaryPrimitives.WriteUInt16LittleEndian(eocd.Slice(10, 2), rebuilt.Count >= 0xFFFF ? (ushort)0xFFFF : (ushort)rebuilt.Count);
        BinaryPrimitives.WriteUInt32LittleEndian(eocd.Slice(12, 4), cdSize >= 0xFFFF_FFFF ? 0xFFFF_FFFFu : (uint)cdSize);
        BinaryPrimitives.WriteUInt32LittleEndian(eocd.Slice(16, 4), cdStart >= 0xFFFF_FFFF ? 0xFFFF_FFFFu : (uint)cdStart);
        BinaryPrimitives.WriteUInt16LittleEndian(eocd.Slice(20, 2), 0);
        output.Write(eocd);
    }

    private static List<ulong> FindLocalHeaderOffsets(FileStream stream, ulong fileSize, ArchiveTaskHandle handle)
    {
        const int chunkSize = 1024 * 1024;
        const int overlap = 32;
        var buffer = new byte[chunkSize];
        var offsets = new List<ulong>();
        ulong pos = 0;

        while (pos + 30 <= fileSize)
        {
            handle.CheckCancellation();
            int toRead = (int)Math.Min((ulong)chunkSize, fileSize - pos);
            int read = PolyglotDetector.ReadExactAtMost(stream, (long)pos, buffer.AsSpan(0, toRead));
            if (read < 30) break;

            int i = 0;
            while (i <= read - 30)
            {
                int idx = buffer.AsSpan(i, read - i).IndexOf(LocalHeaderSig);
                if (idx < 0) break;
                int hit = i + idx;
                if (hit + 30 <= read)
                {
                    int version = BinaryPrimitives.ReadUInt16LittleEndian(buffer.AsSpan(hit + 4, 2)) & 0x00FF;
                    ushort method = BinaryPrimitives.ReadUInt16LittleEndian(buffer.AsSpan(hit + 8, 2));
                    ushort nameLen = BinaryPrimitives.ReadUInt16LittleEndian(buffer.AsSpan(hit + 26, 2));
                    if (version <= 80 && ValidMethods.Contains(method) && nameLen > 0 && nameLen <= 4096)
                    {
                        ulong candidate = pos + (ulong)hit;
                        if (offsets.Count == 0 || candidate > offsets[^1])
                        {
                            offsets.Add(candidate);
                        }
                    }
                }
                i = hit + 4;
            }

            if (read < chunkSize) break;
            pos += (ulong)(read - overlap);
        }
        return offsets;
    }

    private static void TryParseLocalZip64Extra(byte[] extra, ref ulong uncomp, ref ulong comp)
    {
        int pos = 0;
        while (pos + 4 <= extra.Length)
        {
            ushort id = BinaryPrimitives.ReadUInt16LittleEndian(extra.AsSpan(pos, 2));
            int size = BinaryPrimitives.ReadUInt16LittleEndian(extra.AsSpan(pos + 2, 2));
            if (id == 0x0001 && pos + 4 + size <= extra.Length)
            {
                int p = pos + 4;
                if (uncomp == 0xFFFF_FFFF && p + 8 <= pos + 4 + size)
                {
                    uncomp = BinaryPrimitives.ReadUInt64LittleEndian(extra.AsSpan(p, 8));
                    p += 8;
                }
                if (comp == 0xFFFF_FFFF && p + 8 <= pos + 4 + size)
                {
                    comp = BinaryPrimitives.ReadUInt64LittleEndian(extra.AsSpan(p, 8));
                }
                return;
            }
            pos += 4 + size;
        }
    }

    private static bool TryFindDataDescriptor(
        FileStream input, ulong dataStart, ulong nextBoundary, out uint crc, out ulong comp, out ulong uncomp)
    {
        crc = 0; comp = 0; uncomp = 0;
        if (nextBoundary <= dataStart + 16) return false;
        int window = (int)Math.Min(64UL, nextBoundary - dataStart);
        var tail = new byte[window];
        ulong tailStart = nextBoundary - (ulong)window;
        if (PolyglotDetector.ReadExactAtMost(input, (long)tailStart, tail) != window) return false;

        int idx = tail.AsSpan().LastIndexOf(DataDescSig);
        if (idx >= 0 && idx + 16 <= window)
        {
            ulong ddOffset = tailStart + (ulong)idx;
            ulong expectedComp = ddOffset - dataStart;
            uint c32 = BinaryPrimitives.ReadUInt32LittleEndian(tail.AsSpan(idx + 8, 4));
            if (c32 == expectedComp)
            {
                crc = BinaryPrimitives.ReadUInt32LittleEndian(tail.AsSpan(idx + 4, 4));
                comp = c32;
                uncomp = BinaryPrimitives.ReadUInt32LittleEndian(tail.AsSpan(idx + 12, 4));
                return true;
            }
            if (idx + 24 <= window)
            {
                ulong c64 = BinaryPrimitives.ReadUInt64LittleEndian(tail.AsSpan(idx + 8, 8));
                if (c64 == expectedComp)
                {
                    crc = BinaryPrimitives.ReadUInt32LittleEndian(tail.AsSpan(idx + 4, 4));
                    comp = c64;
                    uncomp = BinaryPrimitives.ReadUInt64LittleEndian(tail.AsSpan(idx + 16, 8));
                    return true;
                }
            }
        }
        return false;
    }

    private static ulong TrimCentralDirFromTail(FileStream input, ulong dataStart, ulong nextBoundary)
    {
        ulong span = nextBoundary - dataStart;
        int tailLen = (int)Math.Min(span, 256UL * 1024UL);
        var buf = new byte[tailLen];
        ulong bufStart = nextBoundary - (ulong)tailLen;
        if (PolyglotDetector.ReadExactAtMost(input, (long)bufStart, buf) != tailLen) return span;
        ReadOnlySpan<byte> cdSig = stackalloc byte[] { 0x50, 0x4B, 0x01, 0x02 };
        int idx = buf.AsSpan().IndexOf(cdSig);
        if (idx >= 0) return (bufStart + (ulong)idx) - dataStart;
        return span;
    }

    private static void CopyStreamBytes(FileStream input, ulong start, ulong count, FileStream output, ArchiveTaskHandle handle)
    {
        if (count == 0) return;
        input.Seek((long)start, SeekOrigin.Begin);
        var buf = new byte[256 * 1024];
        ulong left = count;
        while (left > 0)
        {
            handle.CheckCancellation();
            int n = input.Read(buf, 0, (int)Math.Min((ulong)buf.Length, left));
            if (n <= 0) break;
            output.Write(buf, 0, n);
            left -= (ulong)n;
        }
    }
}
