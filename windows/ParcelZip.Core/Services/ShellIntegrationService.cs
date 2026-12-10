using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Text;
using Microsoft.Win32;
using ParcelZip.Core.Constants;
using ParcelZip.Core.Localization;

namespace ParcelZip.Core.Services;

public sealed record ShellExtensionStatus(bool IsEnabled, string StatusMessage, bool SparsePackageAvailable);

/// <summary>
/// Manages per-user Windows file associations (HKCU), URL protocol registration (parcelzip://),
/// and Windows 11 top-level Explorer context menu registration (Sparse Package + C++ COM IExplorerCommand).
/// </summary>
[SupportedOSPlatform("windows")]
public static class ShellIntegrationService
{
    private const string ProgId = "ParcelZip.Archive";
    private const string ShellExtClsid = "{8A4E6F1D-9B2C-4E7A-A1D3-5C8F2E4B7A90}";

    [DllImport("shell32.dll")]
    private static extern void SHChangeNotify(int wEventId, uint uFlags, IntPtr dwItem1, IntPtr dwItem2);

    private const int ShcneAssocChanged = 0x08000000;
    private const uint ShcnfIdList = 0x0000;

    public static string? FindSparsePackagePath()
    {
        var baseDir = AppContext.BaseDirectory;
        var candidates = new[]
        {
            Path.Combine(baseDir, "ShellExt", "ParcelZip.ShellExt.msix"),
            Path.Combine(baseDir, "ParcelZip.ShellExt.msix"),
        };
        return candidates.FirstOrDefault(File.Exists);
    }

    public static string? FindSparseManifestPath()
    {
        var baseDir = AppContext.BaseDirectory;
        var candidates = new[]
        {
            Path.Combine(baseDir, "ShellExt", "SparsePackage", "AppxManifest.xml"),
            Path.Combine(baseDir, "SparsePackage", "AppxManifest.xml"),
        };
        return candidates.FirstOrDefault(File.Exists);
    }

    public static string? FindShellExtensionDllPath()
    {
        var baseDir = AppContext.BaseDirectory;
        var candidates = new[]
        {
            Path.Combine(baseDir, "ShellExt", "ParcelZip.ShellExt.dll"),
            Path.Combine(baseDir, "ParcelZip.ShellExt.dll"),
        };
        return candidates.FirstOrDefault(File.Exists);
    }

    public static Task<ShellExtensionStatus> GetStatusAsync()
    {
        return Task.Run(() =>
        {
            bool sparseAvailable = FindSparsePackagePath() is not null || FindSparseManifestPath() is not null;
            bool appxInstalled = CheckSparsePackageInstalled();
            bool classicRegistered = CheckClassicContextMenuRegistered();

            if (appxInstalled)
            {
                return new ShellExtensionStatus(
                    IsEnabled: true,
                    StatusMessage: L10n.S("Windows 11 现代右键菜单已启用。"),
                    SparsePackageAvailable: sparseAvailable);
            }

            if (classicRegistered)
            {
                return new ShellExtensionStatus(
                    IsEnabled: true,
                    StatusMessage: L10n.S("已启用经典右键菜单（Win11 中可通过「显示更多选项」或 Shift+右键使用；开启系统「开发者模式」可升级为 Win11 顶层菜单）。"),
                    SparsePackageAvailable: sparseAvailable);
            }

            return new ShellExtensionStatus(
                IsEnabled: false,
                StatusMessage: L10n.S("尚未注册资源管理器右键扩展。"),
                SparsePackageAvailable: sparseAvailable);
        });
    }

