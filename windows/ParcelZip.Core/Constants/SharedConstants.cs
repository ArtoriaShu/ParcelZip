using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using ParcelZip.Core.Localization;

namespace ParcelZip.Core.Constants;

public static partial class SharedConstants
{
    public const string AppName = "ParcelZip";
    public const string AppId = "ParcelZip.Desktop";
    public const string SparsePackageFamilyPrefix = "ParcelZip.ShellExtension";
    public const string UrlScheme = "parcelzip";
    public const string NamedPipeName = "ParcelZip.SingleInstance.CommandPipe.v1";

    public static string SharedConfigDirectory
    {
        get
        {
            var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            return Path.Combine(localAppData, AppName);
        }
    }

    public static string SharedExplorerPrefsPath => Path.Combine(SharedConfigDirectory, "explorer_prefs.json");
    public static string AppSettingsFilePath => Path.Combine(SharedConfigDirectory, "settings.json");

    public static readonly HashSet<string> KnownArchiveExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        "zip", "zipx", "cbz", "jar", "war", "ear", "apk", "ipa", "epub", "xpi",
        "7z", "cb7",
        "rar", "cbr",
        "tar", "tgz", "tbz", "tbz2", "txz", "tlz", "taz", "tzst",
        "gz", "gzip", "bz2", "bzip2", "xz", "lzma", "zst", "lz4",
        "iso", "dmg", "cab", "arj", "lzh", "lha", "cpio", "rpm", "deb", "xar", "pkg", "wim", "esd"
    };

    public static readonly string[] DefaultAssociatedExtensions =
    {
        ".zip", ".7z", ".rar", ".tar", ".gz", ".bz2", ".xz", ".tgz", ".tbz2", ".txz", ".cbz", ".cbr", ".cb7", ".iso"
    };

    [GeneratedRegex(@"\.part\d+\.rar$", RegexOptions.IgnoreCase)]
    private static partial Regex PartRarRegex();

    [GeneratedRegex(@"\.(7z|zip|rar)\.\d{3}$", RegexOptions.IgnoreCase)]
    private static partial Regex SplitThreeDigitTypedRegex();

    [GeneratedRegex(@"\.z\d{2}$", RegexOptions.IgnoreCase)]
    private static partial Regex SplitZipRegex();

    [GeneratedRegex(@"\.r\d{2}$", RegexOptions.IgnoreCase)]
    private static partial Regex SplitRarRegex();

    [GeneratedRegex(@"\.\d{3}$", RegexOptions.IgnoreCase)]
    private static partial Regex SplitNumericRegex();

    public static bool IsSplitArchiveFilename(string filename)
    {
        if (string.IsNullOrEmpty(filename)) return false;
        return PartRarRegex().IsMatch(filename)
            || SplitThreeDigitTypedRegex().IsMatch(filename)
            || SplitZipRegex().IsMatch(filename)
            || SplitRarRegex().IsMatch(filename)
            || SplitNumericRegex().IsMatch(filename);
    }

    public static bool IsKnownArchivePath(string path)
    {
        var ext = Path.GetExtension(path).TrimStart('.');
        if (KnownArchiveExtensions.Contains(ext)) return true;
        return IsSplitArchiveFilename(Path.GetFileName(path));
    }

    /// <summary>
    /// Preserve selection order, collapsing multi-volume sets to their primary first volume.
    /// </summary>
    public static List<string> PrimaryVolumes(IEnumerable<string> paths)
    {
        var list = paths.ToList();
        var selected = new HashSet<string>(list, StringComparer.OrdinalIgnoreCase);
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var result = new List<string>();

        foreach (var path in list)
        {
            var candidates = PrimaryCandidates(path);
            var primary = candidates.FirstOrDefault(selected.Contains)
                ?? candidates.FirstOrDefault(File.Exists)
                ?? candidates.FirstOrDefault()
                ?? path;
            if (seen.Add(primary))
            {
                result.Add(primary);
            }
        }
        return result;
    }

    private static List<string> PrimaryCandidates(string path)
    {
        var dir = Path.GetDirectoryName(path) ?? string.Empty;
        var extWithDot = Path.GetExtension(path);
        var ext = extWithDot.TrimStart('.');
        var lower = ext.ToLowerInvariant();
        var nameWithoutExt = Path.GetFileNameWithoutExtension(path);

        static bool IsAllDigits(ReadOnlySpan<char> span)
        {
            if (span.IsEmpty) return false;
            foreach (var c in span)
            {
                if (c < '0' || c > '9') return false;
            }
            return true;
        }

        if (ext.Length == 3 && IsAllDigits(ext))
        {
            return [Path.Combine(dir, nameWithoutExt + ".001")];
        }

        if (ext.Length == 3 && (lower[0] == 'z' || lower[0] == 'r') && IsAllDigits(ext.AsSpan(1)))
        {
            var primary = lower[0] == 'z' ? "zip" : "rar";
            return [Path.Combine(dir, nameWithoutExt + "." + primary)];
        }

        if (lower == "rar")
        {
            var partExt = Path.GetExtension(nameWithoutExt).TrimStart('.');
            if (partExt.StartsWith("part", StringComparison.OrdinalIgnoreCase) && IsAllDigits(partExt.AsSpan(4)))
            {
                var digits = partExt.AsSpan(4);
                var trimmed = digits.TrimStart('0');
                if (trimmed.SequenceEqual("1"))
                {
                    return [path];
                }
                var stem = Path.GetFileNameWithoutExtension(nameWithoutExt);
                var prefix = partExt[..4];
                var candidates = new List<string>();
                for (int width = digits.Length; width >= 1; width--)
                {
                    var first = prefix + new string('0', width - 1) + "1";
                    candidates.Add(Path.Combine(dir, $"{stem}.{first}.{ext}"));
                }
                return candidates;
            }
        }

        return [path];
    }
}

