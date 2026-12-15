using System.Collections.Concurrent;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using ParcelZip.Core.Services;

namespace ParcelZip.App;

/// <summary>
/// File Explorer's own thumbnails for the preview filmstrip's "All files" mode: the system's
/// thumbnail handlers (PDF page, video frame, Office document…) or, when a file type has none,
/// its Explorer type icon. Same idea as Quick Look thumbnails on macOS. PNGs are written into
/// the preview cache folder (served as https://parcelzip.preview/) and reused while it lives.
/// </summary>
internal static class ShellThumbnailService
{
    private const int SiigbfBiggerSizeOk = 0x1;
    private const int SiigbfIconOnly = 0x4;
    private const int SiigbfThumbnailOnly = 0x8;

    [StructLayout(LayoutKind.Sequential)]
    private struct NativeSize
    {
        public int Width;
        public int Height;
    }

    [ComImport, Guid("bcc18b79-ba16-442f-80c4-8a59c30c463b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellItemImageFactory
    {
        [PreserveSig]
        int GetImage(NativeSize size, int flags, out IntPtr phbm);
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = true)]
    private static extern int SHCreateItemFromParsingName(string path, IntPtr pbc, ref Guid riid,
        [MarshalAs(UnmanagedType.Interface)] out IShellItemImageFactory ppv);

    [DllImport("gdi32.dll")]
    private static extern bool DeleteObject(IntPtr hObject);

    /// <summary>
    /// Thumbnail of an extracted file: PDFs render their first page with Windows' built-in PDF
    /// engine (like Quick Look on macOS, no PDF thumbnail handler needed); other types use
    /// Explorer's thumbnail handler; anything else falls back to the type icon. Null on failure.
    /// </summary>
    public static async Task<string?> ThumbnailPngAsync(string filePath, string extension, int size)
    {
        var output = $"{filePath}.shell{size}.png";
        if (File.Exists(output)) return output;
        if (string.Equals(extension.TrimStart('.'), "pdf", StringComparison.OrdinalIgnoreCase))
        {
            var page = await PdfFirstPagePngAsync(filePath, size, output).ConfigureAwait(false);
            if (page is not null) return page;
        }
        return await RunStaAsync(extension, () => Render(filePath, size, SiigbfThumbnailOnly | SiigbfBiggerSizeOk, output)
                                                ?? Render(filePath, size, SiigbfIconOnly | SiigbfBiggerSizeOk, output)).ConfigureAwait(false)
               ?? await TypeIconPngAsync(extension, size).ConfigureAwait(false);
    }

    private static async Task<string?> PdfFirstPagePngAsync(string filePath, int size, string output)
    {
        try
        {
            var file = await Windows.Storage.StorageFile.GetFileFromPathAsync(filePath);
            var document = await Windows.Data.Pdf.PdfDocument.LoadFromFileAsync(file);
            if (document.PageCount == 0) return null;
            using var page = document.GetPage(0);
            using var stream = new Windows.Storage.Streams.InMemoryRandomAccessStream();
            var options = new Windows.Data.Pdf.PdfPageRenderOptions
            {
                DestinationWidth = (uint)Math.Max(64, size),
                BackgroundColor = Windows.UI.Color.FromArgb(255, 255, 255, 255),
            };
            await page.RenderToStreamAsync(stream, options);
            var temp = $"{output}.tmp.{Guid.NewGuid():N}";
            try
            {
                using (var target = File.Create(temp))
                {
                    stream.Seek(0);
                    await stream.AsStreamForRead().CopyToAsync(target).ConfigureAwait(false);
                }
                File.Move(temp, output, overwrite: true);
                PreviewCacheManager.Shared.NoteDerivedFileWritten(output);
                return output;
            }
            finally
            {
                WindowsPathSanitizer.SafeDeleteFile(temp, maxRetries: 1);
            }
        }
        catch
        {
            return null; // encrypted or damaged PDF: Explorer's handler / the type icon takes over
        }
    }

    /// <summary>
    /// Explorer's icon for a file type, without extracting anything: rendered from an empty
    /// placeholder file with that extension. Cached per extension and size.
    /// </summary>
    public static async Task<string?> TypeIconPngAsync(string extension, int size, CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();
        var ext = new string((extension ?? string.Empty).TrimStart('.').ToLowerInvariant()
            .Where(c => char.IsLetterOrDigit(c) || c is '_' or '-').Take(16).ToArray());
        if (ext.Length == 0) ext = "bin";
        var output = Path.Combine(PreviewCacheManager.Shared.CacheDirectory, $"typeicon-{ext}-{size}.png");
        if (File.Exists(output)) return output;
        try
        {
            var dir = Path.Combine(Path.GetTempPath(), "ParcelZip", "type-icons");
            Directory.CreateDirectory(dir);
            var placeholder = Path.Combine(dir, "file." + ext);
            if (!File.Exists(placeholder))
            {
                try
                {
                    using var _ = new FileStream(placeholder, FileMode.OpenOrCreate, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete);
                }
                catch { }
            }
            return await RunStaAsync(ext, () => Render(placeholder, size, SiigbfIconOnly | SiigbfBiggerSizeOk, output), cancellationToken)
                .ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch
        {
            return null;
        }
    }

    private static string? Render(string path, int size, int flags, string output)
    {
        var iid = typeof(IShellItemImageFactory).GUID;
        if (SHCreateItemFromParsingName(path, IntPtr.Zero, ref iid, out var factory) != 0 || factory is null) return null;
        IntPtr hbitmap = IntPtr.Zero;
        try
        {
            if (factory.GetImage(new NativeSize { Width = size, Height = size }, flags, out hbitmap) != 0 || hbitmap == IntPtr.Zero)
                return null;
            using var bitmap = ToArgbBitmap(hbitmap);
            var temp = $"{output}.tmp.{Guid.NewGuid():N}";
            try
            {
                bitmap.Save(temp, ImageFormat.Png);
                File.Move(temp, output, overwrite: true);
                PreviewCacheManager.Shared.NoteDerivedFileWritten(output);
                return output;
            }
            finally
            {
                WindowsPathSanitizer.SafeDeleteFile(temp, maxRetries: 1);
            }
        }
        catch
        {
            return null;
        }
        finally
        {
            if (hbitmap != IntPtr.Zero) DeleteObject(hbitmap);
            Marshal.ReleaseComObject(factory);
        }
    }

    /// <summary>
    /// Shell bitmaps are 32-bit with alpha, but Image.FromHbitmap drops it; copy the raw pixels into
    /// an ARGB bitmap. Opaque thumbnails (alpha all zero) are kept as they are.
    /// </summary>
    private static Bitmap ToArgbBitmap(IntPtr hbitmap)
    {
        using var raw = Image.FromHbitmap(hbitmap);
        var rect = new Rectangle(0, 0, raw.Width, raw.Height);
        var data = raw.LockBits(rect, ImageLockMode.ReadOnly, raw.PixelFormat);
        try
        {
            if (Image.GetPixelFormatSize(raw.PixelFormat) != 32) return new Bitmap(raw);
            bool hasAlpha = false;
            var row = new byte[Math.Abs(data.Stride)];
            for (int y = 0; y < data.Height && !hasAlpha; y++)
            {
                Marshal.Copy(data.Scan0 + y * data.Stride, row, 0, row.Length);
                for (int x = 3; x < data.Width * 4; x += 4)
                {
                    if (row[x] != 0) { hasAlpha = true; break; }
                }
            }
            if (!hasAlpha) return new Bitmap(raw);
            using var view = new Bitmap(data.Width, data.Height, data.Stride, PixelFormat.Format32bppArgb, data.Scan0);
            return new Bitmap(view);
        }
        finally
        {
            raw.UnlockBits(data);
        }
    }

    // ---- STA worker with hang recovery -------------------------------------------------------------------------
    // Third-party thumbnail handlers can hang forever inside GetImage. Callers never block a thread on them: they
    // await with a timeout. A worker that times out is abandoned (its queued jobs move to a fresh STA thread) and the
    // extension that hung is put on a short circuit breaker so the next filmstrip scroll does not hang it again.

    private static readonly TimeSpan StaJobTimeout = TimeSpan.FromSeconds(15);
    private static readonly TimeSpan BreakerOpenDuration = TimeSpan.FromMinutes(5);
    private const int BreakerTimeoutThreshold = 2;
    // Each abandoned worker is a thread stuck in foreign code; stop spawning replacements past this many.
    private const int MaxAbandonedWorkers = 4;

    private sealed class StaJob(Action run, Action abort)
    {
        public Action Run { get; } = run;
        /// <summary>Completes the waiting caller with "no thumbnail" without touching COM.</summary>
        public Action Abort { get; } = abort;
    }

    private sealed class StaWorker
    {
        public readonly BlockingCollection<StaJob> Queue = new();

        public StaWorker()
        {
            var thread = new Thread(() =>
            {
                foreach (var job in Queue.GetConsumingEnumerable())
                {
                    try { job.Run(); } catch { }
                }
            })
            {
                IsBackground = true,
                Name = "ParcelZip.ShellThumbnailSTA"
            };
            thread.SetApartmentState(ApartmentState.STA);
            thread.Start();
        }
    }

    private sealed class BreakerState
    {
        public int ConsecutiveTimeouts;
        public long OpenUntilTicks;
    }

    private static readonly object WorkerLock = new();
    private static StaWorker? _worker;
    private static int _abandonedWorkers;
    private static readonly ConcurrentDictionary<string, BreakerState> Breakers = new(StringComparer.OrdinalIgnoreCase);

    private static string BreakerKey(string extension)
    {
        var ext = (extension ?? string.Empty).TrimStart('.');
        return ext.Length == 0 ? "(none)" : ext;
    }

    private static bool IsBreakerOpen(string key) =>
        Breakers.TryGetValue(key, out var state) && Interlocked.Read(ref state.OpenUntilTicks) > DateTime.UtcNow.Ticks;

    private static bool TryEnqueue(StaJob job, out StaWorker? worker)
    {
        for (int attempt = 0; attempt < 2; attempt++)
        {
            lock (WorkerLock)
            {
                if (_worker is null && _abandonedWorkers < MaxAbandonedWorkers) _worker = new StaWorker();
                worker = _worker;
            }
            if (worker is null) return false; // Too many hung handlers this session.
            try
            {
                worker.Queue.Add(job);
                return true;
            }
            catch (InvalidOperationException)
            {
                // Abandoned between the lock and Add; retry on the replacement.
            }
        }
        worker = null;
        return false;
    }

    /// <summary>Shell thumbnail handlers are COM objects that expect a single-threaded apartment.</summary>
    private static async Task<T?> RunStaAsync<T>(string extension, Func<T?> work, CancellationToken cancellationToken = default) where T : class
    {
        var key = BreakerKey(extension);
        if (IsBreakerOpen(key)) return null;

        var tcs = new TaskCompletionSource<T?>(TaskCreationOptions.RunContinuationsAsynchronously);
        var started = new StrongBox<int>(0);
        var job = new StaJob(
            run: () =>
            {
                if (tcs.Task.IsCompleted) return; // Caller already gave up (timeout / cancellation).
                Volatile.Write(ref started.Value, 1);
                try { tcs.TrySetResult(work()); }
                catch { tcs.TrySetResult(null); }
            },
            abort: () => tcs.TrySetResult(null));
        if (!TryEnqueue(job, out var worker) || worker is null) return null;

        try
        {
            var result = await tcs.Task.WaitAsync(StaJobTimeout, cancellationToken).ConfigureAwait(false);
            if (Breakers.TryGetValue(key, out var state)) Interlocked.Exchange(ref state.ConsecutiveTimeouts, 0);
            return result;
        }
        catch (TimeoutException)
        {
            tcs.TrySetResult(null);
            // Either our handler hung or the job ahead of us did: the worker is stuck in both cases.
            AbandonWorker(worker);
            // Only a job that actually ran counts against its extension; one merely queued behind a hung
            // handler is no evidence that this file type is broken.
            if (Volatile.Read(ref started.Value) == 0) return null;
            var state = Breakers.GetOrAdd(key, _ => new BreakerState());
            if (Interlocked.Increment(ref state.ConsecutiveTimeouts) >= BreakerTimeoutThreshold)
            {
                Interlocked.Exchange(ref state.OpenUntilTicks, (DateTime.UtcNow + BreakerOpenDuration).Ticks);
                Interlocked.Exchange(ref state.ConsecutiveTimeouts, 0);
            }
            return null;
        }
        catch (OperationCanceledException)
        {
            tcs.TrySetResult(null);
            throw;
        }
    }

    /// <summary>
    /// Retires a worker whose current job hung: no new jobs go to it, and jobs still waiting in its queue move to a
    /// fresh STA thread (or are completed empty when no replacement may be created). The stuck thread exits on its
    /// own if the handler ever returns.
    /// </summary>
    private static void AbandonWorker(StaWorker stuck)
    {
        StaWorker? replacement;
        lock (WorkerLock)
        {
            if (!ReferenceEquals(_worker, stuck)) return; // Already replaced by another timed-out caller.
            _abandonedWorkers++;
            _worker = _abandonedWorkers < MaxAbandonedWorkers ? new StaWorker() : null;
            replacement = _worker;
            try { stuck.Queue.CompleteAdding(); } catch { }
        }
        while (stuck.Queue.TryTake(out var pending))
        {
            if (replacement is not null)
            {
                try
                {
                    replacement.Queue.Add(pending);
                    continue;
                }
                catch (InvalidOperationException) { }
            }
            try { pending.Abort(); } catch { }
        }
    }
}
