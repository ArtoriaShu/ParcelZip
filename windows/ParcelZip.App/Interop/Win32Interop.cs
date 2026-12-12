using Microsoft.Win32.SafeHandles;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;
using ComIDataObject = System.Runtime.InteropServices.ComTypes.IDataObject;

namespace ParcelZip.App.Interop;

public static class Win32InteropHelper
{
    private const uint CF_HDROP = 15;
    private const uint GMEM_MOVEABLE = 0x0002;
    private const uint GMEM_ZEROINIT = 0x0040;
    private const uint DROPEFFECT_COPY = 1;
    private const uint DROPEFFECT_MOVE = 2;

    public const int WM_NCLBUTTONDOWN = 0x00A1;
    public const int HTCAPTION = 2;
    private const int DWMWA_USE_IMMERSIVE_DARK_MODE = 20;
    private const int DWMWA_WINDOW_CORNER_PREFERENCE = 33;
    private const int DWMWCP_ROUND = 2;

    [DllImport("user32.dll")]
    public static extern bool ReleaseCapture();

    [DllImport("user32.dll")]
    public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool AllowSetForegroundWindow(uint processId);

    [DllImport("user32.dll")]
    private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

    [DllImport("dwmapi.dll")]
    private static extern int DwmExtendFrameIntoClientArea(IntPtr hWnd, ref MARGINS pMarInset);

    [StructLayout(LayoutKind.Sequential)]
    private struct MARGINS
    {
        public int Left, Right, Top, Bottom;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr GlobalAlloc(uint uFlags, UIntPtr dwBytes);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr GlobalLock(IntPtr hMem);

    [DllImport("kernel32.dll")]
    private static extern bool GetNamedPipeServerProcessId(SafePipeHandle pipe, out uint serverProcessId);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GlobalUnlock(IntPtr hMem);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr GlobalFree(IntPtr hMem);

    [DllImport("ole32.dll")]
    private static extern int DoDragDrop(ComIDataObject pDataObj, IDropSource pDropSource, uint dwOKEffects, out uint pdwEffect);

    [StructLayout(LayoutKind.Sequential)]
    private struct DROPFILES
    {
        public uint pFiles;
        public int ptX;
        public int ptY;
        public int fNC;
        public int fWide;
    }

