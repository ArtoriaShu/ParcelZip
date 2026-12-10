using System.Buffers.Binary;
using System.IO.Compression;
using System.Text;
using ParcelZip.Core.Models;
using ParcelZip.Core.Services;
using Xunit;
using ZipCompressionLevel = System.IO.Compression.CompressionLevel;

namespace ParcelZip.Tests;

public sealed class PreviewCacheAndTranscoderTests : IDisposable
{
    private readonly string _workDir = Path.Combine(Path.GetTempPath(), $"PzPreviewTests_{Guid.NewGuid():N}");

    public PreviewCacheAndTranscoderTests()
    {
        Directory.CreateDirectory(_workDir);
    }

    public void Dispose()
    {
        WindowsPathSanitizer.SafeDeleteDirectory(_workDir);
    }

    private string CreateDummyArchive(string name = "dummy.zip")
    {
        var path = Path.Combine(_workDir, name);
        File.WriteAllText(path, "dummy-archive-marker");
        return path;
    }

    private static ArchiveEntry MakeEntry(string path, ulong size = 128) =>
        new(path, isDirectory: false, size: size, packedSize: size, modifiedDate: null, isEncrypted: false);

    [Fact]
    public async Task TempDirectoryCreationFailure_DoesNotLeakSemaphoreOrLeaveStuckPendingJob()
    {
        var cacheDir = Path.Combine(_workDir, "cache-temp-fail");
        var archive = CreateDummyArchive();
        var entry = MakeEntry("pic.jpg", 16);
        int tempDirCalls = 0;

        var cache = new PreviewCacheManager(
            cacheDirectory: cacheDir,
            sizeLimitBytes: 1024 * 1024,
            maxConcurrentExtractions: 1,
            extractor: (_, _, dest, _, _, _, _, _) =>
            {
                File.WriteAllText(dest, "recovered-bytes");
                return Task.CompletedTask;
            },
            makeTempDirectory: () =>
            {
                if (Interlocked.Increment(ref tempDirCalls) == 1)
                {
                    throw new IOException("Simulated temp directory creation failure");
                }
                var dir = Path.Combine(_workDir, $"staging-{Guid.NewGuid():N}");
                Directory.CreateDirectory(dir);
                return dir;
            });

        await Assert.ThrowsAsync<IOException>(() =>
            cache.GetCachedFilePathAsync(archive, entry, null, CodePageOption.Auto, null));

        // Second call must acquire the single slot immediately (no semaphore leak, no stuck pending job)
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        var cachedPath = await cache.GetCachedFilePathAsync(archive, entry, null, CodePageOption.Auto, null, timeout.Token);
        Assert.True(File.Exists(cachedPath));
        Assert.Equal("recovered-bytes", File.ReadAllText(cachedPath));
        Assert.Equal(2, tempDirCalls);
    }

    [Fact]
    public async Task SharedJob_KeepsRunningWhenOneCallerCancels_AndCancelsWhenAllCallersCancel()
    {
        var cacheDir = Path.Combine(_workDir, "cache-shared-cancel");
        var archive = CreateDummyArchive();

        // Part 1: 2 callers share a job; 1 cancels -> job must stay alive for the remaining caller
        var entry1 = MakeEntry("shared1.png", 32);
        var started1 = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var release1 = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        int extractCount1 = 0;
        bool job1TokenCancelled = false;

        var cache = new PreviewCacheManager(
            cacheDirectory: cacheDir,
            sizeLimitBytes: 1024 * 1024,
            maxConcurrentExtractions: 2,
            extractor: async (_, entryPath, dest, _, _, _, _, ct) =>
            {
                if (entryPath == "shared1.png")
                {
                    Interlocked.Increment(ref extractCount1);
                    using var _ = ct.Register(() => job1TokenCancelled = true);
                    started1.TrySetResult();
                    await release1.Task.WaitAsync(ct);
                    File.WriteAllText(dest, "shared1-ok");
                }
            });

        using var ctsA = new CancellationTokenSource();
        using var ctsB = new CancellationTokenSource();
        var taskA = cache.GetCachedFilePathAsync(archive, entry1, null, CodePageOption.Auto, null, ctsA.Token);
        await started1.Task.WaitAsync(TimeSpan.FromSeconds(5));
        var taskB = cache.GetCachedFilePathAsync(archive, entry1, null, CodePageOption.Auto, null, ctsB.Token);

        ctsA.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => taskA);
        Assert.False(job1TokenCancelled);

