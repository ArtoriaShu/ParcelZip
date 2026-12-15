using System.Runtime.InteropServices;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;
using Microsoft.Win32;
using ParcelZip.App.Interop;
using ParcelZip.App.ViewModels;
using ParcelZip.Core.Localization;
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
    // Logical (96-DPI) sizes; every use goes through ScaleLogical so 125/150/200% monitors get matching pixels.
    private const int ResizeBorder = 7;
    // Thin client padding kept free of the WebView2 child HWND so WM_NCHITTEST on the edges reaches this form
    // (the WebView2 child would otherwise swallow every edge hit). Painted with BackColor, removed when maximized.
    private const int ResizeGripPadding = 4;
    private static readonly Size LogicalInitialSize = new(1240, 780);
    private static readonly Size LogicalMinimumSize = new(860, 560);
    // Match design.css --pz-chrome (#111215 dark / #F9F9FA light) so the 4px resize grip padding and cold-start frame are seamless.
    private static readonly Color DarkChromeBackground = Color.FromArgb(17, 18, 21);
    private static readonly Color LightChromeBackground = Color.FromArgb(249, 249, 250);
    private const string WebView2DownloadUrl = "https://developer.microsoft.com/microsoft-edge/webview2/";
    private const uint MONITOR_DEFAULTTONEAREST = 2;
    private const uint ABM_GETSTATE = 0x00000004;
    private const uint ABS_AUTOHIDE = 0x00000001;

    private readonly WebView2 _webView = new() { Dock = DockStyle.Fill };
    private readonly TaskCompletionSource _readyTcs = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private Icon? _ownedIcon;
    private IntPtr _nativeBigIcon;
    private IntPtr _nativeSmallIcon;
    private bool? _lastPushedMaximized;
    private bool _isDarkChrome;
    private string? _themeScriptId;
    private bool _systemEventsHooked;

    public ArchiveDocumentViewModel ViewModel { get; } = new();
    /// <summary>The currently resolved chrome theme (after "system" resolution).</summary>
    public bool IsDarkChrome => _isDarkChrome;
    public WebBridge Bridge { get; }
    public Task ReadyTask => _readyTcs.Task;

    public HostWindow()
    {
        Text = "ParcelZip";
        StartPosition = FormStartPosition.CenterScreen;
        FormBorderStyle = FormBorderStyle.Sizable;
        ApplyDpiMetrics(DeviceDpi, resizeWindow: true);
        _isDarkChrome = ResolveIsDarkTheme(AppSettingsStore.Shared.AppTheme);
        BackColor = _isDarkChrome ? DarkChromeBackground : LightChromeBackground;
        // Paint the not-yet-initialized WebView2 host with the theme colour instead of white (the WinForms control
        // stores DefaultBackgroundColor until its controller exists and applies it on creation).
        _webView.BackColor = BackColor;
        try { _webView.DefaultBackgroundColor = BackColor; } catch { }

        var icoPath = Path.Combine(AppContext.BaseDirectory, "Assets", "AppIcon.ico");
        if (File.Exists(icoPath))
        {
            try { _ownedIcon = new Icon(icoPath); Icon = _ownedIcon; } catch { }
        }

        Controls.Add(_webView);
        Bridge = new WebBridge(this, _webView, ViewModel);

        Load += async (_, _) => await InitializeWebViewAsync();
        SizeChanged += (_, _) =>
        {
            bool maximized = WindowState == FormWindowState.Maximized;
            UpdateResizeGripPadding();
            // Interactive resizing raises SizeChanged every frame; only state flips are worth a bridge message.
            if (_lastPushedMaximized == maximized) return;
            _lastPushedMaximized = maximized;
            Bridge.PushWindowMaximized(maximized);
        };
        // Lets the association pages re-read system state when the user comes back from Windows Settings.
        Activated += (_, _) => Bridge.PushEvent("windowActivated", null);
        SystemEvents.UserPreferenceChanged += OnUserPreferenceChanged;
        _systemEventsHooked = true;
        FormClosed += (_, _) =>
        {
            UnhookSystemEvents();
            _readyTcs.TrySetCanceled();
            Bridge.Dispose();
            ViewModel.Dispose();
        };
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            UnhookSystemEvents();
            _ownedIcon?.Dispose();
            _ownedIcon = null;
        }
        Win32InteropHelper.DestroyWindowIcons(ref _nativeBigIcon, ref _nativeSmallIcon);
        base.Dispose(disposing);
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        // The constructor only knew the primary monitor's DPI; the real HWND may live on another monitor.
        if (DeviceDpi != _appliedDpi) ApplyDpiMetrics(DeviceDpi, resizeWindow: true);
        Win32InteropHelper.ApplyWin11WindowChrome(Handle, _isDarkChrome);
        ReapplyWindowIcons();
    }

    protected override void OnDpiChanged(DpiChangedEventArgs e)
    {
        // Lower the minimum first: moving to a lower-DPI monitor must not be clamped by the old (larger) minimum
        // before WinForms applies the suggested window rectangle in base.OnDpiChanged.
        ApplyDpiMetrics(e.DeviceDpiNew, resizeWindow: false);
        base.OnDpiChanged(e);
        ReapplyWindowIcons();
    }

    private int _appliedDpi;

    private static int ScaleLogical(int logical, int dpi) => (int)Math.Round(logical * (dpi <= 0 ? 96 : dpi) / 96f);

    private void ApplyDpiMetrics(int dpi, bool resizeWindow)
    {
        _appliedDpi = dpi;
        MinimumSize = new Size(ScaleLogical(LogicalMinimumSize.Width, dpi), ScaleLogical(LogicalMinimumSize.Height, dpi));
        if (resizeWindow && WindowState == FormWindowState.Normal)
        {
            var target = new Size(ScaleLogical(LogicalInitialSize.Width, dpi), ScaleLogical(LogicalInitialSize.Height, dpi));
            // Never open larger than the monitor's work area (e.g. 1240×780 logical at 200% on a 1080p panel).
            var work = (IsHandleCreated ? Screen.FromHandle(Handle) : Screen.PrimaryScreen)?.WorkingArea;
            if (work is { } wa && wa.Width > 0 && wa.Height > 0)
            {
                target = new Size(Math.Min(target.Width, wa.Width), Math.Min(target.Height, wa.Height));
                MinimumSize = new Size(Math.Min(MinimumSize.Width, wa.Width), Math.Min(MinimumSize.Height, wa.Height));
            }
            Size = target;
        }
        UpdateResizeGripPadding();
    }

    private void UpdateResizeGripPadding()
    {
        int grip = WindowState == FormWindowState.Maximized ? 0 : ScaleLogical(ResizeGripPadding, _appliedDpi);
        var padding = new Padding(grip);
        if (Padding != padding) Padding = padding;
    }

    private void ReapplyWindowIcons()
    {
        if (!IsHandleCreated) return;
        var icoPath = Path.Combine(AppContext.BaseDirectory, "Assets", "AppIcon.ico");
        Win32InteropHelper.DestroyWindowIcons(ref _nativeBigIcon, ref _nativeSmallIcon);
        (_nativeBigIcon, _nativeSmallIcon) = Win32InteropHelper.ApplyWindowIcon(Handle, icoPath);
    }

    public void UpdateBackdropTheme(string theme)
    {
        bool isDark = ResolveIsDarkTheme(theme);
        _isDarkChrome = isDark;
        BackColor = isDark ? DarkChromeBackground : LightChromeBackground;
        _webView.BackColor = BackColor;
        if (IsHandleCreated)
        {
            Win32InteropHelper.ApplyWin11WindowChrome(Handle, isDark);
        }
        try { _webView.DefaultBackgroundColor = BackColor; } catch { }
        if (_webView.CoreWebView2 is not null)
        {
            _ = RefreshThemeBootstrapScriptAsync();
        }
    }

    private void OnUserPreferenceChanged(object? sender, UserPreferenceChangedEventArgs e)
    {
        // Light/dark switches in Windows Settings arrive as General ("ImmersiveColorSet"); Color covers accent/HC.
        if (e.Category is not (UserPreferenceCategory.General or UserPreferenceCategory.Color)) return;
        if (IsDisposed || Disposing || !IsHandleCreated) return;
        try
        {
            BeginInvoke(new Action(() =>
            {
                if (IsDisposed || Disposing) return;
                var theme = AppSettingsStore.Shared.AppTheme;
                if (!string.Equals(theme, "system", StringComparison.OrdinalIgnoreCase)) return;
                bool wasDark = _isDarkChrome;
                UpdateBackdropTheme(theme);
                if (wasDark != _isDarkChrome)
                {
                    Bridge.PushEvent("systemThemeChanged", new { theme = _isDarkChrome ? "dark" : "light" });
                }
            }));
        }
        catch (InvalidOperationException) { }
    }

    private void UnhookSystemEvents()
    {
        if (!_systemEventsHooked) return;
        _systemEventsHooked = false;
        try { SystemEvents.UserPreferenceChanged -= OnUserPreferenceChanged; } catch { }
    }

    private string ThemeBootstrapScript =>
        "(function(){var t='" + (_isDarkChrome ? "dark" : "light") +
        "';function a(){if(document.documentElement)document.documentElement.dataset.theme=t;}a();" +
        "if(!document.documentElement){new MutationObserver(function(_,o){if(document.documentElement){a();o.disconnect();}}).observe(document,{childList:true});}})();";

    /// <summary>
    /// Keeps the document-created script in sync with the resolved theme so reloads (and the very first frame of the
    /// first navigation) start in the right theme instead of flashing white.
    /// </summary>
    private async Task RefreshThemeBootstrapScriptAsync()
    {
        var core = _webView.CoreWebView2;
        if (core is null) return;
        try
        {
            var previous = _themeScriptId;
            _themeScriptId = await core.AddScriptToExecuteOnDocumentCreatedAsync(ThemeBootstrapScript);
            if (previous is not null) core.RemoveScriptToExecuteOnDocumentCreated(previous);
        }
        catch { }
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

            // Match the resolved dark/light backdrop before anything paints, so dark/system starts never flash white.
            _webView.DefaultBackgroundColor = BackColor;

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

            // Pre-inject the resolved theme ("dark"/"light") so the WebUI's first frame already uses it.
            _themeScriptId = await core.AddScriptToExecuteOnDocumentCreatedAsync(ThemeBootstrapScript);
            if (IsDisposed || Disposing)
            {
                _readyTcs.TrySetCanceled();
                return;
            }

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
            var answer = MessageBox.Show(
                L10n.F("无法初始化 Microsoft Edge WebView2 运行时，ParcelZip 界面无法显示。\n\n%@\n\n是否打开微软官方 WebView2 下载页面？", ex.Message),
                "ParcelZip",
                MessageBoxButtons.YesNo,
                MessageBoxIcon.Error);
            if (answer == DialogResult.Yes)
            {
                ShellIntegrationService.OpenWithDefaultApp(WebView2DownloadUrl);
            }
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
                int border = ScaleLogical(ResizeBorder, _appliedDpi);
                bool left = pt.X <= border;
                bool right = pt.X >= ClientSize.Width - border;
                bool top = pt.Y <= border;
                bool bottom = pt.Y >= ClientSize.Height - border;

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
