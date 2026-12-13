using System.Runtime.CompilerServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using ParcelZip.Core.Localization;
using ParcelZip.Core.Models;

[assembly: InternalsVisibleTo("ParcelZip.Tests")]

namespace ParcelZip.Core.Services;

public enum PreviewPriority
{
    Background = 0,
    Foreground = 1
}

/// <summary>
/// Bounded 512 MB LRU preview cache with ephemeral HMAC password salting (passwords never hit disk),
/// shared-job cancellation when all callers detach, priority-scheduled extraction slots,
/// zero-scan cache hits, and Windows file-lock safe reads.
/// </summary>
public sealed class PreviewCacheManager
{
    public static readonly PreviewCacheManager Shared = new();

    private const ulong DefaultSizeLimitBytes = 512UL * 1024 * 1024;
    private const int DefaultMaxConcurrentExtractions = 3;

    internal delegate Task ExtractFileDelegate(
        string archivePath,
        string entryPath,
        string destinationFile,
        string? password,
        CodePageOption codePage,
        DetectedArchiveType? explicitType,
        ulong maxOutputBytes,
        CancellationToken cancellationToken);

    private readonly string _directory;
    private readonly ulong _sizeLimitBytes;
    private readonly ExtractFileDelegate _extractor;
    private readonly Func<string> _makeTempDirectory;
    private readonly Action? _onDirectoryScan;
    private readonly object _lock = new();
    private readonly byte[] _ephemeralKey = RandomNumberGenerator.GetBytes(32);
    private Guid _generation = Guid.NewGuid();
    private readonly Dictionary<string, PendingJob> _pending = new(StringComparer.Ordinal);
    private readonly PriorityExtractionGate _extractGate;
    private (DateTime DirectoryLastWriteUtc, ulong Bytes)? _cacheUsage;

    public string CacheDirectory => _directory;
    internal int QueuedWaiterCount => _extractGate.QueuedWaiterCount;

    public PreviewCacheManager()
        : this(cacheDirectory: null)
    {
    }

    internal PreviewCacheManager(
        string? cacheDirectory = null,
        ulong sizeLimitBytes = DefaultSizeLimitBytes,
        int maxConcurrentExtractions = DefaultMaxConcurrentExtractions,
        ExtractFileDelegate? extractor = null,
        Func<string>? makeTempDirectory = null,
        Action? onDirectoryScan = null)
    {
        _directory = string.IsNullOrWhiteSpace(cacheDirectory)
            ? Path.Combine(Path.GetTempPath(), "ParcelZipPreviewCache")
            : Path.GetFullPath(cacheDirectory);
        _sizeLimitBytes = sizeLimitBytes > 0 ? sizeLimitBytes : DefaultSizeLimitBytes;
        _extractGate = new PriorityExtractionGate(Math.Max(1, maxConcurrentExtractions));
        _extractor = extractor ?? DefaultExtractAsync;
        _makeTempDirectory = makeTempDirectory ?? SevenZipEngine.MakeTempDirectory;
        _onDirectoryScan = onDirectoryScan;
    }

    private static Task DefaultExtractAsync(
        string archivePath,
        string entryPath,
        string destinationFile,
        string? password,
        CodePageOption codePage,
        DetectedArchiveType? explicitType,
        ulong maxOutputBytes,
        CancellationToken cancellationToken) =>
        SevenZipEngine.Shared.ExtractSingleFileToTempAsync(
            archivePath,
            entryPath,
            destinationFile,
            password,
            codePage,
            explicitType,
            maxOutputBytes: maxOutputBytes,
            cancellationToken: cancellationToken);

    /// <summary>
    /// Synchronous zero-latency lookup for files already extracted in the preview cache.
    /// Does not scan the cache directory.
    /// </summary>
    public string? TryGetExistingCachedFilePath(
        string archivePath,
        ArchiveEntry entry,
        string? password,
        CodePageOption codePage,
        DetectedArchiveType? explicitType)
    {
        if (entry.IsDirectory || entry.Size > _sizeLimitBytes) return null;
        if (!TryComputeDescriptor(archivePath, entry, password, codePage, explicitType, out _, out _, out var destination))
            return null;

        lock (_lock)
        {
            if (TryGetValidHitLocked(destination, deleteIfOversized: false))
            {
                Touch(destination);
                return destination;
            }
            return null;
        }
    }