    public static Task<(bool Success, string Message)> EnableExplorerContextMenuAsync(string appExePath)
    {
        return Task.Run(() =>
        {
            try
            {
                AppSettingsStore.Shared.EnsureExecutablePathSynced(appExePath);
                UnregisterUrlProtocol();

                var dllPath = FindShellExtensionDllPath();
                var externalLocation = Path.GetDirectoryName(Path.GetFullPath(appExePath))!;
                bool modernRegistered = false;

                // 1. Prefer loose manifest registration first (works immediately on Win11 Developer Mode
                //    without a code-signing cert), then fall back to a signed .msix when available.
                var manifestPath = FindSparseManifestPath();
                var msixPath = FindSparsePackagePath();

                if (manifestPath is not null)
                {
                    // Windows AppX may repair folder ACLs on the first attempt and succeed on the immediate retry.
                    var env = new Dictionary<string, string>
                    {
                        ["PZ_PATH"] = manifestPath,
                        ["PZ_EXT_LOC"] = externalLocation
                    };
                    for (int attempt = 0; attempt < 2 && !modernRegistered; attempt++)
                    {
                        var (code, _, _) = RunPowerShell(
                            "Add-AppxPackage -Register $env:PZ_PATH -ExternalLocation $env:PZ_EXT_LOC",
                            env);
                        modernRegistered = code == 0 && CheckSparsePackageInstalled();
                    }
                }

                if (!modernRegistered && msixPath is not null)
                {
                    var env = new Dictionary<string, string>
                    {
                        ["PZ_PATH"] = msixPath,
                        ["PZ_EXT_LOC"] = externalLocation
                    };
                    var (code, _, _) = RunPowerShell(
                        "Add-AppxPackage -Path $env:PZ_PATH -ExternalLocation $env:PZ_EXT_LOC -ForceApplicationShutdown",
                        env);
                    modernRegistered = code == 0 && CheckSparsePackageInstalled();
                }

                if (modernRegistered)
                {
                    if (dllPath is not null)
                    {
                        RegisterComServerPerUser(dllPath);
                    }
                    // Remove classic fallback to avoid duplicate entries once Win11 modern menu is active
                    UnregisterClassicContextMenuPerUser();
                    SHChangeNotify(ShcneAssocChanged, ShcnfIdList, IntPtr.Zero, IntPtr.Zero);
                    return (true, L10n.S("已成功注册 Windows 11 现代右键菜单。"));
                }

                // Clean up any stale per-user COM server key before falling back to classic context menu
                UnregisterComServerPerUser();
                // Fallback: register clean per-user classic context menu (always works with zero admin/cert prompts)
                RegisterClassicContextMenuPerUser(appExePath);
                SHChangeNotify(ShcneAssocChanged, ShcnfIdList, IntPtr.Zero, IntPtr.Zero);
                return (true, L10n.S("已启用经典右键菜单（Win11 中可通过「显示更多选项」或 Shift+右键使用）。"));
            }
            catch (Exception ex)
            {
                return (false, ex.Message);
            }
        });
    }

    public static Task<(bool Success, string Message)> DisableExplorerContextMenuAsync()
    {
        return Task.Run(() =>
        {
            try
            {
                RunPowerShell($"Get-AppxPackage -Name '{SharedConstants.SparsePackageFamilyPrefix}*' | Remove-AppxPackage");
                UnregisterComServerPerUser();
                UnregisterClassicContextMenuPerUser();
                SHChangeNotify(ShcneAssocChanged, ShcnfIdList, IntPtr.Zero, IntPtr.Zero);
                return (true, L10n.S("已移除 Windows 资源管理器右键菜单。"));
            }
            catch (Exception ex)
            {
                return (false, ex.Message);
            }
        });
    }

    public static string RegisterFileAssociationsPerUser(string appExePath)
    {
        var fullExe = Path.GetFullPath(appExePath);
        var iconSpec = $"\"{fullExe}\",0";
        var openCommand = $"\"{fullExe}\" \"%1\"";

        UnregisterUrlProtocol();

        // Register ProgID
        using (var progKey = Registry.CurrentUser.CreateSubKey($@"Software\Classes\{ProgId}"))
        {
            progKey.SetValue(null, "ParcelZip Archive");
            using var iconKey = progKey.CreateSubKey("DefaultIcon");
            iconKey.SetValue(null, iconSpec);
            using var cmdKey = progKey.CreateSubKey(@"shell\open\command");
            cmdKey.SetValue(null, openCommand);
        }

        // Register Application entry for "Open With" and Default Apps
        var exeName = Path.GetFileName(fullExe);
        using (var appKey = Registry.CurrentUser.CreateSubKey($@"Software\Classes\Applications\{exeName}"))
        {
            appKey.SetValue("FriendlyAppName", "ParcelZip");
            using var cmdKey = appKey.CreateSubKey(@"shell\open\command");
            cmdKey.SetValue(null, openCommand);
            using var supportedKey = appKey.CreateSubKey("SupportedTypes");
            foreach (var ext in SharedConstants.DefaultAssociatedExtensions)
            {
                supportedKey.SetValue(ext, string.Empty);
            }
        }

        // Register RegisteredApplications capabilities for Windows Default Apps UI
        const string capPath = @"Software\ParcelZip\Capabilities";
        using (var capKey = Registry.CurrentUser.CreateSubKey(capPath))
        {
            capKey.SetValue("ApplicationName", "ParcelZip");
            capKey.SetValue("ApplicationDescription", "Fast native archive manager for Windows");
            capKey.SetValue("ApplicationIcon", iconSpec);
            using var assocKey = capKey.CreateSubKey("FileAssociations");
            foreach (var ext in SharedConstants.DefaultAssociatedExtensions)
            {
                assocKey.SetValue(ext, ProgId);
            }
        }
        using (var regApps = Registry.CurrentUser.CreateSubKey(@"Software\RegisteredApplications"))
        {
            regApps.SetValue("ParcelZip", capPath);
        }

        // Associate OpenWithProgids for each extension; formats the user never picked an app for
        // (no UserChoice) are claimed outright. A format another app holds through UserChoice is
        // hash-protected since Windows 8 and can only be switched in Settings > Default apps.
        foreach (var ext in SharedConstants.DefaultAssociatedExtensions)
        {
            using (var extKey = Registry.CurrentUser.CreateSubKey($@"Software\Classes\{ext}\OpenWithProgids"))
            {
                extKey.SetValue(ProgId, Array.Empty<byte>(), RegistryValueKind.None);
            }
            if (!HasUserChoice(ext))
            {
                using var extRoot = Registry.CurrentUser.CreateSubKey($@"Software\Classes\{ext}");
                extRoot.SetValue(null, ProgId);
            }
        }

        SHChangeNotify(ShcneAssocChanged, ShcnfIdList, IntPtr.Zero, IntPtr.Zero);
        var (associated, total) = GetAssociationStatus();
        return associated >= total
            ? L10n.F("已将 ParcelZip 设为全部 %d 种压缩格式的默认打开方式。", total)
            : L10n.F("已关联 %d/%d 种格式。其余格式已被其他软件设为默认，Windows 只允许在系统设置中更改：已打开 ParcelZip 的「默认应用」页面，把列表中的格式改选为 ParcelZip 即可。", associated, total);
    }

