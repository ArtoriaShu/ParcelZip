using System.Drawing;
using System.Windows.Forms;
using Microsoft.Win32;
using ParcelZip.App.Interop;
using ParcelZip.Core.Localization;
using ParcelZip.Core.Models;
using ParcelZip.Core.Services;

namespace ParcelZip.App;

/// <summary>
/// Lightweight native floating mini-HUD used for double-click direct extract and headless Explorer actions
/// so ParcelZip never pops up the giant 1280×760 main workspace window just to show extraction progress.
/// </summary>
public sealed class CompactExtractHudForm : Form
{
    private readonly Label _titleLabel;
    private readonly Label _itemLabel;
    private readonly Label _percentLabel;
    private readonly HudProgressBar _progressBar;
    private readonly Button _cancelButton;
    private readonly Action _onCancel;
    private readonly List<IDisposable> _ownedGdi = new();
    private bool _completedProgrammatically;

    private T Own<T>(T resource) where T : IDisposable
    {
        _ownedGdi.Add(resource);
        return resource;
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            for (int i = _ownedGdi.Count - 1; i >= 0; i--)
            {
                try { _ownedGdi[i].Dispose(); } catch { }
            }
            _ownedGdi.Clear();
        }
        base.Dispose(disposing);
    }

    public CompactExtractHudForm(string initialTitle, string initialItem, Action onCancel)
    {
        _onCancel = onCancel;
        bool isDark = ResolveIsDarkTheme(AppSettingsStore.Shared.AppTheme);

        // Layout below is in 96-DPI logical units; suspend layout while adding controls, then declare AutoScaleMode.Dpi
        // right before ResumeLayout so WinForms scales ClientSize and every child control on 125/150/200% displays.
        SuspendLayout();
        Text = "ParcelZip";
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        MinimizeBox = false;
        ShowInTaskbar = true;
        TopMost = true;
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(440, 128);
        Font = Own(new Font("Segoe UI", 9.5f));
        BackColor = isDark ? Color.FromArgb(30, 30, 34) : Color.White;
        ForeColor = isDark ? Color.FromArgb(242, 242, 245) : Color.FromArgb(24, 24, 28);

        var icoPath = Path.Combine(AppContext.BaseDirectory, "Assets", "AppIcon.ico");
        if (File.Exists(icoPath))
        {
            try { Icon = Own(new Icon(icoPath)); } catch { }
        }

        var secondaryColor = isDark ? Color.FromArgb(168, 170, 178) : Color.FromArgb(100, 104, 114);

        var iconBox = new PictureBox
        {
            Location = new Point(16, 20),
            Size = new Size(36, 36),
            SizeMode = PictureBoxSizeMode.Zoom,
            Image = Icon is { } ic ? Own(ic.ToBitmap()) : null
        };

        _titleLabel = new Label
        {
            Location = new Point(64, 18),
            Size = new Size(300, 22),
            Font = Own(new Font("Segoe UI", 10f, FontStyle.Bold)),
            Text = initialTitle,
            AutoEllipsis = true,
            ForeColor = ForeColor
        };

        _percentLabel = new Label
        {
            Location = new Point(366, 20),
            Size = new Size(58, 20),
            TextAlign = ContentAlignment.MiddleRight,
            Font = Own(new Font("Segoe UI", 9f)),
            ForeColor = secondaryColor,
            Text = ""
        };

        _progressBar = new HudProgressBar(isDark)
        {
            Location = new Point(64, 50),
            Size = new Size(360, 8),
            IsIndeterminate = true
        };

        _itemLabel = new Label
        {
            Location = new Point(64, 72),
            Size = new Size(276, 20),
            Font = Own(new Font("Segoe UI", 8.5f)),
            ForeColor = secondaryColor,
            AutoEllipsis = true,
            Text = initialItem
        };

        _cancelButton = new Button
        {
            Location = new Point(346, 86),
            Size = new Size(78, 28),
            Text = L10n.S("取消")
        };
        CompactUiTheme.StyleButton(_cancelButton, isDark, primary: false);
        _cancelButton.Click += (_, _) =>
        {
            _cancelButton.Enabled = false;
            _onCancel();
        };

        Controls.AddRange([iconBox, _titleLabel, _percentLabel, _progressBar, _itemLabel, _cancelButton]);
        CompactUiTheme.EnableDpiAutoScale(this);
        ResumeLayout(false);
        PerformLayout();
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        Win32InteropHelper.ApplyWin11WindowChrome(Handle, ResolveIsDarkTheme(AppSettingsStore.Shared.AppTheme));
    }

    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        if (!_completedProgrammatically && e.CloseReason == CloseReason.UserClosing)
        {
            _onCancel();
        }
        base.OnFormClosing(e);
    }

    public void UpdateProgress(ArchiveTaskProgress progress)
    {
        if (IsDisposed) return;
        if (InvokeRequired)
        {
            try { BeginInvoke(() => UpdateProgress(progress)); } catch { }
            return;
        }
        if (IsDisposed) return;

        if (!string.IsNullOrEmpty(progress.Title))
            _titleLabel.Text = progress.Title;

        var detailParts = new List<string>();
        if (!string.IsNullOrEmpty(progress.CurrentItem)) detailParts.Add(progress.CurrentItem);
        if (progress.BytesPerSecond is > 0) detailParts.Add($"{ByteCountFormatter.Format((ulong)progress.BytesPerSecond.Value)}/s");
        _itemLabel.Text = string.Join(" · ", detailParts);

        if (progress.FractionCompleted >= 0)
        {
            _progressBar.IsIndeterminate = false;
            _progressBar.Fraction = Math.Clamp(progress.FractionCompleted, 0, 1);
            _percentLabel.Text = $"{(int)Math.Round(Math.Clamp(progress.FractionCompleted, 0, 1) * 100)}%";
        }
        else
        {
            _progressBar.IsIndeterminate = true;
            _percentLabel.Text = "";
        }
    }

    public void CloseCleanly()
    {
        if (IsDisposed) return;
        if (InvokeRequired)
        {
            try { BeginInvoke(CloseCleanly); } catch { }
            return;
        }
        if (IsDisposed) return;
        _completedProgrammatically = true;
        Close();
    }

    internal static bool ResolveIsDarkTheme(string theme)
    {
        if (string.Equals(theme, "dark", StringComparison.OrdinalIgnoreCase)) return true;
        if (string.Equals(theme, "light", StringComparison.OrdinalIgnoreCase)) return false;
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            if (key?.GetValue("AppsUseLightTheme") is int v) return v == 0;
        }
        catch { }
        return false;
    }
}