    public static void ApplyWin11WindowChrome(IntPtr hwnd, bool dark)
    {
        try
        {
            int round = DWMWCP_ROUND;
            DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, ref round, sizeof(int));
            int useDark = dark ? 1 : 0;
            DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, ref useDark, sizeof(int));
            var margins = new MARGINS { Left = 0, Right = 0, Top = 1, Bottom = 0 };
            DwmExtendFrameIntoClientArea(hwnd, ref margins);
        }
        catch { }
    }

    public static void BeginWindowDrag(IntPtr hwnd)
    {
        ReleaseCapture();
        SendMessage(hwnd, WM_NCLBUTTONDOWN, (IntPtr)HTCAPTION, IntPtr.Zero);
    }

    public static void BringToForeground(Form form)
    {
        try
        {
            if (form.WindowState == FormWindowState.Minimized)
            {
                ShowWindow(form.Handle, 9);
            }
            form.Activate();
            SetForegroundWindow(form.Handle);
        }
        catch { }
    }

    internal static void GrantForegroundToPipeServer(SafePipeHandle pipe)
    {
        if (GetNamedPipeServerProcessId(pipe, out uint processId))
        {
            AllowSetForegroundWindow(processId);
        }
    }

    public static string? PickOpenArchiveFile(IWin32Window owner)
    {
        using var dlg = new OpenFileDialog
        {
            Filter = "Archives & Polyglots (*.*)|*.*|Common Archives|*.zip;*.zipx;*.7z;*.rar;*.tar;*.gz;*.tgz;*.bz2;*.tbz2;*.xz;*.txz;*.zst;*.tzst;*.lz4;*.iso;*.img;*.udf;*.dmg;*.cab;*.arj;*.lzh;*.lha;*.wim;*.esd;*.chm;*.msi;*.vhd;*.vhdx;*.vmdk;*.cbz;*.cbr;*.cb7;*.cbt;*.mp4;*.jpg;*.png",
            CheckFileExists = true,
            Multiselect = false
        };
        return dlg.ShowDialog(owner) == DialogResult.OK ? dlg.FileName : null;
    }

    public static IReadOnlyList<string> PickMultipleFiles(IWin32Window owner)
    {
        using var dlg = new OpenFileDialog
        {
            Filter = "All Files (*.*)|*.*",
            CheckFileExists = true,
            Multiselect = true
        };
        return dlg.ShowDialog(owner) == DialogResult.OK ? dlg.FileNames : Array.Empty<string>();
    }

    public static string? PickFolder(IWin32Window owner, string? initialDir = null)
    {
        using var dlg = new FolderBrowserDialog
        {
            UseDescriptionForTitle = true,
            ShowNewFolderButton = true
        };
        if (!string.IsNullOrEmpty(initialDir) && Directory.Exists(initialDir))
        {
            dlg.InitialDirectory = initialDir;
        }
        return dlg.ShowDialog(owner) == DialogResult.OK ? dlg.SelectedPath : null;
    }

    public static string? PickSaveFile(IWin32Window owner, string suggestedName, string extensionWithoutDot)
    {
        var cleanExt = extensionWithoutDot.TrimStart('.');
        using var dlg = new SaveFileDialog
        {
            FileName = suggestedName,
            DefaultExt = cleanExt,
            Filter = $"{cleanExt.ToUpperInvariant()} Archive (*.{cleanExt})|*.{cleanExt}|All Files (*.*)|*.*"
        };
        return dlg.ShowDialog(owner) == DialogResult.OK ? dlg.FileName : null;
    }

    public static bool StartFileDragOut(IReadOnlyList<string> filePaths)
    {
        if (filePaths.Count == 0) return false;
        try
        {
            var dataObj = new HDropDataObject(filePaths);
            var dropSource = new SimpleDropSource();
            int hr = DoDragDrop(dataObj, dropSource, DROPEFFECT_COPY | DROPEFFECT_MOVE, out uint effect);
            return hr >= 0 && effect != 0;
        }
        catch
        {
            return false;
        }
    }

    [ComImport, Guid("00000121-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDropSource
    {
        [PreserveSig] int QueryContinueDrag([MarshalAs(UnmanagedType.Bool)] bool fEscapePressed, uint grfKeyState);
        [PreserveSig] int GiveFeedback(uint dwEffect);
    }

    private sealed class SimpleDropSource : IDropSource
    {
        private const int DRAGDROP_S_DROP = 0x00040100;
        private const int DRAGDROP_S_CANCEL = 0x00040101;
        private const int DRAGDROP_S_USEDEFAULTCURSORS = 0x00040102;
        private const uint MK_LBUTTON = 0x0001;

        public int QueryContinueDrag(bool fEscapePressed, uint grfKeyState)
        {
            if (fEscapePressed) return DRAGDROP_S_CANCEL;
            if ((grfKeyState & MK_LBUTTON) == 0) return DRAGDROP_S_DROP;
            return 0;
        }

        public int GiveFeedback(uint dwEffect) => DRAGDROP_S_USEDEFAULTCURSORS;
    }

    private sealed class HDropDataObject : ComIDataObject
    {
        private readonly IReadOnlyList<string> _paths;
        private const int DV_E_FORMATETC = unchecked((int)0x80040064);
        private const int E_NOTIMPL = unchecked((int)0x80004001);

        public HDropDataObject(IReadOnlyList<string> paths) => _paths = paths;

        public void GetData(ref FORMATETC format, out STGMEDIUM medium)
        {
            if (format.cfFormat == (short)CF_HDROP && (format.tymed & TYMED.TYMED_HGLOBAL) != 0)
            {
                medium = new STGMEDIUM
                {
                    tymed = TYMED.TYMED_HGLOBAL,
                    unionmember = BuildHDropGlobal(_paths),
                    pUnkForRelease = null
                };
                return;
            }
            throw new COMException("Unsupported format", DV_E_FORMATETC);
        }

        public int QueryGetData(ref FORMATETC format) =>
            format.cfFormat == (short)CF_HDROP && (format.tymed & TYMED.TYMED_HGLOBAL) != 0 ? 0 : DV_E_FORMATETC;

        public void GetDataHere(ref FORMATETC format, ref STGMEDIUM medium) => throw new COMException(string.Empty, E_NOTIMPL);
        public int GetCanonicalFormatEtc(ref FORMATETC formatIn, out FORMATETC formatOut) { formatOut = formatIn; return E_NOTIMPL; }
        public void SetData(ref FORMATETC formatIn, ref STGMEDIUM medium, bool release) => throw new COMException(string.Empty, E_NOTIMPL);
        public IEnumFORMATETC EnumFormatEtc(DATADIR direction) => new SingleFormatEnum();
        public int DAdvise(ref FORMATETC pFormatetc, ADVF advf, IAdviseSink adviseSink, out int connection) { connection = 0; return E_NOTIMPL; }
        public void DUnadvise(int connection) => throw new COMException(string.Empty, E_NOTIMPL);
        public int EnumDAdvise(out IEnumSTATDATA? enumAdvise) { enumAdvise = null; return E_NOTIMPL; }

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
            if (ptr == IntPtr.Zero) { GlobalFree(hMem); throw new OutOfMemoryException(); }
            try
            {
                Marshal.StructureToPtr(new DROPFILES { pFiles = (uint)headerSize, fWide = 1 }, ptr, false);
                Marshal.Copy(strBytes, 0, IntPtr.Add(ptr, headerSize), strBytes.Length);
            }
            finally { GlobalUnlock(hMem); }
            return hMem;
        }

        private sealed class SingleFormatEnum : IEnumFORMATETC
        {
            private bool _done;
            public int Next(int celt, FORMATETC[] rgelt, int[]? pceltFetched)
            {
                if (_done || celt <= 0)
                {
                    if (pceltFetched is { Length: > 0 }) pceltFetched[0] = 0;
                    return 1;
                }
                _done = true;
                rgelt[0] = new FORMATETC { cfFormat = (short)CF_HDROP, dwAspect = DVASPECT.DVASPECT_CONTENT, lindex = -1, tymed = TYMED.TYMED_HGLOBAL };
                if (pceltFetched is { Length: > 0 }) pceltFetched[0] = 1;
                return 0;
            }
            public int Skip(int celt) { _done = true; return 0; }
            public int Reset() { _done = false; return 0; }
            public void Clone(out IEnumFORMATETC newEnum) => newEnum = new SingleFormatEnum { _done = _done };
        }
    }
}
