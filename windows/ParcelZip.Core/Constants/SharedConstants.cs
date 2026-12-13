using System.Security.Principal;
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
    public const string NamedPipeBaseName = "ParcelZip.SingleInstance.CommandPipe.v1";

    public static string NamedPipeName { get; } = BuildPerUserPipeName();

    private static string BuildPerUserPipeName()
    {
        if (OperatingSystem.IsWindows())
        {
            try
            {
                using var identity = WindowsIdentity.GetCurrent();
                var sid = identity.User?.Value;
                if (!string.IsNullOrWhiteSpace(sid))
                {
                    return $"{NamedPipeBaseName}.{sid}";
                }
            }
            catch
            {
                // Fall back to base pipe name if token query is unavailable.
            }
        }
        return NamedPipeBaseName;
    }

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
        // Core & compound archives
        "zip", "zipx", "7z", "rar",
        "tar", "tgz", "tbz", "tbz2", "txz", "tlz", "taz", "tzst",
        "gz", "gzip", "bz", "bz2", "bzip2", "xz", "lz", "lzma", "lzma86", "zst", "lz4", "br", "z",
        // Comic book & app/package containers
        "cbz", "cb7", "cbr", "cbt",
        "jar", "war", "ear", "apk", "aab", "ipa", "epub", "xpi", "crx",
        "appx", "msix", "vsix", "nupkg", "whl", "ova", "xip",
        // Legacy, OS, installer & disk image formats (Bandizip & 7-Zip)
        "iso", "img", "udf", "dmg", "cab", "arj", "lzh", "lha", "pma",
        "cpio", "ar", "rpm", "deb", "udeb", "xar", "pkg",
        "wim", "swm", "esd", "ppkg", "msi", "msp", "msm", "chm", "nsis",
        "vhd", "vhdx", "vmdk", "vdi", "qcow", "qcow2",
        "squashfs", "cramfs", "hfs", "hfsx", "apfs", "ntfs", "fat", "ext", "ext2", "ext3", "ext4"
    };

    public static readonly string[] DefaultAssociatedExtensions =
    {
        ".zip", ".zipx", ".7z", ".rar", ".tar", ".gz", ".bz2", ".xz", ".zst",
        ".tgz", ".tbz2", ".txz", ".tzst", ".cbz", ".cbr", ".cb7", ".cbt",
        ".iso", ".cab", ".lzh", ".arj", ".wim"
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

    public static bool IsNonArchiveZipContainerPath(string path)
    {
        var ext = Path.GetExtension(path).TrimStart('.').ToLowerInvariant();
        return ext is "docx" or "docm" or "dotx" or "dotm"
            or "xlsx" or "xlsm" or "xltx" or "xltm" or "xlsb"
            or "pptx" or "pptm" or "potx" or "potm" or "ppsx" or "ppsm"
            or "odt" or "ods" or "odp" or "odg" or "odf" or "ott" or "ots" or "otp"
            or "vsdx" or "vsdm" or "pages" or "numbers" or "key"
            or "3mf" or "kra" or "ora" or "sketch" or "xd" or "xmind" or "mmap" or "mm";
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
        ExplorerMenuStyle.Submenu => L10n.S("收进一个子菜单（推荐）"),
        ExplorerMenuStyle.Flat => L10n.S("在顶层显示常用操作"),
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

    private static readonly object SaveLock = new();

    public void Save()
    {
        lock (SaveLock)
        {
            var tmp = $"{SharedConstants.SharedExplorerPrefsPath}.{Guid.NewGuid():N}.tmp";
            try
            {
                Directory.CreateDirectory(SharedConstants.SharedConfigDirectory);
                File.WriteAllText(tmp, JsonSerializer.Serialize(this, JsonOptions));
                File.Move(tmp, SharedConstants.SharedExplorerPrefsPath, overwrite: true);
            }
            catch
            {
                try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
            }
        }
    }
}
