using System.Runtime.InteropServices;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;
using ParcelZip.App.Interop;
using ParcelZip.App.ViewModels;
using ParcelZip.Core.Services;

namespace ParcelZip.App;

/// <summary>
/// Frameless Windows 11 rounded-corner native Win32 Form hosting a full-bleed WebView2 surface.
/// Provides native edge resizing, DWM shadow, virtual host mapping for instant local media/image streaming,
/// and zero WinUI 3 runtime overhead.
/// </summary>
public sealed class HostWindow : Form
{
    private const int WM_NCCALCSIZE = 0x0083;
    private const int WM_NCHITTEST = 0x0084;
    private const int ResizeBorder = 7;
    private const uint MONITOR_DEFAULTTONEAREST = 2;
    private const uint ABM_GETSTATE = 0x00000004;
    private const uint ABS_AUTOHIDE = 0x00000001;

    private readonly WebView2 _webView = new() { Dock = DockStyle.Fill };
    private readonly TaskCompletionSource _readyTcs = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private Icon? _ownedIcon;
    private IntPtr _nativeBigIcon;
    private IntPtr _nativeSmallIcon;

    public ArchiveDocumentViewModel ViewModel { get; } = new();
    public WebBridge Bridge { get; }
    public Task ReadyTask => _readyTcs.Task;

