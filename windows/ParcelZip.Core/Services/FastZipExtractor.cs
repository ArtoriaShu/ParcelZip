using System.Buffers;
using System.Buffers.Binary;
using System.Collections.Concurrent;
using System.Globalization;
using System.IO.Compression;
using System.Numerics;
using System.Runtime.CompilerServices;
using System.Runtime.ExceptionServices;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Win32.SafeHandles;
using ParcelZip.Core.Localization;
using ParcelZip.Core.Models;

namespace ParcelZip.Core.Services;

public enum FastZipVerifyResult
{
    Verified,
    WrongPassword,
    PasswordRequired,
    FallbackToSevenZip
}

public sealed class FastZipExtractor
{
    public static readonly FastZipExtractor Shared = new();

    private const uint EndSignature = 0x06054B50;
    private const uint Zip64EndSignature = 0x06064B50;
    private const uint Zip64LocatorSignature = 0x07064B50;
    private const uint CentralSignature = 0x02014B50;
    private const uint LocalSignature = 0x04034B50;
    private const ushort Encrypted = 1;
    private const ushort DataDescriptor = 1 << 3;
    private const ushort Utf8Name = 1 << 11;
    private const int BufferSize = 256 * 1024;
    private const int EntryFieldsCapacity = 2 * ushort.MaxValue;
    private static readonly UTF8Encoding StrictUtf8 = new(false, true);
    private static readonly uint[] CrcTable = BuildCrcTable();
    private readonly object _indexLock = new();
    private (IndexIdentity Identity, ZipIndex Index)? _recentIndex;

    static FastZipExtractor()
    {
        Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
    }

    public Task<FastZipVerifyResult> TryVerifyPasswordAsync(
        string archivePath, string? password, CodePageOption codePage, bool skipMacJunk, CancellationToken ct) =>
        TryVerifyPasswordAsync(archivePath, password, codePage, skipMacJunk, null, ct, null, null);

