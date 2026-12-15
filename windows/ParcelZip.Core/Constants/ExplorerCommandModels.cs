using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace ParcelZip.Core.Constants;

public enum ExplorerCommandAction
{
    Open,
    SmartExtract,
    ExtractHere,
    ExtractToFolder,
    ExtractToCustom,
    TestIntegrity,
    RepairArchive,
    CompressZip,
    Compress7z,
    CompressStoreZip,
    AddToArchive
}

public static class ExplorerCommandActionHelper
{
    public static string ToWireString(this ExplorerCommandAction action) => action switch
    {
        ExplorerCommandAction.Open => "open",
        ExplorerCommandAction.SmartExtract => "smart_extract",
        ExplorerCommandAction.ExtractHere => "extract_here",
        ExplorerCommandAction.ExtractToFolder => "extract_to_folder",
        ExplorerCommandAction.ExtractToCustom => "extract_to_custom",
        ExplorerCommandAction.TestIntegrity => "test_integrity",
        ExplorerCommandAction.RepairArchive => "repair_archive",
        ExplorerCommandAction.CompressZip => "compress_zip",
        ExplorerCommandAction.Compress7z => "compress_7z",
        ExplorerCommandAction.CompressStoreZip => "compress_store_zip",
        ExplorerCommandAction.AddToArchive => "add_to_archive",
        _ => "open"
    };

    public static bool TryParse(string? raw, out ExplorerCommandAction action)
    {
        switch (raw?.Trim().ToLowerInvariant())
        {
            case "open": action = ExplorerCommandAction.Open; return true;
            case "smart_extract": action = ExplorerCommandAction.SmartExtract; return true;
            case "extract_here": action = ExplorerCommandAction.ExtractHere; return true;
            case "extract_to_folder": action = ExplorerCommandAction.ExtractToFolder; return true;
            case "extract_to_custom": action = ExplorerCommandAction.ExtractToCustom; return true;
            case "test_integrity": action = ExplorerCommandAction.TestIntegrity; return true;
            case "repair_archive": action = ExplorerCommandAction.RepairArchive; return true;
            case "compress_zip": action = ExplorerCommandAction.CompressZip; return true;
            case "compress_7z": action = ExplorerCommandAction.Compress7z; return true;
            case "compress_store_zip": action = ExplorerCommandAction.CompressStoreZip; return true;
            case "add_to_archive": action = ExplorerCommandAction.AddToArchive; return true;
            default:
                action = ExplorerCommandAction.Open;
                return false;
        }
    }
}

public sealed class ExplorerCommandPayload
{
    [JsonPropertyName("action")]
    public string ActionRaw { get; set; } = "open";

    [JsonPropertyName("paths")]
    public List<string> Paths { get; set; } = new();

    [JsonPropertyName("timestamp")]
    public double Timestamp { get; set; } = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;

    /// <summary>
    /// True when invoked via direct file path arguments (e.g. Explorer double-click or "Open With"),
    /// false when invoked explicitly via context menu ("--command open") or URL protocol.
    /// </summary>
    [JsonPropertyName("isDirectFileOpen")]
    public bool IsDirectFileOpen { get; set; }

    [JsonIgnore]
    public ExplorerCommandAction Action
    {
        get => ExplorerCommandActionHelper.TryParse(ActionRaw, out var a) ? a : ExplorerCommandAction.Open;
        set => ActionRaw = value.ToWireString();
    }

    public ExplorerCommandPayload() { }

