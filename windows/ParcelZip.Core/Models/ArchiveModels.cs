using System.Globalization;
using System.Runtime.InteropServices;
using ParcelZip.Core.Constants;
using ParcelZip.Core.Localization;

namespace ParcelZip.Core.Models;

public enum DetectedArchiveType
{
    Zip,
    SevenZip,
    Rar,
    Rar5,
    Tar,
    Gzip,
    Bzip2,
    Xz,
    Iso,
    Dmg
}

public static class DetectedArchiveTypeExtensions
{
    public static string SevenZipTypeFlag(this DetectedArchiveType type) => type switch
    {
        DetectedArchiveType.Zip => "zip",
        DetectedArchiveType.SevenZip => "7z",
        DetectedArchiveType.Rar => "rar",
        DetectedArchiveType.Rar5 => "rar5",
        DetectedArchiveType.Tar => "tar",
        DetectedArchiveType.Gzip => "gzip",
        DetectedArchiveType.Bzip2 => "bzip2",
        DetectedArchiveType.Xz => "xz",
        DetectedArchiveType.Iso => "iso",
        DetectedArchiveType.Dmg => "dmg",
        _ => "zip"
    };

    public static string FileExtension(this DetectedArchiveType type) => type switch
    {
        DetectedArchiveType.Rar5 => "rar",
        DetectedArchiveType.Gzip => "gz",
        DetectedArchiveType.Bzip2 => "bz2",
        _ => type.SevenZipTypeFlag()
    };

    public static string DisplayName(this DetectedArchiveType type) => type switch
    {
        DetectedArchiveType.Zip => "ZIP",
        DetectedArchiveType.SevenZip => "7z",
        DetectedArchiveType.Rar => "RAR",
        DetectedArchiveType.Rar5 => "RAR5",
        DetectedArchiveType.Tar => "TAR",
        DetectedArchiveType.Gzip => "GZIP",
        DetectedArchiveType.Bzip2 => "BZIP2",
        DetectedArchiveType.Xz => "XZ",
        DetectedArchiveType.Iso => "ISO",
        DetectedArchiveType.Dmg => "DMG",
        _ => type.ToString().ToUpperInvariant()
    };

    public static DetectedArchiveType? FromSevenZipType(string? raw) => raw?.Trim().ToLowerInvariant() switch
    {
        "zip" => DetectedArchiveType.Zip,
        "7z" => DetectedArchiveType.SevenZip,
        "rar" => DetectedArchiveType.Rar,
        "rar5" => DetectedArchiveType.Rar5,
        "tar" => DetectedArchiveType.Tar,
        "gzip" or "gz" => DetectedArchiveType.Gzip,
        "bzip2" or "bz2" => DetectedArchiveType.Bzip2,
        "xz" => DetectedArchiveType.Xz,
        "iso" => DetectedArchiveType.Iso,
        "dmg" => DetectedArchiveType.Dmg,
        _ => null
    };
}

public sealed record PolyglotDetectionResult(
    DetectedArchiveType ArchiveType,
    ulong PayloadOffset,
    bool IsDisguised,
    string? DisguiseContainer = null,
    bool IsZip64 = false,
    ulong TrailingGarbageBytes = 0,
    ulong? ArchiveEndOffset = null)
{
    public string FormattedOffset => ByteCountFormatter.Format(PayloadOffset);

    public string? StatusBadgeText
    {
        get
        {
            if (!IsDisguised) return null;
            if (PayloadOffset > 0)
            {
                return !string.IsNullOrEmpty(DisguiseContainer)
                    ? L10n.F("检测到伪装 %@（%@）· 偏移 %@", ArchiveType.DisplayName(), DisguiseContainer, FormattedOffset)
                    : L10n.F("检测到伪装 %@ · 偏移 %@", ArchiveType.DisplayName(), FormattedOffset);
            }
            return L10n.F("检测到伪装后缀 %@", ArchiveType.DisplayName());
        }
    }
}

