using System.Runtime.InteropServices;

namespace ParcelZip.App.Interop;

/// <summary>
/// Direct Win32 / WinRT COM ABI interop for Windows built-in PDF rendering (<c>Windows.Data.Pdf</c>)
/// and Shell media duration properties (<c>IShellItem2</c> / <c>PKEY_Media_Duration</c>), avoiding
/// the ~6 MB <c>Microsoft.Windows.SDK.NET.dll</c> + <c>WinRT.Runtime.dll</c> projection packages.
/// </summary>
internal static unsafe class NativeMediaInterop
{
    private const int S_OK = 0;
    private const int S_FALSE = 1;
    private const int RO_INIT_MULTITHREADED = 1;
    private const uint FileAccessModeRead = 0;
    private const uint FileAccessModeReadWrite = 1;
    private const int AsyncStatusStarted = 0;
    private const int AsyncStatusCompleted = 1;

    private static readonly Guid IidIShellItem2 = new("7e9fb0d3-919f-4307-ab2e-9b1860310c93");
    private static readonly Guid IidIRandomAccessStream = new("905a0fe1-bc53-11df-8c49-001e4fc686da");
    private static readonly Guid IidIAsyncInfo = new("00000036-0000-0000-c000-000000000046");
    private static readonly Guid IidIClosable = new("30d5a829-7fa4-4026-83bb-d75bae4ea99e");
    private static readonly Guid IidIPdfDocumentStatics = new("433a0b5f-c007-4788-90f2-08143d922599");
    private static readonly Guid IidIPdfPageRenderOptions = new("3c98056f-b7cf-4c29-9a04-52d90267f425");

    // PKEY_Media_Duration = {64440490-4C8B-11D1-8B70-080036B11A03}, pid 3 (100ns units)
    private static readonly PropertyKey PKeyMediaDuration = new(
        new Guid(0x64440490, 0x4C8B, 0x11D1, 0x8B, 0x70, 0x08, 0x00, 0x36, 0xB1, 0x1A, 0x03), 3);

    [StructLayout(LayoutKind.Sequential)]
    private readonly struct PropertyKey(Guid fmtid, uint pid)
    {
        public readonly Guid FmtId = fmtid;
        public readonly uint Pid = pid;
    }

    [StructLayout(LayoutKind.Sequential)]
    private readonly struct WinRtColor(byte a, byte r, byte g, byte b)
    {
        public readonly byte A = a;
        public readonly byte R = r;
        public readonly byte G = g;
        public readonly byte B = b;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct HStringHeader
    {
        public nint Reserved1;
        public nint Reserved2;
        public nint Reserved3;
        public nint Reserved4;
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = true)]
    private static extern int SHCreateItemFromParsingName(string path, nint pbc, ref Guid riid, out nint ppv);

    [DllImport("shcore.dll", CharSet = CharSet.Unicode, PreserveSig = true)]
    private static extern int CreateRandomAccessStreamOnFile(string filePath, uint accessMode, ref Guid riid, out nint ppv);

    [DllImport("combase.dll", PreserveSig = true)]
    private static extern int RoInitialize(int initType);

    [DllImport("combase.dll", PreserveSig = true)]
    private static extern void RoUninitialize();

    [DllImport("combase.dll", CharSet = CharSet.Unicode, PreserveSig = true)]
    private static extern int WindowsCreateStringReference(
        char* sourceString, uint length, out HStringHeader hstringHeader, out nint hstring);

    [DllImport("combase.dll", PreserveSig = true)]
    private static extern int RoGetActivationFactory(nint activatableClassId, ref Guid iid, out nint factory);

    [DllImport("combase.dll", PreserveSig = true)]
    private static extern int RoActivateInstance(nint activatableClassId, out nint instance);

    /// <summary>
    /// Formats a media duration given in Windows 100-nanosecond ticks as <c>M:SS</c>, or null if non-positive.
    /// </summary>
    internal static string? FormatDuration100Ns(ulong duration100Ns)
    {
        if (duration100Ns == 0) return null;
        var seconds = (long)Math.Round(duration100Ns / 10_000_000.0, MidpointRounding.AwayFromZero);
        return seconds > 0 ? $"{seconds / 60}:{seconds % 60:00}" : null;
    }

    /// <summary>
    /// Reads the duration of a video/audio file via the Windows Shell Property System (<c>PKEY_Media_Duration</c>).
    /// </summary>
    public static Task<string?> TryGetVideoDurationAsync(string filePath, CancellationToken ct) =>
        Task.Run(() =>
        {
            if (ct.IsCancellationRequested || string.IsNullOrWhiteSpace(filePath)) return null;
            int roHr = RoInitialize(RO_INIT_MULTITHREADED);
            bool uninit = roHr is S_OK or S_FALSE;
            nint shellItem2 = 0;
            try
            {
                Guid iid = IidIShellItem2;
                if (SHCreateItemFromParsingName(filePath, 0, ref iid, out shellItem2) != S_OK || shellItem2 == 0)
                    return null;

                PropertyKey key = PKeyMediaDuration;
                var getUInt64 = (delegate* unmanaged[Stdcall]<nint, PropertyKey*, ulong*, int>)GetVtblSlot(shellItem2, 19);
                ulong duration100Ns = 0;
                int hr = getUInt64(shellItem2, &key, &duration100Ns);
                return hr == S_OK ? FormatDuration100Ns(duration100Ns) : null;
            }
            catch
            {
                return null;
            }
            finally
            {
                Release(ref shellItem2);
                if (uninit) RoUninitialize();
            }
        }, ct);

