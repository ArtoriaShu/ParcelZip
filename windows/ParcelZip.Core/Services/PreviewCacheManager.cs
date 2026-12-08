using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using ParcelZip.Core.Localization;
using ParcelZip.Core.Models;

namespace ParcelZip.Core.Services;

/// <summary>
/// Bounded 512 MB LRU preview cache with ephemeral HMAC password salting (passwords never hit disk)
/// and Windows file-lock safe reads.
/// </summary>
public sealed class PreviewCacheManager
{
    public static readonly PreviewCacheManager Shared = new();

    private const ulong SizeLimitBytes = 512UL * 1024 * 1024;
    private readonly string _directory = Path.Combine(Path.GetTempPath(), "ParcelZipPreviewCache");
    public string CacheDirectory => _directory;
    private readonly object _lock = new();
    private readonly byte[] _ephemeralKey = RandomNumberGenerator.GetBytes(32);
    private Guid _generation = Guid.NewGuid();
    private readonly Dictionary<string, Task<string>> _pending = new(StringComparer.Ordinal);
    private readonly SemaphoreSlim _extractGate = new(3, 3);

    public async Task<string> GetCachedFilePathAsync(
        string archivePath,
        ArchiveEntry entry,
        string? password,
        CodePageOption codePage,
        DetectedArchiveType? explicitType,
        CancellationToken cancellationToken = default)
    {
        if (entry.IsDirectory)
        {
            throw ArchiveEngineException.UnsupportedOperation(L10n.S("无法预览压缩包中的目录。"));
        }
        if (entry.Size > SizeLimitBytes)
        {
            lock (_lock) EvictOldFiles();
            throw PreviewTooLarge();
        }

        var fullArchive = Path.GetFullPath(archivePath);
        var fi = new FileInfo(WindowsPathSanitizer.ToLongPath(fullArchive));
        if (!fi.Exists) throw new FileNotFoundException(fullArchive);

        string? credentialHash = null;
        if (!string.IsNullOrEmpty(password))
        {
            using var hmac = new HMACSHA256(_ephemeralKey);
            credentialHash = Convert.ToHexString(hmac.ComputeHash(Encoding.UTF8.GetBytes(password)));
        }

        var keyPayload = JsonSerializer.Serialize(new string?[]
        {
            fullArchive,
            fi.LastWriteTimeUtc.Ticks.ToString(),
            fi.Length.ToString(),
            entry.Path,
            codePage.WireValue(),
            explicitType?.ToString(),
            credentialHash
        });
        var key = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(keyPayload))).ToLowerInvariant();

        var rawExt = Path.GetExtension(entry.Name);
        var ext = SanitizeExtension(rawExt);
        var filename = string.IsNullOrEmpty(ext) || ext.Length > 24 ? key : key + ext;
        var destination = Path.Combine(_directory, filename);

        Task<string>? activeTask = null;
        lock (_lock)
        {
            if (File.Exists(destination))
            {
                var cachedSize = (ulong)new FileInfo(destination).Length;
                if (cachedSize <= SizeLimitBytes)
                {
                    Touch(destination);
                    EvictOldFiles(keepingFilename: filename);
                    return destination;
                }
                WindowsPathSanitizer.SafeDeleteFile(destination);
            }

            if (_pending.TryGetValue(key, out var existing))
            {
                activeTask = existing;
            }
            else
            {
                var gen = _generation;
                var task = Task.Run(async () =>
                {
                    await _extractGate.WaitAsync().ConfigureAwait(false);
                    var staging = SevenZipEngine.MakeTempDirectory();
                    try
                    {
                        var tempFile = Path.Combine(staging, filename);
                        await SevenZipEngine.Shared.ExtractSingleFileToTempAsync(
                            fullArchive, entry.Path, tempFile, password, codePage, explicitType,
                            maxOutputBytes: SizeLimitBytes,
                            cancellationToken: CancellationToken.None);

                        var extractedSize = (ulong)new FileInfo(tempFile).Length;
                        if (extractedSize > SizeLimitBytes)
                        {
                            throw PreviewTooLarge();
                        }

                        lock (_lock)
                        {
                            if (_generation != gen) throw ArchiveEngineException.Cancelled();
                            EvictOldFiles(reservingBytes: extractedSize);
                            Directory.CreateDirectory(_directory);
                            try
                            {
                                File.Move(tempFile, destination, overwrite: true);
                            }
                            catch (IOException)
                            {
                                // Another reader or instance may already hold the identical cached file
                                if (!File.Exists(destination)) throw;
                            }
                            Touch(destination);
                        }
                        return destination;
                    }
                    finally
                    {
                        _extractGate.Release();
                        WindowsPathSanitizer.SafeDeleteDirectory(staging);
                        lock (_lock)
                        {
                            if (_generation == gen) _pending.Remove(key);
                        }
                    }
                });
                _pending[key] = task;
                activeTask = task;
            }
        }

        return await activeTask.WaitAsync(cancellationToken);
    }

    /// <summary>
    /// Reads cached bytes into memory immediately so Windows does not keep an open file lock on the preview file.
    /// </summary>
    public async Task<byte[]> ReadCachedBytesAsync(
        string archivePath,
        ArchiveEntry entry,
        string? password,
        CodePageOption codePage,
        DetectedArchiveType? explicitType,
        int maxBytes = 64 * 1024 * 1024,
        CancellationToken cancellationToken = default)
    {
        var path = await GetCachedFilePathAsync(archivePath, entry, password, codePage, explicitType, cancellationToken);
        await using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        var toRead = (int)Math.Min(fs.Length, maxBytes);
        var buffer = new byte[toRead];
        int offset = 0;
        while (offset < toRead)
        {
            int n = await fs.ReadAsync(buffer.AsMemory(offset, toRead - offset), cancellationToken);
            if (n <= 0) break;
            offset += n;
        }
        return offset == toRead ? buffer : buffer[..offset];
    }

    public void ClearCache()
    {
        lock (_lock)
        {
            _generation = Guid.NewGuid();
            _pending.Clear();
            WindowsPathSanitizer.SafeDeleteDirectory(_directory);
        }
    }

    private static string SanitizeExtension(string? rawExt)
    {
        if (string.IsNullOrEmpty(rawExt) || !rawExt.StartsWith('.')) return string.Empty;
        var sb = new StringBuilder(rawExt.Length);
        sb.Append('.');
        for (int i = 1; i < rawExt.Length; i++)
        {
            char c = rawExt[i];
            if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-')
            {
                sb.Append(c);
            }
            else
            {
                break;
            }
        }
        return sb.Length > 1 ? sb.ToString() : string.Empty;
    }

    private void EvictOldFiles(string? keepingFilename = null, ulong reservingBytes = 0)
    {
        if (!Directory.Exists(_directory)) return;
        var files = new List<(string Path, string Name, ulong Size, DateTime Modified)>();
        ulong total = 0;

        foreach (var file in Directory.EnumerateFiles(_directory))
        {
            try
            {
                var info = new FileInfo(file);
                var sz = (ulong)Math.Max(0, info.Length);
                files.Add((file, info.Name, sz, info.LastWriteTimeUtc));
                total += sz;
            }
            catch { }
        }

        ulong budget = reservingBytes >= SizeLimitBytes ? 0 : SizeLimitBytes - reservingBytes;
        if (total <= budget) return;

        files.Sort((a, b) => a.Modified.CompareTo(b.Modified));
        foreach (var f in files)
        {
            if (keepingFilename is not null && string.Equals(f.Name, keepingFilename, StringComparison.OrdinalIgnoreCase))
                continue;
            WindowsPathSanitizer.SafeDeleteFile(f.Path, maxRetries: 1);
            if (!File.Exists(f.Path))
            {
                total = total >= f.Size ? total - f.Size : 0;
                if (total <= budget) break;
            }
        }
    }

    private static void Touch(string path)
    {
        try { File.SetLastWriteTimeUtc(path, DateTime.UtcNow); } catch { }
    }

    private static ArchiveEngineException PreviewTooLarge() =>
        ArchiveEngineException.UnsupportedOperation(L10n.S("此文件超过 512 MB 的预览大小上限。"));
}