public sealed class ArchiveEntry : IEquatable<ArchiveEntry>
{
    private static readonly HashSet<string> CameraRawExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        "dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2",
        "raf", "orf", "rw2", "pef", "srw", "3fr", "fff", "iiq", "rwl",
        "x3f", "erf", "mrw", "dcr", "kdc", "gpr", "raw", "mos", "mef"
    };

    private static readonly HashSet<string> ImageExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        "jpg", "jpeg", "jfif", "jpe", "pjpeg", "pjp",
        "png", "gif", "webp", "apng", "heic", "heif",
        "bmp", "dib", "tiff", "tif", "avif", "ico", "cur", "icns",
        "jp2", "j2k", "jpf", "jxl", "tga", "exr", "hdr", "dds",
        "psd", "psb", "wdp", "hdp", "jxr",
        "ppm", "pgm", "pbm", "pnm", "xbm", "pcx", "sgi", "pct", "pict", "qoi"
    };

    private static readonly HashSet<string> AnimatedExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        "gif", "webp", "apng", "png"
    };

    private static readonly HashSet<string> VideoExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        "mp4", "mov", "m4v", "3gp", "3g2", "webm", "mkv", "avi",
        "mpg", "mpeg", "m2v", "flv", "f4v", "wmv", "asf",
        "ts", "mts", "m2ts", "ogv", "vob", "rm", "rmvb"
    };

    private static readonly HashSet<string> AudioExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        "mp3", "m4a", "wav", "aac", "flac", "aiff", "aif", "aifc",
        "caf", "alac", "ogg", "oga", "opus", "wma", "weba", "mka",
        "amr", "ape", "wv", "mpc", "ac3", "dts", "mid", "midi"
    };

    private static readonly HashSet<string> MarkdownExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        "md", "markdown", "mdown", "mkd", "mdx"
    };

    private static readonly HashSet<string> SubtitleExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        "lrc", "srt", "ass", "ssa", "vtt", "sub", "sbv", "smi", "sami", "ttml", "dfxp", "trc", "yrc"
    };

    private static readonly HashSet<string> HtmlExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        "html", "htm", "xhtml"
    };

    private static readonly HashSet<string> TabularExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        "csv", "tsv"
    };

    private static readonly HashSet<string> FontExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        "ttf", "otf", "woff", "woff2", "ttc"
    };

    private static readonly HashSet<string> OfficeDocumentExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        "docx", "docm", "dotx", "dotm", "xlsx", "xlsm", "xltx", "xltm", "pptx", "pptm", "ppsx", "ppsm", "potx", "potm",
        "odt", "ods", "odp", "pages", "numbers", "key"
    };

    private static readonly HashSet<string> TextExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        "txt", "text", "json", "jsonc", "json5", "jsonl", "ndjson",
        "xml", "xsd", "xsl", "xslt", "dtd", "rss", "atom", "kml", "gpx",
        "yaml", "yml", "toml", "ini", "cfg", "conf", "cnf", "env", "properties",
        "cs", "csx", "xaml", "csproj", "sln", "props", "targets", "ps1", "psm1", "bat", "cmd", "reg", "inf",
        "swift", "c", "h", "cpp", "cxx", "cc", "hpp", "hxx", "hh", "m", "mm",
        "py", "pyi", "js", "mjs", "cjs", "ts", "mts", "cts", "tsx", "jsx",
        "css", "scss", "sass", "less", "sh", "zsh", "bash", "fish", "rb", "go", "rs",
        "java", "kt", "kts", "scala", "groovy", "gradle", "lua", "php", "pl", "pm", "r", "dart",
        "vue", "svelte", "astro", "zig", "nim", "ex", "exs", "erl", "hs", "ml", "clj", "jl",
        "fs", "fsx", "vb", "vbs", "asm", "s", "sql", "graphql", "gql", "proto", "prisma", "sol",
        "tf", "hcl", "nix", "cmake", "mk", "mak", "glsl", "hlsl", "wgsl", "metal", "vert", "frag",
        "log", "out", "err", "trace", "plist", "strings", "xcconfig", "pbxproj", "entitlements",
        "nfo", "diz", "asc", "ans", "me", "1st", "cue", "m3u", "m3u8", "pls", "xspf", "opml",
        "vcf", "ics", "vcard", "sfv", "md5", "sha1", "sha256", "sha512",
        "tex", "latex", "bib", "rst", "adoc", "asciidoc", "org", "diff", "patch",
        "iss", "nsi", "nsh", "spec", "desktop", "service", "manifest",
        "gitignore", "gitattributes", "gitmodules", "editorconfig", "dockerignore", "npmrc",
        "geojson", "topojson", "webmanifest", "ipynb", "lock", "tcl", "eml"
    };

    private static readonly HashSet<string> KnownExtensionlessTextNames = new(StringComparer.OrdinalIgnoreCase)
    {
        "readme", "license", "licence", "copying", "notice", "makefile", "gnumakefile",
        "dockerfile", "containerfile", "vagrantfile", "procfile", "rakefile", "justfile",
        "changelog", "changes", "history", "news", "todo", "authors", "contributors",
        "contributing", "podfile", "gemfile", "brewfile", "fastfile", "cartfile", "hosts"
    };

    private static readonly HashSet<string> DisguisedCandidateExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        "mp4", "mkv", "mov", "avi", "webm", "m4v",
        "jpg", "jpeg", "png", "gif", "webp", "bmp", "heic",
        "bin", "dat", "bak", "tmp", ""
    };

    public string Id { get; }
    public string NormalizedPath { get; }
    public string Path { get; }
    public string Name { get; }
    public string ParentPath { get; }
    public bool IsDirectory { get; }
    /// <summary>Null when the archive listing omits the size (e.g. bzip2).</summary>
    public ulong? UncompressedSize { get; }
    /// <summary>Known bytes for extraction estimates.</summary>
    public ulong Size => UncompressedSize ?? 0;
    /// <summary>Null when the format has no per-entry value (e.g. a shared solid 7z block).</summary>
    public ulong? PackedSize { get; }
    public DateTime? ModifiedDate { get; }
    public bool IsEncrypted { get; }
    public string? Crc { get; }
    public string? Method { get; }
    public string? Attributes { get; }

    public ArchiveEntry(
        string path,
        bool isDirectory,
        ulong? size,
        ulong? packedSize,
        DateTime? modifiedDate,
        bool isEncrypted,
        string? id = null,
        string? crc = null,
        string? method = null,
        string? attributes = null)
    {
        Path = path;
        var unified = path.Replace('\\', '/').Trim('/');
        NormalizedPath = unified;
        Id = id ?? unified;
        IsDirectory = isDirectory;
        UncompressedSize = size;
        PackedSize = packedSize;
        ModifiedDate = modifiedDate;
        IsEncrypted = isEncrypted;
        Crc = crc;
        Method = method;
        Attributes = attributes;

        var parts = unified.Split('/', StringSplitOptions.RemoveEmptyEntries);
        Name = parts.Length > 0 ? parts[^1] : unified;
        ParentPath = parts.Length > 1 ? string.Join("/", parts[..^1]) : string.Empty;
        FileExtension = System.IO.Path.GetExtension(Name).TrimStart('.').ToLowerInvariant();
    }

    public string FileExtension { get; }
    public bool IsCameraRawFile => CameraRawExtensions.Contains(FileExtension);
    public bool IsSvgFile => FileExtension is "svg" or "svgz";
    public bool IsAnimatedImageCandidate => AnimatedExtensions.Contains(FileExtension);
    public bool IsImageFile => ImageExtensions.Contains(FileExtension) || IsCameraRawFile || IsSvgFile;
    public bool IsVideoFile => VideoExtensions.Contains(FileExtension);
    public bool IsAudioFile => AudioExtensions.Contains(FileExtension);
    public bool IsMarkdownFile => MarkdownExtensions.Contains(FileExtension);
    public bool IsSubtitleFile => SubtitleExtensions.Contains(FileExtension);
    public bool IsHtmlFile => HtmlExtensions.Contains(FileExtension);
    public bool IsTabularFile => TabularExtensions.Contains(FileExtension);
    public bool IsRtfFile => FileExtension == "rtf";
    public bool IsFontFile => FontExtensions.Contains(FileExtension);
    public bool IsOfficeDocumentFile => OfficeDocumentExtensions.Contains(FileExtension);
    public bool IsPdfFile => FileExtension == "pdf";

    public bool IsTextLikeFile
    {
        get
        {
            if (IsMarkdownFile || IsSubtitleFile || IsHtmlFile || IsTabularFile) return true;
            if (TextExtensions.Contains(FileExtension)) return true;
            if (string.IsNullOrEmpty(FileExtension)) return KnownExtensionlessTextNames.Contains(Name);
            return false;
        }
    }

    public bool IsKnownArchiveFile =>
        !IsDirectory && (SharedConstants.KnownArchiveExtensions.Contains(FileExtension) ||
                         SharedConstants.IsSplitArchiveFilename(Name));

    public bool IsPotentiallyNestedArchive
    {
        get
        {
            if (IsDirectory) return false;
            if (SharedConstants.KnownArchiveExtensions.Contains(FileExtension) ||
                SharedConstants.IsSplitArchiveFilename(Name) ||
                DisguisedCandidateExtensions.Contains(FileExtension))
                return true;
            if (FileExtension.StartsWith("zip", StringComparison.OrdinalIgnoreCase) ||
                FileExtension.StartsWith("7z", StringComparison.OrdinalIgnoreCase) ||
                FileExtension.StartsWith("rar", StringComparison.OrdinalIgnoreCase) ||
                FileExtension.StartsWith("tar", StringComparison.OrdinalIgnoreCase))
                return true;
            foreach (var ch in FileExtension)
            {
                if (ch > 127) return true;
            }
            return false;
        }
    }

    public double? CompressionRatio =>
        !IsDirectory && UncompressedSize is > 0 and { } size && PackedSize is { } packed ? (double)packed / size : null;

    public string FormattedSize => !IsDirectory && UncompressedSize is { } size ? ByteCountFormatter.Format(size) : "—";
    public string FormattedPackedSize => !IsDirectory && PackedSize is { } packed ? ByteCountFormatter.Format(packed) : "—";
    public string FormattedRatio => CompressionRatio is { } r ? $"{Math.Round(r * 100)}%" : "—";
    public ArchiveEntry WithoutPackedSize() =>
        new(Path, IsDirectory, UncompressedSize, null, ModifiedDate, IsEncrypted, Id, Crc, Method, Attributes);

    public string FormattedModified => ModifiedDate?.ToString("yyyy-MM-dd HH:mm", CultureInfo.CurrentCulture) ?? "—";

    public string KindLabel
    {
        get
        {
            if (IsDirectory) return L10n.S("文件夹");
            if (string.IsNullOrEmpty(FileExtension)) return L10n.S("文件");
            return FileExtension.ToUpperInvariant();
        }
    }

    public bool Equals(ArchiveEntry? other) => other is not null && string.Equals(Id, other.Id, StringComparison.Ordinal);
    public override bool Equals(object? obj) => Equals(obj as ArchiveEntry);
    public override int GetHashCode() => StringComparer.Ordinal.GetHashCode(Id);
}

