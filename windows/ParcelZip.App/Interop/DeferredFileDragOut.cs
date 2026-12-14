using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Drawing.Text;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;
using ComIDataObject = System.Runtime.InteropServices.ComTypes.IDataObject;

namespace ParcelZip.App.Interop;

/// <summary>
/// Metadata used to render a native Windows drag image before any archive extraction starts.
/// </summary>
public readonly record struct DragVisualDescriptor(
    string Label,
    int ItemCount,
    bool IsDirectory,
    string? RepresentativeExtension,
    bool IsDarkTheme);

/// <summary>
/// Result produced lazily when the user actually drops dragged entries onto Explorer or another app.
/// </summary>
public readonly record struct DeferredDragPayload(
    string? ScratchDirectory,
    IReadOnlyList<string> StagedPaths);

/// <summary>
/// Native OLE drag-out engine with zero-latency start, deferred extraction on actual drop,
/// IDataObjectAsyncCapability (IAsyncOperation) so Explorer copies asynchronously without freezing,
/// and IDragSourceHelper visual drag preview.
/// </summary>
public static class DeferredFileDragOut
{
    private const uint CF_HDROP = 15;
    private const uint GMEM_MOVEABLE = 0x0002;
    private const uint GMEM_ZEROINIT = 0x0040;
    private const uint DROPEFFECT_NONE = 0;
    private const uint DROPEFFECT_COPY = 1;
    private const uint DROPEFFECT_MOVE = 2;
    private const int VK_LBUTTON = 0x01;
    private const uint QS_ALLINPUT = 0x04FF;

    private const uint FILE_ATTRIBUTE_DIRECTORY = 0x00000010;
    private const uint FILE_ATTRIBUTE_NORMAL = 0x00000080;
    private const uint SHGFI_ICON = 0x000000100;
    private const uint SHGFI_LARGEICON = 0x000000000;
    private const uint SHGFI_USEFILEATTRIBUTES = 0x000000010;

    private const int S_OK = 0;
    private const int S_FALSE = 1;
    private const int E_FAIL = unchecked((int)0x80004005);
    private const int E_NOTIMPL = unchecked((int)0x80004001);
    private const int DV_E_FORMATETC = unchecked((int)0x80040064);
    private const int DRAGDROP_S_DROP = 0x00040100;
    private const int DRAGDROP_S_CANCEL = 0x00040101;
    private const int DRAGDROP_S_USEDEFAULTCURSORS = 0x00040102;
    private const uint MK_LBUTTON = 0x0001;
    private const uint GA_ROOT = 2;
    private const uint SWP_NOSIZE = 0x0001;
    private const uint SWP_NOZORDER = 0x0004;
    private const uint SWP_NOACTIVATE = 0x0010;
    private const uint SWP_SHOWWINDOW = 0x0040;
    private const int ULW_ALPHA = 0x02;
    private const byte AC_SRC_OVER = 0x00;
    private const byte AC_SRC_ALPHA = 0x01;
    private static readonly IntPtr HWND_TOPMOST = new(-1);
    private static readonly IntPtr IDC_ARROW = new(32512);

    private static readonly short CfPreferredDropEffect = unchecked((short)RegisterClipboardFormat("Preferred DropEffect"));
    private static readonly short CfInShellDragLoop = unchecked((short)RegisterClipboardFormat("InShellDragLoop"));

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern uint RegisterClipboardFormat(string lpszFormat);

    [DllImport("user32.dll")]
    private static extern short GetAsyncKeyState(int vKey);

    [DllImport("user32.dll")]
    private static extern bool ReleaseCapture();

    [DllImport("user32.dll")]
    private static extern bool GetCursorPos(out POINT lpPoint);

    [DllImport("user32.dll")]
    private static extern IntPtr WindowFromPoint(POINT point);

    [DllImport("user32.dll")]
    private static extern IntPtr GetAncestor(IntPtr hwnd, uint gaFlags);

    [DllImport("user32.dll")]
    private static extern IntPtr LoadCursor(IntPtr hInstance, IntPtr lpCursorName);

    [DllImport("user32.dll")]
    private static extern IntPtr SetCursor(IntPtr hCursor);

