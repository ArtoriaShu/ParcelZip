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
    // First-run onboarding. A null status means the field was never written (older versions);
    // AppSettingsStore migrates it instead of treating the user as new.
    public string? OnboardingStatus { get; set; }
    public int OnboardingVersion { get; set; }
    public string? OnboardingLastStep { get; set; }
    public OnboardingDraft? OnboardingDraft { get; set; }

    internal AppSettingsData Clone()
    {
        var copy = (AppSettingsData)MemberwiseClone();
        if (OnboardingDraft is { } draft)
        {
            copy.OnboardingDraft = new OnboardingDraft
            {
                AssociationSelection = draft.AssociationSelection is null ? null : [.. draft.AssociationSelection],
                EnableExplorerMenu = draft.EnableExplorerMenu,
                ExplorerMenuStyle = draft.ExplorerMenuStyle,
                Theme = draft.Theme,
                DoubleClickArchiveAction = draft.DoubleClickArchiveAction
            };
        }
        return copy;
    }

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
    /// <summary>"all" (default: every file) or "images": what the preview filmstrip lists.</summary>
    public string FilmstripContent { get; set; } = "all";
}

public interface IExtractionSettings
{
    bool SkipMacJunkOnExtract { get; }
    ExtractConflictPolicy ExtractConflictPolicy { get; }
    bool RevealInExplorerAfterExtract { get; }
}

public sealed class AppSettingsStore : IExtractionSettings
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
        _data = LoadInternal(out bool settingsFileExisted);
        // Classify before SyncExplorerPrefs below writes explorer_prefs.json, which is itself a legacy signal.
        bool needsOnboardingMigration = OnboardingPolicy.ParseStatus(_data.OnboardingStatus) is null;
        if (needsOnboardingMigration)
        {
            _data.OnboardingStatus = OnboardingPolicy.Migrate(
                _data.OnboardingStatus, settingsFileExisted, HasLegacyFootprint()).WireValue();
        }
        L10n.SetLanguage(AppLanguage);
        if (needsOnboardingMigration)
        {
            // Persist the decision right away so a quit before onboarding never reclassifies a new user as existing.
            SaveAll();
        }
        else
        {
            SyncExplorerPrefs();
        }
    }

    public OnboardingSnapshot Onboarding
    {
        get
        {
            lock (_lock)
            {
                return new OnboardingSnapshot(
                    OnboardingPolicy.ParseStatus(_data.OnboardingStatus) ?? OnboardingStatus.Skipped,
                    _data.OnboardingVersion,
                    OnboardingPolicy.NormalizeStep(_data.OnboardingLastStep),
                    _data.Clone().OnboardingDraft);
            }
        }
    }

    /// <summary>Records onboarding progress in one atomic settings write. Never touches system state.</summary>
    public void UpdateOnboarding(OnboardingStatus status, string? lastStep, OnboardingDraft? draft)
    {
        lock (_lock)
        {
            _data.OnboardingStatus = status.WireValue();
            _data.OnboardingLastStep = OnboardingPolicy.NormalizeStep(lastStep);
            _data.OnboardingDraft = status is OnboardingStatus.Completed or OnboardingStatus.Skipped ? null : draft;
            if (status is OnboardingStatus.Completed or OnboardingStatus.Skipped)
            {
                _data.OnboardingVersion = OnboardingPolicy.CurrentVersion;
            }
        }
        SaveAll();
    }

    private static bool HasLegacyFootprint()
    {
        try
        {
            if (File.Exists(SharedConstants.SharedExplorerPrefsPath)) return true;
            if (OperatingSystem.IsWindows())
            {
                foreach (var key in new[]
                {
                    @"Software\Classes\ParcelZip.Archive",
                    @"Software\Classes\*\shell\ParcelZip",
                    @"Software\ParcelZip\Capabilities"
                })
                {
                    using var k = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(key);
                    if (k is not null) return true;
                }
            }
        }
        catch { }
        return false;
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

    /// <summary>Preview filmstrip contents: "all" (every file, the default) or "images" (only images).</summary>
    public string FilmstripContent
    {
        get { lock (_lock) return _data.FilmstripContent == "images" ? "images" : "all"; }
        set { lock (_lock) _data.FilmstripContent = value == "images" ? "images" : "all"; SaveAll(); }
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

    private static AppSettingsData LoadInternal(out bool settingsFileExisted)
    {
        settingsFileExisted = false;
        try
        {
            var path = SharedConstants.AppSettingsFilePath;
            if (File.Exists(path))
            {
                settingsFileExisted = true;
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
                snapshot = _data.Clone();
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
        lock (_saveFileLock)
        {
            var existing = SharedExplorerPreferences.Load();
            var prefs = new SharedExplorerPreferences
            {
                MenuStyle = ExplorerMenuStyle,
                DetectDisguisedArchivesInMenu = DetectDisguisedInExplorerMenu,
                AppLanguage = AppLanguage,
                // Only explicit Explorer registration may change the command target.
                AppExecutablePath = executablePathOverride ?? existing.AppExecutablePath
            };
            prefs.Save();
        }
    }
}