/// <summary>
/// Compact native password dialog for headless / double-click direct extraction.
/// </summary>
public sealed class CompactPasswordDialog : Form
{
    private readonly TextBox _passwordBox;
    private readonly CheckBox? _rememberCheck;
    private readonly List<IDisposable> _ownedGdi = new();
    private string? _acceptedPassword;
    private bool _skipped;

    private T Own<T>(T resource) where T : IDisposable
    {
        _ownedGdi.Add(resource);
        return resource;
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            for (int i = _ownedGdi.Count - 1; i >= 0; i--)
            {
                try { _ownedGdi[i].Dispose(); } catch { }
            }
            _ownedGdi.Clear();
        }
        base.Dispose(disposing);
    }

    public CompactPasswordDialog(
        string title, string subtitle, bool isRetry, bool showRemember, bool showSkip,
        Func<string, CancellationToken, Task> verify)
    {
        bool isDark = CompactExtractHudForm.ResolveIsDarkTheme(AppSettingsStore.Shared.AppTheme);

        SuspendLayout();
        Text = title;
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        MinimizeBox = false;
        ShowInTaskbar = true;
        TopMost = true;
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(430, showRemember ? 218 : 192);
        Font = Own(new Font("Segoe UI", 9.5f));
        BackColor = isDark ? Color.FromArgb(30, 30, 34) : Color.White;
        ForeColor = isDark ? Color.FromArgb(242, 242, 245) : Color.FromArgb(24, 24, 28);

        var icoPath = Path.Combine(AppContext.BaseDirectory, "Assets", "AppIcon.ico");
        if (File.Exists(icoPath))
        {
            try { Icon = Own(new Icon(icoPath)); } catch { }
        }

        var titleLbl = new Label
        {
            Location = new Point(18, 16),
            Size = new Size(394, 22),
            Font = Own(new Font("Segoe UI", 10.5f, FontStyle.Bold)),
            Text = title,
            ForeColor = isRetry ? Color.FromArgb(220, 68, 55) : ForeColor
        };

        var subLbl = new Label
        {
            Location = new Point(18, 42),
            Size = new Size(394, 20),
            Font = Own(new Font("Segoe UI", 9f)),
            ForeColor = isDark ? Color.FromArgb(168, 170, 178) : Color.FromArgb(100, 104, 114),
            AutoEllipsis = true,
            Text = subtitle
        };

        _passwordBox = new TextBox
        {
            Location = new Point(18, 72),
            Size = new Size(394, 26),
            UseSystemPasswordChar = true,
            PlaceholderText = L10n.S("请输入密码")
        };
        CompactUiTheme.StyleTextBox(_passwordBox, isDark);

        string retryMessage = L10n.S("密码验证未通过，请检查大小写后重试。");
        var statusLabel = new Label
        {
            Location = new Point(18, 102),
            Size = new Size(394, 34),
            Text = isRetry ? retryMessage : string.Empty,
            ForeColor = Color.FromArgb(220, 68, 55)
        };
        int nextY = 136;
        if (showRemember)
        {
            _rememberCheck = new CheckBox
            {
                Location = new Point(18, nextY),
                Size = new Size(394, 22),
                Text = L10n.S("本次批量任务会话内复用此密码（不持久化保存）"),
                Font = Own(new Font("Segoe UI", 8.75f)),
                AutoEllipsis = true
            };
            if (isDark)
            {
                _rememberCheck.FlatStyle = FlatStyle.Flat;
                _rememberCheck.FlatAppearance.BorderColor = CompactUiTheme.DarkBorder;
                _rememberCheck.FlatAppearance.CheckedBackColor = CompactUiTheme.DarkAccent;
            }
            Controls.Add(_rememberCheck);
            nextY += 30;
        }

        int btnY = ClientSize.Height - 44;
        Button? skipBtn = null;
        if (showSkip)
        {
            skipBtn = new Button
            {
                Location = new Point(18, btnY),
                Size = new Size(92, 28),
                Text = L10n.S("跳过此包")
            };
            CompactUiTheme.StyleButton(skipBtn, isDark, primary: false);
            skipBtn.Click += (_, _) =>
            {
                _skipped = true;
                DialogResult = DialogResult.Ignore;
                Close();
            };
            Controls.Add(skipBtn);
        }

        var cancelBtn = new Button
        {
            Location = new Point(242, btnY),
            Size = new Size(80, 28),
            Text = L10n.S("取消"),
            DialogResult = DialogResult.Cancel
        };
        CompactUiTheme.StyleButton(cancelBtn, isDark, primary: false);

        var okBtn = new Button
        {
            Location = new Point(332, btnY),
            Size = new Size(80, 28),
            Text = L10n.S("确定"),
            Enabled = false
        };
        CompactUiTheme.StyleButton(okBtn, isDark, primary: true);

        AcceptButton = okBtn;
        CancelButton = cancelBtn;

        CancellationTokenSource? activeVerification = null;
        _passwordBox.TextChanged += (_, _) => okBtn.Enabled = activeVerification is null && _passwordBox.TextLength > 0;
        FormClosing += (_, e) =>
        {
            if (activeVerification is null) return;
            e.Cancel = true;
            activeVerification.Cancel();
            cancelBtn.Enabled = false;
        };
        okBtn.Click += async (_, _) =>
        {
            if (activeVerification is not null || _passwordBox.TextLength == 0) return;
            using var verification = new CancellationTokenSource();
            activeVerification = verification;
            var candidate = _passwordBox.Text;
            _passwordBox.Clear();
            _passwordBox.Enabled = okBtn.Enabled = false;
            if (_rememberCheck is not null) _rememberCheck.Enabled = false;
            if (skipBtn is not null) skipBtn.Enabled = false;
            statusLabel.ForeColor = ForeColor;
            statusLabel.Text = L10n.S("正在验证密码…");
            var outcome = DialogResult.None;
            try
            {
                await verify(candidate, verification.Token);
                verification.Token.ThrowIfCancellationRequested();
                _acceptedPassword = candidate;
                outcome = DialogResult.OK;
            }
            catch (ArchiveEngineException ex) when (ArchivePasswordAttempt.IsPasswordError(ex))
            {
                statusLabel.Text = retryMessage;
            }
            catch (Exception ex) when (ex is OperationCanceledException or ArchiveEngineException { Kind: ArchiveEngineErrorKind.Cancelled })
            {
                outcome = DialogResult.Cancel;
            }
            catch (Exception ex)
            {
                statusLabel.Text = ex.Message;
            }
            finally
            {
                activeVerification = null;
            }

            if (outcome != DialogResult.None || verification.IsCancellationRequested)
            {
                DialogResult = verification.IsCancellationRequested ? DialogResult.Cancel : outcome;
                return;
            }
            statusLabel.ForeColor = Color.FromArgb(220, 68, 55);
            _passwordBox.Enabled = true;
            if (_rememberCheck is not null) _rememberCheck.Enabled = true;
            if (skipBtn is not null) skipBtn.Enabled = true;
            _passwordBox.Focus();
        };

        Controls.AddRange([titleLbl, subLbl, _passwordBox, statusLabel, cancelBtn, okBtn]);
        CompactUiTheme.EnableDpiAutoScale(this);
        ResumeLayout(false);
        PerformLayout();
        Shown += (_, _) => _passwordBox.Focus();
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        Win32InteropHelper.ApplyWin11WindowChrome(Handle, CompactExtractHudForm.ResolveIsDarkTheme(AppSettingsStore.Shared.AppTheme));
    }

    public PasswordPromptResponse ShowAndGetResult()
    {
        var dr = ShowDialog();
        if (_skipped || dr == DialogResult.Ignore)
            return new PasswordPromptResponse(string.Empty, false, Skipped: true, Cancelled: false);
        if (dr != DialogResult.OK)
            return new PasswordPromptResponse(string.Empty, false, Skipped: false, Cancelled: true);
        return new PasswordPromptResponse(_acceptedPassword ?? string.Empty, _rememberCheck?.Checked == true, Skipped: false, Cancelled: false);
    }
}