[JsonConverter(typeof(JsonStringEnumConverter))]
public enum ExplorerMenuStyle
{
    [JsonStringEnumMemberName("submenu")]
    Submenu,
    [JsonStringEnumMemberName("flat")]
    Flat
}

public static class ExplorerMenuStyleExtensions
{
    public static string DisplayName(this ExplorerMenuStyle style) => style switch
    {
        ExplorerMenuStyle.Submenu => L10n.S("方案 B：收进单行子菜单（默认 · 最清爽）"),
        ExplorerMenuStyle.Flat => L10n.S("方案 A：平铺高频操作 + 更多子菜单"),
        _ => style.ToString()
    };
}

public sealed class SharedExplorerPreferences
{
    [JsonPropertyName("menuStyle")]
    public string MenuStyleRaw { get; set; } = "submenu";

    [JsonPropertyName("detectDisguisedArchivesInMenu")]
    public bool DetectDisguisedArchivesInMenu { get; set; } = true;

    [JsonPropertyName("appLanguage")]
    public string AppLanguageRaw { get; set; } = "system";

    [JsonPropertyName("appExecutablePath")]
    public string AppExecutablePath { get; set; } = string.Empty;

    [JsonIgnore]
    public ExplorerMenuStyle MenuStyle
    {
        get => string.Equals(MenuStyleRaw, "flat", StringComparison.OrdinalIgnoreCase)
            ? ExplorerMenuStyle.Flat
            : ExplorerMenuStyle.Submenu;
        set => MenuStyleRaw = value == ExplorerMenuStyle.Flat ? "flat" : "submenu";
    }

    [JsonIgnore]
    public AppLanguage AppLanguage
    {
        get => AppLanguageHelper.Parse(AppLanguageRaw);
        set => AppLanguageRaw = value.ToCode();
    }

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = true,
        PropertyNameCaseInsensitive = true,
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping
    };

    public static SharedExplorerPreferences Load()
    {
        try
        {
            var path = SharedConstants.SharedExplorerPrefsPath;
            if (File.Exists(path))
            {
                var json = File.ReadAllText(path);
                return JsonSerializer.Deserialize<SharedExplorerPreferences>(json, JsonOptions) ?? new();
            }
        }
        catch
        {
            // Fall back to defaults on unreadable config
        }
        return new SharedExplorerPreferences();
    }

    public void Save()
    {
        try
        {
            Directory.CreateDirectory(SharedConstants.SharedConfigDirectory);
            var tmp = SharedConstants.SharedExplorerPrefsPath + ".tmp";
            File.WriteAllText(tmp, JsonSerializer.Serialize(this, JsonOptions));
            File.Move(tmp, SharedConstants.SharedExplorerPrefsPath, overwrite: true);
        }
        catch
        {
            // Ignore transient IO failures when saving preferences
        }
    }
}
