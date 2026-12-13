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
    private readonly ProgressBar _progressBar;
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

        _progressBar = new ProgressBar
        {
            Location = new Point(64, 48),
            Size = new Size(360, 14),
            Style = ProgressBarStyle.Marquee,
            MarqueeAnimationSpeed = 28,
            Minimum = 0,
            Maximum = 1000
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
            Text = L10n.S("取消"),
            FlatStyle = FlatStyle.System
        };
        _cancelButton.Click += (_, _) =>
        {
            _cancelButton.Enabled = false;
            _onCancel();
        };

        Controls.AddRange([iconBox, _titleLabel, _percentLabel, _progressBar, _itemLabel, _cancelButton]);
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
            if (_progressBar.Style != ProgressBarStyle.Continuous)
                _progressBar.Style = ProgressBarStyle.Continuous;
            int val = (int)Math.Clamp(Math.Round(progress.FractionCompleted * 1000), 0, 1000);
            _progressBar.Value = val;
            _percentLabel.Text = $"{(int)Math.Round(Math.Clamp(progress.FractionCompleted, 0, 1) * 100)}%";
        }
        else
        {
            if (_progressBar.Style != ProgressBarStyle.Marquee)
                _progressBar.Style = ProgressBarStyle.Marquee;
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
                Font = Own(new Font("Segoe UI", 8.75f))
            };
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
                Text = L10n.S("跳过此包"),
                FlatStyle = FlatStyle.System
            };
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
            DialogResult = DialogResult.Cancel,
            FlatStyle = FlatStyle.System
        };

        var okBtn = new Button
        {
            Location = new Point(332, btnY),
            Size = new Size(80, 28),
            Text = L10n.S("确定"),
            Enabled = false,
            FlatStyle = FlatStyle.System
        };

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
            HeaderStyle = ColumnHeaderStyle.Nonclickable
        };
        list.Columns.Add(L10n.S("名称"), 200);
        list.Columns.Add(L10n.S("状态"), 246);
        foreach (var item in items)
        {
            var row = new ListViewItem(Path.GetFileName(item.ArchivePath));
            row.SubItems.Add(item.Succeeded ? item.Summary : (item.ErrorMessage ?? item.Summary));
            list.Items.Add(row);
        }

        var closeBtn = new Button
        {
            Location = new Point(398, 278),
            Size = new Size(86, 28),
            Text = L10n.S("完成"),
            DialogResult = DialogResult.OK,
            FlatStyle = FlatStyle.System
        };
        AcceptButton = closeBtn;
        CancelButton = closeBtn;

        Controls.AddRange([list, closeBtn]);
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        Win32InteropHelper.ApplyWin11WindowChrome(Handle, CompactExtractHudForm.ResolveIsDarkTheme(AppSettingsStore.Shared.AppTheme));
    }
}