/// <summary>
/// Compact native summary dialog shown only when headless extraction encounters errors or multi-item failures.
/// </summary>
public sealed class CompactBatchResultsDialog : Form
{
    private readonly List<IDisposable> _ownedGdi = new();
    private readonly ListView _list;
    private readonly bool _isDark;

    private T Own<T>(T resource) where T : IDisposable
    {
        _ownedGdi.Add(resource);
        return resource;
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            for (int i = _ownedGdi.Count - 1; i >= 0; i--)
            {
                try { _ownedGdi[i].Dispose(); } catch { }
            }
            _ownedGdi.Clear();
        }
        base.Dispose(disposing);
    }

    public CompactBatchResultsDialog(string title, IReadOnlyList<BatchItemResult> items)
    {
        bool isDark = CompactExtractHudForm.ResolveIsDarkTheme(AppSettingsStore.Shared.AppTheme);
        _isDark = isDark;

        SuspendLayout();
        Text = title;
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        MinimizeBox = false;
        ShowInTaskbar = true;
        TopMost = true;
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(500, 320);
        Font = Own(new Font("Segoe UI", 9.5f));
        BackColor = isDark ? Color.FromArgb(30, 30, 34) : Color.White;
        ForeColor = isDark ? Color.FromArgb(242, 242, 245) : Color.FromArgb(24, 24, 28);

        var icoPath = Path.Combine(AppContext.BaseDirectory, "Assets", "AppIcon.ico");
        if (File.Exists(icoPath))
        {
            try { Icon = Own(new Icon(icoPath)); } catch { }
        }

        var list = new ListView
        {
            Location = new Point(16, 16),
            Size = new Size(468, 248),
            View = View.Details,
            FullRowSelect = true,
            HeaderStyle = ColumnHeaderStyle.Nonclickable,
            ShowItemToolTips = true
        };
        _list = list;
        list.Columns.Add(L10n.S("名称"), 200);
        list.Columns.Add(L10n.S("状态"), 246);
        if (isDark)
        {
            list.BackColor = CompactUiTheme.DarkSurface;
            list.ForeColor = ForeColor;
            list.BorderStyle = BorderStyle.FixedSingle;
            // The native header ignores BackColor: draw it ourselves, rows keep default rendering.
            list.OwnerDraw = true;
            list.DrawColumnHeader += (_, e) =>
            {
                using var bg = new SolidBrush(CompactUiTheme.DarkRaised);
                using var border = new Pen(CompactUiTheme.DarkBorder);
                e.Graphics.FillRectangle(bg, e.Bounds);
                e.Graphics.DrawLine(border, e.Bounds.Right - 1, e.Bounds.Top + 4, e.Bounds.Right - 1, e.Bounds.Bottom - 4);
                e.Graphics.DrawLine(border, e.Bounds.Left, e.Bounds.Bottom - 1, e.Bounds.Right, e.Bounds.Bottom - 1);
                var textBounds = Rectangle.Inflate(e.Bounds, -list.LogicalToDeviceUnits(6), 0);
                TextRenderer.DrawText(e.Graphics, e.Header?.Text ?? string.Empty, list.Font, textBounds, ForeColor,
                    TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
            };
            list.DrawItem += (_, e) => e.DrawDefault = true;
            list.DrawSubItem += (_, e) => e.DrawDefault = true;
        }
        foreach (var item in items)
        {
            var row = new ListViewItem(Path.GetFileName(item.ArchivePath));
            var status = item.Succeeded ? item.Summary : (item.ErrorMessage ?? item.Summary);
            row.SubItems.Add(status);
            row.ToolTipText = status;
            list.Items.Add(row);
        }

        var closeBtn = new Button
        {
            Location = new Point(398, 278),
            Size = new Size(86, 28),
            Text = L10n.S("完成"),
            DialogResult = DialogResult.OK
        };
        CompactUiTheme.StyleButton(closeBtn, isDark, primary: true);
        AcceptButton = closeBtn;
        CancelButton = closeBtn;

        Controls.AddRange([list, closeBtn]);
        CompactUiTheme.EnableDpiAutoScale(this);
        ResumeLayout(false);
        PerformLayout();
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        Win32InteropHelper.ApplyWin11WindowChrome(Handle, CompactExtractHudForm.ResolveIsDarkTheme(AppSettingsStore.Shared.AppTheme));
        if (_isDark) Win32InteropHelper.ApplyDarkControlTheme(_list.Handle);
    }

    protected override void OnLoad(EventArgs e)
    {
        base.OnLoad(e); // AutoScale runs here; column widths are not part of it.
        ScaleColumns();
    }

    protected override void OnDpiChanged(DpiChangedEventArgs e)
    {
        base.OnDpiChanged(e);
        ScaleColumns();
    }

    private void ScaleColumns()
    {
        if (_list.Columns.Count < 2) return;
        int nameWidth = _list.LogicalToDeviceUnits(200);
        _list.Columns[0].Width = nameWidth;
        // The status column takes the rest of the client width so nothing hides behind a horizontal scrollbar.
        int rest = _list.ClientSize.Width - nameWidth - SystemInformation.VerticalScrollBarWidth;
        _list.Columns[1].Width = Math.Max(_list.LogicalToDeviceUnits(120), rest);
    }
}

