using System.Text.Json;
using System.Text.Json.Serialization;
using ParcelZip.Core.Constants;
using ParcelZip.Core.Localization;
using ParcelZip.Core.Models;

namespace ParcelZip.Core.Services;

public enum DoubleClickArchiveAction
{
    OpenUI,
    SmartExtract,
    ExtractToFolder
}

public static class DoubleClickArchiveActionExtensions
{
    public static string WireValue(this DoubleClickArchiveAction action) => action switch
    {
        DoubleClickArchiveAction.SmartExtract => "smart_extract",
        DoubleClickArchiveAction.ExtractToFolder => "extract_to_folder",
        _ => "open_ui"
    };

    public static DoubleClickArchiveAction Parse(string? raw) => raw?.Trim().ToLowerInvariant() switch
    {
        "smart_extract" => DoubleClickArchiveAction.SmartExtract,
        "extract_to_folder" => DoubleClickArchiveAction.ExtractToFolder,
        _ => DoubleClickArchiveAction.OpenUI
    };
}

public sealed class AppSettingsData
{
    public string AppLanguage { get; set; } = "system";
    public string AppTheme { get; set; } = "light";
    public string DoubleClickArchiveAction { get; set; } = "open_ui";
    public string ExplorerMenuStyle { get; set; } = "submenu";
    public bool DetectDisguisedInExplorerMenu { get; set; } = true;
    public bool SkipMacJunkOnExtract { get; set; } = true;
    public string ExtractConflictPolicy { get; set; } = "keep_both";
    public bool RevealInExplorerAfterExtract { get; set; } = true;
    public bool ShowSidebarByDefault { get; set; } = true;
    public bool ShowPreviewInspectorByDefault { get; set; } = true;
    public double DefaultPreviewWidthFraction { get; set; } = 0.32;
}