        release1.TrySetResult();
        var pathB = await taskB.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal("shared1-ok", File.ReadAllText(pathB));
        Assert.Equal(1, extractCount1);

        // Part 2: 2 callers share a job; BOTH cancel -> extraction token MUST be cancelled and retry succeeds
        var entry2 = MakeEntry("shared2.png", 32);
        var started2 = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var observedCancel2 = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        int extractCount2 = 0;

        var cache2 = new PreviewCacheManager(
            cacheDirectory: cacheDir,
            sizeLimitBytes: 1024 * 1024,
            maxConcurrentExtractions: 1,
            extractor: async (_, _, dest, _, _, _, _, ct) =>
            {
                int attempt = Interlocked.Increment(ref extractCount2);
                if (attempt == 1)
                {
                    using var _ = ct.Register(() => observedCancel2.TrySetResult());
                    started2.TrySetResult();
                    await Task.Delay(Timeout.Infinite, ct);
                }
                File.WriteAllText(dest, "retry-ok");
            });

        using var ctsC = new CancellationTokenSource();
        using var ctsD = new CancellationTokenSource();
        var taskC = cache2.GetCachedFilePathAsync(archive, entry2, null, CodePageOption.Auto, null, ctsC.Token);
        await started2.Task.WaitAsync(TimeSpan.FromSeconds(5));
        var taskD = cache2.GetCachedFilePathAsync(archive, entry2, null, CodePageOption.Auto, null, ctsD.Token);