    public ExplorerCommandPayload(ExplorerCommandAction action, IEnumerable<string> paths)
    {
        Action = action;
        Paths = paths.Where(p => !string.IsNullOrWhiteSpace(p)).ToList();
    }

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true
    };

    public string ToJson() => JsonSerializer.Serialize(this, JsonOptions);

    public static ExplorerCommandPayload? FromJson(string json)
    {
        try
        {
            return JsonSerializer.Deserialize<ExplorerCommandPayload>(json, JsonOptions);
        }
        catch
        {
            return null;
        }
    }

    public static ExplorerCommandPayload? FromCommandLineArgs(string[] args) => FromCommandLineArgs(args, deferredTempListFiles: null);

    /// <summary>
    /// Parses launch arguments. When <paramref name="deferredTempListFiles"/> is provided, owned
    /// <c>%TEMP%\pz-cmd-*.txt</c> path lists are collected there instead of being deleted immediately, so a
    /// secondary instance keeps them until its forward was acknowledged (or it took over as the primary).
    /// </summary>
    public static ExplorerCommandPayload? FromCommandLineArgs(string[] args, ICollection<string>? deferredTempListFiles)
    {
        if (args.Length == 0) return null;

        // Reject unauthenticated parcelzip:// URL launches on Windows (Explorer ShellExt uses Named Pipe & --command).
        if (args.Length >= 1 && args[0].StartsWith($"{SharedConstants.UrlScheme}://", StringComparison.OrdinalIgnoreCase))
        {
            return null;
        }

        // Form 1: --command <action> [--paths-file <utf8-file>] <path1> <path2> ...
        if (args.Length >= 2 && (args[0].Equals("--command", StringComparison.OrdinalIgnoreCase) || args[0].Equals("-c", StringComparison.OrdinalIgnoreCase)))
        {
            if (!ExplorerCommandActionHelper.TryParse(args[1], out var action))
            {
                return null;
            }
            var paths = new List<string>();
            for (int i = 2; i < args.Length; i++)
            {
                if (args[i].Equals("--paths-file", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    var listFile = args[++i];
                    if (File.Exists(listFile))
                    {
                        try
                        {
                            var info = new FileInfo(listFile);
                            if (info.Length <= 4L * 1024 * 1024)
                            {
                                foreach (var line in File.ReadAllLines(listFile, Encoding.UTF8))
                                {
                                    var cleaned = line.TrimEnd('\r', '\n');
                                    if (!string.IsNullOrWhiteSpace(cleaned)) paths.Add(cleaned);
                                }
                            }
                        }
                        catch { }
                        if (IsOwnedTempPathsListFile(listFile))
                        {
                            if (deferredTempListFiles is not null) deferredTempListFiles.Add(listFile);
                            else DeleteOwnedTempListFile(listFile);
                        }
                    }
                }
                else if (!string.IsNullOrWhiteSpace(args[i]))
                {
                    paths.Add(args[i]);
                }
            }
            return paths.Count > 0 ? new ExplorerCommandPayload(action, paths) : null;
        }

        // Form 2: Direct file paths (double-click or "Open With")
        var directPaths = args.Where(a => !a.StartsWith('-') && !string.IsNullOrWhiteSpace(a)).ToList();
        return directPaths.Count > 0
            ? new ExplorerCommandPayload(ExplorerCommandAction.Open, directPaths) { IsDirectFileOpen = true }
            : null;
    }

    /// <summary>Deletes a path list file only when it is an Explorer-owned <c>%TEMP%\pz-cmd-*.txt</c> file.</summary>
    public static void DeleteOwnedTempListFile(string filePath)
    {
        if (!IsOwnedTempPathsListFile(filePath)) return;
        try { File.Delete(filePath); } catch { }
    }

    private static bool IsOwnedTempPathsListFile(string filePath)
    {
        try
        {
            var full = Path.GetFullPath(filePath);
            var tempDir = Path.GetFullPath(Path.GetTempPath()).TrimEnd(Path.DirectorySeparatorChar);
            var parent = Path.GetDirectoryName(full)?.TrimEnd(Path.DirectorySeparatorChar);
            var name = Path.GetFileName(full);
            return string.Equals(parent, tempDir, StringComparison.OrdinalIgnoreCase)
                && name.StartsWith("pz-cmd-", StringComparison.OrdinalIgnoreCase)
                && name.EndsWith(".txt", StringComparison.OrdinalIgnoreCase);
        }
        catch
        {
            return false;
        }
    }

    public static ExplorerCommandPayload? FromUri(string uriString)
    {
        if (!Uri.TryCreate(uriString, UriKind.Absolute, out var uri)) return null;
        if (!string.Equals(uri.Scheme, SharedConstants.UrlScheme, StringComparison.OrdinalIgnoreCase)) return null;
        var query = uri.Query.TrimStart('?');
        foreach (var pair in query.Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            var idx = pair.IndexOf('=');
            if (idx <= 0) continue;
            var key = Uri.UnescapeDataString(pair[..idx]);
            if (!string.Equals(key, "payload", StringComparison.OrdinalIgnoreCase)) continue;
            var b64 = Uri.UnescapeDataString(pair[(idx + 1)..])
                .Replace('-', '+')
                .Replace('_', '/');
            var rem = b64.Length % 4;
            if (rem > 0) b64 += new string('=', 4 - rem);
            try
            {
                var bytes = Convert.FromBase64String(b64);
                return FromJson(Encoding.UTF8.GetString(bytes));
            }
            catch
            {
                return null;
            }
        }
        return null;
    }
}