public sealed class AppSettingsStore
{
    public static readonly AppSettingsStore Shared = new();

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = true,
        PropertyNameCaseInsensitive = true
    };

    private readonly object _lock = new();
    private AppSettingsData _data;

    public event Action? SettingsChanged;

    private AppSettingsStore()
    {
        _data = LoadInternal();
        L10n.SetLanguage(AppLanguage);
        SyncExplorerPrefs();
    }

    public AppLanguage AppLanguage
    {
        get { lock (_lock) return AppLanguageHelper.Parse(_data.AppLanguage); }
        set
        {
            lock (_lock) _data.AppLanguage = value.ToCode();
            L10n.SetLanguage(value);
            SaveAll();
        }
    }

    public string AppTheme
    {
        get { lock (_lock) return _data.AppTheme is "dark" or "system" ? _data.AppTheme : "light"; }
        set
        {
            var normalized = value is "dark" or "system" ? value : "light";
            lock (_lock) _data.AppTheme = normalized;
            SaveAll();
        }
    }

    public ExplorerMenuStyle ExplorerMenuStyle
    {
        get { lock (_lock) return string.Equals(_data.ExplorerMenuStyle, "flat", StringComparison.OrdinalIgnoreCase) ? ExplorerMenuStyle.Flat : ExplorerMenuStyle.Submenu; }
        set
        {
            lock (_lock) _data.ExplorerMenuStyle = value == ExplorerMenuStyle.Flat ? "flat" : "submenu";
            SaveAll();
        }
    }

    public bool DetectDisguisedInExplorerMenu
    {
        get { lock (_lock) return _data.DetectDisguisedInExplorerMenu; }
        set { lock (_lock) _data.DetectDisguisedInExplorerMenu = value; SaveAll(); }
    }

    public bool SkipMacJunkOnExtract
    {
        get { lock (_lock) return _data.SkipMacJunkOnExtract; }
        set { lock (_lock) _data.SkipMacJunkOnExtract = value; SaveAll(); }
    }

    public DoubleClickArchiveAction DoubleClickArchiveAction
    {
        get { lock (_lock) return DoubleClickArchiveActionExtensions.Parse(_data.DoubleClickArchiveAction); }
        set { lock (_lock) _data.DoubleClickArchiveAction = value.WireValue(); SaveAll(); }
    }

    public ExtractConflictPolicy ExtractConflictPolicy
    {
        get { lock (_lock) return ExtractConflictPolicyExtensions.Parse(_data.ExtractConflictPolicy); }
        set { lock (_lock) _data.ExtractConflictPolicy = value.WireValue(); SaveAll(); }
    }

    public bool RevealInExplorerAfterExtract
    {
        get { lock (_lock) return _data.RevealInExplorerAfterExtract; }
        set { lock (_lock) _data.RevealInExplorerAfterExtract = value; SaveAll(); }
    }

    public bool ShowSidebarByDefault
    {
        get { lock (_lock) return _data.ShowSidebarByDefault; }
        set { lock (_lock) _data.ShowSidebarByDefault = value; SaveAll(); }
    }

    public bool ShowPreviewInspectorByDefault
    {
        get { lock (_lock) return _data.ShowPreviewInspectorByDefault; }
        set { lock (_lock) _data.ShowPreviewInspectorByDefault = value; SaveAll(); }
    }

    public double DefaultPreviewWidthFraction
    {
        get { lock (_lock) return Math.Clamp(_data.DefaultPreviewWidthFraction, 0.20, 0.72); }
        set { lock (_lock) _data.DefaultPreviewWidthFraction = Math.Clamp(value, 0.20, 0.72); SaveAll(); }
    }

    public void EnsureExecutablePathSynced(string executablePath)
    {
        SyncExplorerPrefs(executablePath);
    }

    private static AppSettingsData LoadInternal()
    {
        try
        {
            var path = SharedConstants.AppSettingsFilePath;
            if (File.Exists(path))
            {
                var json = File.ReadAllText(path);
                return JsonSerializer.Deserialize<AppSettingsData>(json, JsonOptions) ?? new();
            }
        }
        catch { }

        var shared = SharedExplorerPreferences.Load();
        return new AppSettingsData
        {
            AppLanguage = shared.AppLanguageRaw,
            ExplorerMenuStyle = shared.MenuStyleRaw,
            DetectDisguisedInExplorerMenu = shared.DetectDisguisedArchivesInMenu
        };
    }

    private readonly object _saveFileLock = new();

    private void SaveAll()
    {
        lock (_saveFileLock)
        {
            AppSettingsData snapshot;
            lock (_lock)
            {
                snapshot = new AppSettingsData
                {
                    AppLanguage = _data.AppLanguage,
                    AppTheme = _data.AppTheme,
                    DoubleClickArchiveAction = _data.DoubleClickArchiveAction,
                    ExplorerMenuStyle = _data.ExplorerMenuStyle,
                    DetectDisguisedInExplorerMenu = _data.DetectDisguisedInExplorerMenu,
                    SkipMacJunkOnExtract = _data.SkipMacJunkOnExtract,
                    ExtractConflictPolicy = _data.ExtractConflictPolicy,
                    RevealInExplorerAfterExtract = _data.RevealInExplorerAfterExtract,
                    ShowSidebarByDefault = _data.ShowSidebarByDefault,
                    ShowPreviewInspectorByDefault = _data.ShowPreviewInspectorByDefault,
                    DefaultPreviewWidthFraction = _data.DefaultPreviewWidthFraction
                };
            }

            var tmp = $"{SharedConstants.AppSettingsFilePath}.{Guid.NewGuid():N}.tmp";
            try
            {
                Directory.CreateDirectory(SharedConstants.SharedConfigDirectory);
                File.WriteAllText(tmp, JsonSerializer.Serialize(snapshot, JsonOptions));
                File.Move(tmp, SharedConstants.AppSettingsFilePath, overwrite: true);
            }
            catch
            {
                try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
            }
        }

        SyncExplorerPrefs();
        SettingsChanged?.Invoke();
    }

    private void SyncExplorerPrefs(string? executablePathOverride = null)
    {
        var existing = SharedExplorerPreferences.Load();
        var exePath = executablePathOverride;
        if (string.IsNullOrWhiteSpace(exePath))
        {
            exePath = Environment.ProcessPath;
            if (string.IsNullOrWhiteSpace(exePath) || !exePath.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
            {
                exePath = existing.AppExecutablePath;
            }
        }

        var prefs = new SharedExplorerPreferences
        {
            MenuStyle = ExplorerMenuStyle,
            DetectDisguisedArchivesInMenu = DetectDisguisedInExplorerMenu,
            AppLanguage = AppLanguage,
            AppExecutablePath = exePath ?? string.Empty
        };
        prefs.Save();
    }
}