    /// <summary>How many of the archive formats currently open with ParcelZip (as Explorer resolves them).</summary>
    public static (int Associated, int Total) GetAssociationStatus()
    {
        int associated = 0;
        foreach (var ext in SharedConstants.DefaultAssociatedExtensions)
        {
            if (string.Equals(QueryAssociatedProgId(ext), ProgId, StringComparison.OrdinalIgnoreCase)) associated++;
        }
        return (associated, SharedConstants.DefaultAssociatedExtensions.Length);
    }

    private static bool HasUserChoice(string ext)
    {
        const string root = @"Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\";
        using var uc = Registry.CurrentUser.OpenSubKey(root + ext + @"\UserChoice");
        using var ucl = Registry.CurrentUser.OpenSubKey(root + ext + @"\UserChoiceLatest");
        return uc?.GetValue("ProgId") is string || ucl?.GetValue("ProgId") is string;
    }

    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode)]
    private static extern int AssocQueryStringW(uint flags, int str, string pszAssoc, string? pszExtra, StringBuilder? pszOut, ref uint pcchOut);

    private static string? QueryAssociatedProgId(string ext)
    {
        const int AssocStrProgId = 20;
        uint len = 512;
        var sb = new StringBuilder((int)len);
        return AssocQueryStringW(0, AssocStrProgId, ext, null, sb, ref len) == 0 ? sb.ToString() : null;
    }

    public static void UnregisterFileAssociationsPerUser()
    {
        try { Registry.CurrentUser.DeleteSubKeyTree($@"Software\Classes\{SharedConstants.UrlScheme}", throwOnMissingSubKey: false); } catch { }
        try { Registry.CurrentUser.DeleteSubKeyTree($@"Software\Classes\{ProgId}", throwOnMissingSubKey: false); } catch { }
        try { Registry.CurrentUser.DeleteSubKeyTree(@"Software\Classes\Applications\ParcelZip.exe", throwOnMissingSubKey: false); } catch { }
        try { Registry.CurrentUser.DeleteSubKeyTree(@"Software\ParcelZip", throwOnMissingSubKey: false); } catch { }
        try
        {
            using var regApps = Registry.CurrentUser.OpenSubKey(@"Software\RegisteredApplications", writable: true);
            regApps?.DeleteValue("ParcelZip", throwOnMissingValue: false);
        }
        catch { }

        foreach (var ext in SharedConstants.DefaultAssociatedExtensions)
        {
            try
            {
                using var extKey = Registry.CurrentUser.OpenSubKey($@"Software\Classes\{ext}\OpenWithProgids", writable: true);
                extKey?.DeleteValue(ProgId, throwOnMissingValue: false);
            }
            catch { }
        }
        SHChangeNotify(ShcneAssocChanged, ShcnfIdList, IntPtr.Zero, IntPtr.Zero);
    }

    public static void OpenWindowsDefaultAppsSettings()
    {
        // Straight to ParcelZip's own page (Windows 11 shows a one-click "Set default" button there);
        // older builds ignore the query and land on the Default apps list.
        try
        {
            Process.Start(new ProcessStartInfo("ms-settings:defaultapps?registeredAppUser=ParcelZip") { UseShellExecute = true });
        }
        catch
        {
            try { Process.Start(new ProcessStartInfo("ms-settings:defaultapps") { UseShellExecute = true }); } catch { }
        }
    }

    public static void RevealInExplorer(string path)
    {
        if (string.IsNullOrWhiteSpace(path)) return;
        var full = WindowsPathSanitizer.StripLongPathPrefix(Path.GetFullPath(path));
        if (full.Length > 3) full = full.TrimEnd('\\', '/');
        try
        {
            if (File.Exists(full) || Directory.Exists(full))
            {
                Process.Start(new ProcessStartInfo
                {
                    FileName = "explorer.exe",
                    Arguments = $"/select,\"{full}\"",
                    UseShellExecute = true
                });
            }
            else if (Path.GetDirectoryName(full) is { } parent && Directory.Exists(parent))
            {
                if (parent.Length > 3) parent = parent.TrimEnd('\\', '/');
                Process.Start(new ProcessStartInfo
                {
                    FileName = "explorer.exe",
                    Arguments = $"\"{parent}\"",
                    UseShellExecute = true
                });
            }
        }
        catch { }
    }

    public static void OpenWithDefaultApp(string filePath)
    {
        if (string.IsNullOrWhiteSpace(filePath)) return;
        if (Uri.TryCreate(filePath, UriKind.Absolute, out var uri) &&
            (uri.Scheme == Uri.UriSchemeHttp || uri.Scheme == Uri.UriSchemeHttps))
        {
            try
            {
                Process.Start(new ProcessStartInfo(uri.AbsoluteUri) { UseShellExecute = true });
            }
            catch { }
            return;
        }
        var full = WindowsPathSanitizer.StripLongPathPrefix(Path.GetFullPath(filePath));
        if (!File.Exists(full)) return;
        try
        {
            Process.Start(new ProcessStartInfo(full) { UseShellExecute = true });
        }
        catch { }
    }

    private static void UnregisterUrlProtocol()
    {
        // Security: never register an unauthenticated parcelzip:// protocol handler that browsers could trigger;
        // also clean up any legacy key left behind by earlier versions.
        try { Registry.CurrentUser.DeleteSubKeyTree($@"Software\Classes\{SharedConstants.UrlScheme}", throwOnMissingSubKey: false); } catch { }
    }

    private static void RegisterComServerPerUser(string dllPath)
    {
        using var clsid = Registry.CurrentUser.CreateSubKey($@"Software\Classes\CLSID\{ShellExtClsid}");
        clsid.SetValue(null, "ParcelZip Explorer Command");
        using var inproc = clsid.CreateSubKey("InprocServer32");
        inproc.SetValue(null, Path.GetFullPath(dllPath));
        inproc.SetValue("ThreadingModel", "Apartment");
    }

    private static void UnregisterComServerPerUser()
    {
        try { Registry.CurrentUser.DeleteSubKeyTree($@"Software\Classes\CLSID\{ShellExtClsid}", throwOnMissingSubKey: false); } catch { }
    }

    private static void RegisterClassicContextMenuPerUser(string appExePath)
    {
        appExePath = Path.GetFullPath(appExePath);
        var iconSpec = $"\"{appExePath}\",0";

        // Files: extract + preview + compress actions
        using (var fileKey = Registry.CurrentUser.CreateSubKey(@"Software\Classes\*\shell\ParcelZip"))
        {
            fileKey.SetValue("MUIVerb", "ParcelZip");
            fileKey.SetValue("Icon", iconSpec);
            fileKey.SetValue("SubCommands", string.Empty);

            AddClassicSubVerb(fileKey, "01_open", L10n.S("用 ParcelZip 打开"), $"\"{appExePath}\" --command open \"%1\"");
            AddClassicSubVerb(fileKey, "02_smart_extract", L10n.S("智能解压到此处"), $"\"{appExePath}\" --command smart_extract \"%1\"");
            AddClassicSubVerb(fileKey, "03_extract_folder", L10n.S("解压到同名文件夹"), $"\"{appExePath}\" --command extract_to_folder \"%1\"");
            AddClassicSubVerb(fileKey, "04_compress_zip", L10n.S("压缩为 .zip"), $"\"{appExePath}\" --command compress_zip \"%1\"");
            AddClassicSubVerb(fileKey, "05_compress_7z", L10n.S("压缩为 .7z"), $"\"{appExePath}\" --command compress_7z \"%1\"");
            AddClassicSubVerb(fileKey, "06_add_archive", L10n.S("添加到压缩包…"), $"\"{appExePath}\" --command add_to_archive \"%1\"");
        }

        // Directories: compress actions only (never show Extract on a plain folder)
        UnregisterClassicDirectorySubverbs();
        using (var dirKey = Registry.CurrentUser.CreateSubKey(@"Software\Classes\Directory\shell\ParcelZip"))
        {
            dirKey.SetValue("MUIVerb", "ParcelZip");
            dirKey.SetValue("Icon", iconSpec);
            dirKey.SetValue("SubCommands", string.Empty);

            AddClassicSubVerb(dirKey, "01_compress_zip", L10n.S("压缩为 .zip"), $"\"{appExePath}\" --command compress_zip \"%1\"");
            AddClassicSubVerb(dirKey, "02_compress_7z", L10n.S("压缩为 .7z"), $"\"{appExePath}\" --command compress_7z \"%1\"");
            AddClassicSubVerb(dirKey, "03_add_archive", L10n.S("添加到压缩包…"), $"\"{appExePath}\" --command add_to_archive \"%1\"");
        }
    }

    private static void UnregisterClassicDirectorySubverbs()
    {
        try { Registry.CurrentUser.DeleteSubKeyTree(@"Software\Classes\Directory\shell\ParcelZip", throwOnMissingSubKey: false); } catch { }
    }

    private static void AddClassicSubVerb(RegistryKey parent, string subName, string label, string command)
    {
        using var sub = parent.CreateSubKey($@"shell\{subName}");
        sub.SetValue("MUIVerb", label);
        using var cmd = sub.CreateSubKey("command");
        cmd.SetValue(null, command);
    }

    private static void UnregisterClassicContextMenuPerUser()
    {
        try { Registry.CurrentUser.DeleteSubKeyTree(@"Software\Classes\*\shell\ParcelZip", throwOnMissingSubKey: false); } catch { }
        try { Registry.CurrentUser.DeleteSubKeyTree(@"Software\Classes\Directory\shell\ParcelZip", throwOnMissingSubKey: false); } catch { }
    }

    private static bool CheckClassicContextMenuRegistered()
    {
        using var classic = Registry.CurrentUser.OpenSubKey(@"Software\Classes\*\shell\ParcelZip");
        return classic is not null;
    }

    private static bool CheckSparsePackageInstalled()
    {
        // Only stdout carries the package name; stderr can hold unrelated noise (for example log lines
        // from other shell extensions loaded into PowerShell), which used to read as "installed".
        var (code, output, _) = RunPowerShell($"(Get-AppxPackage -Name '{SharedConstants.SparsePackageFamilyPrefix}*').PackageFullName");
        return code == 0 && output.Contains(SharedConstants.SparsePackageFamilyPrefix, StringComparison.OrdinalIgnoreCase);
    }

    private static (int ExitCode, string Output, string Error) RunPowerShell(
        string script,
        IReadOnlyDictionary<string, string>? environment = null)
    {
        var encoded = Convert.ToBase64String(Encoding.Unicode.GetBytes(script));
        var psi = new ProcessStartInfo
        {
            FileName = "powershell.exe",
            Arguments = $"-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand {encoded}",
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true
        };
        if (environment is not null)
        {
            foreach (var kv in environment)
            {
                psi.Environment[kv.Key] = kv.Value;
            }
        }
        using var proc = Process.Start(psi);
        if (proc is null) return (-1, string.Empty, string.Empty);
        var stdoutTask = Task.Run(() => { try { return proc.StandardOutput.ReadToEnd(); } catch { return string.Empty; } });
        var stderrTask = Task.Run(() => { try { return proc.StandardError.ReadToEnd(); } catch { return string.Empty; } });
        if (!proc.WaitForExit(15000))
        {
            try { proc.Kill(entireProcessTree: true); } catch { }
            try { Task.WhenAll(stdoutTask, stderrTask).Wait(1000); } catch { }
            return (-1, string.Empty, "PowerShell command timed out.");
        }
        var stdout = stdoutTask.GetAwaiter().GetResult();
        var stderr = stderrTask.GetAwaiter().GetResult();
        return (proc.ExitCode, stdout, stderr);
    }
}
