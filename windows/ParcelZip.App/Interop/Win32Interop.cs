using Microsoft.Win32.SafeHandles;
using System.Runtime.InteropServices;
using ParcelZip.Core.Localization;

namespace ParcelZip.App.Interop;

public static class Win32InteropHelper
{
    public const int WM_NCLBUTTONDOWN = 0x00A1;
    public const int HTCAPTION = 2;
    private const int WM_SETICON = 0x0080;
    private const uint IMAGE_ICON = 1;
    private const uint LR_LOADFROMFILE = 0x00000010;
    private const uint LR_DEFAULTSIZE = 0x00000040;
    private const int SM_CXICON = 11;
    private const int SM_CYICON = 12;
    private const int SM_CXSMICON = 49;
    private const int SM_CYSMICON = 50;
    private const int DWMWA_USE_IMMERSIVE_DARK_MODE = 20;
    private const int DWMWA_WINDOW_CORNER_PREFERENCE = 33;
    private const int DWMWCP_ROUND = 2;

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr LoadImage(IntPtr hInst, string name, uint type, int cx, int cy, uint fuLoad);

    [DllImport("user32.dll")]
    private static extern int GetSystemMetrics(int nIndex);

    [DllImport("user32.dll")]
    private static extern int GetSystemMetricsForDpi(int nIndex, uint dpi);

    [DllImport("user32.dll")]
    private static extern uint GetDpiForWindow(IntPtr hwnd);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool DestroyIcon(IntPtr hIcon);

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

    [DllImport("kernel32.dll")]
    private static extern bool GetNamedPipeServerProcessId(SafePipeHandle pipe, out uint serverProcessId);

    public static (IntPtr BigIcon, IntPtr SmallIcon) ApplyWindowIcon(IntPtr hwnd, string icoPath)
    {
        if (hwnd == IntPtr.Zero || !File.Exists(icoPath))
            return (IntPtr.Zero, IntPtr.Zero);

        IntPtr big = IntPtr.Zero;
        IntPtr small = IntPtr.Zero;
        try
        {
            // Size icons for the monitor the window is on (a 150% secondary screen needs 24/48 px, not the
            // primary screen's 16/32 px). GetSystemMetricsForDpi is Win10 1607+; fall back to system metrics.
            uint dpi = 0;
            try { dpi = GetDpiForWindow(hwnd); } catch (EntryPointNotFoundException) { }
            int cxBig = Math.Max(32, MetricForDpi(SM_CXICON, dpi));
            int cyBig = Math.Max(32, MetricForDpi(SM_CYICON, dpi));
            int cxSmall = Math.Max(16, MetricForDpi(SM_CXSMICON, dpi));
            int cySmall = Math.Max(16, MetricForDpi(SM_CYSMICON, dpi));

            big = LoadImage(IntPtr.Zero, icoPath, IMAGE_ICON, cxBig, cyBig, LR_LOADFROMFILE);
            if (big == IntPtr.Zero)
                big = LoadImage(IntPtr.Zero, icoPath, IMAGE_ICON, 0, 0, LR_LOADFROMFILE | LR_DEFAULTSIZE);
            small = LoadImage(IntPtr.Zero, icoPath, IMAGE_ICON, cxSmall, cySmall, LR_LOADFROMFILE);
            if (small == IntPtr.Zero)
                small = LoadImage(IntPtr.Zero, icoPath, IMAGE_ICON, 0, 0, LR_LOADFROMFILE | LR_DEFAULTSIZE);

            if (big != IntPtr.Zero)
                SendMessage(hwnd, WM_SETICON, (IntPtr)1, big);
            if (small != IntPtr.Zero)
                SendMessage(hwnd, WM_SETICON, IntPtr.Zero, small);
        }
        catch { }
        return (big, small);
    }

    private static int MetricForDpi(int index, uint dpi)
    {
        if (dpi > 0)
        {
            try
            {
                int value = GetSystemMetricsForDpi(index, dpi);
                if (value > 0) return value;
            }
            catch (EntryPointNotFoundException) { }
        }
        return GetSystemMetrics(index);
    }

    public static void DestroyWindowIcons(ref IntPtr bigIcon, ref IntPtr smallIcon)
    {
        if (bigIcon != IntPtr.Zero) { DestroyIcon(bigIcon); bigIcon = IntPtr.Zero; }
        if (smallIcon != IntPtr.Zero) { DestroyIcon(smallIcon); smallIcon = IntPtr.Zero; }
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

    [DllImport("uxtheme.dll", CharSet = CharSet.Unicode)]
    private static extern int SetWindowTheme(IntPtr hwnd, string? pszSubAppName, string? pszSubIdList);

    /// <summary>Dark scrollbars / header theme for common controls (ListView, TreeView) on a dark surface.</summary>
    public static void ApplyDarkControlTheme(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero) return;
        try { _ = SetWindowTheme(hwnd, "DarkMode_Explorer", null); } catch { }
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
            Filter = L10n.S("压缩包与伪装文件") + " (*.*)|*.*|" + L10n.S("常见压缩格式") + "|*.zip;*.zipx;*.7z;*.rar;*.tar;*.gz;*.tgz;*.bz2;*.tbz2;*.xz;*.txz;*.zst;*.tzst;*.lz4;*.iso;*.img;*.udf;*.dmg;*.cab;*.arj;*.lzh;*.lha;*.wim;*.esd;*.chm;*.msi;*.vhd;*.vhdx;*.vmdk;*.cbz;*.cbr;*.cb7;*.cbt;*.mp4;*.jpg;*.png",
            CheckFileExists = true,
            Multiselect = false
        };
        return dlg.ShowDialog(owner) == DialogResult.OK ? dlg.FileName : null;
    }

    public static IReadOnlyList<string> PickMultipleFiles(IWin32Window owner)
    {
        using var dlg = new OpenFileDialog
        {
            Filter = L10n.S("所有文件") + " (*.*)|*.*",
            Title = L10n.S("选择要压缩的项目"),
            CheckFileExists = true,
            Multiselect = true
        };
        return dlg.ShowDialog(owner) == DialogResult.OK ? dlg.FileNames : Array.Empty<string>();
    }

    /// <param name="title">Dialog title; with <c>UseDescriptionForTitle</c> the description IS the title bar text,
    /// so an empty description would show a blank caption. Defaults to a localized "Choose Folder".</param>
    public static string? PickFolder(IWin32Window owner, string? initialDir = null, string? title = null)
    {
        using var dlg = new FolderBrowserDialog
        {
            Description = string.IsNullOrWhiteSpace(title) ? L10n.S("选择文件夹") : title,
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
            Filter = $"{L10n.F("%@ 压缩包", cleanExt.ToUpperInvariant())} (*.{cleanExt})|*.{cleanExt}|{L10n.S("所有文件")} (*.*)|*.*"
        };
        return dlg.ShowDialog(owner) == DialogResult.OK ? dlg.FileName : null;
    }

    public static bool StartFileDragOut(IReadOnlyList<string> filePaths) =>
        DeferredFileDragOut.StartImmediateFileDragOut(filePaths);
}
