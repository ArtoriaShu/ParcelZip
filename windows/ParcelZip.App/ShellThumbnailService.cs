using System.Collections.Concurrent;
using System.Drawing;
using System.Drawing.Imaging;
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
        return RunSta(() => Render(filePath, size, SiigbfThumbnailOnly | SiigbfBiggerSizeOk, output)
                            ?? Render(filePath, size, SiigbfIconOnly | SiigbfBiggerSizeOk, output))
               ?? TypeIconPng(extension, size);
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
    public static string? TypeIconPng(string extension, int size)
    {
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
            return RunSta(() => Render(placeholder, size, SiigbfIconOnly | SiigbfBiggerSizeOk, output));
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

    private static readonly Lazy<BlockingCollection<Action>> StaQueue = new(() =>
    {
        var queue = new BlockingCollection<Action>();
        var worker = new Thread(() =>
        {
            foreach (var job in queue.GetConsumingEnumerable())
            {
                try { job(); } catch { }
            }
        })
        {
            IsBackground = true,
            Name = "ParcelZip.ShellThumbnailSTA"
        };
        worker.SetApartmentState(ApartmentState.STA);
        worker.Start();
        return queue;
    });

    /// <summary>Shell thumbnail handlers are COM objects that expect a single-threaded apartment.</summary>
    private static T? RunSta<T>(Func<T?> work) where T : class
    {
        var done = new ManualResetEventSlim(false);
        T? result = null;
        try
        {
            StaQueue.Value.Add(() =>
            {
                try { result = work(); }
                catch { result = null; }
                finally { done.Set(); }
            });
            done.Wait(TimeSpan.FromSeconds(15));
            return result;
        }
        finally
        {
            done.Dispose();
        }
    }
}
