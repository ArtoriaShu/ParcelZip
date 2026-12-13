using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Text;
using Microsoft.Win32;
using ParcelZip.Core.Constants;
using ParcelZip.Core.Localization;

namespace ParcelZip.Core.Services;

public sealed record ShellExtensionStatus(bool IsEnabled, string StatusMessage, bool SparsePackageAvailable, bool IsModern = false);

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
                    SparsePackageAvailable: sparseAvailable,
                    IsModern: true);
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
                UnregisterUrlProtocol();

                var dllPath = FindShellExtensionDllPath();
                var externalLocation = Path.GetDirectoryName(Path.GetFullPath(appExePath))!;
                EnsureSparsePackageAssetsInExternalLocation(externalLocation);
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
                    AppSettingsStore.Shared.EnsureExecutablePathSynced(appExePath);
                    SHChangeNotify(ShcneAssocChanged, ShcnfIdList, IntPtr.Zero, IntPtr.Zero);
                    return (true, L10n.S("已成功注册 Windows 11 现代右键菜单。"));
                }

                // Clean up any stale per-user COM server key before falling back to classic context menu
                UnregisterComServerPerUser();
                // Fallback: register clean per-user classic context menu (always works with zero admin/cert prompts)
                RegisterClassicContextMenuPerUser(appExePath);
                AppSettingsStore.Shared.EnsureExecutablePathSynced(appExePath);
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

    private static readonly string[] ClassicFlatFileVerbs =
    [
        "ParcelZip_01_open",
        "ParcelZip_02_smart_extract",
        "ParcelZip_03_extract_folder",
        "ParcelZip_04_compress_zip",
        "ParcelZip_05_compress_7z",
        "ParcelZip_06_add_archive"
    ];

    private static readonly string[] ClassicFlatDirVerbs =
    [
        "ParcelZip_01_compress_zip",
        "ParcelZip_02_compress_7z",
        "ParcelZip_03_add_archive"
    ];

    /// <summary>
    /// Refreshes classic per-user context menu entries when the user switches menu style or display language
    /// (only when classic menu is currently registered and the modern Win11 sparse package is not installed).
    /// </summary>
    public static void RefreshClassicContextMenuIfRegistered(string appExePath)
    {
        try
        {
            if (CheckClassicContextMenuRegistered() && !CheckSparsePackageInstalled())
            {
                RegisterClassicContextMenuPerUser(appExePath);
                SHChangeNotify(ShcneAssocChanged, ShcnfIdList, IntPtr.Zero, IntPtr.Zero);
            }
        }
        catch { }
    }

    private static void RegisterClassicContextMenuPerUser(string appExePath)
    {
        appExePath = Path.GetFullPath(appExePath);
        var iconSpec = $"\"{appExePath}\",0";
        var prefs = SharedExplorerPreferences.Load();
        bool flat = prefs.MenuStyle == ExplorerMenuStyle.Flat;

        UnregisterClassicContextMenuPerUser();

        if (flat)
        {
            AddClassicTopVerb(@"Software\Classes\*\shell\ParcelZip_01_open", L10n.S("用 ParcelZip 打开"), iconSpec, $"\"{appExePath}\" --command open \"%1\"");
            AddClassicTopVerb(@"Software\Classes\*\shell\ParcelZip_02_smart_extract", L10n.S("智能解压到此处"), iconSpec, $"\"{appExePath}\" --command smart_extract \"%1\"");
            AddClassicTopVerb(@"Software\Classes\*\shell\ParcelZip_03_extract_folder", L10n.S("解压到同名文件夹"), iconSpec, $"\"{appExePath}\" --command extract_to_folder \"%1\"");
            AddClassicTopVerb(@"Software\Classes\*\shell\ParcelZip_04_compress_zip", L10n.S("压缩为 .zip"), iconSpec, $"\"{appExePath}\" --command compress_zip \"%1\"");
            AddClassicTopVerb(@"Software\Classes\*\shell\ParcelZip_05_compress_7z", L10n.S("压缩为 .7z"), iconSpec, $"\"{appExePath}\" --command compress_7z \"%1\"");
            AddClassicTopVerb(@"Software\Classes\*\shell\ParcelZip_06_add_archive", L10n.S("添加到压缩包…"), iconSpec, $"\"{appExePath}\" --command add_to_archive \"%1\"");

            AddClassicTopVerb(@"Software\Classes\Directory\shell\ParcelZip_01_compress_zip", L10n.S("压缩为 .zip"), iconSpec, $"\"{appExePath}\" --command compress_zip \"%1\"");
            AddClassicTopVerb(@"Software\Classes\Directory\shell\ParcelZip_02_compress_7z", L10n.S("压缩为 .7z"), iconSpec, $"\"{appExePath}\" --command compress_7z \"%1\"");
            AddClassicTopVerb(@"Software\Classes\Directory\shell\ParcelZip_03_add_archive", L10n.S("添加到压缩包…"), iconSpec, $"\"{appExePath}\" --command add_to_archive \"%1\"");
            return;
        }

        // Files: extract + preview + compress actions (submenu)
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

    private static void AddClassicTopVerb(string subKeyPath, string label, string iconSpec, string command)
    {
        using var verb = Registry.CurrentUser.CreateSubKey(subKeyPath);
        verb.SetValue("MUIVerb", label);
        verb.SetValue("Icon", iconSpec);
        using var cmd = verb.CreateSubKey("command");
        cmd.SetValue(null, command);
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
        foreach (var verb in ClassicFlatFileVerbs)
        {
            try { Registry.CurrentUser.DeleteSubKeyTree($@"Software\Classes\*\shell\{verb}", throwOnMissingSubKey: false); } catch { }
        }
        foreach (var verb in ClassicFlatDirVerbs)
        {
            try { Registry.CurrentUser.DeleteSubKeyTree($@"Software\Classes\Directory\shell\{verb}", throwOnMissingSubKey: false); } catch { }
        }
    }

    private static bool CheckClassicContextMenuRegistered()
    {
        using var classic = Registry.CurrentUser.OpenSubKey(@"Software\Classes\*\shell\ParcelZip");
        if (classic is not null) return true;
        using var flat = Registry.CurrentUser.OpenSubKey(@"Software\Classes\*\shell\ParcelZip_01_open");
        return flat is not null;
    }

    private static void EnsureSparsePackageAssetsInExternalLocation(string externalLocation)
    {
        try
        {
            var sourceAssetsDir = Path.Combine(externalLocation, "ShellExt", "SparsePackage", "Assets");
            if (!Directory.Exists(sourceAssetsDir)) return;
            var targetAssetsDir = Path.Combine(externalLocation, "Assets");
            Directory.CreateDirectory(targetAssetsDir);
            foreach (var name in new[] { "Square44x44Logo.png", "Square150x150Logo.png", "StoreLogo.png" })
            {
                var src = Path.Combine(sourceAssetsDir, name);
                var dst = Path.Combine(targetAssetsDir, name);
                if (File.Exists(src) && !File.Exists(dst))
                {
                    File.Copy(src, dst, overwrite: false);
                }
            }
        }
        catch { }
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