public sealed class ArchiveDirectoryNode
{
    public string Id => FullPath;
    public string Name { get; }
    public string FullPath { get; }
    public List<ArchiveDirectoryNode> Children { get; } = new();
    public int DirectFileCount { get; set; }
    public int TotalFileCount { get; set; }
    public ulong TotalSize { get; set; }

    public ArchiveDirectoryNode(string fullPath, string name)
    {
        FullPath = fullPath;
        Name = name;
    }

    public static ArchiveDirectoryNode BuildTree(IReadOnlyList<ArchiveEntry> entries, string rootName)
    {
        var root = new ArchiveDirectoryNode(string.Empty, rootName);
        var map = new Dictionary<string, ArchiveDirectoryNode>(StringComparer.Ordinal) { [string.Empty] = root };

        ArchiveDirectoryNode EnsureDirectory(string path)
        {
            if (map.TryGetValue(path, out var existing)) return existing;
            var parts = path.Split('/', StringSplitOptions.RemoveEmptyEntries);
            var current = string.Empty;
            var parent = root;
            foreach (var part in parts)
            {
                current = string.IsNullOrEmpty(current) ? part : $"{current}/{part}";
                if (map.TryGetValue(current, out var node))
                {
                    parent = node;
                }
                else
                {
                    node = new ArchiveDirectoryNode(current, part);
                    map[current] = node;
                    parent.Children.Add(node);
                    parent = node;
                }
            }
            return parent;
        }

        foreach (var entry in entries)
        {
            if (entry.IsDirectory)
            {
                if (!string.IsNullOrEmpty(entry.NormalizedPath))
                {
                    _ = EnsureDirectory(entry.NormalizedPath);
                }
            }
            else
            {
                var parent = string.IsNullOrEmpty(entry.ParentPath) ? root : EnsureDirectory(entry.ParentPath);
                parent.DirectFileCount++;
                parent.TotalSize = SaturatingAdd(parent.TotalSize, entry.Size);
            }
        }

        (int files, ulong size) SortAndAggregate(ArchiveDirectoryNode node)
        {
            node.Children.Sort((a, b) => NaturalStringComparer.Instance.Compare(a.Name, b.Name));
            int files = node.DirectFileCount;
            ulong size = node.TotalSize;
            foreach (var child in node.Children)
            {
                var (cf, cs) = SortAndAggregate(child);
                files += cf;
                size = SaturatingAdd(size, cs);
            }
            node.TotalFileCount = files;
            node.TotalSize = size;
            return (files, size);
        }

        _ = SortAndAggregate(root);
        return root;
    }

