using ParcelZip.Core.Models;

namespace ParcelZip.Core.Services;

/// <summary>
/// Propagates Mark-of-the-Web (the NTFS <c>Zone.Identifier</c> stream) from a downloaded archive to every file
/// extracted from it, as Windows Explorer does. SmartScreen, Office Protected View and macro blocking rely on it.
/// Reparse points are never followed; failures (FAT/exFAT volumes, read-only media) are ignored.
/// </summary>
public static class DownloadProvenance
{
    private const string ZoneStream = ":Zone.Identifier";
    private const int MaxZoneBytes = 64 * 1024;

    /// <summary>Returns the archive's Zone.Identifier contents, or null when it carries no Mark-of-the-Web.</summary>
    public static byte[]? ReadZoneIdentifier(string path)
    {
        if (!OperatingSystem.IsWindows()) return null;
        try
        {
            var stream = WindowsPathSanitizer.ToLongPath(Path.GetFullPath(path)) + ZoneStream;
            if (!File.Exists(stream)) return null;
            using var reader = new FileStream(stream, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            if (reader.Length is <= 0 or > MaxZoneBytes) return null;
            var buffer = new byte[reader.Length];
            reader.ReadExactly(buffer);
            return buffer;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or NotSupportedException or ArgumentException)
        {
            return null;
        }
    }

    /// <summary>Copies the archive's Mark-of-the-Web onto every regular file in <paramref name="roots"/> (recursively).</summary>
    public static void Propagate(string? archivePath, IEnumerable<string> roots, ArchiveTaskHandle? handle = null)
    {
        if (archivePath is null || ReadZoneIdentifier(archivePath) is not { } zone) return;
        var files = new List<string>();
        foreach (var root in roots)
        {
            CollectRegularFiles(root, files, handle);
        }
        if (files.Count == 0) return;
        if (files.Count < 64)
        {
            foreach (var file in files)
            {
                handle?.CheckCancellation();
                Write(zone, file);
            }
            return;
        }
        var options = new ParallelOptions
        {
            MaxDegreeOfParallelism = Math.Min(Math.Max(1, Environment.ProcessorCount), 8)
        };
        Parallel.ForEach(files, options, (file, loopState) =>
        {
            if (handle?.IsCancelled == true)
            {
                loopState.Stop();
                return;
            }
            Write(zone, file);
        });
        handle?.CheckCancellation();
    }

    private static void CollectRegularFiles(string root, List<string> files, ArchiveTaskHandle? handle)
    {
        FileAttributes attributes;
        try
        {
            attributes = File.GetAttributes(WindowsPathSanitizer.ToLongPath(root));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return;
        }
        if ((attributes & FileAttributes.ReparsePoint) != 0) return;
        if ((attributes & FileAttributes.Directory) == 0)
        {
            files.Add(root);
            return;
        }
        var pending = new Stack<string>();
        pending.Push(root);
        while (pending.Count > 0)
        {
            handle?.CheckCancellation();
            var directory = pending.Pop();
            IEnumerable<string> children;
            try
            {
                children = Directory.EnumerateFileSystemEntries(WindowsPathSanitizer.ToLongPath(directory)).ToList();
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                continue;
            }
            foreach (var child in children)
            {
                FileAttributes childAttributes;
                try { childAttributes = File.GetAttributes(child); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { continue; }
                if ((childAttributes & FileAttributes.ReparsePoint) != 0) continue;
                if ((childAttributes & FileAttributes.Directory) != 0) pending.Push(child);
                else files.Add(child);
            }
        }
    }

    private static void Write(byte[] zone, string file)
    {
        try
        {
            var path = WindowsPathSanitizer.ToLongPath(file);
            var attrs = File.GetAttributes(path);
            bool wasReadOnly = (attrs & FileAttributes.ReadOnly) != 0;
            if (wasReadOnly)
            {
                File.SetAttributes(path, attrs & ~FileAttributes.ReadOnly);
            }
            var modifiedUtc = File.GetLastWriteTimeUtc(path);
            try
            {
                using var writer = new FileStream(path + ZoneStream, FileMode.Create,
                    FileAccess.Write, FileShare.None);
                writer.Write(zone);
            }
            finally
            {
                // NTFS updates the file's modification time when the alternate stream is written.
                try { File.SetLastWriteTimeUtc(path, modifiedUtc); } catch { }
                if (wasReadOnly)
                {
                    try { File.SetAttributes(path, attrs); } catch { }
                }
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or NotSupportedException)
        {
            // Non-NTFS volumes cannot store alternate data streams.
        }
    }
}