    /// <summary>
    /// Renders page 0 of a PDF file to a PNG file using Windows' built-in <c>Windows.Data.Pdf</c> engine.
    /// Returns true on success (having written <paramref name="tempPngPath"/>); false on encrypted/damaged/unsupported PDFs.
    /// </summary>
    public static Task<bool> TryRenderPdfFirstPageToPngAsync(
        string pdfPath, int destinationWidth, string tempPngPath, CancellationToken ct = default) =>
        Task.Run(() => RenderPdfFirstPageToPngSync(pdfPath, destinationWidth, tempPngPath, ct), ct);

    private static bool RenderPdfFirstPageToPngSync(
        string pdfPath, int destinationWidth, string tempPngPath, CancellationToken ct)
    {
        if (ct.IsCancellationRequested || string.IsNullOrWhiteSpace(pdfPath) || !File.Exists(pdfPath))
            return false;

        int roHr = RoInitialize(RO_INIT_MULTITHREADED);
        bool uninit = roHr is S_OK or S_FALSE;

        nint inputRas = 0;
        nint factory = 0;
        nint loadOp = 0;
        nint pdfDoc = 0;
        nint pdfPage = 0;
        nint optionsInspectable = 0;
        nint options = 0;
        nint outputRas = 0;
        nint renderAction = 0;

        try
        {
            // Ensure target temp file exists before opening it as a writable IRandomAccessStream.
            using (File.Create(tempPngPath)) { }

            Guid rasIid = IidIRandomAccessStream;
            if (CreateRandomAccessStreamOnFile(pdfPath, FileAccessModeRead, ref rasIid, out inputRas) != S_OK || inputRas == 0)
                return false;

            if (!TryGetActivationFactory("Windows.Data.Pdf.PdfDocument", IidIPdfDocumentStatics, out factory))
                return false;

            // IPdfDocumentStatics::LoadFromStreamAsync (vtable slot 8)
            var loadFromStream = (delegate* unmanaged[Stdcall]<nint, nint, nint*, int>)GetVtblSlot(factory, 8);
            if (loadFromStream(factory, inputRas, &loadOp) != S_OK || loadOp == 0)
                return false;

            if (!WaitWinRtSync(loadOp, TimeSpan.FromSeconds(15), ct))
                return false;

            // IAsyncOperation<PdfDocument>::GetResults (vtable slot 8)
            var getDocResults = (delegate* unmanaged[Stdcall]<nint, nint*, int>)GetVtblSlot(loadOp, 8);
            if (getDocResults(loadOp, &pdfDoc) != S_OK || pdfDoc == 0)
                return false;

            // IPdfDocument::get_PageCount (vtable slot 7)
            var getPageCount = (delegate* unmanaged[Stdcall]<nint, uint*, int>)GetVtblSlot(pdfDoc, 7);
            uint pageCount = 0;
            if (getPageCount(pdfDoc, &pageCount) != S_OK || pageCount == 0)
                return false;

            // IPdfDocument::GetPage (vtable slot 6)
            var getPage = (delegate* unmanaged[Stdcall]<nint, uint, nint*, int>)GetVtblSlot(pdfDoc, 6);
            if (getPage(pdfDoc, 0, &pdfPage) != S_OK || pdfPage == 0)
                return false;

            if (!TryActivateInstance("Windows.Data.Pdf.PdfPageRenderOptions", out optionsInspectable))
                return false;
            if (!TryQueryInterface(optionsInspectable, IidIPdfPageRenderOptions, out options))
                return false;

            // IPdfPageRenderOptions::put_DestinationWidth (slot 9) & put_BackgroundColor (slot 13)
            var putDestWidth = (delegate* unmanaged[Stdcall]<nint, uint, int>)GetVtblSlot(options, 9);
            if (putDestWidth(options, (uint)Math.Max(64, destinationWidth)) != S_OK)
                return false;

            var putBgColor = (delegate* unmanaged[Stdcall]<nint, WinRtColor, int>)GetVtblSlot(options, 13);
            if (putBgColor(options, new WinRtColor(255, 255, 255, 255)) != S_OK)
                return false;

            rasIid = IidIRandomAccessStream;
            if (CreateRandomAccessStreamOnFile(tempPngPath, FileAccessModeReadWrite, ref rasIid, out outputRas) != S_OK || outputRas == 0)
                return false;

            // IPdfPage::RenderWithOptionsToStreamAsync (vtable slot 7)
            var renderWithOptions = (delegate* unmanaged[Stdcall]<nint, nint, nint, nint*, int>)GetVtblSlot(pdfPage, 7);
            if (renderWithOptions(pdfPage, outputRas, options, &renderAction) != S_OK || renderAction == 0)
                return false;

            if (!WaitWinRtSync(renderAction, TimeSpan.FromSeconds(15), ct))
                return false;

            // IAsyncAction::GetResults (vtable slot 8)
            var getRenderResults = (delegate* unmanaged[Stdcall]<nint, int>)GetVtblSlot(renderAction, 8);
            if (getRenderResults(renderAction) != S_OK)
                return false;

            // Close and release the output file handle before checking length / moving.
            CloseAndRelease(ref outputRas);
            CloseAndRelease(ref pdfPage);
            Release(ref pdfDoc);
            CloseAndRelease(ref inputRas);

            var info = new FileInfo(tempPngPath);
            return info.Exists && info.Length > 8;
        }
        catch
        {
            return false;
        }
        finally
        {
            CloseAsyncInfo(renderAction);
            Release(ref renderAction);
            CloseAndRelease(ref outputRas);
            Release(ref options);
            Release(ref optionsInspectable);
            CloseAndRelease(ref pdfPage);
            Release(ref pdfDoc);
            CloseAsyncInfo(loadOp);
            Release(ref loadOp);
            Release(ref factory);
            CloseAndRelease(ref inputRas);
            if (uninit) RoUninitialize();
        }
    }