    private static ulong SaturatingAdd(ulong a, ulong b)
    {
        return ulong.MaxValue - a < b ? ulong.MaxValue : a + b;
    }
}

public sealed class NaturalStringComparer : IComparer<string?>
{
    public static readonly NaturalStringComparer Instance = new();

    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode)]
    private static extern int StrCmpLogicalW(string psz1, string psz2);

    public int Compare(string? x, string? y)
    {
        if (ReferenceEquals(x, y)) return 0;
        if (x is null) return -1;
        if (y is null) return 1;
        if (TryCompareAsciiFast(x, y, out int fast))
        {
            return fast;
        }
        if (OperatingSystem.IsWindows())
        {
            return StrCmpLogicalW(x, y);
        }
        return StringComparer.CurrentCultureIgnoreCase.Compare(x, y);
    }

    /// <summary>
    /// Fast managed natural comparison for ASCII alphanumeric runs so sorting 100k+ entries avoids
    /// per-comparison P/Invoke marshaling while preserving exact StrCmpLogicalW order for punctuation / Unicode.
    /// </summary>
    private static bool TryCompareAsciiFast(string x, string y, out int result)
    {
        int ix = 0, iy = 0;
        int lx = x.Length, ly = y.Length;
        while (ix < lx && iy < ly)
        {
            char cx = x[ix];
            char cy = y[iy];
            if (cx >= 128 || cy >= 128)
            {
                result = 0;
                return false;
            }
            bool dx = cx is >= '0' and <= '9';
            bool dy = cy is >= '0' and <= '9';
            if (dx && dy)
            {
                int sx = ix, sy = iy;
                while (ix < lx && x[ix] is >= '0' and <= '9') ix++;
                while (iy < ly && y[iy] is >= '0' and <= '9') iy++;
                int nx = sx, ny = sy;
                while (nx < ix && x[nx] == '0') nx++;
                while (ny < iy && y[ny] == '0') ny++;
                int sigX = ix - nx;
                int sigY = iy - ny;
                if (sigX != sigY)
                {
                    result = sigX < sigY ? -1 : 1;
                    return true;
                }
                for (int k = 0; k < sigX; k++)
                {
                    char a = x[nx + k], b = y[ny + k];
                    if (a != b)
                    {
                        result = a < b ? -1 : 1;
                        return true;
                    }
                }
                // Equal numeric value: StrCmpLogicalW breaks ties by leading-zero count (more zeros first)
                int lenX = ix - sx;
                int lenY = iy - sy;
                if (lenX != lenY)
                {
                    result = lenX > lenY ? -1 : 1;
                    return true;
                }
                continue;
            }
            if (cx == cy)
            {
                ix++;
                iy++;
                continue;
            }
            char ux = cx is >= 'a' and <= 'z' ? (char)(cx - 32) : cx;
            char uy = cy is >= 'a' and <= 'z' ? (char)(cy - 32) : cy;
            if (ux == uy)
            {
                ix++;
                iy++;
                continue;
            }
            bool ax = ux is >= 'A' and <= 'Z';
            bool ay = uy is >= 'A' and <= 'Z';
            if ((ax || dx) && (ay || dy))
            {
                result = ux < uy ? -1 : 1;
                return true;
            }
            // Fall back to StrCmpLogicalW for punctuation precedence differences
            result = 0;
            return false;
        }
        result = lx == ly ? 0 : (lx < ly ? -1 : 1);
        return true;
    }
}