    [DllImport("user32.dll")]
    private static extern uint GetDpiForWindow(IntPtr hwnd);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int x, int y, int cx, int cy, uint uFlags);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr GetDC(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern int ReleaseDC(IntPtr hWnd, IntPtr hDC);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool UpdateLayeredWindow(
        IntPtr hwnd,
        IntPtr hdcDst,
        ref POINT pptDst,
        ref SIZE psize,
        IntPtr hdcSrc,
        ref POINT pptSrc,
        int crKey,
        ref BLENDFUNCTION pblend,
        int dwFlags);

    [DllImport("user32.dll")]
    private static extern uint MsgWaitForMultipleObjects(uint nCount, IntPtr pHandles, bool fWaitAll, uint dwMilliseconds, uint dwWakeMask);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool DestroyIcon(IntPtr hIcon);

    [DllImport("gdi32.dll", SetLastError = true)]
    private static extern IntPtr CreateCompatibleDC(IntPtr hdc);

    [DllImport("gdi32.dll", SetLastError = true)]
    private static extern bool DeleteDC(IntPtr hdc);

    [DllImport("gdi32.dll", SetLastError = true)]
    private static extern IntPtr SelectObject(IntPtr hdc, IntPtr hgdiobj);

    [DllImport("gdi32.dll")]
    private static extern bool DeleteObject(IntPtr hObject);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr GlobalAlloc(uint uFlags, UIntPtr dwBytes);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr GlobalLock(IntPtr hMem);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GlobalUnlock(IntPtr hMem);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr GlobalFree(IntPtr hMem);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern UIntPtr GlobalSize(IntPtr hMem);

    [DllImport("ole32.dll")]
    private static extern int DoDragDrop(ComIDataObject pDataObj, IDropSource pDropSource, uint dwOKEffects, out uint pdwEffect);

    [DllImport("ole32.dll")]
    private static extern void ReleaseStgMedium(ref STGMEDIUM pmedium);

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr SHGetFileInfo(
        string pszPath,
        uint dwFileAttributes,
        out SHFILEINFO psfi,
        uint cbFileInfo,
        uint uFlags);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct SHFILEINFO
    {
        public IntPtr hIcon;
        public int iIcon;
        public uint dwAttributes;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
        public string szDisplayName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 80)]
        public string szTypeName;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct DROPFILES
    {
        public uint pFiles;
        public int ptX;
        public int ptY;
        public int fNC;
        public int fWide;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SIZE
    {
        public int cx;
        public int cy;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct POINT
    {
        public int x;
        public int y;
    }

    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    private struct BLENDFUNCTION
    {
        public byte BlendOp;
        public byte BlendFlags;
        public byte SourceConstantAlpha;
        public byte AlphaFormat;
    }

    [ComImport, Guid("00000121-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDropSource
    {
        [PreserveSig] int QueryContinueDrag([MarshalAs(UnmanagedType.Bool)] bool fEscapePressed, uint grfKeyState);
        [PreserveSig] int GiveFeedback(uint dwEffect);
    }

    [ComImport, Guid("3D8B0590-F691-11d2-8EA9-006097DF5BD4"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDataObjectAsyncCapability
    {
        [PreserveSig] int SetAsyncMode([MarshalAs(UnmanagedType.Bool)] bool fDoOpAsync);
        [PreserveSig] int GetAsyncMode([MarshalAs(UnmanagedType.Bool)] out bool pfIsOpAsync);
        [PreserveSig] int StartOperation(IBindCtx? pbcReserved);
        [PreserveSig] int InOperation([MarshalAs(UnmanagedType.Bool)] out bool pfInAsyncOp);
        [PreserveSig] int EndOperation(int hResult, IBindCtx? pbcReserved, uint dwEffects);
    }

    /// <summary>
    /// Starts an immediate Win32 OLE drag-out operation on the UI thread with a live
    /// click-through layered preview icon card following the cursor inside and outside the app.
    /// Extraction runs lazily only if and when the user drops onto a valid target.
    /// </summary>
    public static bool StartDeferredDragOut(
        DragVisualDescriptor visual,
        Func<Task<DeferredDragPayload>> materializeAsync,
        Action<string?, bool>? onFinished = null,
        bool requireMouseButtonDown = true,
        IntPtr ownerWindowHandle = default)
    {
        if (requireMouseButtonDown && !IsLeftMouseButtonDown())
        {
            return false;
        }

        // Critical: [STAThread] calls CoInitializeEx, NOT OleInitialize.
        // Without Application.OleRequired(), ole32!DoDragDrop fails immediately with CO_E_NOTINITIALIZED.
        if (Application.OleRequired() != ApartmentState.STA)
        {
            return false;
        }

        ReleaseCapture();

        var dataObject = new DeferredHDropDataObject(
            materializeAsync,
            Environment.CurrentManagedThreadId,
            onFinished);

        float scale = ResolveDpiScale(ownerWindowHandle);
        using var overlay = TryCreateDragOverlay(visual, scale);
        var dropSource = new DeferredDropSource(dataObject, overlay, ownerWindowHandle);

        try
        {
            int hr = DoDragDrop(dataObject, dropSource, DROPEFFECT_COPY, out uint effect);
            if (!dataObject.WasAsyncOperationStarted)
            {
                // Synchronous target (e.g. third-party app or cancelled drag):
                // DoDragDrop has already returned, so notify completion and dispose stored media now.
                dataObject.NotifySynchronousCompletion(hr == DRAGDROP_S_DROP && effect != DROPEFFECT_NONE);
            }
            return hr == DRAGDROP_S_DROP && effect != DROPEFFECT_NONE;
        }
        catch
        {
            if (!dataObject.WasAsyncOperationStarted)
            {
                dataObject.NotifySynchronousCompletion(succeeded: false);
            }
            return false;
        }
    }

    /// <summary>
    /// Immediate drag-out helper for already materialized file paths (retained for backwards compatibility).
    /// </summary>
    public static bool StartImmediateFileDragOut(IReadOnlyList<string> filePaths, bool isDarkTheme = false)
    {
        if (filePaths.Count == 0) return false;
        var first = filePaths[0];
        var label = Path.GetFileName(first.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar));
        var isDir = Directory.Exists(first);
        var ext = isDir ? null : Path.GetExtension(first);
        var visual = new DragVisualDescriptor(
            string.IsNullOrEmpty(label) ? first : label,
            filePaths.Count,
            isDir,
            ext,
            isDarkTheme);
        return StartDeferredDragOut(
            visual,
            () => Task.FromResult(new DeferredDragPayload(null, filePaths)),
            onFinished: null,
            requireMouseButtonDown: false);
    }

    internal static bool IsLeftMouseButtonDown() => (GetAsyncKeyState(VK_LBUTTON) & 0x8000) != 0;

    private static float ResolveDpiScale(IntPtr ownerWindowHandle)
    {
        try
        {
            if (ownerWindowHandle != IntPtr.Zero)
            {
                uint dpi = GetDpiForWindow(ownerWindowHandle);
                if (dpi >= 96) return Math.Clamp(dpi / 96f, 1f, 3f);
            }
        }
        catch { }
        return 1f;
    }

    private static DragPreviewOverlayWindow? TryCreateDragOverlay(DragVisualDescriptor visual, float scale)
    {
        try
        {
            var overlay = new DragPreviewOverlayWindow(visual, scale);
            if (GetCursorPos(out var pt))
            {
                overlay.ShowAtCursor(pt);
            }
            return overlay;
        }
        catch
        {
            return null;
        }
    }

    private static Bitmap RenderDragCardBitmap(DragVisualDescriptor visual, float scale, bool canDrop)
    {
        int S(int px) => Math.Max(1, (int)Math.Round(px * scale));

        int shadowPad = S(8);
        int cardHeight = S(46);
        int iconSize = S(30);
        int paddingX = S(10);
        int gap = S(8);

        string displayLabel = string.IsNullOrWhiteSpace(visual.Label) ? "ParcelZip" : visual.Label.Trim();
        if (displayLabel.Length > 28)
        {
            displayLabel = displayLabel[..27] + "…";
        }
        string? badgeText = visual.ItemCount > 1 ? visual.ItemCount.ToString() : null;

        using var labelFont = new Font("Segoe UI", 13f * scale, FontStyle.Regular, GraphicsUnit.Pixel);
        using var countFont = new Font("Segoe UI", 11.5f * scale, FontStyle.Bold, GraphicsUnit.Pixel);

        int textWidth;
        int badgeWidth = 0;
        using (var measureBmp = new Bitmap(1, 1))
        using (var mg = Graphics.FromImage(measureBmp))
        {
            mg.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
            textWidth = Math.Clamp((int)Math.Ceiling(mg.MeasureString(displayLabel, labelFont).Width), S(42), S(210));
            if (badgeText is not null)
            {
                badgeWidth = Math.Max(S(22), (int)Math.Ceiling(mg.MeasureString(badgeText, countFont).Width) + S(10));
            }
        }

        int cardWidth = paddingX + iconSize + gap + textWidth + (badgeWidth > 0 ? gap + badgeWidth : 0) + paddingX;
        int totalWidth = cardWidth + shadowPad * 2;
        int totalHeight = cardHeight + shadowPad * 2;

        var bmp = new Bitmap(totalWidth, totalHeight, PixelFormat.Format32bppPArgb);
        using var g = Graphics.FromImage(bmp);
        g.Clear(Color.Transparent);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.InterpolationMode = InterpolationMode.HighQualityBicubic;
        g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;

        // Soft multi-pass drop shadow so the floating drag card reads clearly over light or dark surfaces
        var cardRect = new Rectangle(shadowPad, shadowPad, cardWidth, cardHeight);
        int radius = S(10);
        for (int pass = 3; pass >= 1; pass--)
        {
            int inflate = S(pass);
            var shadowRect = new Rectangle(
                cardRect.X - inflate / 2,
                cardRect.Y + S(2) - inflate / 3,
                cardRect.Width + inflate,
                cardRect.Height + inflate);
            using var shadowPath = CreateRoundedRect(shadowRect, radius + inflate / 2);
            using var shadowBrush = new SolidBrush(Color.FromArgb(visual.IsDarkTheme ? 30 : 18, 0, 0, 0));
            g.FillPath(shadowBrush, shadowPath);
        }

        var bg = visual.IsDarkTheme
            ? Color.FromArgb(232, 36, 38, 44)
            : Color.FromArgb(238, 252, 253, 255);
        var border = canDrop
            ? Color.FromArgb(245, 0, 120, 212)
            : (visual.IsDarkTheme ? Color.FromArgb(220, 92, 96, 108) : Color.FromArgb(220, 198, 206, 218));
        var textColor = visual.IsDarkTheme
            ? Color.FromArgb(255, 245, 246, 249)
            : Color.FromArgb(255, 24, 28, 36);

        using (var path = CreateRoundedRect(cardRect, radius))
        using (var fill = new SolidBrush(bg))
        using (var pen = new Pen(border, canDrop ? Math.Max(1.5f, 1.5f * scale) : Math.Max(1f, scale)))
        {
            g.FillPath(fill, path);
            g.DrawPath(pen, path);
        }

        int iconX = cardRect.X + paddingX;
        int iconY = cardRect.Y + (cardHeight - iconSize) / 2;
        DrawShellFileIcon(g, visual, new Rectangle(iconX, iconY, iconSize, iconSize));

        // Subtle green "+" copy badge on the icon corner once hovering over a valid drop target (like macOS Finder)
        if (canDrop)
        {
            int plusSize = S(15);
            var plusRect = new Rectangle(iconX + iconSize - plusSize + S(3), iconY + iconSize - plusSize + S(3), plusSize, plusSize);
            using var plusBg = new SolidBrush(Color.FromArgb(255, 22, 163, 74));
            using var plusRing = new Pen(Color.White, Math.Max(1.25f, 1.25f * scale));
            using var plusPen = new Pen(Color.White, Math.Max(1.75f, 1.75f * scale)) { StartCap = LineCap.Round, EndCap = LineCap.Round };
            g.FillEllipse(plusBg, plusRect);
            g.DrawEllipse(plusRing, plusRect);
            int cx = plusRect.X + plusRect.Width / 2;
            int cy = plusRect.Y + plusRect.Height / 2;
            int arm = S(3);
            g.DrawLine(plusPen, cx - arm, cy, cx + arm, cy);
            g.DrawLine(plusPen, cx, cy - arm, cx, cy + arm);
        }

        int textX = iconX + iconSize + gap;
        var textRect = new RectangleF(textX, cardRect.Y, textWidth + S(2), cardHeight);
        using (var textBrush = new SolidBrush(textColor))
        using (var sf = new StringFormat
        {
            LineAlignment = StringAlignment.Center,
            Alignment = StringAlignment.Near,
            Trimming = StringTrimming.EllipsisCharacter,
            FormatFlags = StringFormatFlags.NoWrap
        })
        {
            g.DrawString(displayLabel, labelFont, textBrush, textRect, sf);
        }

        if (badgeText is not null)
        {
            int badgeH = S(20);
            int bx = textX + textWidth + gap;
            int by = cardRect.Y + (cardHeight - badgeH) / 2;
            var badgeRect = new Rectangle(bx, by, badgeWidth, badgeH);
            using var badgePath = CreateRoundedRect(badgeRect, badgeH / 2);
            using var badgeBrush = new SolidBrush(Color.FromArgb(255, 0, 120, 212));
            using var badgeTextBrush = new SolidBrush(Color.White);
            using var bsf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center };
            g.FillPath(badgeBrush, badgePath);
            g.DrawString(badgeText, countFont, badgeTextBrush, badgeRect, bsf);
        }

        return bmp;
    }

    /// <summary>
    /// Topmost, non-activating, click-through 32-bit per-pixel alpha window that follows the cursor
    /// throughout the entire Win32 OLE drag loop (both inside WebView2 and over Desktop/Explorer).
    /// </summary>
    private sealed class DragPreviewOverlayWindow : Form
    {
        private const int WS_EX_LAYERED = 0x00080000;
        private const int WS_EX_TRANSPARENT = 0x00000020;
        private const int WS_EX_TOPMOST = 0x00000008;
        private const int WS_EX_TOOLWINDOW = 0x00000080;
        private const int WS_EX_NOACTIVATE = 0x08000000;
        private const int WS_POPUP = unchecked((int)0x80000000);
        private const int WM_NCHITTEST = 0x0084;
        private const int WM_MOUSEACTIVATE = 0x0021;
        private static readonly IntPtr HTTRANSPARENT = new(-1);
        private static readonly IntPtr MA_NOACTIVATE = new(3);

        private readonly Bitmap _idleBitmap;
        private readonly Bitmap _dropBitmap;
        private IntPtr _idleHBitmap;
        private IntPtr _dropHBitmap;
        private readonly int _offsetX;
        private readonly int _offsetY;
        private bool _canDrop;
        private POINT _lastPos = new() { x = int.MinValue, y = int.MinValue };
        private bool _shown;

        public DragPreviewOverlayWindow(DragVisualDescriptor visual, float scale)
        {
            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            StartPosition = FormStartPosition.Manual;
            TopMost = true;

            _idleBitmap = RenderDragCardBitmap(visual, scale, canDrop: false);
            _dropBitmap = RenderDragCardBitmap(visual, scale, canDrop: true);
            _idleHBitmap = _idleBitmap.GetHbitmap(Color.FromArgb(0));
            _dropHBitmap = _dropBitmap.GetHbitmap(Color.FromArgb(0));
            _offsetX = Math.Max(12, (int)Math.Round(14 * scale));
            _offsetY = Math.Max(14, (int)Math.Round(16 * scale));

            Size = _idleBitmap.Size;
            _ = Handle; // Create native HWND immediately without activating
        }

        protected override bool ShowWithoutActivation => true;

        protected override CreateParams CreateParams
        {
            get
            {
                var cp = base.CreateParams;
                cp.Style = WS_POPUP;
                cp.ExStyle |= WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE;
                return cp;
            }
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == WM_NCHITTEST)
            {
                m.Result = HTTRANSPARENT;
                return;
            }
            if (m.Msg == WM_MOUSEACTIVATE)
            {
                m.Result = MA_NOACTIVATE;
                return;
            }
            base.WndProc(ref m);
        }

        public void ShowAtCursor(POINT cursor)
        {
            if (IsDisposed || !IsHandleCreated) return;
            var pos = new POINT { x = cursor.x + _offsetX, y = cursor.y + _offsetY };
            _lastPos = pos;
            _canDrop = false;
            ApplyBitmap(_idleHBitmap, pos);
            SetWindowPos(Handle, HWND_TOPMOST, pos.x, pos.y, 0, 0, SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
            _shown = true;
        }

        public void UpdateForCursor(POINT cursor, bool canDrop)
        {
            if (IsDisposed || !IsHandleCreated) return;
            var pos = new POINT { x = cursor.x + _offsetX, y = cursor.y + _offsetY };
            if (!_shown)
            {
                ShowAtCursor(cursor);
            }
            if (canDrop != _canDrop)
            {
                _canDrop = canDrop;
                _lastPos = pos;
                ApplyBitmap(canDrop ? _dropHBitmap : _idleHBitmap, pos);
                return;
            }
            if (pos.x != _lastPos.x || pos.y != _lastPos.y)
            {
                _lastPos = pos;
                SetWindowPos(Handle, HWND_TOPMOST, pos.x, pos.y, 0, 0, SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOZORDER);
            }
        }

        private void ApplyBitmap(IntPtr hBitmap, POINT dstPos)
        {
            IntPtr screenDc = GetDC(IntPtr.Zero);
            if (screenDc == IntPtr.Zero) return;
            IntPtr memDc = CreateCompatibleDC(screenDc);
            if (memDc == IntPtr.Zero)
            {
                ReleaseDC(IntPtr.Zero, screenDc);
                return;
            }

            IntPtr oldObj = IntPtr.Zero;
            try
            {
                oldObj = SelectObject(memDc, hBitmap);
                var size = new SIZE { cx = _idleBitmap.Width, cy = _idleBitmap.Height };
                var srcPos = new POINT { x = 0, y = 0 };
                var blend = new BLENDFUNCTION
                {
                    BlendOp = AC_SRC_OVER,
                    BlendFlags = 0,
                    SourceConstantAlpha = 255,
                    AlphaFormat = AC_SRC_ALPHA
                };
                UpdateLayeredWindow(Handle, screenDc, ref dstPos, ref size, memDc, ref srcPos, 0, ref blend, ULW_ALPHA);
            }
            finally
            {
                if (oldObj != IntPtr.Zero) SelectObject(memDc, oldObj);
                DeleteDC(memDc);
                ReleaseDC(IntPtr.Zero, screenDc);
            }
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                _idleBitmap.Dispose();
                _dropBitmap.Dispose();
            }
            if (_idleHBitmap != IntPtr.Zero) { DeleteObject(_idleHBitmap); _idleHBitmap = IntPtr.Zero; }
            if (_dropHBitmap != IntPtr.Zero) { DeleteObject(_dropHBitmap); _dropHBitmap = IntPtr.Zero; }
            base.Dispose(disposing);
        }
    }

    private static void DrawShellFileIcon(Graphics g, DragVisualDescriptor visual, Rectangle target)
    {
        IntPtr hIcon = IntPtr.Zero;
        try
        {
            string probe = visual.IsDirectory
                ? "folder"
                : string.IsNullOrWhiteSpace(visual.RepresentativeExtension)
                    ? "file.bin"
                    : "file." + visual.RepresentativeExtension.TrimStart('.');
            uint attrs = visual.IsDirectory ? FILE_ATTRIBUTE_DIRECTORY : FILE_ATTRIBUTE_NORMAL;
            uint flags = SHGFI_ICON | SHGFI_LARGEICON | SHGFI_USEFILEATTRIBUTES;

            SHGetFileInfo(probe, attrs, out var info, (uint)Marshal.SizeOf<SHFILEINFO>(), flags);
            hIcon = info.hIcon;
            if (hIcon != IntPtr.Zero)
            {
                using var icon = Icon.FromHandle(hIcon);
                g.DrawIcon(icon, target);
            }
        }
        catch
        {
            // Fallback silently if Shell icon lookup fails.
        }
        finally
        {
            if (hIcon != IntPtr.Zero)
            {
                DestroyIcon(hIcon);
            }
        }
    }

    private static GraphicsPath CreateRoundedRect(Rectangle bounds, int radius)
    {
        int diameter = radius * 2;
        var path = new GraphicsPath();
        path.AddArc(bounds.X, bounds.Y, diameter, diameter, 180, 90);
        path.AddArc(bounds.Right - diameter, bounds.Y, diameter, diameter, 270, 90);
        path.AddArc(bounds.Right - diameter, bounds.Bottom - diameter, diameter, diameter, 0, 90);
        path.AddArc(bounds.X, bounds.Bottom - diameter, diameter, diameter, 90, 90);
        path.CloseFigure();
        return path;
    }

    private sealed class DeferredDropSource : IDropSource
    {
        private readonly DeferredHDropDataObject _dataObject;
        private readonly DragPreviewOverlayWindow? _overlay;
        private readonly IntPtr _ownerRootHwnd;
        private readonly IntPtr _arrowCursor;
        private bool _lastCanDrop;

        public DeferredDropSource(
            DeferredHDropDataObject dataObject,
            DragPreviewOverlayWindow? overlay,
            IntPtr ownerWindowHandle)
        {
            _dataObject = dataObject;
            _overlay = overlay;
            _ownerRootHwnd = ownerWindowHandle != IntPtr.Zero ? GetAncestor(ownerWindowHandle, GA_ROOT) : IntPtr.Zero;
            if (_ownerRootHwnd == IntPtr.Zero) _ownerRootHwnd = ownerWindowHandle;
            _arrowCursor = LoadCursor(IntPtr.Zero, IDC_ARROW);
        }

        public int QueryContinueDrag(bool fEscapePressed, uint grfKeyState)
        {
            if (fEscapePressed)
            {
                _overlay?.Hide();
                return DRAGDROP_S_CANCEL;
            }
            if ((grfKeyState & MK_LBUTTON) == 0)
            {
                _overlay?.Hide();
                _dataObject.MarkDropped();
                return DRAGDROP_S_DROP;
            }
            if (_overlay is not null && GetCursorPos(out var pt))
            {
                _overlay.UpdateForCursor(pt, _lastCanDrop);
            }
            return S_OK;
        }

        public int GiveFeedback(uint dwEffect)
        {
            bool canDrop = dwEffect != DROPEFFECT_NONE;
            _lastCanDrop = canDrop;

            if (GetCursorPos(out var pt))
            {
                _overlay?.UpdateForCursor(pt, canDrop);

                // While dragging inside our own ParcelZip window, keep a clean arrow cursor alongside
                // the floating folder/file card (matching macOS) instead of showing a "blocked" symbol.
                if (!canDrop && _ownerRootHwnd != IntPtr.Zero && _arrowCursor != IntPtr.Zero)
                {
                    IntPtr under = WindowFromPoint(pt);
                    if (under != IntPtr.Zero)
                    {
                        IntPtr root = GetAncestor(under, GA_ROOT);
                        if (root == _ownerRootHwnd || under == _ownerRootHwnd)
                        {
                            SetCursor(_arrowCursor);
                            return S_OK;
                        }
                    }
                }
            }

            return DRAGDROP_S_USEDEFAULTCURSORS;
        }
    }

    /// <summary>
    /// COM IDataObject + IDataObjectAsyncCapability that advertises CF_HDROP immediately
    /// and materializes extracted files lazily only after the user drops onto a target.
    /// Also stores arbitrary Shell-injected formats (DragImageBits, DragContext, InShellDragLoop, etc.).
    /// </summary>
    internal sealed class DeferredHDropDataObject : ComIDataObject, IDataObjectAsyncCapability, IDisposable
    {
        private readonly Func<Task<DeferredDragPayload>> _materializeAsync;
        private readonly int _uiThreadId;
        private readonly Action<string?, bool>? _onFinished;
        private readonly object _storeLock = new();
        private readonly List<StoredFormatEntry> _storedFormats = new();
        private readonly object _materializeLock = new();

        private Task<DeferredDragPayload>? _materializeTask;
        private DeferredDragPayload? _materializedPayload;
        private volatile bool _dropped;
        private volatile bool _inShellDragLoop;
        private volatile bool _asyncMode = true;
        private volatile bool _inAsyncOp;
        private volatile bool _asyncStarted;
        private volatile bool _disposed;
        private volatile bool _notifiedFinished;

        public bool WasAsyncOperationStarted => _asyncStarted;

        public DeferredHDropDataObject(
            Func<Task<DeferredDragPayload>> materializeAsync,
            int uiThreadId,
            Action<string?, bool>? onFinished)
        {
            _materializeAsync = materializeAsync;
            _uiThreadId = uiThreadId;
            _onFinished = onFinished;
        }

        public void MarkDropped() => _dropped = true;

        public void NotifySynchronousCompletion(bool succeeded)
        {
            string? scratch = _materializedPayload?.ScratchDirectory;
            if (!_notifiedFinished)
            {
                _notifiedFinished = true;
                // Synchronous Drop targets (non-async apps) may still read files briefly after DoDragDrop returns,
                // so pass wasAsync: false to let the host retain scratch until process exit if needed.
                _onFinished?.Invoke(scratch, false);
            }
            Dispose();
        }

        // ---- IDataObjectAsyncCapability ----

        public int SetAsyncMode(bool fDoOpAsync)
        {
            _asyncMode = fDoOpAsync;
            return S_OK;
        }

        public int GetAsyncMode(out bool pfIsOpAsync)
        {
            pfIsOpAsync = _asyncMode;
            return S_OK;
        }

        public int StartOperation(IBindCtx? pbcReserved)
        {
            _asyncStarted = true;
            _inAsyncOp = true;
            _dropped = true;
            return S_OK;
        }

        public int InOperation(out bool pfInAsyncOp)
        {
            pfInAsyncOp = _inAsyncOp;
            return S_OK;
        }

        public int EndOperation(int hResult, IBindCtx? pbcReserved, uint dwEffects)
        {
            _inAsyncOp = false;
            string? scratch = _materializedPayload?.ScratchDirectory;
            if (!_notifiedFinished)
            {
                _notifiedFinished = true;
                // Explorer calls EndOperation ONLY after finishing copying/moving all files from scratch.
                _onFinished?.Invoke(scratch, true);
            }
            Dispose();
            return S_OK;
        }

        // ---- ComIDataObject ----

        public void GetData(ref FORMATETC format, out STGMEDIUM medium)
        {
            if (IsHDropFormat(ref format))
            {
                // Never run 7-Zip while the user is still hovering mid-drag.
                if (!ShouldMaterializeNow())
                {
                    throw new COMException("Deferred drag payload is not dropped yet.", DV_E_FORMATETC);
                }

                var payload = MaterializeSyncOrPumped();
                if (payload.StagedPaths.Count == 0)
                {
                    throw new COMException("No files extracted for drag-out.", E_FAIL);
                }

                medium = new STGMEDIUM
                {
                    tymed = TYMED.TYMED_HGLOBAL,
                    unionmember = BuildHDropGlobal(payload.StagedPaths),
                    pUnkForRelease = null
                };
                return;
            }

            if (IsPreferredDropEffectFormat(ref format))
            {
                medium = new STGMEDIUM
                {
                    tymed = TYMED.TYMED_HGLOBAL,
                    unionmember = BuildDwordGlobal(DROPEFFECT_COPY),
                    pUnkForRelease = null
                };
                return;
            }

            if (TryCloneStoredData(ref format, out medium))
            {
                return;
            }

            throw new COMException("Unsupported format", DV_E_FORMATETC);
        }

        public int QueryGetData(ref FORMATETC format)
        {
            if (IsHDropFormat(ref format) || IsPreferredDropEffectFormat(ref format))
            {
                return S_OK;
            }
            return HasStoredFormat(ref format) ? S_OK : DV_E_FORMATETC;
        }

        public void GetDataHere(ref FORMATETC format, ref STGMEDIUM medium) =>
            throw new COMException(string.Empty, E_NOTIMPL);

        public int GetCanonicalFormatEtc(ref FORMATETC formatIn, out FORMATETC formatOut)
        {
            formatOut = formatIn;
            return E_NOTIMPL;
        }

        public void SetData(ref FORMATETC formatIn, ref STGMEDIUM medium, bool release)
        {
            if (_disposed)
            {
                if (release) ReleaseStgMedium(ref medium);
                return;
            }

            if (formatIn.cfFormat == CfInShellDragLoop &&
                (medium.tymed & TYMED.TYMED_HGLOBAL) != 0 &&
                medium.unionmember != IntPtr.Zero)
            {
                int val = ReadDwordFromHGlobal(medium.unionmember);
                _inShellDragLoop = val != 0;
            }

            StoreFormat(formatIn, medium, release);
        }

        public IEnumFORMATETC EnumFormatEtc(DATADIR direction)
        {
            var list = new List<FORMATETC>
            {
                new()
                {
                    cfFormat = (short)CF_HDROP,
                    dwAspect = DVASPECT.DVASPECT_CONTENT,
                    lindex = -1,
                    tymed = TYMED.TYMED_HGLOBAL
                },
                new()
                {
                    cfFormat = CfPreferredDropEffect,
                    dwAspect = DVASPECT.DVASPECT_CONTENT,
                    lindex = -1,
                    tymed = TYMED.TYMED_HGLOBAL
                }
            };
            lock (_storeLock)
            {
                foreach (var entry in _storedFormats)
                {
                    if (entry.Format.cfFormat != (short)CF_HDROP &&
                        entry.Format.cfFormat != CfPreferredDropEffect)
                    {
                        list.Add(entry.Format);
                    }
                }
            }
            return new FormatListEnumerator(list);
        }

        public int DAdvise(ref FORMATETC pFormatetc, ADVF advf, IAdviseSink adviseSink, out int connection)
        {
            connection = 0;
            return E_NOTIMPL;
        }

        public void DUnadvise(int connection) => throw new COMException(string.Empty, E_NOTIMPL);

        public int EnumDAdvise(out IEnumSTATDATA? enumAdvise)
        {
            enumAdvise = null;
            return E_NOTIMPL;
        }

        private bool ShouldMaterializeNow()
        {
            if (_inAsyncOp || _dropped) return true;
            if (!_inShellDragLoop && !IsLeftMouseButtonDown()) return true;
            return false;
        }

        private DeferredDragPayload MaterializeSyncOrPumped()
        {
            Task<DeferredDragPayload> task;
            lock (_materializeLock)
            {
                if (_materializedPayload is { } ready) return ready;
                _materializeTask ??= Task.Run(_materializeAsync);
                task = _materializeTask;
            }

            DeferredDragPayload result;
            if (Environment.CurrentManagedThreadId == _uiThreadId)
            {
                // Synchronous drop target on UI thread: keep pumping Windows messages so progress HUD
                // and encrypted archive password prompts remain responsive and never deadlock.
                while (!task.IsCompleted)
                {
                    Application.DoEvents();
                    if (!task.IsCompleted)
                    {
                        MsgWaitForMultipleObjects(0, IntPtr.Zero, false, 15, QS_ALLINPUT);
                    }
                }
                result = task.GetAwaiter().GetResult();
            }
            else
            {
                result = task.GetAwaiter().GetResult();
            }

            lock (_materializeLock)
            {
                _materializedPayload = result;
            }
            return result;
        }

        private static bool IsHDropFormat(ref FORMATETC format) =>
            format.cfFormat == (short)CF_HDROP &&
            format.dwAspect == DVASPECT.DVASPECT_CONTENT &&
            (format.tymed & TYMED.TYMED_HGLOBAL) != 0;

        private static bool IsPreferredDropEffectFormat(ref FORMATETC format) =>
            CfPreferredDropEffect != 0 &&
            format.cfFormat == CfPreferredDropEffect &&
            format.dwAspect == DVASPECT.DVASPECT_CONTENT &&
            (format.tymed & TYMED.TYMED_HGLOBAL) != 0;

        private void StoreFormat(FORMATETC format, STGMEDIUM medium, bool takeOwnership)
        {
            STGMEDIUM stored;
            if (medium.tymed == TYMED.TYMED_HGLOBAL && medium.unionmember != IntPtr.Zero)
            {
                if (takeOwnership)
                {
                    stored = medium;
                }
                else
                {
                    IntPtr clone = CloneHGlobal(medium.unionmember);
                    if (clone == IntPtr.Zero) return;
                    stored = new STGMEDIUM { tymed = TYMED.TYMED_HGLOBAL, unionmember = clone, pUnkForRelease = null };
                }
            }
            else if (takeOwnership)
            {
                stored = medium;
            }
            else
            {
                return;
            }

            lock (_storeLock)
            {
                for (int i = 0; i < _storedFormats.Count; i++)
                {
                    if (FormatsMatch(_storedFormats[i].Format, format))
                    {
                        var prev = _storedFormats[i].Medium;
                        ReleaseStgMedium(ref prev);
                        _storedFormats[i] = new StoredFormatEntry(format, stored);
                        return;
                    }
                }
                _storedFormats.Add(new StoredFormatEntry(format, stored));
            }
        }

        private bool HasStoredFormat(ref FORMATETC format)
        {
            lock (_storeLock)
            {
                foreach (var entry in _storedFormats)
                {
                    if (FormatsMatch(entry.Format, format) &&
                        entry.Medium.tymed == TYMED.TYMED_HGLOBAL &&
                        entry.Medium.unionmember != IntPtr.Zero)
                    {
                        return true;
                    }
                }
                return false;
            }
        }

        private bool TryCloneStoredData(ref FORMATETC format, out STGMEDIUM medium)
        {
            lock (_storeLock)
            {
                foreach (var entry in _storedFormats)
                {
                    if (!FormatsMatch(entry.Format, format)) continue;
                    if (entry.Medium.tymed == TYMED.TYMED_HGLOBAL && entry.Medium.unionmember != IntPtr.Zero)
                    {
                        IntPtr clone = CloneHGlobal(entry.Medium.unionmember);
                        if (clone == IntPtr.Zero) break;
                        medium = new STGMEDIUM
                        {
                            tymed = TYMED.TYMED_HGLOBAL,
                            unionmember = clone,
                            pUnkForRelease = null
                        };
                        return true;
                    }
                }
            }
            medium = default;
            return false;
        }

        private static bool FormatsMatch(FORMATETC a, FORMATETC b) =>
            a.cfFormat == b.cfFormat &&
            a.dwAspect == b.dwAspect &&
            a.lindex == b.lindex &&
            (a.tymed & b.tymed) != 0;

        private static IntPtr CloneHGlobal(IntPtr source)
        {
            UIntPtr size = GlobalSize(source);
            ulong byteCount = size.ToUInt64();
            if (byteCount == 0 || byteCount > int.MaxValue) return IntPtr.Zero;

            IntPtr dest = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, size);
            if (dest == IntPtr.Zero) return IntPtr.Zero;

            IntPtr srcPtr = GlobalLock(source);
            if (srcPtr == IntPtr.Zero)
            {
                GlobalFree(dest);
                return IntPtr.Zero;
            }

            IntPtr dstPtr = GlobalLock(dest);
            if (dstPtr == IntPtr.Zero)
            {
                GlobalUnlock(source);
                GlobalFree(dest);
                return IntPtr.Zero;
            }

            try
            {
                int len = (int)byteCount;
                byte[] buffer = new byte[len];
                Marshal.Copy(srcPtr, buffer, 0, len);
                Marshal.Copy(buffer, 0, dstPtr, len);
                return dest;
            }
            finally
            {
                GlobalUnlock(dest);
                GlobalUnlock(source);
            }
        }

        private static int ReadDwordFromHGlobal(IntPtr hGlobal)
        {
            if (GlobalSize(hGlobal).ToUInt64() < sizeof(int)) return 0;
            IntPtr ptr = GlobalLock(hGlobal);
            if (ptr == IntPtr.Zero) return 0;
            try
            {
                return Marshal.ReadInt32(ptr);
            }
            finally
            {
                GlobalUnlock(hGlobal);
            }
        }

        private static IntPtr BuildDwordGlobal(uint value)
        {
            IntPtr hMem = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, (UIntPtr)sizeof(uint));
            if (hMem == IntPtr.Zero) throw new OutOfMemoryException();
            IntPtr ptr = GlobalLock(hMem);
            if (ptr == IntPtr.Zero)
            {
                GlobalFree(hMem);
                throw new OutOfMemoryException();
            }
            try
            {
                Marshal.WriteInt32(ptr, unchecked((int)value));
            }
            finally
            {
                GlobalUnlock(hMem);
            }
            return hMem;
        }

        private static IntPtr BuildHDropGlobal(IReadOnlyList<string> paths)
        {
            var sb = new StringBuilder();
            foreach (var p in paths) sb.Append(Path.GetFullPath(p)).Append('\0');
            sb.Append('\0');
            var strBytes = Encoding.Unicode.GetBytes(sb.ToString());
            int headerSize = Marshal.SizeOf<DROPFILES>();
            IntPtr hMem = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, (UIntPtr)(headerSize + strBytes.Length));
            if (hMem == IntPtr.Zero) throw new OutOfMemoryException();
            IntPtr ptr = GlobalLock(hMem);
            if (ptr == IntPtr.Zero)
            {
                GlobalFree(hMem);
                throw new OutOfMemoryException();
            }
            try
            {
                Marshal.StructureToPtr(new DROPFILES { pFiles = (uint)headerSize, fWide = 1 }, ptr, false);
                Marshal.Copy(strBytes, 0, IntPtr.Add(ptr, headerSize), strBytes.Length);
            }
            finally
            {
                GlobalUnlock(hMem);
            }
            return hMem;
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            lock (_storeLock)
            {
                for (int i = 0; i < _storedFormats.Count; i++)
                {
                    var m = _storedFormats[i].Medium;
                    ReleaseStgMedium(ref m);
                }
                _storedFormats.Clear();
            }
        }

        private readonly record struct StoredFormatEntry(FORMATETC Format, STGMEDIUM Medium);

        private sealed class FormatListEnumerator : IEnumFORMATETC
        {
            private readonly IReadOnlyList<FORMATETC> _items;
            private int _index;

            public FormatListEnumerator(IReadOnlyList<FORMATETC> items, int index = 0)
            {
                _items = items;
                _index = index;
            }

            public int Next(int celt, FORMATETC[] rgelt, int[]? pceltFetched)
            {
                int fetched = 0;
                while (fetched < celt && _index < _items.Count)
                {
                    rgelt[fetched++] = _items[_index++];
                }
                if (pceltFetched is { Length: > 0 }) pceltFetched[0] = fetched;
                return fetched == celt ? S_OK : S_FALSE;
            }

            public int Skip(int celt)
            {
                _index = Math.Min(_items.Count, _index + Math.Max(0, celt));
                return _index < _items.Count ? S_OK : S_FALSE;
            }

            public int Reset()
            {
                _index = 0;
                return S_OK;
            }

            public void Clone(out IEnumFORMATETC newEnum) =>
                newEnum = new FormatListEnumerator(_items, _index);
        }
    }
}