    public Task<string> GetCachedFilePathAsync(
        string archivePath,
        ArchiveEntry entry,
        string? password,
        CodePageOption codePage,
        DetectedArchiveType? explicitType,
        CancellationToken cancellationToken = default) =>
        GetCachedFilePathAsync(
            archivePath,
            entry,
            password,
            codePage,
            explicitType,
            PreviewPriority.Foreground,
            cancellationToken);

    public async Task<string> GetCachedFilePathAsync(
        string archivePath,
        ArchiveEntry entry,
        string? password,
        CodePageOption codePage,
        DetectedArchiveType? explicitType,
        PreviewPriority priority,
        CancellationToken cancellationToken = default)
    {
        if (entry.IsDirectory)
        {
            throw ArchiveEngineException.UnsupportedOperation(L10n.S("无法预览压缩包中的目录。"));
        }
        if (entry.Size > _sizeLimitBytes)
        {
            throw PreviewTooLarge();
        }
        cancellationToken.ThrowIfCancellationRequested();

        var fullArchive = Path.GetFullPath(archivePath);
        if (!TryComputeDescriptor(fullArchive, entry, password, codePage, explicitType, out var key, out var filename, out var destination))
        {
            throw new FileNotFoundException(fullArchive);
        }

        var waiterId = Guid.NewGuid();
        PendingJob? job = null;
        bool shouldPromote = false;

        lock (_lock)
        {
            if (TryGetValidHitLocked(destination, deleteIfOversized: true))
            {
                Touch(destination);
                return destination;
            }

            if (_pending.TryGetValue(key, out var existing))
            {
                existing.Waiters.Add(waiterId);
                if (priority == PreviewPriority.Foreground && existing.Priority != PreviewPriority.Foreground)
                {
                    existing.Priority = PreviewPriority.Foreground;
                    shouldPromote = true;
                }
                job = existing;
            }
            else
            {
                var gen = _generation;
                var newJob = new PendingJob(priority, waiterId);
                _pending[key] = newJob;
                newJob.Task = Task.Run(() => RunExtractionJobAsync(
                    newJob, gen, key, filename, destination, fullArchive, entry.Path, password, codePage, explicitType,
                    Math.Min(entry.UncompressedSize ?? _sizeLimitBytes, _sizeLimitBytes)));
                _ = newJob.Task.ContinueWith(
                    static t => _ = t.Exception,
                    CancellationToken.None,
                    TaskContinuationOptions.OnlyOnFaulted | TaskContinuationOptions.ExecuteSynchronously,
                    TaskScheduler.Default);
                job = newJob;
            }
        }

        if (shouldPromote)
        {
            _extractGate.PromoteToForeground(job.GateRequest);
        }

        using var reg = cancellationToken.Register(static state =>
        {
            var (mgr, k, pendingJob, wId) = ((PreviewCacheManager, string, PendingJob, Guid))state!;
            mgr.DetachWaiter(k, pendingJob, wId);
        }, (this, key, job, waiterId));

        try
        {
            var result = await job.Task.WaitAsync(cancellationToken).ConfigureAwait(false);
            cancellationToken.ThrowIfCancellationRequested();
            return result;
        }
        finally
        {
            DetachWaiter(key, job, waiterId);
        }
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
        ArgumentOutOfRangeException.ThrowIfNegative(maxBytes);
        var path = await GetCachedFilePathAsync(
            archivePath, entry, password, codePage, explicitType, PreviewPriority.Foreground, cancellationToken);
        if (maxBytes == 0) return Array.Empty<byte>();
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
        List<CancellationTokenSource> toCancel;
        string? tombstoneDir = null;
        lock (_lock)
        {
            _generation = Guid.NewGuid();
            _cacheUsage = null;
            toCancel = new List<CancellationTokenSource>(_pending.Count);
            foreach (var job in _pending.Values)
            {
                toCancel.Add(job.Cts);
            }
            _pending.Clear();

            if (Directory.Exists(_directory))
            {
                var candidate = $"{_directory}.clearing.{Guid.NewGuid():N}";
                try
                {
                    Directory.Move(_directory, candidate);
                    tombstoneDir = candidate;
                }
                catch
                {
                    // Live directory could not be moved aside (e.g. transiently locked file);
                    // clean up in-place under _lock so concurrent readers/publishers cannot race with deletion.
                    WindowsPathSanitizer.SafeDeleteDirectory(_directory);
                }
            }
        }

        foreach (var cts in toCancel)
        {
            TryCancel(cts);
        }

        if (tombstoneDir is not null)
        {
            WindowsPathSanitizer.SafeDeleteDirectory(tombstoneDir);
        }
    }