public sealed record ArchiveMetadata(
    string FilePath,
    string ArchiveType,
    ulong PhysicalSize,
    ulong PayloadOffset,
    bool IsZip64 = false,
    bool IsSolid = false,
    bool IsHeaderEncrypted = false,
    PolyglotDetectionResult? PolyglotDetection = null,
    bool IsSplitVolume = false,
    string? Comment = null)
{
    public bool IsEditable
    {
        get
        {
            var lower = ArchiveType.ToLowerInvariant();
            return (lower is "zip" or "7z" or "tar") && PayloadOffset == 0 && !IsSplitVolume;
        }
    }

    /// <summary>Only plain (non-polyglot, single-volume) ZIP archives can have their comment rewritten in place.</summary>
    public bool SupportsCommentEditing =>
        IsEditable && ArchiveType.Equals("zip", StringComparison.OrdinalIgnoreCase);
}

public enum CodePageOption
{
    Auto,
    Utf8,
    Gbk,
    ShiftJis,
    Big5,
    EucKr
}

public static class CodePageOptionExtensions
{
    public static readonly CodePageOption[] All = Enum.GetValues<CodePageOption>();

    public static string WireValue(this CodePageOption cp) => cp switch
    {
        CodePageOption.Auto => "auto",
        CodePageOption.Utf8 => "65001",
        CodePageOption.Gbk => "936",
        CodePageOption.ShiftJis => "932",
        CodePageOption.Big5 => "950",
        CodePageOption.EucKr => "949",
        _ => "auto"
    };

    public static string DisplayName(this CodePageOption cp) => cp switch
    {
        CodePageOption.Auto => L10n.S("自动检测"),
        CodePageOption.Utf8 => "UTF-8",
        CodePageOption.Gbk => L10n.S("简体中文 (GBK)"),
        CodePageOption.ShiftJis => L10n.S("日文 (Shift-JIS)"),
        CodePageOption.Big5 => L10n.S("繁体中文 (Big5)"),
        CodePageOption.EucKr => L10n.S("韩文 (EUC-KR)"),
        _ => "Auto"
    };

    public static string ShortLabel(this CodePageOption cp) => cp switch
    {
        CodePageOption.Auto => L10n.S("编码: 自动"),
        CodePageOption.Utf8 => "UTF-8",
        CodePageOption.Gbk => "GBK",
        CodePageOption.ShiftJis => "Shift-JIS",
        CodePageOption.Big5 => "Big5",
        CodePageOption.EucKr => "EUC-KR",
        _ => "Auto"
    };

