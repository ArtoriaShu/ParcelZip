using System.Text;

namespace ParcelZip.Core.Services;

/// <summary>
/// Windows filesystem helpers: long path handling (\\?\), illegal filename sanitization,
/// reserved device name escaping, and transient-lock resilient deletion.
/// </summary>
public static class WindowsPathSanitizer
{
    private static readonly HashSet<char> IllegalFileNameChars = new(new[]
    {
        '<', '>', ':', '"', '|', '?', '*', '\0'
    });

    private static readonly HashSet<string> ReservedDeviceNames = new(StringComparer.OrdinalIgnoreCase)
    {
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"
    };

    /// <summary>
    /// Converts an absolute Windows path to extended-length \\?\ form when needed to bypass 260-char MAX_PATH.
    /// </summary>
    public static string ToLongPath(string path)
    {
        if (string.IsNullOrEmpty(path)) return path;
        if (path.StartsWith(@"\\?\", StringComparison.Ordinal)) return path;

        var full = Path.GetFullPath(path);
        if (full.Length < 240) return full;

        if (full.StartsWith(@"\\", StringComparison.Ordinal))
        {
            return @"\\?\UNC\" + full[2..];
        }
        return @"\\?\" + full;
    }

    public static string StripLongPathPrefix(string path)
    {
        if (path.StartsWith(@"\\?\UNC\", StringComparison.Ordinal))
            return @"\\" + path[8..];
        if (path.StartsWith(@"\\?\", StringComparison.Ordinal))
            return path[4..];
        return path;
    }

    /// <summary>
    /// Validates that an archive entry path does not escape extraction root via absolute paths, drive letters, or "..".
    /// </summary>
    public static bool IsSafeArchiveRelativePath(string archivePath, bool isDirectory)
    {
        if (string.IsNullOrEmpty(archivePath)) return false;
        if (archivePath.Contains('\0')) return false;
        var normalized = archivePath.Replace('\\', '/');
        if (normalized.StartsWith('/')) return false;
        // Block drive letters (C:/) and NTFS Alternate Data Streams (file.txt:stream) anywhere in path
        if (normalized.Contains(':')) return false;

        var parts = normalized.Split('/', StringSplitOptions.RemoveEmptyEntries);
        int meaningful = 0;
        foreach (var part in parts)
        {
            if (part == "..") return false;
            if (part != ".") meaningful++;
        }
        return isDirectory || meaningful > 0;
    }

    /// <summary>
    /// Splits an archive internal path into normalized relative segments (ignoring ".").
    /// </summary>
    public static string[] SplitArchiveSegments(string archivePath)
    {
        var normalized = archivePath.Replace('\\', '/');
        return normalized
            .Split('/', StringSplitOptions.RemoveEmptyEntries)
            .Where(s => s != ".")
            .ToArray();
    }

    /// <summary>
    /// Sanitizes a single filename or directory segment for Windows NTFS/FAT compatibility.
    /// </summary>
    public static string SanitizeSegment(string segment)
    {
        if (string.IsNullOrEmpty(segment)) return "_";
        var sb = new StringBuilder(segment.Length);
        foreach (var ch in segment)
        {
            if (ch < 32 || IllegalFileNameChars.Contains(ch) || ch == '/' || ch == '\\')
            {
                sb.Append('_');
            }
            else
            {
                sb.Append(ch);
            }
        }

        // Windows disallows trailing spaces or trailing dots in filenames
        var cleaned = sb.ToString().TrimEnd(' ', '.');
        if (string.IsNullOrEmpty(cleaned)) cleaned = "_";

        // Check reserved DOS device names (e.g. "CON", "NUL.txt", "CON .txt")
        var stem = cleaned;
        var dotIdx = cleaned.IndexOf('.');
        if (dotIdx > 0) stem = cleaned[..dotIdx].TrimEnd(' ');
        if (ReservedDeviceNames.Contains(stem))
        {
            cleaned = "_" + cleaned;
        }
        return cleaned;
    }

    public static string SanitizeRelativePath(string archivePath)
    {
        var segments = SplitArchiveSegments(archivePath);
        return Path.Combine(segments.Select(SanitizeSegment).ToArray());
    }

    /// <summary>
    /// Deletes a directory tree, clearing ReadOnly attributes and retrying briefly on transient Windows file locks.
    /// </summary>
    public static void SafeDeleteDirectory(string path, int maxRetries = 4)
    {
        var longPath = ToLongPath(path);
        if (!Directory.Exists(longPath)) return;

        for (int attempt = 0; attempt < maxRetries; attempt++)
        {
            try
            {
                ClearReadOnlyAttributes(longPath);
                Directory.Delete(longPath, recursive: true);
                return;
            }
            catch (IOException) when (attempt + 1 < maxRetries)
            {
                Thread.Sleep(60 * (attempt + 1));
            }
            catch (UnauthorizedAccessException) when (attempt + 1 < maxRetries)
            {
                Thread.Sleep(60 * (attempt + 1));
            }
            catch
            {
                // Best-effort partial cleanup so one locked file doesn't leave hundreds of MB behind
                DeleteUnlockedEntriesBestEffort(longPath);
                return;
            }
        }
        DeleteUnlockedEntriesBestEffort(longPath);
    }

    private static void DeleteUnlockedEntriesBestEffort(string longDir)
    {
        try
        {
            foreach (var file in Directory.EnumerateFiles(longDir, "*", SearchOption.AllDirectories))
            {
                try
                {
                    var attrs = File.GetAttributes(file);
                    if ((attrs & FileAttributes.ReadOnly) != 0)
                        File.SetAttributes(file, attrs & ~FileAttributes.ReadOnly);
                    File.Delete(file);
                }
                catch { }
            }
            foreach (var dir in Directory.EnumerateDirectories(longDir, "*", SearchOption.AllDirectories).OrderByDescending(d => d.Length))
            {
                try { Directory.Delete(dir, recursive: false); } catch { }
            }
            try { Directory.Delete(longDir, recursive: false); } catch { }
        }
        catch { }
    }

    public static void SafeDeleteFile(string path, int maxRetries = 3)
    {
        var longPath = ToLongPath(path);
        if (!File.Exists(longPath)) return;

        for (int attempt = 0; attempt < maxRetries; attempt++)
        {
            try
            {
                var attrs = File.GetAttributes(longPath);
                if ((attrs & FileAttributes.ReadOnly) != 0)
                {
                    File.SetAttributes(longPath, attrs & ~FileAttributes.ReadOnly);
                }
                File.Delete(longPath);
                return;
            }
            catch (IOException) when (attempt + 1 < maxRetries)
            {
                Thread.Sleep(50 * (attempt + 1));
            }
            catch (UnauthorizedAccessException) when (attempt + 1 < maxRetries)
            {
                Thread.Sleep(50 * (attempt + 1));
            }
            catch
            {
                return;
            }
        }
    }

    private static void ClearReadOnlyAttributes(string dirPath)
    {
        try
        {
            foreach (var entry in Directory.EnumerateFileSystemEntries(dirPath, "*", SearchOption.AllDirectories))
            {
                try
                {
                    var attrs = File.GetAttributes(entry);
                    if ((attrs & FileAttributes.ReadOnly) != 0)
                    {
                        File.SetAttributes(entry, attrs & ~FileAttributes.ReadOnly);
                    }
                }
                catch { }
            }
        }
        catch { }
    }
}