/// <summary>Shared DPI + dark-theme styling for the compact native dialogs (HUD, password, results).</summary>
internal static class CompactUiTheme
{
    public static readonly Color DarkSurface = Color.FromArgb(30, 30, 34);
    public static readonly Color DarkRaised = Color.FromArgb(44, 44, 50);
    public static readonly Color DarkRaisedHover = Color.FromArgb(56, 56, 63);
    public static readonly Color DarkRaisedPressed = Color.FromArgb(36, 36, 41);
    public static readonly Color DarkBorder = Color.FromArgb(70, 70, 78);
    public static readonly Color DarkAccent = Color.FromArgb(10, 132, 255);
    public static readonly Color DarkAccentHover = Color.FromArgb(52, 154, 255);
    public static readonly Color DarkAccentPressed = Color.FromArgb(8, 110, 214);
    public static readonly Color DarkText = Color.FromArgb(242, 242, 245);
    public static readonly Color DarkDisabledText = Color.FromArgb(120, 122, 130);

    /// <summary>Declares the layout as 96-DPI so WinForms scales bounds and fonts to the current monitor.</summary>
    public static void EnableDpiAutoScale(Form form)
    {
        form.AutoScaleDimensions = new SizeF(96F, 96F);
        form.AutoScaleMode = AutoScaleMode.Dpi;
    }