    private static bool WaitWinRtSync(nint asyncObj, TimeSpan timeout, CancellationToken ct)
    {
        if (!TryQueryInterface(asyncObj, IidIAsyncInfo, out nint asyncInfo))
            return false;
        try
        {
            var getStatus = (delegate* unmanaged[Stdcall]<nint, int*, int>)GetVtblSlot(asyncInfo, 7);
            var cancel = (delegate* unmanaged[Stdcall]<nint, int>)GetVtblSlot(asyncInfo, 9);
            var deadline = Environment.TickCount64 + (long)timeout.TotalMilliseconds;
            int delayMs = 2;
            while (true)
            {
                int status = 0;
                if (getStatus(asyncInfo, &status) != S_OK)
                    return false;
                if (status == AsyncStatusCompleted)
                    return true;
                if (status != AsyncStatusStarted)
                    return false;
                if (ct.IsCancellationRequested || Environment.TickCount64 >= deadline)
                {
                    cancel(asyncInfo);
                    return false;
                }
                Thread.Sleep(delayMs);
                if (delayMs < 16) delayMs *= 2;
            }
        }
        finally
        {
            Release(ref asyncInfo);
        }
    }

    private static bool TryGetActivationFactory(string className, Guid iid, out nint factory)
    {
        factory = 0;
        fixed (char* ptr = className)
        {
            if (WindowsCreateStringReference(ptr, (uint)className.Length, out _, out nint hstr) != S_OK)
                return false;
            return RoGetActivationFactory(hstr, ref iid, out factory) == S_OK && factory != 0;
        }
    }

    private static bool TryActivateInstance(string className, out nint instance)
    {
        instance = 0;
        fixed (char* ptr = className)
        {
            if (WindowsCreateStringReference(ptr, (uint)className.Length, out _, out nint hstr) != S_OK)
                return false;
            return RoActivateInstance(hstr, out instance) == S_OK && instance != 0;
        }
    }

    private static bool TryQueryInterface(nint obj, Guid iid, out nint result)
    {
        result = 0;
        if (obj == 0) return false;
        nint queried = 0;
        var qi = (delegate* unmanaged[Stdcall]<nint, Guid*, nint*, int>)GetVtblSlot(obj, 0);
        if (qi(obj, &iid, &queried) != S_OK || queried == 0) return false;
        result = queried;
        return true;
    }

    private static nint GetVtblSlot(nint obj, int slot) => ((nint*)*(nint*)obj)[slot];

    private static void CloseAsyncInfo(nint asyncObj)
    {
        if (asyncObj == 0) return;
        if (!TryQueryInterface(asyncObj, IidIAsyncInfo, out nint info)) return;
        try
        {
            var close = (delegate* unmanaged[Stdcall]<nint, int>)GetVtblSlot(info, 10);
            _ = close(info);
        }
        finally
        {
            Release(ref info);
        }
    }

    private static void CloseAndRelease(ref nint obj)
    {
        if (obj == 0) return;
        if (TryQueryInterface(obj, IidIClosable, out nint closable))
        {
            try
            {
                var close = (delegate* unmanaged[Stdcall]<nint, int>)GetVtblSlot(closable, 6);
                _ = close(closable);
            }
            finally
            {
                Release(ref closable);
            }
        }
        Release(ref obj);
    }

    private static void Release(ref nint obj)
    {
        nint ptr = obj;
        if (ptr == 0) return;
        obj = 0;
        var release = (delegate* unmanaged[Stdcall]<nint, uint>)GetVtblSlot(ptr, 2);
        _ = release(ptr);
    }
}