    /// <summary>
    /// Accounts for derived files (e.g., transcoded previews or thumbnails) written into the cache directory
    /// so capacity controls remain accurate without scanning on cache hits.
    /// </summary>
    public void NoteDerivedFileWritten(string filePath)
    {
        if (string.IsNullOrEmpty(filePath)) return;
        try
        {
            var fullPath = Path.GetFullPath(filePath);
            var dir = Path.GetDirectoryName(fullPath);
            if (dir is null || !string.Equals(dir.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar),
                    _directory.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar),
                    StringComparison.OrdinalIgnoreCase))
            {
                return;
            }

            var info = new FileInfo(fullPath);
            if (!info.Exists) return;
            var addedBytes = (ulong)Math.Max(0, info.Length);
            var keepName = info.Name;

            lock (_lock)
            {
                if (_cacheUsage is { } usage)
                {
                    ulong estimated = usage.Bytes + addedBytes;
                    if (estimated <= _sizeLimitBytes)
                    {
                        if (TryGetDirectoryWriteTimeUtc() is { } stamp)
                        {
                            _cacheUsage = (stamp, estimated);
                        }
                        else
                        {
                            _cacheUsage = null;
                        }
                        return;
                    }
                }
                _cacheUsage = null;
                MakeRoomLocked(incomingBytes: 0, keepingFilename: keepName);
            }
        }
        catch { }
    }

    private async Task<string> RunExtractionJobAsync(
        PendingJob job,
        Guid gen,
        string key,
        string filename,
        string destination,
        string fullArchive,
        string entryPath,
        string? password,
        CodePageOption codePage,
        DetectedArchiveType? explicitType,
        ulong maxBytes)
    {
        string? staging = null;
        var jobToken = job.Cts.Token;
        try
        {
            await _extractGate.AcquireAsync(job.GateRequest, jobToken).ConfigureAwait(false);
            jobToken.ThrowIfCancellationRequested();

            staging = _makeTempDirectory();
            var tempFile = Path.Combine(staging, filename);
            await _extractor(
                fullArchive,
                entryPath,
                tempFile,
                password,
                codePage,
                explicitType,
                maxBytes,
                jobToken).ConfigureAwait(false);

            jobToken.ThrowIfCancellationRequested();

            var extractedInfo = new FileInfo(tempFile);
            if (!extractedInfo.Exists)
            {
                throw new FileNotFoundException(tempFile);
            }
            var extractedSize = (ulong)Math.Max(0, extractedInfo.Length);
            if (extractedSize > _sizeLimitBytes)
            {
                throw PreviewTooLarge();
            }

            lock (_lock)
            {
                if (_generation != gen ||
                    jobToken.IsCancellationRequested ||
                    !_pending.TryGetValue(key, out var active) ||
                    !ReferenceEquals(active, job))
                {
                    throw ArchiveEngineException.Cancelled();
                }

                ulong previousBytes = MakeRoomLocked(incomingBytes: extractedSize, keepingFilename: null);
                Directory.CreateDirectory(_directory);
                ulong existingSizeBeforeMove = 0;
                bool existedBeforeMove = false;
                try
                {
                    var existingInfo = new FileInfo(destination);
                    if (existingInfo.Exists)
                    {
                        existedBeforeMove = true;
                        existingSizeBeforeMove = (ulong)Math.Max(0, existingInfo.Length);
                    }
                }
                catch { }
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

                if (TryGetDirectoryWriteTimeUtc() is { } stamp)
                {
                    ulong publishedSize = extractedSize;
                    try
                    {
                        var destInfo = new FileInfo(destination);
                        if (destInfo.Exists) publishedSize = (ulong)Math.Max(0, destInfo.Length);
                    }
                    catch { }
                    ulong baseBytes = existedBeforeMove && previousBytes >= existingSizeBeforeMove
                        ? previousBytes - existingSizeBeforeMove
                        : (existedBeforeMove ? 0 : previousBytes);
                    _cacheUsage = (stamp, baseBytes + publishedSize);
                }
                else
                {
                    _cacheUsage = null;
                }
            }

            return destination;
        }
        finally
        {
            _extractGate.Release(job.GateRequest);
            if (staging is not null)
            {
                WindowsPathSanitizer.SafeDeleteDirectory(staging);
            }
            lock (_lock)
            {
                job.IsCompleted = true;
                if (_pending.TryGetValue(key, out var active) && ReferenceEquals(active, job))
                {
                    _pending.Remove(key);
                }
            }
            try { job.Cts.Dispose(); } catch { }
        }
    }

    private void DetachWaiter(string key, PendingJob job, Guid waiterId)
    {
        CancellationTokenSource? ctsToCancel = null;
        lock (_lock)
        {
            if (!job.Waiters.Remove(waiterId)) return;
            if (job.Waiters.Count == 0 && !job.IsCompleted)
            {
                if (_pending.TryGetValue(key, out var active) && ReferenceEquals(active, job))
                {
                    _pending.Remove(key);
                }
                ctsToCancel = job.Cts;
            }
        }

        if (ctsToCancel is not null)
        {
            TryCancel(ctsToCancel);
        }
    }

    private bool TryComputeDescriptor(
        string archivePath,
        ArchiveEntry entry,
        string? password,
        CodePageOption codePage,
        DetectedArchiveType? explicitType,
        out string key,
        out string filename,
        out string destination)
    {
        key = string.Empty;
        filename = string.Empty;
        destination = string.Empty;

        var fullArchive = Path.GetFullPath(WindowsPathSanitizer.StripLongPathPrefix(archivePath));
        var stamp = FastZipExtractor.GetArchiveStamp(fullArchive);
        var file = stamp is null ? new FileInfo(WindowsPathSanitizer.ToLongPath(fullArchive)) : null;
        if (stamp is null && file?.Exists != true) return false;

        string? credentialHash = null;
        if (!string.IsNullOrEmpty(password))
        {
            var pwBytes = Encoding.UTF8.GetBytes(password);
            try
            {
                credentialHash = Convert.ToHexString(HMACSHA256.HashData(_ephemeralKey, pwBytes));
            }
            finally
            {
                CryptographicOperations.ZeroMemory(pwBytes);
            }
        }

        var keyPayload = JsonSerializer.Serialize(new string?[]
        {
            fullArchive,
            stamp?.Volume.ToString(),
            stamp?.IdLow.ToString(),
            stamp?.IdHigh.ToString(),
            stamp?.Changed.ToString(),
            (stamp?.Written ?? file!.LastWriteTimeUtc.Ticks).ToString(),
            (stamp?.Size ?? file!.Length).ToString(),
            entry.Path,
            codePage.WireValue(),
            explicitType?.ToString(),
            credentialHash
        });
        key = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(keyPayload))).ToLowerInvariant();

        var rawExt = Path.GetExtension(entry.Name);
        var ext = SanitizeExtension(rawExt);
        filename = string.IsNullOrEmpty(ext) || ext.Length > 24 ? key : key + ext;
        destination = Path.Combine(_directory, filename);
        return true;
    }

    private bool TryGetValidHitLocked(string destination, bool deleteIfOversized)
    {
        var info = new FileInfo(destination);
        if (!info.Exists) return false;

        var cachedSize = (ulong)Math.Max(0, info.Length);
        if (cachedSize <= _sizeLimitBytes)
        {
            return true;
        }

        if (deleteIfOversized)
        {
            WindowsPathSanitizer.SafeDeleteFile(destination);
            _cacheUsage = null;
        }
        return false;
    }

    private ulong MakeRoomLocked(ulong incomingBytes, string? keepingFilename)
    {
        if (!Directory.Exists(_directory))
        {
            _cacheUsage = null;
            return 0;
        }

        ulong budget = incomingBytes >= _sizeLimitBytes ? 0 : _sizeLimitBytes - incomingBytes;
        var dirStamp = TryGetDirectoryWriteTimeUtc();
        if (_cacheUsage is { } usage &&
            dirStamp is { } stamp &&
            usage.DirectoryLastWriteUtc == stamp &&
            usage.Bytes <= budget)
        {
            return usage.Bytes;
        }

        _onDirectoryScan?.Invoke();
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

        if (total <= budget)
        {
            if (dirStamp is { } s) _cacheUsage = (s, total);
            return total;
        }

        // Evict files exceeding the size limit first, then least recently used (oldest LastWriteTimeUtc)
        files.Sort((a, b) =>
        {
            bool aOver = a.Size > _sizeLimitBytes;
            bool bOver = b.Size > _sizeLimitBytes;
            if (aOver != bOver) return aOver ? -1 : 1;
            return a.Modified.CompareTo(b.Modified);
        });

        foreach (var f in files)
        {
            if (keepingFilename is not null &&
                string.Equals(f.Name, keepingFilename, StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }
            WindowsPathSanitizer.SafeDeleteFile(f.Path, maxRetries: 1);
            if (!File.Exists(f.Path))
            {
                total = total >= f.Size ? total - f.Size : 0;
                if (total <= budget) break;
            }
        }

        if (TryGetDirectoryWriteTimeUtc() is { } afterStamp)
        {
            _cacheUsage = (afterStamp, total);
        }
        else
        {
            _cacheUsage = null;
        }
        return total;
    }

    private DateTime? TryGetDirectoryWriteTimeUtc()
    {
        try
        {
            if (!Directory.Exists(_directory)) return null;
            return Directory.GetLastWriteTimeUtc(_directory);
        }
        catch
        {
            return null;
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

    private static void Touch(string path)
    {
        try { File.SetLastWriteTimeUtc(path, DateTime.UtcNow); } catch { }
    }

    private static void TryCancel(CancellationTokenSource cts)
    {
        try { cts.Cancel(); }
        catch (ObjectDisposedException) { }
        catch (AggregateException) { }
    }

    private static ArchiveEngineException PreviewTooLarge() =>
        ArchiveEngineException.UnsupportedOperation(L10n.S("此文件超过 512 MB 的预览大小上限。"));

    private sealed class PendingJob
    {
        public CancellationTokenSource Cts { get; } = new();
        public HashSet<Guid> Waiters { get; } = new();
        public PriorityExtractionGate.GateRequest GateRequest { get; }
        public PreviewPriority Priority { get; set; }
        public Task<string> Task { get; set; } = null!;
        public bool IsCompleted { get; set; }

        public PendingJob(PreviewPriority priority, Guid initialWaiter)
        {
            Priority = priority;
            Waiters.Add(initialWaiter);
            GateRequest = new PriorityExtractionGate.GateRequest(priority);
        }
    }

    /// <summary>
    /// Priority-aware async concurrency limiter that reserves capacity for foreground previews
    /// (when maxConcurrency &gt;= 2), dequeues foreground waiters before background waiters,
    /// supports promoting queued background jobs to foreground, and never leaks slots on cancellation.
    /// </summary>
    private sealed class PriorityExtractionGate
    {
        internal sealed class GateRequest
        {
            public PreviewPriority Priority { get; set; }
            public TaskCompletionSource<bool> Tcs { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
            public LinkedListNode<GateRequest>? Node { get; set; }
            public bool Acquired { get; set; }
            public bool AcquiredAsBackground { get; set; }

            public GateRequest(PreviewPriority priority)
            {
                Priority = priority;
            }
        }

        private readonly object _gateLock = new();
        private readonly int _maxTotal;
        private readonly int _maxBackground;
        private int _activeTotal;
        private int _activeBackground;
        private readonly LinkedList<GateRequest> _foregroundWaiters = new();
        private readonly LinkedList<GateRequest> _backgroundWaiters = new();

        public PriorityExtractionGate(int maxTotal)
        {
            _maxTotal = Math.Max(1, maxTotal);
            // Reserve 1 slot exclusively for foreground when concurrency >= 2 so background thumbnails
            // never block an active foreground preview extraction.
            _maxBackground = _maxTotal >= 2 ? _maxTotal - 1 : 1;
        }

        public int QueuedWaiterCount
        {
            get
            {
                lock (_gateLock)
                {
                    return _foregroundWaiters.Count + _backgroundWaiters.Count;
                }
            }
        }

        public async Task AcquireAsync(GateRequest request, CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();

            lock (_gateLock)
            {
                if (TryAcquireImmediatelyLocked(request))
                {
                    return;
                }

                request.Node = request.Priority == PreviewPriority.Foreground
                    ? _foregroundWaiters.AddLast(request)
                    : _backgroundWaiters.AddLast(request);
            }

            using var reg = cancellationToken.Register(static state =>
            {
                var (gate, req, ct) = ((PriorityExtractionGate, GateRequest, CancellationToken))state!;
                gate.CancelWaiter(req, ct);
            }, (this, request, cancellationToken));

            await request.Tcs.Task.ConfigureAwait(false);
        }

        public void PromoteToForeground(GateRequest request)
        {
            lock (_gateLock)
            {
                if (request.Priority == PreviewPriority.Foreground || request.Acquired)
                {
                    return;
                }

                request.Priority = PreviewPriority.Foreground;
                if (request.Node is null)
                {
                    return;
                }

                _backgroundWaiters.Remove(request.Node);
                request.Node = null;

                if (_activeTotal < _maxTotal)
                {
                    if (request.Tcs.TrySetResult(true))
                    {
                        request.Acquired = true;
                        request.AcquiredAsBackground = false;
                        _activeTotal++;
                    }
                    return;
                }

                request.Node = _foregroundWaiters.AddLast(request);
            }
        }

        public void Release(GateRequest request)
        {
            lock (_gateLock)
            {
                if (!request.Acquired) return;
                request.Acquired = false;
                _activeTotal = Math.Max(0, _activeTotal - 1);
                if (request.AcquiredAsBackground)
                {
                    _activeBackground = Math.Max(0, _activeBackground - 1);
                    request.AcquiredAsBackground = false;
                }
                DrainWaitersLocked();
            }
        }

        private bool TryAcquireImmediatelyLocked(GateRequest request)
        {
            if (request.Priority == PreviewPriority.Foreground)
            {
                if (_activeTotal < _maxTotal)
                {
                    _activeTotal++;
                    request.Acquired = true;
                    request.AcquiredAsBackground = false;
                    return true;
                }
                return false;
            }

            if (_activeTotal < _maxTotal && _activeBackground < _maxBackground && _foregroundWaiters.Count == 0)
            {
                _activeTotal++;
                _activeBackground++;
                request.Acquired = true;
                request.AcquiredAsBackground = true;
                return true;
            }
            return false;
        }

        private void CancelWaiter(GateRequest request, CancellationToken ct)
        {
            lock (_gateLock)
            {
                if (request.Node is not null)
                {
                    request.Node.List?.Remove(request.Node);
                    request.Node = null;
                }
                request.Tcs.TrySetCanceled(ct);
            }
        }

        private void DrainWaitersLocked()
        {
            while (_activeTotal < _maxTotal && _foregroundWaiters.First is { } fgNode)
            {
                _foregroundWaiters.RemoveFirst();
                var req = fgNode.Value;
                req.Node = null;
                if (req.Tcs.TrySetResult(true))
                {
                    req.Acquired = true;
                    req.AcquiredAsBackground = false;
                    _activeTotal++;
                }
            }

            while (_activeTotal < _maxTotal &&
                   _activeBackground < _maxBackground &&
                   _foregroundWaiters.Count == 0 &&
                   _backgroundWaiters.First is { } bgNode)
            {
                _backgroundWaiters.RemoveFirst();
                var req = bgNode.Value;
                req.Node = null;
                if (req.Tcs.TrySetResult(true))
                {
                    req.Acquired = true;
                    req.AcquiredAsBackground = true;
                    _activeTotal++;
                    _activeBackground++;
                }
            }
        }
    }
}