    /// <summary>
    /// Light theme keeps native system buttons; dark theme uses flat buttons with a dark fill and a visible border
    /// so no bright native control sits on the dark surface.
    /// </summary>
    public static void StyleButton(Button button, bool isDark, bool primary)
    {
        if (!isDark)
        {
            button.FlatStyle = FlatStyle.System;
            return;
        }
        button.FlatStyle = FlatStyle.Flat;
        button.UseVisualStyleBackColor = false;
        button.BackColor = primary ? DarkAccent : DarkRaised;
        button.ForeColor = primary ? Color.White : DarkText;
        button.FlatAppearance.BorderSize = 1;
        button.FlatAppearance.BorderColor = primary ? DarkAccent : DarkBorder;
        button.FlatAppearance.MouseOverBackColor = primary ? DarkAccentHover : DarkRaisedHover;
        button.FlatAppearance.MouseDownBackColor = primary ? DarkAccentPressed : DarkRaisedPressed;
        // Flat buttons grey their text with a light-theme colour when disabled; keep it legible on dark.
        button.EnabledChanged += (_, _) =>
        {
            button.ForeColor = button.Enabled ? (primary ? Color.White : DarkText) : DarkDisabledText;
            button.BackColor = button.Enabled ? (primary ? DarkAccent : DarkRaised) : DarkRaisedPressed;
            button.FlatAppearance.BorderColor = button.Enabled && primary ? DarkAccent : DarkBorder;
        };
        if (!button.Enabled)
        {
            button.ForeColor = DarkDisabledText;
            button.BackColor = DarkRaisedPressed;
            button.FlatAppearance.BorderColor = DarkBorder;
        }
    }