    public static string? SevenZipFlag(this CodePageOption cp) =>
        cp == CodePageOption.Auto ? null : $"-mcp={cp.WireValue()}";
}

public enum OutputArchiveFormat
{
    Zip,
    SevenZip,
    Tar,
    TarGz,
    TarBz2,
    TarXz
}

public static class OutputArchiveFormatExtensions
{
    public static readonly OutputArchiveFormat[] All = Enum.GetValues<OutputArchiveFormat>();

    public static string FileExtension(this OutputArchiveFormat format) => format switch
    {
        OutputArchiveFormat.Zip => "zip",
        OutputArchiveFormat.SevenZip => "7z",
        OutputArchiveFormat.Tar => "tar",
        OutputArchiveFormat.TarGz => "tar.gz",
        OutputArchiveFormat.TarBz2 => "tar.bz2",
        OutputArchiveFormat.TarXz => "tar.xz",
        _ => "zip"
    };

    public static string DisplayName(this OutputArchiveFormat format) => format switch
    {
        OutputArchiveFormat.Zip => "ZIP (.zip)",
        OutputArchiveFormat.SevenZip => "7-Zip (.7z)",
        OutputArchiveFormat.Tar => "TAR (.tar)",
        OutputArchiveFormat.TarGz => "TAR.GZ (.tar.gz)",
        OutputArchiveFormat.TarBz2 => "TAR.BZ2 (.tar.bz2)",
        OutputArchiveFormat.TarXz => "TAR.XZ (.tar.xz)",
        _ => "ZIP"
    };

    public static bool SupportsEncryption(this OutputArchiveFormat format) =>
        format is OutputArchiveFormat.Zip or OutputArchiveFormat.SevenZip;

    public static bool SupportsSplitVolumes(this OutputArchiveFormat format) =>
        format is OutputArchiveFormat.Zip or OutputArchiveFormat.SevenZip or OutputArchiveFormat.Tar;

    /// <summary>Only 7z archives can be wrapped in the 7-Zip GUI self-extractor module.</summary>
    public static bool SupportsSelfExtracting(this OutputArchiveFormat format) =>
        format == OutputArchiveFormat.SevenZip;

    /// <summary>Archive-level comments can only be written for ZIP output.</summary>
    public static bool SupportsComment(this OutputArchiveFormat format) =>
        format == OutputArchiveFormat.Zip;
}

public enum CompressionLevel
{
    Store = 0,
    Fastest = 1,
    Fast = 3,
    Normal = 5,
    Maximum = 7,
    Ultra = 9
}

public static class CompressionLevelExtensions
{
    public static readonly CompressionLevel[] All = Enum.GetValues<CompressionLevel>();

    public static string DisplayName(this CompressionLevel level) => level switch
    {
        CompressionLevel.Store => L10n.S("仅存储（不压缩，适合图片和视频）"),
        CompressionLevel.Fastest => L10n.S("最快速度"),
        CompressionLevel.Fast => L10n.S("快速"),
        CompressionLevel.Normal => L10n.S("标准"),
        CompressionLevel.Maximum => L10n.S("高压缩率"),
        CompressionLevel.Ultra => L10n.S("最高压缩率"),
        _ => level.ToString()
    };
}

public sealed class CompressionOptions
{
    public required string OutputPath { get; set; }
    public OutputArchiveFormat Format { get; set; } = OutputArchiveFormat.Zip;
    public CompressionLevel Level { get; set; } = CompressionLevel.Normal;
    public string? Password { get; set; }
    public bool EncryptFileNames { get; set; }
    public bool UseAes256 { get; set; } = true;
    public int? SplitVolumeSizeMB { get; set; }
    public bool ExcludeMacJunk { get; set; } = true;
    /// <summary>7z only: prepend the official Windows GUI <c>7z.sfx</c> module and publish an <c>.exe</c>.</summary>
    public bool SelfExtracting { get; set; }
    /// <summary>ZIP only: archive comment written after creation.</summary>
    public string? Comment { get; set; }

    public string OutputFileExtension =>
        Format == OutputArchiveFormat.SevenZip && SelfExtracting ? "exe" : Format.FileExtension();
}

public enum ExtractConflictPolicy
{
    KeepBoth,
    Skip,
    Overwrite
}

public static class ExtractConflictPolicyExtensions
{
    public static readonly ExtractConflictPolicy[] All = Enum.GetValues<ExtractConflictPolicy>();