        ctsC.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => taskC);
        Assert.False(observedCancel2.Task.IsCompleted);

        ctsD.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => taskD);
        await observedCancel2.Task.WaitAsync(TimeSpan.FromSeconds(5));

        // Slot and pending entry are free for a fresh caller
        var retryPath = await cache2.GetCachedFilePathAsync(archive, entry2, null, CodePageOption.Auto, null);
        Assert.Equal("retry-ok", File.ReadAllText(retryPath));
        Assert.Equal(2, extractCount2);
    }

    [Fact]
    public async Task ClearCache_CancelsInFlightWork_AndPreventsStalePublish()
    {
        var cacheDir = Path.Combine(_workDir, "cache-clear");
        var archive = CreateDummyArchive();
        var entry = MakeEntry("inflight.png", 32);
        var started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var tokenCancelled = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var allowFinish = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        var cache = new PreviewCacheManager(
            cacheDirectory: cacheDir,
            sizeLimitBytes: 1024 * 1024,
            maxConcurrentExtractions: 1,
            extractor: async (_, _, dest, _, _, _, _, ct) =>
            {
                using var _ = ct.Register(() => tokenCancelled.TrySetResult());
                started.TrySetResult();
                await allowFinish.Task;
                // Deliberately ignore ct and write output to verify publish guard rejects stale job
                File.WriteAllText(dest, "stale-content");
            });

        var pending = cache.GetCachedFilePathAsync(archive, entry, null, CodePageOption.Auto, null);
        await started.Task.WaitAsync(TimeSpan.FromSeconds(5));

        cache.ClearCache();
        await tokenCancelled.Task.WaitAsync(TimeSpan.FromSeconds(5));
        allowFinish.TrySetResult();

        await Assert.ThrowsAnyAsync<Exception>(() => pending);
        Assert.False(Directory.Exists(cacheDir) && Directory.EnumerateFiles(cacheDir).Any());
    }

    [Fact]
    public async Task CacheHits_DoNotScanDirectory_AndCapacityEvictsLeastRecentlyUsed()
    {
        var cacheDir = Path.Combine(_workDir, "cache-capacity");
        var archive = CreateDummyArchive();
        int scanCount = 0;

        var cache = new PreviewCacheManager(
            cacheDirectory: cacheDir,
            sizeLimitBytes: 1000,
            maxConcurrentExtractions: 2,
            extractor: (_, entryPath, dest, _, _, _, _, _) =>
            {
                File.WriteAllBytes(dest, new byte[400]);
                return Task.CompletedTask;
            },
            onDirectoryScan: () => Interlocked.Increment(ref scanCount));

        var entryA = MakeEntry("a.bin", 400);
        var entryB = MakeEntry("b.bin", 400);
        var entryC = MakeEntry("c.bin", 400);

        var pathA = await cache.GetCachedFilePathAsync(archive, entryA, null, CodePageOption.Auto, null);
        var pathB = await cache.GetCachedFilePathAsync(archive, entryB, null, CodePageOption.Auto, null);

        // Make B older than A so LRU evicts B when C arrives
        File.SetLastWriteTimeUtc(pathB, DateTime.UtcNow.AddMinutes(-10));
        File.SetLastWriteTimeUtc(pathA, DateTime.UtcNow.AddMinutes(-1));

        int scansBeforeHits = scanCount;
        for (int i = 0; i < 15; i++)
        {
            var hitA = await cache.GetCachedFilePathAsync(archive, entryA, null, CodePageOption.Auto, null);
            Assert.Equal(pathA, hitA);
            var syncHitB = cache.TryGetExistingCachedFilePath(archive, entryB, null, CodePageOption.Auto, null);
            Assert.Equal(pathB, syncHitB);
        }
        Assert.Equal(scansBeforeHits, scanCount);

        // Make B clearly oldest again after syncHitB touched it
        File.SetLastWriteTimeUtc(pathB, DateTime.UtcNow.AddMinutes(-10));
        File.SetLastWriteTimeUtc(pathA, DateTime.UtcNow);

        // Inserting C (400B) pushes total to 1200B > 1000B -> must scan and evict oldest (B)
        var pathC = await cache.GetCachedFilePathAsync(archive, entryC, null, CodePageOption.Auto, null);
        Assert.True(scanCount > scansBeforeHits);
        Assert.True(File.Exists(pathA));
        Assert.False(File.Exists(pathB));
        Assert.True(File.Exists(pathC));

        long totalBytes = Directory.EnumerateFiles(cacheDir).Sum(f => new FileInfo(f).Length);
        Assert.True(totalBytes <= 1000);
    }

    [Fact]
    public async Task ForegroundPriority_PreemptsBackgroundQueue_ReservesSlot_AndPromotesSharedJob()
    {
        var archive = CreateDummyArchive();

        // 1. With maxConcurrentExtractions = 3, 2 background jobs do not block a foreground job (reserved slot)
        var bg1Started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var bg2Started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var releaseBg = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        var cache3 = new PreviewCacheManager(
            cacheDirectory: Path.Combine(_workDir, "cache-prio-3"),
            sizeLimitBytes: 1024 * 1024,
            maxConcurrentExtractions: 3,
            extractor: async (_, entryPath, dest, _, _, _, _, ct) =>
            {
                if (entryPath == "bg1.jpg")
                {
                    bg1Started.TrySetResult();
                    await releaseBg.Task.WaitAsync(ct);
                }
                else if (entryPath == "bg2.jpg")
                {
                    bg2Started.TrySetResult();
                    await releaseBg.Task.WaitAsync(ct);
                }
                File.WriteAllText(dest, entryPath);
            });

        var bg1Task = cache3.GetCachedFilePathAsync(archive, MakeEntry("bg1.jpg"), null, CodePageOption.Auto, null, PreviewPriority.Background);
        var bg2Task = cache3.GetCachedFilePathAsync(archive, MakeEntry("bg2.jpg"), null, CodePageOption.Auto, null, PreviewPriority.Background);
        await Task.WhenAll(bg1Started.Task, bg2Started.Task).WaitAsync(TimeSpan.FromSeconds(5));

        // Foreground must complete immediately even though both background jobs are still blocked!
        var fgPath = await cache3.GetCachedFilePathAsync(archive, MakeEntry("fg.jpg"), null, CodePageOption.Auto, null, PreviewPriority.Foreground)
            .WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal("fg.jpg", File.ReadAllText(fgPath));

        releaseBg.TrySetResult();
        await Task.WhenAll(bg1Task, bg2Task).WaitAsync(TimeSpan.FromSeconds(5));

        // 2. With maxConcurrentExtractions = 1, queued foreground job runs before queued background job,
        //    and promoting a queued background job via a foreground caller runs it before other background jobs.
        var blockerStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var releaseBlocker = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var startOrder = new List<string>();
        var orderLock = new object();

        var cache1 = new PreviewCacheManager(
            cacheDirectory: Path.Combine(_workDir, "cache-prio-1"),
            sizeLimitBytes: 1024 * 1024,
            maxConcurrentExtractions: 1,
            extractor: async (_, entryPath, dest, _, _, _, _, ct) =>
            {
                if (entryPath == "blocker.jpg")
                {
                    blockerStarted.TrySetResult();
                    await releaseBlocker.Task.WaitAsync(ct);
                }
                else
                {
                    lock (orderLock) startOrder.Add(entryPath);
                }
                File.WriteAllText(dest, entryPath);
            });

        var blockerTask = cache1.GetCachedFilePathAsync(archive, MakeEntry("blocker.jpg"), null, CodePageOption.Auto, null, PreviewPriority.Background);
        await blockerStarted.Task.WaitAsync(TimeSpan.FromSeconds(5));

        var bgQueuedTask = cache1.GetCachedFilePathAsync(archive, MakeEntry("bg-queued.jpg"), null, CodePageOption.Auto, null, PreviewPriority.Background);
        var promotedEntry = MakeEntry("promoted.jpg");
        var bgPromotedTask = cache1.GetCachedFilePathAsync(archive, promotedEntry, null, CodePageOption.Auto, null, PreviewPriority.Background);
        // Wait deterministically until both background jobs are queued in the gate
        var deadline1 = DateTime.UtcNow.AddSeconds(5);
        while (cache1.QueuedWaiterCount < 2 && DateTime.UtcNow < deadline1) await Task.Delay(5);
        Assert.Equal(2, cache1.QueuedWaiterCount);

        var fgQueuedTask = cache1.GetCachedFilePathAsync(archive, MakeEntry("fg-queued.jpg"), null, CodePageOption.Auto, null, PreviewPriority.Foreground);
        // Promote bgPromotedTask by joining it with a foreground caller
        var fgJoinTask = cache1.GetCachedFilePathAsync(archive, promotedEntry, null, CodePageOption.Auto, null, PreviewPriority.Foreground);
        var deadline2 = DateTime.UtcNow.AddSeconds(5);
        while (cache1.QueuedWaiterCount < 3 && DateTime.UtcNow < deadline2) await Task.Delay(5);
        Assert.Equal(3, cache1.QueuedWaiterCount);

        releaseBlocker.TrySetResult();
        await Task.WhenAll(blockerTask, bgQueuedTask, bgPromotedTask, fgQueuedTask, fgJoinTask).WaitAsync(TimeSpan.FromSeconds(5));

        Assert.Equal(3, startOrder.Count);
        Assert.Equal("bg-queued.jpg", startOrder[^1]);
    }

    [Fact]
    public async Task StandardZipPreview_ExtractsViaFastRoute_AndHitsCacheWithoutRescan()
    {
        var zipPath = Path.Combine(_workDir, "images.zip");
        var payload = Encoding.UTF8.GetBytes("hello-fast-zip-preview-payload");
        using (var zip = ZipFile.Open(zipPath, ZipArchiveMode.Create))
        {
            var e = zip.CreateEntry("photos/sample.txt", ZipCompressionLevel.Optimal);
            using var s = e.Open();
            s.Write(payload, 0, payload.Length);
        }

        int scans = 0;
        var cacheDir = Path.Combine(_workDir, "cache-fast-zip");
        var cache = new PreviewCacheManager(
            cacheDirectory: cacheDir,
            sizeLimitBytes: 1024 * 1024,
            maxConcurrentExtractions: 3,
            onDirectoryScan: () => Interlocked.Increment(ref scans));

        var entry = MakeEntry("photos/sample.txt", (ulong)payload.Length);
        var first = await cache.GetCachedFilePathAsync(zipPath, entry, null, CodePageOption.Auto, null);
        Assert.Equal(payload, File.ReadAllBytes(first));

        int scansAfterMiss = scans;
        var second = await cache.GetCachedFilePathAsync(zipPath, entry, null, CodePageOption.Auto, null);
        Assert.Equal(first, second);
        Assert.Equal(scansAfterMiss, scans);
    }

    [Fact]
    public void PrepareThumbnailForWeb_DownscalesLargeTgaAndPpmToSmallPng()
    {
        // Build a 640x480 24-bit uncompressed TGA (~921 KB)
        var tgaPath = Path.Combine(_workDir, "large.tga");
        WriteSolidTga(tgaPath, 640, 480, 40, 120, 200);

        var tgaThumb = PreviewImageTranscoder.PrepareThumbnailForWeb(tgaPath, "tga", maxDimension: 120);
        Assert.True(tgaThumb.Supported);
        Assert.True(tgaThumb.IsTranscoded);
        Assert.Equal(120, tgaThumb.Width);
        Assert.Equal(90, tgaThumb.Height);
        Assert.True(File.Exists(tgaThumb.DisplayFilePath));
        Assert.True(new FileInfo(tgaThumb.DisplayFilePath).Length < new FileInfo(tgaPath).Length / 20);
        AssertPngDimensions(tgaThumb.DisplayFilePath, 120, 90);

        // Cache hit on second call returns same thumbnail file
        var tgaThumb2 = PreviewImageTranscoder.PrepareThumbnailForWeb(tgaPath, "tga", maxDimension: 120);
        Assert.Equal(tgaThumb.DisplayFilePath, tgaThumb2.DisplayFilePath);
        Assert.Equal(120, tgaThumb2.Width);
        Assert.Equal(90, tgaThumb2.Height);

        // Build a 640x320 P6 PPM (~614 KB)
        var ppmPath = Path.Combine(_workDir, "wide.ppm");
        WriteSolidPpm(ppmPath, 640, 320, 220, 80, 30);

        var ppmThumb = PreviewImageTranscoder.PrepareThumbnailForWeb(ppmPath, "ppm", maxDimension: 120);
        Assert.True(ppmThumb.Supported);
        Assert.True(ppmThumb.IsTranscoded);
        Assert.Equal(120, ppmThumb.Width);
        Assert.Equal(60, ppmThumb.Height);
        AssertPngDimensions(ppmThumb.DisplayFilePath, 120, 60);
    }

    [Fact]
    public void PrepareThumbnailForWeb_IcnsPrefersSmallestSuitableChunk()
    {
        var icnsPath = Path.Combine(_workDir, "app.icns");
        var smallPng = CreateMinimalPng(128, 128);
        var largePng = CreateMinimalPng(512, 512, padBytes: 4096);
        WriteIcns(icnsPath, [("ic07", smallPng), ("ic09", largePng)]);

        var full = PreviewImageTranscoder.PrepareForWebPreview(icnsPath, "icns");
        Assert.True(full.Supported);
        Assert.Equal(512, full.Width);
        Assert.Equal(512, full.Height);

        var thumb = PreviewImageTranscoder.PrepareThumbnailForWeb(icnsPath, "icns", maxDimension: 128);
        Assert.True(thumb.Supported);
        Assert.Equal(128, thumb.Width);
        Assert.Equal(128, thumb.Height);
        Assert.True(new FileInfo(thumb.DisplayFilePath).Length < new FileInfo(full.DisplayFilePath).Length);
    }

    [Fact]
    public void PrepareThumbnailForWeb_CameraRawPrefersSmallerSuitableEmbeddedJpeg()
    {
        var rawPath = Path.Combine(_workDir, "photo.cr2");
        var smallJpeg = CreateSyntheticJpeg(160, 120, payloadSize: 2048);
        var largeJpeg = CreateSyntheticJpeg(1600, 1200, payloadSize: 16384);
        using (var fs = File.Create(rawPath))
        {
            fs.Write(new byte[64]); // RAW header padding
            fs.Write(smallJpeg);
            fs.Write(new byte[64]);
            fs.Write(largeJpeg);
        }

        var full = PreviewImageTranscoder.PrepareForWebPreview(rawPath, "cr2");
        Assert.True(full.Supported);
        Assert.Equal(1600, full.Width);
        Assert.Equal(1200, full.Height);

        var thumb = PreviewImageTranscoder.PrepareThumbnailForWeb(rawPath, "cr2", maxDimension: 160);
        Assert.True(thumb.Supported);
        Assert.Equal(160, thumb.Width);
        Assert.Equal(120, thumb.Height);
        Assert.True(new FileInfo(thumb.DisplayFilePath).Length < new FileInfo(full.DisplayFilePath).Length);
    }

    [Fact]
    public void PrepareThumbnailForWeb_SmallNativeFormatsReuseOriginalAndReadDimensions()
    {
        var gifPath = Path.Combine(_workDir, "tiny.gif");
        var gif = new byte[14];
        Encoding.ASCII.GetBytes("GIF89a").CopyTo(gif, 0);
        BinaryPrimitives.WriteUInt16LittleEndian(gif.AsSpan(6, 2), 80);
        BinaryPrimitives.WriteUInt16LittleEndian(gif.AsSpan(8, 2), 60);
        File.WriteAllBytes(gifPath, gif);

        var gifThumb = PreviewImageTranscoder.PrepareThumbnailForWeb(gifPath, "gif", maxDimension: 160);
        Assert.True(gifThumb.Supported);
        Assert.False(gifThumb.IsTranscoded);
        Assert.Equal(gifPath, gifThumb.DisplayFilePath);
        Assert.Equal(80, gifThumb.Width);
        Assert.Equal(60, gifThumb.Height);

        var bmpPath = Path.Combine(_workDir, "tiny.bmp");
        var bmp = new byte[54];
        bmp[0] = (byte)'B';
        bmp[1] = (byte)'M';
        BinaryPrimitives.WriteInt32LittleEndian(bmp.AsSpan(14, 4), 40);
        BinaryPrimitives.WriteInt32LittleEndian(bmp.AsSpan(18, 4), 100);
        BinaryPrimitives.WriteInt32LittleEndian(bmp.AsSpan(22, 4), 50);
        File.WriteAllBytes(bmpPath, bmp);

        var bmpThumb = PreviewImageTranscoder.PrepareThumbnailForWeb(bmpPath, "bmp", maxDimension: 160);
        Assert.True(bmpThumb.Supported);
        Assert.False(bmpThumb.IsTranscoded);
        Assert.Equal(bmpPath, bmpThumb.DisplayFilePath);
        Assert.Equal(100, bmpThumb.Width);
        Assert.Equal(50, bmpThumb.Height);

        var webpPath = Path.Combine(_workDir, "tiny.webp");
        var webp = new byte[32];
        Encoding.ASCII.GetBytes("RIFF").CopyTo(webp, 0);
        Encoding.ASCII.GetBytes("WEBPVP8L").CopyTo(webp, 8);
        webp[20] = 0x2F;
        uint packed = (uint)(90 - 1) | ((uint)(70 - 1) << 14);
        BinaryPrimitives.WriteUInt32LittleEndian(webp.AsSpan(21, 4), packed);
        File.WriteAllBytes(webpPath, webp);

        var webpThumb = PreviewImageTranscoder.PrepareThumbnailForWeb(webpPath, "webp", maxDimension: 160);
        Assert.True(webpThumb.Supported);
        Assert.False(webpThumb.IsTranscoded);
        Assert.Equal(webpPath, webpThumb.DisplayFilePath);
        Assert.Equal(90, webpThumb.Width);
        Assert.Equal(70, webpThumb.Height);
    }

    [Fact]
    public void PrepareThumbnailForWeb_WicDownscaleKeepsPixelsAndColors()
    {
        if (!OperatingSystem.IsWindows()) return;

        // Large browser-native images are downscaled through WIC. This used to corrupt the native heap
        // (CopyPixels marshaled its buffer as a SAFEARRAY) and, once fixed, came back with red/blue swapped.
        var bmpPath = Path.Combine(_workDir, "large.bmp");
        WriteSolidBmp(bmpPath, 640, 480, 220, 80, 30);

        for (int i = 0; i < 20; i++)
        {
            var copy = Path.Combine(_workDir, $"large{i}.bmp");
            File.Copy(bmpPath, copy);
            var thumb = PreviewImageTranscoder.PrepareThumbnailForWeb(copy, "bmp", maxDimension: 120);
            Assert.True(thumb.Supported);
            Assert.True(thumb.IsTranscoded);
            Assert.Equal(120, thumb.Width);
            Assert.Equal(90, thumb.Height);
            AssertPngDimensions(thumb.DisplayFilePath, 120, 90);
            var (r, g, b) = ReadUnfilteredRgbaPngPixel(thumb.DisplayFilePath, 60, 45);
            Assert.Equal((220, 80, 30), (r, g, b));
        }
    }

    private static void WriteSolidBmp(string path, int width, int height, byte r, byte g, byte b)
    {
        int rowBytes = (width * 3 + 3) & ~3;
        var buf = new byte[54 + rowBytes * height];
        buf[0] = (byte)'B';
        buf[1] = (byte)'M';
        BinaryPrimitives.WriteInt32LittleEndian(buf.AsSpan(2, 4), buf.Length);
        BinaryPrimitives.WriteInt32LittleEndian(buf.AsSpan(10, 4), 54);
        BinaryPrimitives.WriteInt32LittleEndian(buf.AsSpan(14, 4), 40);
        BinaryPrimitives.WriteInt32LittleEndian(buf.AsSpan(18, 4), width);
        BinaryPrimitives.WriteInt32LittleEndian(buf.AsSpan(22, 4), height);
        BinaryPrimitives.WriteInt16LittleEndian(buf.AsSpan(26, 2), 1);
        BinaryPrimitives.WriteInt16LittleEndian(buf.AsSpan(28, 2), 24);
        for (int y = 0; y < height; y++)
        {
            for (int x = 0; x < width; x++)
            {
                int off = 54 + y * rowBytes + x * 3;
                buf[off] = b;
                buf[off + 1] = g;
                buf[off + 2] = r;
            }
        }
        File.WriteAllBytes(path, buf);
    }

    // Reads one pixel from a PNG written by EncodeRgbaToPng (8-bit RGBA, filter "None" on every row).
    private static (byte R, byte G, byte B) ReadUnfilteredRgbaPngPixel(string path, int x, int y)
    {
        var data = File.ReadAllBytes(path);
        int width = BinaryPrimitives.ReadInt32BigEndian(data.AsSpan(16, 4));
        Assert.Equal(6, data[25]); // RGBA
        using var idat = new MemoryStream();
        for (int p = 8; p < data.Length;)
        {
            int len = BinaryPrimitives.ReadInt32BigEndian(data.AsSpan(p, 4));
            if (Encoding.ASCII.GetString(data, p + 4, 4) == "IDAT") idat.Write(data, p + 8, len);
            p += 12 + len;
        }
        idat.Position = 0;
        using var z = new ZLibStream(idat, CompressionMode.Decompress);
        using var raw = new MemoryStream();
        z.CopyTo(raw);
        var px = raw.GetBuffer();
        int rowBytes = width * 4 + 1;
        Assert.Equal(0, px[y * rowBytes]);
        int o = y * rowBytes + 1 + x * 4;
        return (px[o], px[o + 1], px[o + 2]);
    }

    private static void WriteSolidTga(string path, int width, int height, byte r, byte g, byte b)
    {
        var buf = new byte[18 + width * height * 3];
        buf[2] = 2; // uncompressed true-color
        BinaryPrimitives.WriteUInt16LittleEndian(buf.AsSpan(12, 2), (ushort)width);
        BinaryPrimitives.WriteUInt16LittleEndian(buf.AsSpan(14, 2), (ushort)height);
        buf[16] = 24;
        buf[17] = 0x20; // top-origin
        for (int i = 0; i < width * height; i++)
        {
            int off = 18 + i * 3;
            buf[off] = b;
            buf[off + 1] = g;
            buf[off + 2] = r;
        }
        File.WriteAllBytes(path, buf);
    }

    private static void WriteSolidPpm(string path, int width, int height, byte r, byte g, byte b)
    {
        var header = Encoding.ASCII.GetBytes($"P6\n{width} {height}\n255\n");
        var buf = new byte[header.Length + width * height * 3];
        Buffer.BlockCopy(header, 0, buf, 0, header.Length);
        for (int i = 0; i < width * height; i++)
        {
            int off = header.Length + i * 3;
            buf[off] = r;
            buf[off + 1] = g;
            buf[off + 2] = b;
        }
        File.WriteAllBytes(path, buf);
    }

    private static byte[] CreateMinimalPng(int width, int height, int padBytes = 0)
    {
        using var ms = new MemoryStream();
        ms.Write(new byte[] { 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A });
        var ihdr = new byte[13];
        BinaryPrimitives.WriteInt32BigEndian(ihdr.AsSpan(0, 4), width);
        BinaryPrimitives.WriteInt32BigEndian(ihdr.AsSpan(4, 4), height);
        ihdr[8] = 8;
        ihdr[9] = 6;
        WriteChunk(ms, "IHDR", ihdr);
        if (padBytes > 0)
        {
            WriteChunk(ms, "tEXt", new byte[padBytes]);
        }
        WriteChunk(ms, "IEND", Array.Empty<byte>());
        return ms.ToArray();
    }

    private static void WriteChunk(Stream s, string type, byte[] data)
    {
        Span<byte> len = stackalloc byte[4];
        BinaryPrimitives.WriteInt32BigEndian(len, data.Length);
        s.Write(len);
        s.Write(Encoding.ASCII.GetBytes(type));
        if (data.Length > 0) s.Write(data);
        s.Write(new byte[4]); // dummy CRC for header-only synthetic fixtures
    }

    private static void WriteIcns(string path, (string Type, byte[] Payload)[] chunks)
    {
        int totalLen = 8 + chunks.Sum(c => 8 + c.Payload.Length);
        using var ms = new MemoryStream(totalLen);
        ms.Write(Encoding.ASCII.GetBytes("icns"));
        Span<byte> len = stackalloc byte[4];
        BinaryPrimitives.WriteInt32BigEndian(len, totalLen);
        ms.Write(len);
        foreach (var (type, payload) in chunks)
        {
            ms.Write(Encoding.ASCII.GetBytes(type));
            BinaryPrimitives.WriteInt32BigEndian(len, 8 + payload.Length);
            ms.Write(len);
            ms.Write(payload);
        }
        File.WriteAllBytes(path, ms.ToArray());
    }

    private static byte[] CreateSyntheticJpeg(int width, int height, int payloadSize)
    {
        using var ms = new MemoryStream();
        ms.Write(new byte[] { 0xFF, 0xD8 }); // SOI
        // SOF0 marker
        ms.Write(new byte[] { 0xFF, 0xC0, 0x00, 0x0B, 0x08 });
        ms.Write(new byte[] { (byte)(height >> 8), (byte)(height & 0xFF) });
        ms.Write(new byte[] { (byte)(width >> 8), (byte)(width & 0xFF) });
        ms.Write(new byte[] { 0x01, 0x01, 0x11, 0x00 });
        // SOS marker + entropy bytes (no 0xFF)
        ms.Write(new byte[] { 0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00 });
        var entropy = new byte[payloadSize];
        Array.Fill(entropy, (byte)0x55);
        ms.Write(entropy);
        ms.Write(new byte[] { 0xFF, 0xD9 }); // EOI
        return ms.ToArray();
    }

    private static void AssertPngDimensions(string path, int expectedW, int expectedH)
    {
        var header = new byte[24];
        using (var fs = File.OpenRead(path))
        {
            Assert.Equal(24, fs.Read(header, 0, 24));
        }
        Assert.Equal(0x89, header[0]);
        Assert.Equal((byte)'P', header[1]);
        Assert.Equal((byte)'N', header[2]);
        Assert.Equal((byte)'G', header[3]);
        Assert.Equal(expectedW, BinaryPrimitives.ReadInt32BigEndian(header.AsSpan(16, 4)));
        Assert.Equal(expectedH, BinaryPrimitives.ReadInt32BigEndian(header.AsSpan(20, 4)));
    }
}