    public HostWindow()
    {
        Text = "ParcelZip";
        StartPosition = FormStartPosition.CenterScreen;
        Size = new Size(1240, 780);
        MinimumSize = new Size(860, 560);
        FormBorderStyle = FormBorderStyle.Sizable;
        bool isDark = ResolveIsDarkTheme(AppSettingsStore.Shared.AppTheme);
        BackColor = isDark ? Color.FromArgb(28, 28, 30) : Color.White;

        var icoPath = Path.Combine(AppContext.BaseDirectory, "Assets", "AppIcon.ico");
        if (File.Exists(icoPath))
        {
            try { _ownedIcon = new Icon(icoPath); Icon = _ownedIcon; } catch { }
        }

        Controls.Add(_webView);
        Bridge = new WebBridge(this, _webView, ViewModel);

        Load += async (_, _) => await InitializeWebViewAsync();
        SizeChanged += (_, _) => Bridge.PushWindowMaximized(WindowState == FormWindowState.Maximized);
        // Lets the association pages re-read system state when the user comes back from Windows Settings.
        Activated += (_, _) => Bridge.PushEvent("windowActivated", null);
        FormClosed += (_, _) =>
        {
            _readyTcs.TrySetCanceled();
            Bridge.Dispose();
            ViewModel.Dispose();
        };
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            _ownedIcon?.Dispose();
            _ownedIcon = null;
        }
        Win32InteropHelper.DestroyWindowIcons(ref _nativeBigIcon, ref _nativeSmallIcon);
        base.Dispose(disposing);
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        Win32InteropHelper.ApplyWin11WindowChrome(Handle, ResolveIsDarkTheme(AppSettingsStore.Shared.AppTheme));
        var icoPath = Path.Combine(AppContext.BaseDirectory, "Assets", "AppIcon.ico");
        Win32InteropHelper.DestroyWindowIcons(ref _nativeBigIcon, ref _nativeSmallIcon);
        (_nativeBigIcon, _nativeSmallIcon) = Win32InteropHelper.ApplyWindowIcon(Handle, icoPath);
    }

    public void UpdateBackdropTheme(string theme)
    {
        bool isDark = ResolveIsDarkTheme(theme);
        BackColor = isDark ? Color.FromArgb(28, 28, 30) : Color.White;
        if (IsHandleCreated)
        {
            Win32InteropHelper.ApplyWin11WindowChrome(Handle, isDark);
        }
    }

    private static bool ResolveIsDarkTheme(string theme)
    {
        if (string.Equals(theme, "dark", StringComparison.OrdinalIgnoreCase)) return true;
        if (string.Equals(theme, "light", StringComparison.OrdinalIgnoreCase)) return false;
        try
        {
            using var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(
                @"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            if (key?.GetValue("AppsUseLightTheme") is int v) return v == 0;
        }
        catch { }
        return false;
    }

    private async Task InitializeWebViewAsync()
    {
        try
        {
            var userDataFolder = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "ParcelZip", "WebView2Data");
            Directory.CreateDirectory(userDataFolder);

            var env = await CoreWebView2Environment.CreateAsync(null, userDataFolder);
            if (IsDisposed || Disposing)
            {
                _readyTcs.TrySetCanceled();
                return;
            }
            await _webView.EnsureCoreWebView2Async(env);
            if (IsDisposed || Disposing)
            {
                _readyTcs.TrySetCanceled();
                return;
            }

            var core = _webView.CoreWebView2;
            core.Settings.AreDefaultContextMenusEnabled = false;
            core.Settings.AreDevToolsEnabled = false;
            core.Settings.IsStatusBarEnabled = false;
            core.Settings.IsZoomControlEnabled = false;
            core.Settings.IsBuiltInErrorPageEnabled = false;

            // Strictly lock top-level navigation to our bundled UI host only; subframes (sandboxes) may load srcdoc/preview
            static bool IsAllowedTopLevelUri(string? uri)
            {
                if (string.IsNullOrEmpty(uri)) return false;
                return uri.Equals("about:blank", StringComparison.OrdinalIgnoreCase)
                    || uri.StartsWith("https://parcelzip.app/", StringComparison.OrdinalIgnoreCase);
            }
            static bool IsAllowedFrameUri(string? uri)
            {
                if (string.IsNullOrEmpty(uri)) return false;
                return uri.Equals("about:blank", StringComparison.OrdinalIgnoreCase)
                    || uri.Equals("about:srcdoc", StringComparison.OrdinalIgnoreCase)
                    || uri.StartsWith("https://parcelzip.app/", StringComparison.OrdinalIgnoreCase)
                    || uri.StartsWith("https://parcelzip.preview/", StringComparison.OrdinalIgnoreCase);
            }
            core.NavigationStarting += (_, args) =>
            {
                if (!IsAllowedTopLevelUri(args.Uri)) args.Cancel = true;
            };
            core.FrameNavigationStarting += (_, args) =>
            {
                if (!IsAllowedFrameUri(args.Uri)) args.Cancel = true;
            };

            // Open external Markdown/web links in the system browser instead of an unskinned popup window
            core.NewWindowRequested += (_, args) =>
            {
                args.Handled = true;
                if (!string.IsNullOrWhiteSpace(args.Uri) &&
                    (args.Uri.StartsWith("https://", StringComparison.OrdinalIgnoreCase) ||
                     args.Uri.StartsWith("http://", StringComparison.OrdinalIgnoreCase)))
                {
                    ShellIntegrationService.OpenWithDefaultApp(args.Uri);
                }
            };

            var webUiDir = Path.Combine(AppContext.BaseDirectory, "WebUI");
            core.SetVirtualHostNameToFolderMapping(
                "parcelzip.app", webUiDir, CoreWebView2HostResourceAccessKind.Allow);

            Directory.CreateDirectory(PreviewCacheManager.Shared.CacheDirectory);
            core.SetVirtualHostNameToFolderMapping(
                "parcelzip.preview", PreviewCacheManager.Shared.CacheDirectory, CoreWebView2HostResourceAccessKind.Allow);

            Bridge.Attach(core);
            Bridge.FrontendReady += () => _readyTcs.TrySetResult();
            core.NavigationCompleted += (_, args) =>
            {
                if (!args.IsSuccess)
                {
                    _readyTcs.TrySetResult();
                }
            };
            core.Navigate("https://parcelzip.app/index.html");
        }
        catch (Exception ex)
        {
            if (IsDisposed || Disposing)
            {
                _readyTcs.TrySetCanceled();
                return;
            }
            MessageBox.Show(
                $"Failed to initialize WebView2 runtime:\n{ex.Message}",
                "ParcelZip",
                MessageBoxButtons.OK,
                MessageBoxIcon.Error);
            _readyTcs.TrySetException(ex);
        }
    }

    protected override void WndProc(ref Message m)
    {
        // Strip standard Win32 titlebar while keeping Win11 rounded corners, shadow & Aero Snap!
        if (m.Msg == WM_NCCALCSIZE && m.WParam != IntPtr.Zero)
        {
            if (IsZoomed(Handle))
            {
                var hMon = MonitorFromWindow(Handle, MONITOR_DEFAULTTONEAREST);
                var mi = new MONITORINFO { cbSize = Marshal.SizeOf<MONITORINFO>() };
                if (hMon != IntPtr.Zero && GetMonitorInfoW(hMon, ref mi))
                {
                    var rc = mi.rcWork;
                    // If an auto-hide taskbar is enabled, inset bottom by 1px so moving mouse to edge reveals taskbar
                    var abd = new APPBARDATA { cbSize = Marshal.SizeOf<APPBARDATA>() };
                    if ((SHAppBarMessage(ABM_GETSTATE, ref abd) & ABS_AUTOHIDE) != 0 &&
                        rc.Bottom == mi.rcMonitor.Bottom)
                    {
                        rc.Bottom -= 1;
                    }
                    Marshal.StructureToPtr(rc, m.LParam, false);
                }
            }
            m.Result = IntPtr.Zero;
            return;
        }

        if (m.Msg == WM_NCHITTEST && !IsZoomed(Handle))
        {
            base.WndProc(ref m);
            if ((int)m.Result == 1) // HTCLIENT
            {
                var pt = PointToClient(new Point((short)(m.LParam.ToInt64() & 0xFFFF), (short)((m.LParam.ToInt64() >> 16) & 0xFFFF)));
                bool left = pt.X <= ResizeBorder;
                bool right = pt.X >= ClientSize.Width - ResizeBorder;
                bool top = pt.Y <= ResizeBorder;
                bool bottom = pt.Y >= ClientSize.Height - ResizeBorder;

                if (top && left) { m.Result = (IntPtr)13; return; }     // HTTOPLEFT
                if (top && right) { m.Result = (IntPtr)14; return; }    // HTTOPRIGHT
                if (bottom && left) { m.Result = (IntPtr)16; return; }  // HTBOTTOMLEFT
                if (bottom && right) { m.Result = (IntPtr)17; return; } // HTBOTTOMRIGHT
                if (left) { m.Result = (IntPtr)10; return; }            // HTLEFT
                if (right) { m.Result = (IntPtr)11; return; }           // HTRIGHT
                if (top) { m.Result = (IntPtr)12; return; }             // HTTOP
                if (bottom) { m.Result = (IntPtr)15; return; }          // HTBOTTOM
            }
            return;
        }

        base.WndProc(ref m);
    }

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool IsZoomed(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint dwFlags);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetMonitorInfoW(IntPtr hMonitor, ref MONITORINFO lpmi);

    [DllImport("shell32.dll")]
    private static extern uint SHAppBarMessage(uint dwMessage, ref APPBARDATA pData);

    [StructLayout(LayoutKind.Sequential)]
    private struct RECT
    {
        public int Left, Top, Right, Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MONITORINFO
    {
        public int cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public uint dwFlags;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct APPBARDATA
    {
        public int cbSize;
        public IntPtr hWnd;
        public uint uCallbackMessage;
        public uint uEdge;
        public RECT rc;
        public IntPtr lParam;
    }
}