    public static string WireValue(this ExtractConflictPolicy policy) => policy switch
    {
        ExtractConflictPolicy.KeepBoth => "keep_both",
        ExtractConflictPolicy.Skip => "skip",
        ExtractConflictPolicy.Overwrite => "overwrite",
        _ => "keep_both"
    };

    public static ExtractConflictPolicy Parse(string? raw) => raw?.Trim().ToLowerInvariant() switch
    {
        "skip" => ExtractConflictPolicy.Skip,
        "overwrite" => ExtractConflictPolicy.Overwrite,
        _ => ExtractConflictPolicy.KeepBoth
    };

    public static string DisplayName(this ExtractConflictPolicy policy) => policy switch
    {
        ExtractConflictPolicy.KeepBoth => L10n.S("保留两者（自动重命名）"),
        ExtractConflictPolicy.Skip => L10n.S("跳过已存在文件"),
        ExtractConflictPolicy.Overwrite => L10n.S("替换已存在文件"),
        _ => policy.ToString()
    };
}

public enum ExtractModeKind
{
    Smart,
    Here,
    ToNamedFolder,
    ToCustom
}

public sealed record ExtractMode(ExtractModeKind Kind, string? CustomDirectory = null)
{
    public static ExtractMode Smart => new(ExtractModeKind.Smart);
    public static ExtractMode Here => new(ExtractModeKind.Here);
    public static ExtractMode ToNamedFolder => new(ExtractModeKind.ToNamedFolder);
    public static ExtractMode ToCustom(string directory) => new(ExtractModeKind.ToCustom, directory);
}

public sealed record DiskSpaceInfo(ulong RequiredBytes, ulong AvailableBytes, string TargetVolumePath)
{
    internal const ulong SafetyBuffer = 100UL * 1024 * 1024;
    public bool IsSufficient =>
        ulong.MaxValue - RequiredBytes >= SafetyBuffer && AvailableBytes >= RequiredBytes + SafetyBuffer;
}

public sealed record RecursiveExtractReport(
    IReadOnlyList<string> LayersTraversed,
    string OutputPath,
    int ExtractedFileCount);

public sealed record BatchItemResult(
    string ArchivePath,
    bool Succeeded,
    string Summary,
    bool Skipped = false,
    string? OutputPath = null,
    string? ErrorMessage = null);

public sealed record ArchiveTaskProgress(
    string Title,
    double FractionCompleted,
    string CurrentItem = "",
    double? BytesPerSecond = null,
    double? EstimatedRemainingSeconds = null);

public sealed record IntegrityTestReport(
    string ArchivePath,
    bool Passed,
    int TestedFilesCount,
    ulong TotalUncompressedBytes,
    double DurationSeconds,
    IReadOnlyList<string> Errors,
    string RawSummary);

public enum RepairMode
{
    StripDisguiseAndFixStructure,
    SalvageDamagedArchive
}

public static class RepairModeExtensions
{
    public static string Title(this RepairMode mode) => mode switch
    {
        RepairMode.StripDisguiseAndFixStructure => L10n.S("修复压缩包结构"),
        RepairMode.SalvageDamagedArchive => L10n.S("残缺或损坏包抢救提取"),
        _ => mode.ToString()
    };

    public static string Subtitle(this RepairMode mode) => mode switch
    {
        RepairMode.StripDisguiseAndFixStructure => L10n.S("移除压缩包前附加的视频或图片数据及尾部多余字节，校正 ZIP 中央目录，另存为标准压缩包"),
        RepairMode.SalvageDamagedArchive => L10n.S("针对下载不完整或局部 CRC 损坏的压缩包，跳过坏块尽量抢救所有完好文件并生成损坏报告"),
        _ => string.Empty
    };
}

public sealed record DamagedEntryInfo(string Path, string Reason);

public sealed record RepairReport(
    RepairMode Mode,
    bool Succeeded,
    string OutputPath,
    string Summary,
    ulong StrippedPrefixBytes = 0,
    ulong StrippedTrailingBytes = 0,
    bool AdjustedOffsets = false,
    int SalvagedFileCount = 0,
    IReadOnlyList<DamagedEntryInfo>? DamagedEntries = null)
{
    public IReadOnlyList<DamagedEntryInfo> DamagedEntries { get; init; } = DamagedEntries ?? Array.Empty<DamagedEntryInfo>();
}

public enum ArchiveEngineErrorKind
{
    BinaryNotFound,
    PasswordRequired,
    WrongPassword,
    Cancelled,
    NotAnArchive,
    UnsupportedOperation,
    CommandFailed,
    RepairFailed,
    InsufficientDiskSpace
}

public sealed class ArchiveEngineException : Exception
{
    public ArchiveEngineErrorKind Kind { get; }
    public int ExitCode { get; }
    public ulong RequiredBytes { get; }
    public ulong AvailableBytes { get; }