    public static void StyleTextBox(TextBox box, bool isDark)
    {
        if (!isDark) return;
        box.BackColor = DarkRaised;
        box.ForeColor = DarkText;
        box.BorderStyle = BorderStyle.FixedSingle;
    }
}

/// <summary>
/// Owner-drawn slim progress bar: a native ProgressBar is always light-themed (bright track, green fill) and its
/// marquee cannot be recoloured, which looked out of place on the dark HUD. Supports determinate and marquee modes.
/// </summary>
internal sealed class HudProgressBar : Control
{
    private readonly Color _track;
    private readonly Color _fill;
    private readonly System.Windows.Forms.Timer _marqueeTimer = new() { Interval = 16 };
    private double _fraction;
    private bool _indeterminate;
    private float _marqueePhase;

    public HudProgressBar(bool isDark)
    {
        _track = isDark ? Color.FromArgb(58, 58, 66) : Color.FromArgb(225, 227, 232);
        _fill = isDark ? CompactUiTheme.DarkAccent : Color.FromArgb(0, 103, 192);
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw |
                 ControlStyles.UserPaint | ControlStyles.SupportsTransparentBackColor, true);
        SetStyle(ControlStyles.Selectable, false);
        TabStop = false;
        _marqueeTimer.Tick += (_, _) =>
        {
            _marqueePhase = (_marqueePhase + 0.012f) % 1.35f;
            Invalidate();
        };
    }

    [System.ComponentModel.DesignerSerializationVisibility(System.ComponentModel.DesignerSerializationVisibility.Hidden)]
    public double Fraction
    {
        get => _fraction;
        set
        {
            var clamped = Math.Clamp(value, 0, 1);
            if (Math.Abs(clamped - _fraction) < 0.0005) return;
            _fraction = clamped;
            Invalidate();
        }
    }

    [System.ComponentModel.DesignerSerializationVisibility(System.ComponentModel.DesignerSerializationVisibility.Hidden)]
    public bool IsIndeterminate
    {
        get => _indeterminate;
        set
        {
            if (_indeterminate == value) return;
            _indeterminate = value;
            UpdateTimer();
            Invalidate();
        }
    }

    private void UpdateTimer()
    {
        bool run = _indeterminate && Visible && IsHandleCreated;
        if (run && !_marqueeTimer.Enabled) _marqueeTimer.Start();
        else if (!run && _marqueeTimer.Enabled) _marqueeTimer.Stop();
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        UpdateTimer();
    }

    protected override void OnVisibleChanged(EventArgs e)
    {
        base.OnVisibleChanged(e);
        UpdateTimer();
    }

    protected override void OnPaintBackground(PaintEventArgs e)
    {
        // Parent colour behind the rounded ends.
        using var bg = new SolidBrush(Parent?.BackColor ?? BackColor);
        e.Graphics.FillRectangle(bg, ClientRectangle);
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
        var rect = new RectangleF(0, 0, Width - 1, Height - 1);
        if (rect.Width <= 0 || rect.Height <= 0) return;
        using (var track = new SolidBrush(_track)) FillPill(g, track, rect);

        RectangleF fill;
        if (_indeterminate)
        {
            float segment = rect.Width * 0.35f;
            float x = rect.X + (_marqueePhase - 0.35f) * rect.Width;
            float left = Math.Max(rect.X, x);
            float right = Math.Min(rect.Right, x + segment);
            if (right <= left) return;
            fill = new RectangleF(left, rect.Y, right - left, rect.Height);
        }
        else
        {
            float w = (float)(rect.Width * _fraction);
            if (w <= 0.5f) return;
            fill = new RectangleF(rect.X, rect.Y, Math.Max(w, Math.Min(rect.Height, rect.Width)), rect.Height);
        }
        using var brush = new SolidBrush(_fill);
        FillPill(g, brush, fill);
    }

    private static void FillPill(Graphics g, Brush brush, RectangleF r)
    {
        float d = Math.Min(r.Height, r.Width);
        if (d <= 1)
        {
            g.FillRectangle(brush, r);
            return;
        }
        using var path = new System.Drawing.Drawing2D.GraphicsPath();
        path.AddArc(r.X, r.Y, d, d, 90, 180);
        path.AddArc(r.Right - d, r.Y, d, d, 270, 180);
        path.CloseFigure();
        g.FillPath(brush, path);
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            _marqueeTimer.Stop();
            _marqueeTimer.Dispose();
        }
        base.Dispose(disposing);
    }
}