    public Task<FastZipVerifyResult> TryVerifyPasswordAsync(
        string archivePath, string? password, CodePageOption codePage, bool skipMacJunk,
        ArchiveTaskHandle? taskHandle, CancellationToken ct, ArchiveMetadata? listedArchive,
        IReadOnlyCollection<string>? targetEntryPaths = null) =>
        Task.Run(() =>
        {
            SmartExtractService.CheckCancellation(taskHandle, ct);
            if (!CanUseFastPath(codePage, listedArchive)) return FastZipVerifyResult.FallbackToSevenZip;

            using var archive = OpenArchive(archivePath);
            ArchiveEntryInfo? entry;
            LocalEntry local;
            try
            {
                var index = GetIndex(archive, codePage, taskHandle, ct, listedArchive);
                var directory = index.Directory;
                var entries = index.Entries;
                HashSet<string>? normalizedTargets = targetEntryPaths is { Count: > 0 }
                    ? new HashSet<string>(
                        targetEntryPaths.Select(p => p.Replace('\\', '/').Trim('/')),
                        StringComparer.OrdinalIgnoreCase)
                    : null;
                entry = entries.Where(e =>
                    {
                        if (e.IsDirectory || !e.IsEncrypted) return false;
                        if (normalizedTargets is not null)
                        {
                            var normalized = e.Name.Replace('\\', '/').Trim('/');
                            return normalizedTargets.Contains(normalized) || normalizedTargets.Contains(e.Name);
                        }
                        return !skipMacJunk || !SmartExtractService.IsMacJunk(e.Name);
                    })
                    .MinBy(e => (e.Size, e.CompressedSize));
                if (entry is null)
                {
                    if (normalizedTargets is not null) return FastZipVerifyResult.FallbackToSevenZip;
                    return listedArchive is null ? FastZipVerifyResult.Verified : FastZipVerifyResult.FallbackToSevenZip;
                }
                if (string.IsNullOrEmpty(password)) return FastZipVerifyResult.PasswordRequired;

                var scratch = ArrayPool<byte>.Shared.Rent(EntryFieldsCapacity);
                try { local = ReadLocalEntry(archive, directory, entry, scratch); }
                finally { ArrayPool<byte>.Shared.Return(scratch); }
            }
            catch (InvalidDataException)
            {
                return FastZipVerifyResult.FallbackToSevenZip;
            }

            byte[] passwordBytes = Encoding.UTF8.GetBytes(password);
            try
            {
                const long fullVerifyMaxBytes = 16L * 1024 * 1024;
                if (Math.Max(entry.CompressedSize, entry.Size) > fullVerifyMaxBytes)
                {
                    VerifyEncryptedHeaderFast(archive, entry, local, passwordBytes, taskHandle, ct);
                }
                else
                {
                    DecodeEntry(archive, entry, local, passwordBytes, Stream.Null, null, taskHandle, ct);
                }
                return FastZipVerifyResult.Verified;
            }
            catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.WrongPassword)
            {
                return FastZipVerifyResult.WrongPassword;
            }
            finally
            {
                CryptographicOperations.ZeroMemory(passwordBytes);
            }
        });

    private static void VerifyEncryptedHeaderFast(
        SafeFileHandle archive, ArchiveEntryInfo entry, LocalEntry local, byte[] password,
        ArchiveTaskHandle? taskHandle, CancellationToken ct)
    {
        SmartExtractService.CheckCancellation(taskHandle, ct);
        using var input = OpenEntryStream(archive, entry, local, password, taskHandle, ct);
        if (entry.Aes is not null)
        {
            // OpenEntryStream already verified PBKDF2 2-byte password verifier in constant time.
            return;
        }
        // For large ZipCrypto Deflate entries, also verify the first compressed chunk decompresses cleanly.
        if (entry.Method == 8)
        {
            const int probeSize = 64 * 1024;
            using var inflater = new DeflateStream(input, CompressionMode.Decompress, leaveOpen: true);
            var probe = ArrayPool<byte>.Shared.Rent(probeSize);
            try
            {
                SmartExtractService.CheckCancellation(taskHandle, ct);
                _ = inflater.Read(probe.AsSpan(0, probeSize));
            }
            catch (InvalidDataException)
            {
                throw ArchiveEngineException.WrongPassword();
            }
            finally
            {
                ArrayPool<byte>.Shared.Return(probe, clearArray: true);
            }
        }
    }

    internal static bool HasFastZipPreviewExtension(string archivePath)
    {
        var ext = Path.GetExtension(archivePath);
        return ext.Equals(".zip", StringComparison.OrdinalIgnoreCase)
            || ext.Equals(".cbz", StringComparison.OrdinalIgnoreCase)
            || ext.Equals(".jar", StringComparison.OrdinalIgnoreCase)
            || ext.Equals(".epub", StringComparison.OrdinalIgnoreCase)
            || ext.Equals(".apk", StringComparison.OrdinalIgnoreCase);
    }

    // Only publish a native listing when all fields can be represented like 7-Zip.
    private static string? ListingAttributes(byte system, uint bits, bool directory) => (system, bits, directory) switch
    {
        (0, 0, false) => "",
        (0, 0x01800000, false) => " 01800000",
        (0, 32, false) => "A",
        (0, 128, false) => "N",
        (0, 16, true) => "D",
        (3, 0x01800000, false) => "V 01800000 0rw-------",
        (3, 0x81a40000 or 0x81a48020, false) => " -rw-r--r--",
        (3, 0x81ed0000 or 0x81ed8020, false) => " -rwxr-xr-x",
        (3, 0x41ed0010 or 0x41ed8010, true) => "D drwxr-xr-x",
        (3, 0x41fd0010, true) => "D drwxrwxr-x",
        _ => null
    };

    internal List<ArchiveEntry>? TryList(ArchiveMetadata metadata, ArchiveTaskHandle handle)
    {
        try
        {
            using var file = OpenArchive(metadata.FilePath);
            if (!HasSignature(file, 0, LocalSignature)) return null;
            var index = GetIndex(file, CodePageOption.Auto, handle, default, metadata);
            if (!index.StartsAtFirstHeader || !index.Directory.Plain || index.Directory.Zip64 != metadata.IsZip64)
                return null;

            var result = new List<ArchiveEntry>(index.Entries.Count);
            foreach (var entry in index.Entries)
            {
                handle.CheckCancellation();
                var name = entry.Name;
                if (entry.IsEncrypted || entry.ListingAttributes is null || entry.LocalOffset >= (ulong)index.Directory.Start ||
                    (ulong)entry.CompressedSize > (ulong)index.Directory.Start - entry.LocalOffset ||
                    name.Contains('\\') || name.Contains("//", StringComparison.Ordinal) ||
                    name.AsSpan().IndexOfAnyInRange((char)0, (char)31) >= 0 || index.EntryPositions[name] < 0) return null;
                if (entry.IsDirectory)
                {
                    if (!name.EndsWith('/') || entry.Method != 0 || entry.CompressedSize != 0) return null;
                    name = name[..^1];
                    if (index.EntryPositions.ContainsKey(name)) return null;
                }
                DateTime? modified = entry.ListingTime ?? entry.ModifiedTime;
                if (modified is null && (entry.DosDate != 0 || entry.DosTime != 0))
                {
                    modified = ReadDosTime(entry.DosDate, entry.DosTime);
                    if (modified is null) return null;
                }
                DateTime? local = modified?.ToLocalTime();
                if (local is { } date)
                    local = new DateTime(date.Ticks - date.Ticks % TimeSpan.TicksPerSecond, DateTimeKind.Unspecified);
                var methodName = (entry.Method, entry.Flags & 6) switch
                {
                    (0, _) => "Store",
                    (_, 2) => "Deflate:Maximum",
                    (_, 4) => "Deflate:Fast",
                    (_, 6) => "Deflate:Fastest",
                    _ => "Deflate"
                };
                result.Add(new ArchiveEntry(name.Replace('/', '\\'), entry.IsDirectory, (ulong)entry.Size,
                    (ulong)entry.CompressedSize, local, false, crc: entry.IsDirectory ? null : entry.Crc.ToString("X8"),
                    method: methodName, attributes: entry.ListingAttributes));
            }
            return result;
        }
        catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.UnsupportedOperation) { return null; }
        catch (Exception ex) when (ex is IOException or InvalidDataException or UnauthorizedAccessException) { return null; }
    }

    internal bool TryExtractPreview(string archivePath, string entryPath, string destination,
        string? password, CodePageOption codePage, DetectedArchiveType? explicitType, ulong maxBytes, ArchiveTaskHandle handle)
    {
        if (explicitType is not (null or DetectedArchiveType.Zip) ||
            !HasFastZipPreviewExtension(archivePath) ||
            File.Exists(destination) || Directory.Exists(destination)) return false;

        bool created = false;
        bool succeeded = false;
        byte[] passwordBytes = Encoding.UTF8.GetBytes(password ?? string.Empty);
        try
        {
            using var archive = OpenArchive(archivePath);
            long length = RandomAccess.GetLength(archive);
            if (length < 22 || !HasSignature(archive, 0, LocalSignature)) return false;
            var metadata = new ArchiveMetadata(archivePath, "zip", (ulong)length, 0);
            var index = GetIndex(archive, codePage, handle, default, metadata);
            var normalizedEntryPath = entryPath.Replace('\\', '/');
            if (!index.StartsAtFirstHeader || !index.EntryPositions.TryGetValue(normalizedEntryPath, out var position) || position < 0)
                return false;
            var entry = index.Entries[position];
            if (entry.IsDirectory || (ulong)entry.Size > maxBytes) return false;
            if (entry.IsEncrypted && string.IsNullOrEmpty(password)) throw ArchiveEngineException.PasswordRequired();

            LocalEntry local;
            var scratch = ArrayPool<byte>.Shared.Rent(EntryFieldsCapacity);
            try { local = ReadLocalEntry(archive, index.Directory, entry, scratch); }
            finally { ArrayPool<byte>.Shared.Return(scratch); }
            handle.CheckCancellation();
            using (var output = CreateOutputFile(destination, entry.Size))
            {
                created = true;
                DecodeEntry(archive, entry, local, passwordBytes, output, null, handle, default);
            }
            succeeded = true;
            return true;
        }
        catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.UnsupportedOperation) { return false; }
        catch (Exception ex) when (ex is IOException or InvalidDataException) { return false; }
        finally
        {
            CryptographicOperations.ZeroMemory(passwordBytes);
            if (created && !succeeded) WindowsPathSanitizer.SafeDeleteFile(destination);
        }
    }

    public Task<bool> TryExtractSingleFileAsync(
        string archivePath, string entryPath, string destinationFile,
        string? password, CodePageOption codePage, ArchiveMetadata? listedArchive,
        bool propagateProvenance, ArchiveTaskHandle? taskHandle,
        Action<ArchiveTaskProgress>? onProgress, CancellationToken ct) =>
        Task.Run(() =>
        {
            SmartExtractService.CheckCancellation(taskHandle, ct);
            if (!CanUseFastPath(codePage, listedArchive)) return false;
            var longDest = WindowsPathSanitizer.ToLongPath(destinationFile);
            if (File.Exists(longDest) || Directory.Exists(longDest)) return false;

            using var archive = OpenArchive(archivePath);
            ArchiveEntryInfo? entry;
            LocalEntry local;
            try
            {
                var index = GetIndex(archive, codePage, taskHandle, ct, listedArchive);
                var normalized = entryPath.Replace('\\', '/').Trim('/');
                if (index.EntryPositions.TryGetValue(normalized, out var pos) && pos >= 0)
                {
                    entry = index.Entries[pos];
                }
                else
                {
                    var matches = index.Entries.Where(e =>
                        !e.IsDirectory && string.Equals(e.Name.Replace('\\', '/').Trim('/'), normalized, StringComparison.OrdinalIgnoreCase)).ToList();
                    entry = matches.Count == 1 ? matches[0] : null;
                }
                if (entry is null || entry.IsDirectory) return false;
                var scratch = ArrayPool<byte>.Shared.Rent(EntryFieldsCapacity);
                try { local = ReadLocalEntry(archive, index.Directory, entry, scratch); }
                finally { ArrayPool<byte>.Shared.Return(scratch); }
            }
            catch (InvalidDataException)
            {
                return false;
            }

            if (entry.IsEncrypted && string.IsNullOrEmpty(password))
                throw ArchiveEngineException.PasswordRequired();

            var progress = new ArchiveProgressReporter(L10n.S("正在解压"), (ulong)Math.Max(0, entry.Size), callback: onProgress);
            byte[] passwordBytes = Encoding.UTF8.GetBytes(password ?? string.Empty);
            bool created = false;
            bool succeeded = false;
            try
            {
                progress.Start();
                using (var output = CreateOutputFile(longDest, entry.Size))
                {
                    created = true;
                    DecodeEntry(archive, entry, local, passwordBytes, output, progress, taskHandle, ct);
                }
                TrySetModifiedTime(longDest, local.ModifiedTime, isDirectory: false);
                if (propagateProvenance)
                    DownloadProvenance.Propagate(archivePath, [destinationFile], taskHandle);
                progress.Finish();
                succeeded = true;
                return true;
            }
            catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.UnsupportedOperation)
            {
                return false;
            }
            catch (InvalidDataException)
            {
                return false;
            }
            finally
            {
                CryptographicOperations.ZeroMemory(passwordBytes);
                if (created && !succeeded) WindowsPathSanitizer.SafeDeleteFile(destinationFile);
            }
        });

    public Task<bool> TryExtractAllAsync(
        string archivePath, string destinationDirectory, string? password, CodePageOption codePage,
        bool skipMacJunk, ulong expectedBytes, ArchiveTaskHandle? taskHandle,
        Action<ArchiveTaskProgress>? onProgress, CancellationToken ct) =>
        TryExtractAllAsync(archivePath, destinationDirectory, password, codePage, skipMacJunk,
            expectedBytes, taskHandle, onProgress, ct, null);

    internal Task<bool> TryExtractAllAsync(
        string archivePath, string destinationDirectory, string? password, CodePageOption codePage,
        bool skipMacJunk, ulong expectedBytes, ArchiveTaskHandle? taskHandle,
        Action<ArchiveTaskProgress>? onProgress, CancellationToken ct, ArchiveMetadata? listedArchive) =>
        Task.Run(async () =>
        {
            SmartExtractService.CheckCancellation(taskHandle, ct);
            if (!CanUseFastPath(codePage, listedArchive)) return false;

            using var archive = OpenArchive(archivePath);
            string destination = Path.TrimEndingDirectorySeparator(
                Path.GetFullPath(WindowsPathSanitizer.StripLongPathPrefix(destinationDirectory)));
            List<ExtractionItem> items;
            Dictionary<string, DateTime?> directories;
            ulong totalBytes;
            try
            {
                var index = GetIndex(archive, codePage, taskHandle, ct, listedArchive);
                (items, directories, totalBytes) = PlanExtraction(
                    archive, index.Directory, index.Entries, destination, skipMacJunk, taskHandle, ct);
            }
            catch (InvalidDataException)
            {
                return false;
            }

            if (string.IsNullOrEmpty(password) && items.Any(item => item.Entry.IsEncrypted))
                throw ArchiveEngineException.PasswordRequired();

            var progress = new ArchiveProgressReporter(
                L10n.S("正在解压"), expectedBytes > 0 ? expectedBytes : totalBytes, callback: onProgress);
            var createdDirectories = new List<string>();
            var createdFiles = new ConcurrentBag<string>();
            byte[] passwordBytes = Encoding.UTF8.GetBytes(password ?? string.Empty);
            try
            {
                progress.Start();
                foreach (var path in directories.Keys.OrderBy(path => path.Length))
                {
                    SmartExtractService.CheckCancellation(taskHandle, ct);
                    CreateOutputDirectory(path, createdDirectories);
                }

                // Preserve archive locality for uniformly small files. Avoid batching large outliers.
                int batchSize = items.Count >= 1024 && items.TrueForAll(item => item.Entry.Size <= 128 * 1024) ? 16 : 1;
                if (batchSize == 1) items.Sort((a, b) => b.Entry.CompressedSize.CompareTo(a.Entry.CompressedSize));
                bool smallEntries = totalBytes / (ulong)Math.Max(items.Count, 1) <= 128 * 1024;
                int workerLimit = IsExternalDrive(archivePath) || IsExternalDrive(destination) ? 2 : (smallEntries ? 8 : 16);
                int workerCount = Math.Min(items.Count, Math.Min(Environment.ProcessorCount, workerLimit));
                using var workerCancellation = CancellationTokenSource.CreateLinkedTokenSource(ct);
                CancellationToken workerToken = workerCancellation.Token;
                ExceptionDispatchInfo? firstFailure = null;
                int nextItem = 0;
                var workers = new Task[workerCount];
                for (int i = 0; i < workers.Length; i++) workers[i] = Task.Run(ExtractItems);
                await Task.WhenAll(workers).ConfigureAwait(false);
                firstFailure?.Throw();

                void ExtractItems()
                {
                    try
                    {
                        while (!workerToken.IsCancellationRequested)
                        {
                            int start = Interlocked.Add(ref nextItem, batchSize) - batchSize;
                            if (start >= items.Count) return;
                            int end = Math.Min(items.Count, start + batchSize);
                            for (int index = start; index < end; index++)
                            {
                                SmartExtractService.CheckCancellation(taskHandle, workerToken);
                                var item = items[index];
                                var path = WindowsPathSanitizer.ToLongPath(item.Path);
                                using (var output = CreateOutputFile(path, item.Entry.Size))
                                {
                                    createdFiles.Add(path);
                                    DecodeEntry(archive, item.Entry, item.Local, passwordBytes, output, progress, taskHandle, workerToken);
                                }
                                TrySetModifiedTime(path, item.Local.ModifiedTime, isDirectory: false);
                            }
                        }
                    }
                    catch (Exception ex)
                    {
                        // Record the originating error before cancellation can stop the other workers.
                        if (Interlocked.CompareExchange(ref firstFailure, ExceptionDispatchInfo.Capture(ex), null) is null)
                            workerCancellation.Cancel();
                    }
                }

                foreach (var (path, timestamp) in directories.OrderByDescending(pair => pair.Key.Length))
                {
                    SmartExtractService.CheckCancellation(taskHandle, ct);
                    TrySetModifiedTime(WindowsPathSanitizer.ToLongPath(path), timestamp, isDirectory: true);
                }

                progress.Finish();
                return true;
            }
            catch
            {
                foreach (var path in createdFiles) WindowsPathSanitizer.SafeDeleteFile(path);
                for (int i = createdDirectories.Count - 1; i >= 0; i--)
                {
                    try { Directory.Delete(createdDirectories[i]); }
                    catch (IOException) { }
                    catch (UnauthorizedAccessException) { }
                }
                SmartExtractService.CheckCancellation(taskHandle, ct);
                throw;
            }
            finally
            {
                CryptographicOperations.ZeroMemory(passwordBytes);
            }
        });

    private static bool CanUseFastPath(CodePageOption codePage, ArchiveMetadata? listedArchive) =>
        listedArchive is null ||
        (!listedArchive.IsSplitVolume &&
         DetectedArchiveTypeExtensions.FromSevenZipType(listedArchive.ArchiveType) == DetectedArchiveType.Zip);

    private static bool IsExternalDrive(string path)
    {
        try
        {
            var full = Path.GetFullPath(WindowsPathSanitizer.StripLongPathPrefix(path));
            if (full.StartsWith(@"\\", StringComparison.Ordinal)) return true;
            var root = Path.GetPathRoot(full);
            return !string.IsNullOrEmpty(root) && new DriveInfo(root).DriveType is DriveType.Network or DriveType.Removable;
        }
        catch (Exception ex) when (ex is ArgumentException or IOException or UnauthorizedAccessException) { return false; }
    }

    private sealed record ArchiveEntryInfo(
        string Name, bool IsDirectory, ushort Flags, ushort Method, ushort DosTime, ushort DosDate,
        uint Crc, long Size, long CompressedSize, ulong LocalOffset, AesInfo? Aes, DateTime? ModifiedTime,
        string? ListingAttributes, DateTime? ListingTime, byte[]? RawNameBytes = null)
    {
        public bool IsEncrypted => (Flags & Encrypted) != 0;
    }

    private readonly record struct AesInfo(ushort Version, int KeyLength, ushort Method);
    private readonly record struct CentralDirectory(long Start, long Size, int Count, long BaseOffset, bool Plain, bool Zip64);
    private readonly record struct LocalEntry(
        long HeaderOffset, long DataOffset, long EndOffset, ushort DosTime, DateTime? ModifiedTime);
    private readonly record struct ExtractionItem(ArchiveEntryInfo Entry, LocalEntry Local, string Path);
    private sealed record ZipIndex(CentralDirectory Directory, List<ArchiveEntryInfo> Entries,
        Dictionary<string, int> EntryPositions, bool StartsAtFirstHeader);
    private readonly record struct IndexIdentity(ArchiveFileStamp File, ulong PhysicalSize, ulong PayloadOffset, CodePageOption CodePage);
    internal readonly record struct ArchiveFileStamp(ulong Volume, ulong IdLow, ulong IdHigh, long Size, long Written, long Changed);

    [StructLayout(LayoutKind.Sequential)]
    private record struct FileId(ulong Volume, ulong Low, ulong High);

    [StructLayout(LayoutKind.Sequential)]
    private record struct BasicFileInfo(long CreationTime, long LastAccessTime, long LastWriteTime, long ChangeTime, uint Attributes);

    [DllImport("kernel32.dll", EntryPoint = "GetFileInformationByHandleEx")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetFileId(SafeFileHandle file, int infoClass, out FileId info, uint size);

    [DllImport("kernel32.dll", EntryPoint = "GetFileInformationByHandleEx")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetBasicFileInfo(SafeFileHandle file, int infoClass, out BasicFileInfo info, uint size);

    internal static ArchiveFileStamp? GetArchiveStamp(string path)
    {
        if (!OperatingSystem.IsWindows()) return null;
        try
        {
            using var archive = OpenArchive(path);
            return GetArchiveStamp(archive);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return null; }
    }

    private static ArchiveFileStamp? GetArchiveStamp(SafeFileHandle archive)
    {
        const int fileBasicInfo = 0;
        const int fileIdInfo = 18;
        if (!OperatingSystem.IsWindows() ||
            !GetFileId(archive, fileIdInfo, out var id, (uint)Marshal.SizeOf<FileId>()) ||
            !GetBasicFileInfo(archive, fileBasicInfo, out var basic, (uint)Marshal.SizeOf<BasicFileInfo>())) return null;
        return new ArchiveFileStamp(id.Volume, id.Low, id.High, RandomAccess.GetLength(archive), basic.LastWriteTime, basic.ChangeTime);
    }

    private static IndexIdentity? GetIdentity(SafeFileHandle archive, ArchiveMetadata? metadata, CodePageOption codePage) =>
        GetArchiveStamp(archive) is { } stamp ? new(stamp, metadata?.PhysicalSize ?? 0, metadata?.PayloadOffset ?? 0, codePage) : null;

    private ZipIndex GetIndex(SafeFileHandle archive, CodePageOption codePage, ArchiveTaskHandle? handle, CancellationToken ct, ArchiveMetadata? metadata)
    {
        var identity = GetIdentity(archive, metadata, codePage);
        if (identity is { } observed)
        {
            lock (_indexLock)
            {
                if (_recentIndex is { } cached && cached.Identity == observed) return cached.Index;
            }
        }

        var index = ReadDirectory(archive, codePage, handle, ct, metadata);
        if (identity is { } current)
        {
            if (GetIdentity(archive, metadata, codePage) != current) throw new InvalidDataException("Archive changed while reading its index.");
            if (index.Entries.Count <= 200_000)
            {
                lock (_indexLock) _recentIndex = (current, index);
            }
        }
        return index;
    }

    private static SafeFileHandle OpenArchive(string path) =>
        File.OpenHandle(WindowsPathSanitizer.ToLongPath(path), FileMode.Open, FileAccess.Read,
            FileShare.ReadWrite | FileShare.Delete, FileOptions.RandomAccess);

    private static ZipIndex ReadDirectory(
        SafeFileHandle archive, CodePageOption codePage, ArchiveTaskHandle? taskHandle, CancellationToken ct, ArchiveMetadata? listedArchive)
    {
        var directory = FindDirectory(archive, taskHandle, ct, listedArchive);
        using var input = new BufferedStream(new EntryStream(archive, directory.Start, directory.Size), BufferSize);
        int capacity = Math.Min(200_000, directory.Count);
        var entries = new List<ArchiveEntryInfo>(capacity);
        var entryPositions = new Dictionary<string, int>(capacity, StringComparer.Ordinal);
        bool containsFirstHeader = false;
        Encoding? explicitLegacyEncoding = TryGetStrictCodePageEncoding(codePage);
        List<(int Index, byte[] RawBytes, bool IsDirFromAttr)>? pendingAutoLegacy = null;
        var scratch = ArrayPool<byte>.Shared.Rent(EntryFieldsCapacity);
        Span<byte> header = stackalloc byte[46];
        try
        {
            long remaining = directory.Size;
            for (int i = 0; i < directory.Count; i++)
            {
                SmartExtractService.CheckCancellation(taskHandle, ct);
                Require(remaining >= header.Length);
                input.ReadExactly(header);
                int nameLength = U16(header[28..]);
                int extraLength = U16(header[30..]);
                int commentLength = U16(header[32..]);
                int recordLength = header.Length + nameLength + extraLength + commentLength;
                Require(U32(header) == CentralSignature && nameLength > 0 && recordLength <= remaining);

                var fields = scratch.AsSpan(0, nameLength + extraLength);
                input.ReadExactly(fields);
                var entry = ParseCentralEntry(
                    header, fields[..nameLength], fields[nameLength..], directory.Zip64,
                    codePage, explicitLegacyEncoding, out var pendingRawName, out var isDirFromAttr);
                if (pendingRawName is not null)
                {
                    pendingAutoLegacy ??= [];
                    pendingAutoLegacy.Add((i, pendingRawName, isDirFromAttr));
                }
                else
                {
                    var normalizedName = entry.Name.Replace('\\', '/');
                    if (!entryPositions.TryAdd(normalizedName, i)) entryPositions[normalizedName] = -1;
                }
                containsFirstHeader |= entry.LocalOffset == 0;
                entries.Add(entry);
                if (commentLength > 0) input.ReadExactly(scratch.AsSpan(0, commentLength));
                remaining -= recordLength;
            }
            Require(remaining == 0);
            if (pendingAutoLegacy is { Count: > 0 })
            {
                var rawNames = new List<byte[]>(pendingAutoLegacy.Count);
                foreach (var item in pendingAutoLegacy) rawNames.Add(item.RawBytes);
                var resolvedEncoding = ResolveLegacyEncoding(rawNames, codePage);
                Require(resolvedEncoding is not null);
                foreach (var (idx, rawBytes, isDirFromAttr) in pendingAutoLegacy)
                {
                    var decodedName = DecodeWithEncoding(rawBytes, resolvedEncoding!);
                    var existing = entries[idx];
                    bool isDirectory = decodedName.EndsWith('/') || decodedName.EndsWith('\\') || isDirFromAttr;
                    if (!WindowsPathSanitizer.IsSafeArchiveRelativePath(decodedName, isDirectory))
                        throw SmartExtractService.UnsafePath(decodedName);
                    Require(!isDirectory || existing.Size == 0);
                    entries[idx] = existing with { Name = decodedName, IsDirectory = isDirectory };
                    var normalizedName = decodedName.Replace('\\', '/');
                    if (!entryPositions.TryAdd(normalizedName, idx)) entryPositions[normalizedName] = -1;
                }
            }
            return new ZipIndex(directory, entries, entryPositions, directory.BaseOffset == 0 && containsFirstHeader);
        }
        finally
        {
            ArrayPool<byte>.Shared.Return(scratch);
        }
    }

    private static CentralDirectory FindDirectory(
        SafeFileHandle archive, ArchiveTaskHandle? taskHandle, CancellationToken ct, ArchiveMetadata? listedArchive)
    {
        long length = RandomAccess.GetLength(archive);
        // Match PolyglotDetector's tail window, including modest trailing bytes.
        var bytes = new byte[(int)Math.Min(length, 70_000)];
        long tailStart = length - bytes.Length;
        ReadAt(archive, tailStart, bytes);
        for (int i = bytes.Length - 22; i >= 0; i--)
        {
            var end = bytes.AsSpan(i);
            if (U32(end) != EndSignature) continue;
            int recordLength = 22 + U16(end[20..]);
            if (recordLength > end.Length) continue;

            long anchor = tailStart + i;
            if (listedArchive is { PhysicalSize: > 0 })
            {
                // Absolute ZIP offsets include the prefix in Physical Size. Relative offsets
                // can report it separately. Use the archive selected by the 7-Zip listing.
                ulong archiveEnd = (ulong)(anchor + recordLength);
                if (archiveEnd != listedArchive.PhysicalSize &&
                    (archiveEnd < listedArchive.PayloadOffset ||
                     archiveEnd - listedArchive.PayloadOffset != listedArchive.PhysicalSize))
                    continue;
            }
            ushort disk = U16(end[4..]);
            ushort cdDisk = U16(end[6..]);
            ulong diskCount = U16(end[8..]);
            ulong count = U16(end[10..]);
            ulong size = U32(end[12..]);
            ulong offset = U32(end[16..]);
            if (disk is not (0 or ushort.MaxValue) || cdDisk is not (0 or ushort.MaxValue)) continue;

            long? zip64Base = null;
            if (i >= 20 && U32(bytes.AsSpan(i - 20)) == Zip64LocatorSignature)
            {
                var locator = bytes.AsSpan(i - 20, 20);
                if (U32(locator[4..]) != 0 || U32(locator[16..]) != 1) continue;
                ulong declaredZip64 = U64(locator[8..]);
                var zip64 = FindZip64End(archive, anchor - 20, declaredZip64, taskHandle, ct);
                if (zip64 is null) continue;
                var z = zip64.Value;
                if ((diskCount != ushort.MaxValue && diskCount != z.Count) ||
                    (count != ushort.MaxValue && count != z.Count) ||
                    (size != uint.MaxValue && size != z.Size) ||
                    (offset != uint.MaxValue && offset != z.Offset))
                    continue;

                anchor = z.Position;
                zip64Base = anchor - (long)declaredZip64;
                diskCount = count = z.Count;
                size = z.Size;
                offset = z.Offset;
            }
            else if (disk != 0 || cdDisk != 0)
            {
                continue;
            }

            if (diskCount != count || count > int.MaxValue || size > (ulong)anchor ||
                count > size / 46 || (count == 0 && size != 0)) continue;
            long actualCdPos = anchor - (long)size;
            if (offset > (ulong)actualCdPos) continue;
            long baseOffset = actualCdPos - (long)offset;
            if (zip64Base is not null && zip64Base != baseOffset) continue;
            if (count > 0 && !HasSignature(archive, actualCdPos, CentralSignature)) continue;
            return new CentralDirectory(actualCdPos, (long)size, (int)count, baseOffset,
                recordLength == 22 && disk == 0 && cdDisk == 0, zip64Base.HasValue);
        }
        throw new InvalidDataException("ZIP central directory not found.");
    }

    private readonly record struct Zip64End(long Position, ulong Count, ulong Size, ulong Offset);

    private static Zip64End? FindZip64End(
        SafeFileHandle archive, long locatorPosition, ulong offset, ArchiveTaskHandle? taskHandle, CancellationToken ct)
    {
        long latest = locatorPosition - 56;
        if (latest < 0 || offset > (ulong)latest) return null;

        // Check the declared position and the common 56-byte record before scanning
        // for an extensible record whose physical position was shifted by a prefix.
        long earliest = (long)offset;
        var found = TryReadZip64End(archive, latest, locatorPosition);
        if (found is not null || latest == earliest) return found;
        found = TryReadZip64End(archive, earliest, locatorPosition);
        if (found is not null) return found;

        var buffer = ArrayPool<byte>.Shared.Rent(BufferSize);
        try
        {
            const long maxBackwardScanBytes = 65_536;
            long scanFloor = Math.Max(earliest + 1, latest - maxBackwardScanBytes);
            long lastCandidate = latest - 1;
            while (lastCandidate >= scanFloor)
            {
                SmartExtractService.CheckCancellation(taskHandle, ct);
                long firstCandidate = Math.Max(scanFloor, lastCandidate - (BufferSize - 4));
                var chunk = buffer.AsSpan(0, (int)(lastCandidate - firstCandidate) + 4);
                ReadAt(archive, firstCandidate, chunk);
                for (int i = chunk.Length - 4; i >= 0; i--)
                {
                    if (U32(chunk[i..]) != Zip64EndSignature) continue;
                    found = TryReadZip64End(archive, firstCandidate + i, locatorPosition);
                    if (found is not null) return found;
                }
                lastCandidate = firstCandidate - 1;
            }
            return null;
        }
        finally
        {
            ArrayPool<byte>.Shared.Return(buffer);
        }
    }

    private static Zip64End? TryReadZip64End(SafeFileHandle archive, long position, long locator)
    {
        Span<byte> record = stackalloc byte[56];
        ReadAt(archive, position, record);
        if (U32(record) != Zip64EndSignature || U64(record[4..]) != (ulong)(locator - position - 12) ||
            U32(record[16..]) != 0 || U32(record[20..]) != 0 || U64(record[24..]) != U64(record[32..]))
            return null;
        return new Zip64End(position, U64(record[32..]), U64(record[40..]), U64(record[48..]));
    }

    private static ArchiveEntryInfo ParseCentralEntry(
        ReadOnlySpan<byte> header, ReadOnlySpan<byte> nameBytes, ReadOnlySpan<byte> extras, bool isZip64,
        CodePageOption codePage, Encoding? explicitLegacyEncoding,
        out byte[]? pendingAutoLegacyBytes, out bool isDirFromAttr)
    {
        pendingAutoLegacyBytes = null;
        ushort flags = U16(header[8..]);
        ushort method = U16(header[10..]);
        // Deflate tuning bits, data descriptor, encryption and UTF-8 are understood.
        // This excludes strong encryption, patched data and masked local headers.
        Require((flags & ~(Encrypted | 6 | DataDescriptor | Utf8Name)) == 0);
        ushort dosTime = U16(header[12..]);
        ushort dosDate = U16(header[14..]);
        uint crc = U32(header[16..]);
        ulong compressedSize = U32(header[20..]);
        ulong size = U32(header[24..]);
        ulong localOffset = U32(header[42..]);
        uint disk = U16(header[34..]);

        var zip64 = FindExtra(extras, 0x0001);
        if (size == uint.MaxValue) size = TakeUInt64(ref zip64);
        if (compressedSize == uint.MaxValue) compressedSize = TakeUInt64(ref zip64);
        if (localOffset == uint.MaxValue) localOffset = TakeUInt64(ref zip64);
        if (disk == ushort.MaxValue)
        {
            Require(zip64.Length >= 4);
            disk = U32(zip64);
        }
        Require(disk == 0 && size <= long.MaxValue && compressedSize <= long.MaxValue);

        var aes = ParseAes(FindExtra(extras, 0x9901), method, flags);
        ushort actualMethod = aes?.Method ?? method;
        Require(actualMethod is 0 or 8);
        int overhead = aes is { } encryption ? encryption.KeyLength / 2 + 12 : (flags & Encrypted) != 0 ? 12 : 0;
        Require(compressedSize >= (ulong)overhead);
        ulong dataSize = compressedSize - (ulong)overhead;
        Require(actualMethod == 0 ? dataSize == size : dataSize >= 2);

        uint attributes = U32(header[38..]);
        uint unixType = attributes >> 16 & 0xF000;
        Require(unixType is 0 or 0x4000 or 0x8000 && (attributes & (uint)FileAttributes.ReparsePoint) == 0);
        isDirFromAttr = unixType == 0x4000 || (attributes & 0x10) != 0;
        string name;
        byte[]? rawNameBytes = null;
        bool hasLegacyName = false;
        if ((flags & Utf8Name) == 0)
        {
            var unicodePath = FindExtra(extras, 0x7075);
            if (!unicodePath.IsEmpty)
            {
                // Info-ZIP Unicode Path Extra Field: [version(1)][nameCRC32(4)][utf8Name(...)]
                Require(codePage is CodePageOption.Auto or CodePageOption.Utf8);
                Require(unicodePath.Length > 5 && unicodePath[0] == 1);
                uint expectedCrc = U32(unicodePath[1..]);
                uint actualCrc = ~UpdateCrc(uint.MaxValue, nameBytes);
                Require(actualCrc == expectedCrc);
                name = DecodeName(unicodePath[5..]);
                Require(name.Length > 0);
                rawNameBytes = nameBytes.ToArray();
            }
            else if (nameBytes.IndexOfAnyInRange((byte)0x80, byte.MaxValue) >= 0)
            {
                hasLegacyName = true;
                rawNameBytes = nameBytes.ToArray();
                if (explicitLegacyEncoding is not null)
                {
                    name = DecodeWithEncoding(nameBytes, explicitLegacyEncoding);
                    Require(name.Length > 0);
                }
                else
                {
                    name = string.Empty;
                    pendingAutoLegacyBytes = rawNameBytes;
                }
            }
            else
            {
                name = DecodeName(nameBytes);
            }
        }
        else
        {
            name = DecodeName(nameBytes);
        }
        bool isDirectory = isDirFromAttr || (pendingAutoLegacyBytes is null && (name.EndsWith('/') || name.EndsWith('\\')));
        if (pendingAutoLegacyBytes is null)
        {
            if (!WindowsPathSanitizer.IsSafeArchiveRelativePath(name, isDirectory))
                throw SmartExtractService.UnsafePath(name);
            Require(!isDirectory || size == 0);
        }
        var modifiedTime = ReadModifiedTime(extras);
        string? listingAttributes = hasLegacyName ? null : ListingAttributes(header[5], attributes, isDirectory);
        DateTime? listingTime = null;
        bool seenNtfs = false;
        bool seenUt = false;
        if (U16(header[32..]) != 0 || U16(header[34..]) != 0) listingAttributes = null;
        while (!extras.IsEmpty && listingAttributes != null)
        {
            if (extras.Length < 4 || U16(extras[2..]) > extras.Length - 4) { listingAttributes = null; break; }
            ushort id = U16(extras);
            var field = extras.Slice(4, U16(extras[2..]));
            if (id == 0x000a && !seenNtfs && field.Length == 32 && U16(field[4..]) == 1 && U16(field[6..]) == 24)
            {
                seenNtfs = true;
                ulong ticks = U64(field[8..]);
                if (ticks == 0 || ticks > 2_650_467_743_999_999_999UL) listingAttributes = null;
                else
                {
                    try { listingTime = DateTime.FromFileTimeUtc(checked((long)ticks)); }
                    catch (Exception ex) when (ex is ArgumentOutOfRangeException or OverflowException) { listingAttributes = null; }
                }
            }
            else if (id == 0x5455)
            {
                if (seenUt || field.Length < 1 || ((field[0] & 1) != 0 && (field.Length < 5 || U32(field[1..]) >= 0x8000_0000U)))
                    listingAttributes = null;
                seenUt = true;
            }
            else if (!(id == 1 && isZip64)) listingAttributes = null;
            extras = extras[(4 + field.Length)..];
        }
        return new ArchiveEntryInfo(name, isDirectory, flags, method, dosTime, dosDate, crc, (long)size, (long)compressedSize,
            localOffset, aes, modifiedTime, listingAttributes, listingTime, rawNameBytes);
    }

    private static LocalEntry ReadLocalEntry(
        SafeFileHandle archive, CentralDirectory directory, ArchiveEntryInfo entry, Span<byte> scratch)
    {
        Require(entry.LocalOffset <= (ulong)(directory.Start - directory.BaseOffset));
        long position = directory.BaseOffset + (long)entry.LocalOffset;
        Span<byte> header = stackalloc byte[30];
        Require(directory.Start - position >= header.Length);
        ReadAt(archive, position, header);
        Require(U32(header) == LocalSignature && U16(header[6..]) == entry.Flags && U16(header[8..]) == entry.Method);
        int nameLength = U16(header[26..]);
        int extraLength = U16(header[28..]);
        long dataOffset = position + header.Length;
        Require(nameLength > 0 && nameLength + extraLength <= directory.Start - dataOffset);
        var fields = scratch[..(nameLength + extraLength)];
        ReadAt(archive, dataOffset, fields);
        dataOffset += fields.Length;
        Require(entry.CompressedSize <= directory.Start - dataOffset);
        if (entry.RawNameBytes is { } expectedRawName)
        {
            Require(fields[..nameLength].SequenceEqual(expectedRawName));
        }
        else
        {
            Require(string.Equals(DecodeName(fields[..nameLength]), entry.Name, StringComparison.Ordinal));
        }
        var extras = fields[nameLength..];
        if ((entry.Flags & Utf8Name) == 0)
        {
            var localUnicodePath = FindExtra(extras, 0x7075);
            if (!localUnicodePath.IsEmpty)
            {
                Require(localUnicodePath.Length > 5 && localUnicodePath[0] == 1);
                Require(~UpdateCrc(uint.MaxValue, fields[..nameLength]) == U32(localUnicodePath[1..]));
                Require(string.Equals(DecodeName(localUnicodePath[5..]), entry.Name, StringComparison.Ordinal));
            }
        }
        var zip64 = FindExtra(extras, 0x0001);
        Require(ParseAes(FindExtra(extras, 0x9901), entry.Method, entry.Flags) == entry.Aes);
        long end = dataOffset + entry.CompressedSize;
        if ((entry.Flags & DataDescriptor) == 0)
        {
            ulong size = U32(header[22..]);
            ulong packed = U32(header[18..]);
            if (size == uint.MaxValue) size = TakeUInt64(ref zip64);
            if (packed == uint.MaxValue) packed = TakeUInt64(ref zip64);
            Require(size == (ulong)entry.Size && packed == (ulong)entry.CompressedSize && U32(header[14..]) == entry.Crc);
        }
        else
        {
            end += ReadDescriptorLength(archive, end, directory.Start, entry, preferZip64: !zip64.IsEmpty);
        }
        return new LocalEntry(position, dataOffset, end, U16(header[10..]),
            entry.ModifiedTime ?? ReadModifiedTime(extras) ?? ReadDosTime(entry.DosDate, entry.DosTime));
    }

    private static int ReadDescriptorLength(
        SafeFileHandle archive, long start, long directoryStart, ArchiveEntryInfo entry, bool preferZip64)
    {
        const uint descriptorSignature = 0x08074B50;
        Span<byte> scratch = stackalloc byte[24];
        var descriptor = scratch[..(int)Math.Min(scratch.Length, directoryStart - start)];
        Require(descriptor.Length >= 12);
        ReadAt(archive, start, descriptor);

        int prefix = U32(descriptor) == descriptorSignature ? 4 : 0;
        for (; prefix >= 0; prefix -= 4)
        {
            var data = descriptor[prefix..];
            if (U32(data) != entry.Crc) continue;
            bool sizes32 = data.Length >= 12 &&
                U32(data[4..]) == (ulong)entry.CompressedSize && U32(data[8..]) == (ulong)entry.Size;
            bool sizes64 = data.Length >= 20 &&
                U64(data[4..]) == (ulong)entry.CompressedSize && U64(data[12..]) == (ulong)entry.Size;
            if (sizes64 && (preferZip64 || !sizes32)) return prefix + 20;
            if (sizes32) return prefix + 12;
        }
        throw new InvalidDataException("Invalid ZIP data descriptor.");
    }

    private static (List<ExtractionItem> Files, Dictionary<string, DateTime?> Directories, ulong TotalBytes) PlanExtraction(
        SafeFileHandle archive, CentralDirectory directory, List<ArchiveEntryInfo> entries, string destination,
        bool skipMacJunk, ArchiveTaskHandle? taskHandle, CancellationToken ct)
    {
        var directories = new Dictionary<string, DateTime?>(StringComparer.OrdinalIgnoreCase) { [destination] = null };
        var explicitPaths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var files = new List<ExtractionItem>();
        var ranges = new List<(long Start, long End)>(entries.Count);
        ulong totalBytes = 0;
        string prefix = Path.EndsInDirectorySeparator(destination) ? destination : destination + Path.DirectorySeparatorChar;
        var scratch = ArrayPool<byte>.Shared.Rent(EntryFieldsCapacity);
        try
        {
            foreach (var entry in entries)
            {
                SmartExtractService.CheckCancellation(taskHandle, ct);
                var local = ReadLocalEntry(archive, directory, entry, scratch);
                ranges.Add((local.HeaderOffset, local.EndOffset));
                if (skipMacJunk && SmartExtractService.IsMacJunk(entry.Name)) continue;

                var relative = WindowsPathSanitizer.SanitizeRelativePath(entry.Name);
                if (relative.Length == 0) continue; // A directory entry for "." names the extraction root.
                string path = Path.GetFullPath(Path.Combine(destination, relative));
                if (!path.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
                    throw SmartExtractService.UnsafePath(entry.Name);

                Require(explicitPaths.Add(path));
                var parent = Path.GetDirectoryName(path)!;
                while (directories.TryAdd(parent, null)) parent = Path.GetDirectoryName(parent)!;
                if (entry.IsDirectory)
                {
                    directories[path] = local.ModifiedTime;
                    continue;
                }
                files.Add(new ExtractionItem(entry, local, path));
                totalBytes = ulong.MaxValue - totalBytes < (ulong)entry.Size ? ulong.MaxValue : totalBytes + (ulong)entry.Size;
            }
        }
        finally
        {
            ArrayPool<byte>.Shared.Return(scratch);
        }

        long previousEnd = directory.BaseOffset;
        ranges.Sort((left, right) => left.Start.CompareTo(right.Start));
        foreach (var range in ranges)
        {
            Require(range.Start >= previousEnd);
            previousEnd = range.End;
        }
        Require(!files.Any(file => directories.ContainsKey(file.Path)));
        return (files, directories, totalBytes);
    }

    private static void CreateOutputDirectory(string path, List<string> createdDirectories)
    {
        var longPath = WindowsPathSanitizer.ToLongPath(path);
        bool existed = Directory.Exists(longPath);
        // A dangling reparse point may report false from Directory.Exists.
        try
        {
            if ((File.GetAttributes(longPath) & FileAttributes.ReparsePoint) != 0)
                throw SmartExtractService.UnsafePath(path);
        }
        catch (FileNotFoundException) { }
        catch (DirectoryNotFoundException) { }
        if (!existed)
        {
            Directory.CreateDirectory(longPath);
            createdDirectories.Add(longPath);
        }
    }

    private static FileStream CreateOutputFile(string path, long size)
    {
        var options = new FileStreamOptions
        {
            Mode = FileMode.CreateNew,
            Access = FileAccess.Write,
            Share = FileShare.None,
            BufferSize = 0,
            PreallocationSize = size
        };
        try { return new FileStream(path, options); }
        catch (IOException ex) when (size > 0 && ex.HResult is
            unchecked((int)0x80070070) or // ERROR_DISK_FULL
            unchecked((int)0x800700DF) or // ERROR_FILE_TOO_LARGE
            unchecked((int)0x80070057))   // ERROR_INVALID_PARAMETER
        {
            // On these preallocation errors the runtime closes and deletes its new file.
            // CreateNew also protects a file that appears before the retry.
            options.PreallocationSize = 0;
            return new FileStream(path, options);
        }
    }

    private static DateTime? ReadModifiedTime(ReadOnlySpan<byte> extras)
    {
        var timestamp = FindExtra(extras, 0x5455);
        if (timestamp.Length < 5 || (timestamp[0] & 1) == 0) return null;
        return DateTimeOffset.FromUnixTimeSeconds(BinaryPrimitives.ReadInt32LittleEndian(timestamp[1..])).UtcDateTime;
    }

    private static DateTime? ReadDosTime(ushort date, ushort time)
    {
        if (date == 0) return null;
        try
        {
            return new DateTime(1980 + (date >> 9), (date >> 5) & 15, date & 31,
                time >> 11, (time >> 5) & 63, (time & 31) * 2, DateTimeKind.Local).ToUniversalTime();
        }
        catch (ArgumentOutOfRangeException) { return null; }
    }

    private static void TrySetModifiedTime(string path, DateTime? time, bool isDirectory)
    {
        if (time is not { } modified) return;
        try
        {
            if (isDirectory) Directory.SetLastWriteTimeUtc(path, modified);
            else File.SetLastWriteTimeUtc(path, modified);
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
        catch (ArgumentOutOfRangeException) { }
    }

    private static AesInfo? ParseAes(ReadOnlySpan<byte> extra, ushort method, ushort flags)
    {
        if (method != 99)
        {
            Require(extra.IsEmpty);
            return null;
        }
        Require((flags & Encrypted) != 0 && extra.Length == 7 && extra[2] == 'A' && extra[3] == 'E');
        ushort version = U16(extra);
        int strength = extra[4];
        Require(version is 1 or 2 && strength is >= 1 and <= 3);
        return new AesInfo(version, 8 + 8 * strength, U16(extra[5..]));
    }

    private static ReadOnlySpan<byte> FindExtra(ReadOnlySpan<byte> fields, ushort id)
    {
        ReadOnlySpan<byte> found = default;
        bool seen = false;
        while (!fields.IsEmpty)
        {
            Require(fields.Length >= 4);
            ushort fieldId = U16(fields);
            int size = U16(fields[2..]);
            fields = fields[4..];
            Require(size <= fields.Length);
            if (fieldId == id)
            {
                Require(!seen);
                found = fields[..size];
                seen = true;
            }
            fields = fields[size..];
        }
        return found;
    }

    private static ulong TakeUInt64(ref ReadOnlySpan<byte> field)
    {
        Require(field.Length >= 8);
        ulong value = U64(field);
        field = field[8..];
        return value;
    }

    private static string DecodeName(ReadOnlySpan<byte> bytes)
    {
        try { return StrictUtf8.GetString(bytes); }
        catch (DecoderFallbackException ex) { throw new InvalidDataException("Invalid ZIP filename encoding.", ex); }
    }

    private static string DecodeWithEncoding(ReadOnlySpan<byte> bytes, Encoding encoding)
    {
        try { return encoding.GetString(bytes); }
        catch (DecoderFallbackException ex) { throw new InvalidDataException("Invalid ZIP filename encoding.", ex); }
    }

    private static Encoding? TryGetStrictCodePageEncoding(CodePageOption option) => option switch
    {
        CodePageOption.Utf8 => StrictUtf8,
        CodePageOption.Gbk => Encoding.GetEncoding(936, EncoderFallback.ExceptionFallback, DecoderFallback.ExceptionFallback),
        CodePageOption.ShiftJis => Encoding.GetEncoding(932, EncoderFallback.ExceptionFallback, DecoderFallback.ExceptionFallback),
        CodePageOption.Big5 => Encoding.GetEncoding(950, EncoderFallback.ExceptionFallback, DecoderFallback.ExceptionFallback),
        CodePageOption.EucKr => Encoding.GetEncoding(949, EncoderFallback.ExceptionFallback, DecoderFallback.ExceptionFallback),
        _ => null
    };

    private static bool IsValidStrictUtf8(byte[] data)
    {
        try
        {
            var decoded = StrictUtf8.GetString(data);
            foreach (var rune in decoded.EnumerateRunes())
            {
                int v = rune.Value;
                if (v == 0xFFFD || (v >= 0xEF80 && v <= 0xEFFF)) return false;
            }
            return true;
        }
        catch (DecoderFallbackException)
        {
            return false;
        }
    }

    private static Encoding? ResolveLegacyEncoding(List<byte[]> rawNames, CodePageOption requested)
    {
        if (TryGetStrictCodePageEncoding(requested) is { } explicitEncoding)
            return explicitEncoding;

        bool allUtf8 = true;
        foreach (var raw in rawNames)
        {
            if (!IsValidStrictUtf8(raw))
            {
                allUtf8 = false;
                break;
            }
        }
        if (allUtf8) return StrictUtf8;

        string preferredLang = CultureInfo.CurrentUICulture.Name.ToLowerInvariant();
        CodePageOption[] candidates = [CodePageOption.Gbk, CodePageOption.ShiftJis, CodePageOption.Big5, CodePageOption.EucKr];
        Encoding? bestEncoding = null;
        int bestScore = int.MinValue;

        foreach (var option in candidates)
        {
            var encoding = TryGetStrictCodePageEncoding(option);
            if (encoding is null) continue;
            int score = 0;
            bool allDecoded = true;
            foreach (var raw in rawNames)
            {
                string decoded;
                try { decoded = encoding.GetString(raw); }
                catch (DecoderFallbackException)
                {
                    allDecoded = false;
                    break;
                }
                score += ScoreDecodedFilename(decoded, option, preferredLang);
            }
            if (allDecoded)
            {
                if (preferredLang.StartsWith("ko", StringComparison.Ordinal) && option == CodePageOption.EucKr)
                    score += 4;
                else if (preferredLang.StartsWith("ja", StringComparison.Ordinal) && option == CodePageOption.ShiftJis)
                    score += 4;
                else if ((preferredLang.StartsWith("zh-hant", StringComparison.Ordinal) ||
                          preferredLang.StartsWith("zh-tw", StringComparison.Ordinal) ||
                          preferredLang.StartsWith("zh-hk", StringComparison.Ordinal)) && option == CodePageOption.Big5)
                    score += 4;
                else if (option == CodePageOption.Gbk)
                    score += 2;

                if (score > bestScore)
                {
                    bestScore = score;
                    bestEncoding = encoding;
                }
            }
        }
        return bestEncoding;
    }

    private static int ScoreDecodedFilename(string text, CodePageOption option, string preferredLanguage)
    {
        bool isKoreanLocale = preferredLanguage.StartsWith("ko", StringComparison.Ordinal);
        int score = 0;
        foreach (var rune in text.EnumerateRunes())
        {
            int v = rune.Value;
            if (v == 0xFFFD || v < 0x20 || (v >= 0x7F && v <= 0x9F))
                score -= 50;
            else if (v < 0x80)
                continue;
            else if (v is >= 0x3040 and <= 0x30FF)
                score += option == CodePageOption.ShiftJis ? 7 : 1;
            else if (v is (>= 0xAC00 and <= 0xD7AF) or (>= 0x3130 and <= 0x318F))
                score += option == CodePageOption.EucKr ? (isKoreanLocale ? 6 : 2) : 0;
            else if (v is >= 0x4E00 and <= 0x9FFF)
                score += 4;
            else if (v is (>= 0x3000 and <= 0x303F) or (>= 0xFF01 and <= 0xFF60))
                score += 2;
            else if (v is >= 0xFF61 and <= 0xFF9F)
                score -= 4;
            else if (v is (>= 0x2500 and <= 0x257F) or (>= 0x00A0 and <= 0x02FF))
                score -= 3;
            else
                score -= 2;
        }
        return score;
    }

    private static void DecodeEntry(
        SafeFileHandle archive, ArchiveEntryInfo entry, LocalEntry local, byte[] password, Stream output,
        ArchiveProgressReporter? progress, ArchiveTaskHandle? taskHandle, CancellationToken ct)
    {
        using var input = OpenEntryStream(archive, entry, local, password, taskHandle, ct);
        ushort method = entry.Aes?.Method ?? entry.Method;
        using var inflater = method == 8 ? new DeflateStream(input, CompressionMode.Decompress, leaveOpen: true) : null;
        Stream source = inflater is null ? input : inflater;
        bool checkCrc = entry.Aes?.Version != 2;
        uint crc = uint.MaxValue;
        long remaining = entry.Size;
        var buffer = ArrayPool<byte>.Shared.Rent(BufferSize);
        try
        {
            while (true)
            {
                SmartExtractService.CheckCancellation(taskHandle, ct);
                int count;
                try { count = source.Read(buffer.AsSpan(0, BufferSize)); }
                catch (InvalidDataException) { throw EntryIntegrityError(entry); }
                if (count == 0) break;
                if (count > remaining) throw EntryIntegrityError(entry);

                if (checkCrc) crc = UpdateCrc(crc, buffer.AsSpan(0, count));
                output.Write(buffer.AsSpan(0, count));
                remaining -= count;
                progress?.AddBytes(count, entry.Name);
            }

            if (entry.Aes is not null)
            {
                // DeflateStream may stop at the final block before consuming every
                // ciphertext byte. WinZip authenticates the entire packed payload.
                while (input.RemainingData > 0)
                {
                    SmartExtractService.CheckCancellation(taskHandle, ct);
                    input.ReadExactly(buffer.AsSpan(0, (int)Math.Min(BufferSize, input.RemainingData)));
                }
                input.VerifyAuthentication();
            }
            if (remaining != 0 || (checkCrc && ~crc != entry.Crc)) throw EntryIntegrityError(entry);
        }
        finally
        {
            ArrayPool<byte>.Shared.Return(buffer, clearArray: entry.IsEncrypted);
        }
    }

    private static EntryStream OpenEntryStream(SafeFileHandle archive, ArchiveEntryInfo entry, LocalEntry local, byte[] password,
        ArchiveTaskHandle? taskHandle, CancellationToken ct)
    {
        long offset = local.DataOffset;
        long count = entry.CompressedSize;
        if (entry.Aes is { } aes)
        {
            int saltLength = aes.KeyLength / 2;
            Span<byte> prefix = stackalloc byte[saltLength + 2];
            ReadAt(archive, offset, prefix);
            var decryptor = new AesPayload(aes.KeyLength, password, prefix[..saltLength], prefix[saltLength..]);
            return new EntryStream(archive, offset + prefix.Length, count - prefix.Length - 10,
                deflated: aes.Method == 8, aes: decryptor, taskHandle: taskHandle, ct: ct);
        }
        if (entry.IsEncrypted)
        {
            Span<byte> header = stackalloc byte[12];
            ReadAt(archive, offset, header);
            var decryptor = new ZipCrypto(password);
            decryptor.Decrypt(header);
            byte check = (entry.Flags & DataDescriptor) != 0 ? (byte)(local.DosTime >> 8) : (byte)(entry.Crc >> 24);
            if (header[^1] != check) throw ArchiveEngineException.WrongPassword();
            return new EntryStream(archive, offset + header.Length, count - header.Length,
                deflated: entry.Method == 8, zipCrypto: decryptor, taskHandle: taskHandle, ct: ct);
        }
        return new EntryStream(archive, offset, count, deflated: entry.Method == 8, taskHandle: taskHandle, ct: ct);
    }

    private static Exception EntryIntegrityError(ArchiveEntryInfo entry) => entry.IsEncrypted
        ? ArchiveEngineException.WrongPassword()
        : ArchiveEngineException.CommandFailed(2, $"{L10n.S("校验失败")}: {entry.Name}");

    // Independent bounded cursors allow parallel reads from the same archive handle.
    private sealed class EntryStream(
        SafeFileHandle archive, long offset, long remaining, bool deflated = false,
        ZipCrypto? zipCrypto = null, AesPayload? aes = null,
        ArchiveTaskHandle? taskHandle = null, CancellationToken ct = default) : Stream
    {
        private byte[]? _readAhead;
        private int _readAheadStart;
        private int _readAheadEnd;

        // The on-disk cursor advances on refill, even while plaintext remains buffered.
        public long RemainingData => remaining + (_readAheadEnd - _readAheadStart);
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override long Seek(long value, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int start, int count) => throw new NotSupportedException();
        public override int Read(byte[] buffer, int start, int count) => Read(buffer.AsSpan(start, count));

        public override int Read(Span<byte> buffer)
        {
            if (buffer.IsEmpty) return 0;
            if (!deflated) return ReadPayload(buffer);

            if (_readAheadStart == _readAheadEnd)
            {
                // DeflateStream asks for more input when it has yet to reach the final block.
                if (remaining == 0) throw new InvalidDataException("Truncated ZIP deflate stream.");
                SmartExtractService.CheckCancellation(taskHandle, ct);
                if (remaining <= buffer.Length || buffer.Length >= BufferSize) return ReadPayload(buffer);

                _readAhead ??= ArrayPool<byte>.Shared.Rent(BufferSize);
                _readAheadEnd = ReadPayload(_readAhead.AsSpan(0, BufferSize));
                _readAheadStart = 0;
            }

            int count = Math.Min(buffer.Length, _readAheadEnd - _readAheadStart);
            _readAhead.AsSpan(_readAheadStart, count).CopyTo(buffer);
            _readAheadStart += count;
            return count;
        }

        private int ReadPayload(Span<byte> buffer)
        {
            int count = (int)Math.Min(buffer.Length, remaining);
            if (count == 0) return 0;
            if (aes is not null)
            {
                count = Math.Min(count, BufferSize);
                aes.Read(archive, offset, buffer[..count]);
            }
            else
            {
                ReadAt(archive, offset, buffer[..count]);
                zipCrypto?.Decrypt(buffer[..count]);
            }
            offset += count;
            remaining -= count;
            return count;
        }

        public void VerifyAuthentication()
        {
            if (aes is null) return;
            Span<byte> authentication = stackalloc byte[10];
            ReadAt(archive, offset, authentication);
            aes.VerifyAuthentication(authentication);
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                if (_readAhead is { } buffer)
                {
                    _readAhead = null;
                    ArrayPool<byte>.Shared.Return(buffer, clearArray: zipCrypto is not null || aes is not null);
                }
                aes?.Dispose();
            }
            base.Dispose(disposing);
        }
    }

    private sealed class ZipCrypto
    {
        private uint _key0 = 0x12345678;
        private uint _key1 = 0x23456789;
        private uint _key2 = 0x34567890;

        public ZipCrypto(ReadOnlySpan<byte> password)
        {
            ref uint table = ref MemoryMarshal.GetArrayDataReference(CrcTable);
            foreach (byte value in password) UpdateKeys(ref _key0, ref _key1, ref _key2, ref table, value);
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        private static void UpdateKeys(ref uint key0, ref uint key1, ref uint key2, ref uint table, byte value)
        {
            key0 = (key0 >> 8) ^ Unsafe.Add(ref table, (byte)(key0 ^ value));
            key1 = unchecked((key1 + (byte)key0) * 134775813 + 1);
            key2 = (key2 >> 8) ^ Unsafe.Add(ref table, (byte)(key2 ^ (key1 >> 24)));
        }

        public void Decrypt(Span<byte> data)
        {
            uint key0 = _key0;
            uint key1 = _key1;
            uint key2 = _key2;
            ref uint table = ref MemoryMarshal.GetArrayDataReference(CrcTable);
            ref byte bytes = ref MemoryMarshal.GetReference(data);
            for (int i = 0; i < data.Length; i++)
            {
                ref byte value = ref Unsafe.Add(ref bytes, i);
                uint temp = (key2 & 0xFFFF) | 2;
                value ^= (byte)(unchecked(temp * (temp ^ 1)) >> 8);
                UpdateKeys(ref key0, ref key1, ref key2, ref table, value);
            }
            _key0 = key0;
            _key1 = key1;
            _key2 = key2;
        }
    }

    private sealed class AesPayload : IDisposable
    {
        private readonly Aes _aes;
        private readonly ICryptoTransform _encryptor;
        private readonly HMACSHA1 _hmac;
        private readonly byte[] _ciphertext;
        private readonly byte[] _counters;
        private readonly byte[] _keystream;
        private int _streamStart;
        private int _streamEnd;
        private ulong _counter = 1;

        public AesPayload(int keyLength, ReadOnlySpan<byte> password, ReadOnlySpan<byte> salt, ReadOnlySpan<byte> verifier)
        {
            Span<byte> derived = stackalloc byte[2 * keyLength + 2];
            Rfc2898DeriveBytes.Pbkdf2(password, salt, derived, 1000, HashAlgorithmName.SHA1);
            try
            {
                if (!CryptographicOperations.FixedTimeEquals(derived[^2..], verifier))
                    throw ArchiveEngineException.WrongPassword();

                _aes = Aes.Create();
                _aes.Mode = CipherMode.ECB;
                _aes.Padding = PaddingMode.None;
                var key = derived[..keyLength].ToArray();
                try { _aes.Key = key; }
                finally { CryptographicOperations.ZeroMemory(key); }
                _encryptor = _aes.CreateEncryptor();
                var macKey = derived.Slice(keyLength, keyLength).ToArray();
                try { _hmac = new HMACSHA1(macKey); }
                finally { CryptographicOperations.ZeroMemory(macKey); }
                _ciphertext = ArrayPool<byte>.Shared.Rent(BufferSize);
                _counters = ArrayPool<byte>.Shared.Rent(BufferSize);
                _keystream = ArrayPool<byte>.Shared.Rent(BufferSize);
            }
            finally
            {
                CryptographicOperations.ZeroMemory(derived);
            }
        }

        public void Read(SafeFileHandle archive, long offset, Span<byte> destination)
        {
            var ciphertext = _ciphertext.AsSpan(0, destination.Length);
            ReadAt(archive, offset, ciphertext);
            _hmac.TransformBlock(_ciphertext, 0, ciphertext.Length, null, 0);

            int copied = Math.Min(_streamEnd - _streamStart, destination.Length);
            Xor(ciphertext[..copied], _keystream.AsSpan(_streamStart, copied), destination[..copied]);
            _streamStart += copied;
            if (copied == destination.Length) return;

            int needed = destination.Length - copied;
            _streamEnd = (needed + 15) & ~15;
            var counters = _counters.AsSpan(0, _streamEnd);
            for (int pos = 0; pos < counters.Length; pos += 16)
            {
                // A ZIP entry is at most long.MaxValue bytes, so the high half
                // of its little-endian 128-bit block counter is always zero.
                BinaryPrimitives.WriteUInt64LittleEndian(counters[pos..], _counter++);
                BinaryPrimitives.WriteUInt64LittleEndian(counters[(pos + 8)..], 0);
            }
            _encryptor.TransformBlock(_counters, 0, _streamEnd, _keystream, 0);
            Xor(ciphertext[copied..], _keystream.AsSpan(0, needed), destination[copied..]);
            _streamStart = needed;
        }

        private static void Xor(ReadOnlySpan<byte> ciphertext, ReadOnlySpan<byte> keystream, Span<byte> destination)
        {
            ref byte source = ref MemoryMarshal.GetReference(ciphertext);
            ref byte key = ref MemoryMarshal.GetReference(keystream);
            ref byte output = ref MemoryMarshal.GetReference(destination);
            nuint length = (nuint)destination.Length;
            nuint i = 0;
            if (Vector.IsHardwareAccelerated)
            {
                nuint width = (nuint)Vector<byte>.Count;
                for (; i + width <= length; i += width)
                {
                    var block = Vector.LoadUnsafe(ref source, i) ^ Vector.LoadUnsafe(ref key, i);
                    block.StoreUnsafe(ref output, i);
                }
            }
            for (; i + sizeof(ulong) <= length; i += sizeof(ulong))
            {
                ulong block = Unsafe.ReadUnaligned<ulong>(ref Unsafe.Add(ref source, i)) ^
                    Unsafe.ReadUnaligned<ulong>(ref Unsafe.Add(ref key, i));
                Unsafe.WriteUnaligned(ref Unsafe.Add(ref output, i), block);
            }
            for (; i < length; i++)
                Unsafe.Add(ref output, i) = (byte)(Unsafe.Add(ref source, i) ^ Unsafe.Add(ref key, i));
        }

        public void VerifyAuthentication(ReadOnlySpan<byte> expected)
        {
            _hmac.TransformFinalBlock([], 0, 0);
            if (!CryptographicOperations.FixedTimeEquals(_hmac.Hash.AsSpan(0, 10), expected))
                throw ArchiveEngineException.WrongPassword();
        }

        public void Dispose()
        {
            _hmac.Dispose();
            _encryptor.Dispose();
            _aes.Dispose();
            ArrayPool<byte>.Shared.Return(_keystream, clearArray: true);
            ArrayPool<byte>.Shared.Return(_counters);
            ArrayPool<byte>.Shared.Return(_ciphertext);
        }
    }

    private static void ReadAt(SafeFileHandle archive, long offset, Span<byte> buffer)
    {
        while (!buffer.IsEmpty)
        {
            int read = RandomAccess.Read(archive, buffer, offset);
            if (read == 0) throw new InvalidDataException("Unexpected end of ZIP data.");
            buffer = buffer[read..];
            offset += read;
        }
    }

    private static bool HasSignature(SafeFileHandle archive, long offset, uint expected)
    {
        Span<byte> signature = stackalloc byte[4];
        ReadAt(archive, offset, signature);
        return U32(signature) == expected;
    }

    internal static uint UpdateCrc(uint state, ReadOnlySpan<byte> data)
    {
        ref uint table = ref MemoryMarshal.GetArrayDataReference(CrcTable);
        ref byte bytes = ref MemoryMarshal.GetReference(data);
        int i = 0;
        for (; i <= data.Length - sizeof(ulong); i += sizeof(ulong))
        {
            ulong block = Unsafe.ReadUnaligned<ulong>(ref Unsafe.Add(ref bytes, i));
            if (!BitConverter.IsLittleEndian) block = BinaryPrimitives.ReverseEndianness(block);
            block ^= state;
            state = Unsafe.Add(ref table, 0x700 + (byte)block) ^
                Unsafe.Add(ref table, 0x600 + (byte)(block >> 8)) ^
                Unsafe.Add(ref table, 0x500 + (byte)(block >> 16)) ^
                Unsafe.Add(ref table, 0x400 + (byte)(block >> 24)) ^
                Unsafe.Add(ref table, 0x300 + (byte)(block >> 32)) ^
                Unsafe.Add(ref table, 0x200 + (byte)(block >> 40)) ^
                Unsafe.Add(ref table, 0x100 + (byte)(block >> 48)) ^
                Unsafe.Add(ref table, (byte)(block >> 56));
        }
        for (; i < data.Length; i++)
            state = (state >> 8) ^ Unsafe.Add(ref table, (byte)(state ^ Unsafe.Add(ref bytes, i)));
        return state;
    }

    private static uint[] BuildCrcTable()
    {
        var table = new uint[8 * 256];
        for (uint i = 0; i < 256; i++)
        {
            uint value = i;
            for (int bit = 0; bit < 8; bit++)
                value = (value >> 1) ^ ((value & 1) == 0 ? 0 : 0xEDB88320);
            table[i] = value;
        }
        for (int i = 256; i < table.Length; i++)
        {
            uint previous = table[i - 256];
            table[i] = (previous >> 8) ^ table[(byte)previous];
        }
        return table;
    }

    private static ushort U16(ReadOnlySpan<byte> bytes) => BinaryPrimitives.ReadUInt16LittleEndian(bytes);
    private static uint U32(ReadOnlySpan<byte> bytes) => BinaryPrimitives.ReadUInt32LittleEndian(bytes);
    private static ulong U64(ReadOnlySpan<byte> bytes) => BinaryPrimitives.ReadUInt64LittleEndian(bytes);

    private static void Require(bool condition)
    {
        if (!condition) throw new InvalidDataException("Unsupported or malformed ZIP record.");
    }
}