    public ArchiveEngineException(ArchiveEngineErrorKind kind, string message, int exitCode = 0, ulong requiredBytes = 0, ulong availableBytes = 0)
        : base(message)
    {
        Kind = kind;
        ExitCode = exitCode;
        RequiredBytes = requiredBytes;
        AvailableBytes = availableBytes;
    }

    public static ArchiveEngineException BinaryNotFound(string detail) =>
        new(ArchiveEngineErrorKind.BinaryNotFound, L10n.F("找不到内置 7z.exe 引擎：%@", detail));

    public static ArchiveEngineException PasswordRequired() =>
        new(ArchiveEngineErrorKind.PasswordRequired, L10n.S("此压缩包已加密，请输入密码。"));

    public static ArchiveEngineException WrongPassword() =>
        new(ArchiveEngineErrorKind.WrongPassword, L10n.S("密码错误，请重新输入。"));

    public static ArchiveEngineException Cancelled() =>
        new(ArchiveEngineErrorKind.Cancelled, L10n.S("操作已取消。"));

    public static ArchiveEngineException NotAnArchive(string name) =>
        new(ArchiveEngineErrorKind.NotAnArchive, L10n.F("无法将「%@」识别为有效的压缩包或伪装压缩包。", name));

    public static ArchiveEngineException UnsupportedOperation(string reason) =>
        new(ArchiveEngineErrorKind.UnsupportedOperation, reason);

    public static ArchiveEngineException CommandFailed(int exitCode, string stderr)
    {
        var trimmed = stderr.Trim();
        var msg = string.IsNullOrEmpty(trimmed) ? L10n.F("压缩引擎返回错误（退出码 %d）。", exitCode) : trimmed;
        return new(ArchiveEngineErrorKind.CommandFailed, msg, exitCode: exitCode);
    }

    public static ArchiveEngineException RepairFailed(string reason) =>
        new(ArchiveEngineErrorKind.RepairFailed, L10n.F("修复失败：%@", reason));

    public static ArchiveEngineException InsufficientDiskSpace(ulong required, ulong available) =>
        new(ArchiveEngineErrorKind.InsufficientDiskSpace,
            L10n.F("磁盘空间不足。需要约 %@，另需预留 %@，当前可用 %@。",
                ByteCountFormatter.Format(required), ByteCountFormatter.Format(DiskSpaceInfo.SafetyBuffer), ByteCountFormatter.Format(available)),
            requiredBytes: required,
            availableBytes: available);
}

public sealed class NestedArchiveFrame
{
    public Guid Id { get; } = Guid.NewGuid();
    public string DisplayName { get; }
    public string ArchivePath { get; }
    public string? SourceEntryPath { get; }
    public string? Password { get; set; }
    public string SavedDirectoryPath { get; set; } = string.Empty;
    public HashSet<string> SavedSelectedIds { get; set; } = new(StringComparer.Ordinal);
    public string? OwnedScratchDirectory { get; }
    public bool IsDisguised { get; }
    public bool IsZip64 { get; }
    public string FormatLabel { get; }

    public NestedArchiveFrame(
        string displayName,
        string archivePath,
        string? sourceEntryPath = null,
        string? password = null,
        string? ownedScratchDirectory = null,
        bool isDisguised = false,
        bool isZip64 = false,
        string formatLabel = "")
    {
        DisplayName = displayName;
        ArchivePath = archivePath;
        SourceEntryPath = sourceEntryPath;
        Password = password;
        OwnedScratchDirectory = ownedScratchDirectory;
        IsDisguised = isDisguised;
        IsZip64 = isZip64;
        FormatLabel = formatLabel;
    }
}

public static class ByteCountFormatter
{
    private static readonly string[] Units = { "B", "KB", "MB", "GB", "TB", "PB" };

    public static string Format(ulong bytes)
    {
        if (bytes < 1024) return $"{bytes} B";
        double value = bytes;
        int unit = 0;
        while (value >= 1024 && unit < Units.Length - 1)
        {
            value /= 1024.0;
            unit++;
        }
        return value >= 100
            ? $"{value:F0} {Units[unit]}"
            : value >= 10
                ? $"{value:F1} {Units[unit]}"
                : $"{value:F2} {Units[unit]}";
    }

    public static string FormatDuration(double seconds)
    {
        if (seconds < 60) return L10n.F("%d 秒", Math.Max(1, (int)Math.Round(seconds)));
        var totalMinutes = (int)(seconds / 60);
        var remSec = (int)(seconds % 60);
        if (totalMinutes < 60) return L10n.F("%d 分 %d 秒", totalMinutes, remSec);
        return L10n.F("%d 小时 %d 分", totalMinutes / 60, totalMinutes % 60);
    }
}
