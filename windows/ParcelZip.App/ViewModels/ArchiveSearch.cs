using System.Globalization;
using ParcelZip.Core.Models;
using ParcelZip.Core.Services;

namespace ParcelZip.App.ViewModels;

public sealed partial class ArchiveDocumentViewModel
{
    private long _searchRevision;
    private (List<ArchiveEntry> Source, List<string[]> Hits)? _searchResults;

    public async Task<object> FindFilesAsync(int scope, string query, string extension, string? minMB,
        string? since, CancellationToken token)
    {
        var revision = ++_searchRevision;
        var source = _allEntries;
        var frame = CurrentFrame;
        var directory = _currentDirectoryPath;
        var cp = CodePage;
        var skipJunk = _settings.SkipMacJunkOnExtract;
        var hits = new List<string[]>();
        int encrypted = 0, failed = 0, limited = 0;
        var workspace = NestedWorkspaceManager.Shared;
        var scratch = new List<string>();
        _searchResults = null;
        if (frame is null) return new { hits, partial = false };
        var ext = extension.Trim().TrimStart('.');
        double.TryParse(minMB, NumberStyles.Float, CultureInfo.InvariantCulture, out var mb);
        DateTime.TryParseExact(since, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var start);
        var stack = new Stack<(string File, List<ArchiveEntry> Entries, string[] Path)>();
        stack.Push((frame.ArchivePath, source, []));
        ulong left = 256UL * 1024 * 1024;
        int count = 0, archives = 0;
        try
        {
            while (stack.TryPop(out var current))
            {
                foreach (var e in current.Entries)
                {
                    if (++count % 256 == 0) await Task.Yield();
                    token.ThrowIfCancellationRequested();
                    if (source != _allEntries || revision != _searchRevision) return Finish(false);
                    if (count > 150000 || hits.Count >= 1000) { limited++; return Finish(false); }
                    if (e.IsDirectory || skipJunk && IsMacJunk(e) || scope == 0 && e.ParentPath != directory) continue;
                    if (e.NormalizedPath.Contains(query, StringComparison.OrdinalIgnoreCase)
                        && (ext.Length == 0 || e.FileExtension.Equals(ext, StringComparison.OrdinalIgnoreCase))
                        && (mb <= 0 || e.UncompressedSize >= mb * 1048576)
                        && (start == default || e.ModifiedDate >= start))
                        hits.Add([.. current.Path, e.Id]);
                    if (scope != 2 || !e.IsKnownArchiveFile) continue;
                    var password = current.Path.Length == 0 ? frame.Password : null;
                    if (e.IsEncrypted && password is null) { encrypted++; continue; }
                    if (current.Path.Length >= 4 || archives >= 48 || e.UncompressedSize is not { } size ||
                        size > left) { limited++; continue; }
                    left -= size;
                    archives++;
                    try
                    {
                        var dir = workspace.AllocateScratchDirectory(size);
                        scratch.Add(dir);
                        var child = await SevenZipEngine.Shared.ExtractSingleFileToTempAsync(
                            current.File, e.Path, Path.Combine(dir, "inner"), password, cp,
                            maxOutputBytes: size, cancellationToken: token);
                        var listing = await SevenZipEngine.Shared.ListArchiveAsync(child, codePage: cp, cancellationToken: token);
                        stack.Push((child, listing.Entries, [.. current.Path, e.Id]));
                    }
                    catch (ArchiveEngineException ex) when (ex.Kind is ArchiveEngineErrorKind.PasswordRequired or ArchiveEngineErrorKind.WrongPassword)
                    { encrypted++; }
                    catch (Exception ex) when (ex is ArchiveEngineException or IOException or UnauthorizedAccessException)
                    { failed++; }
                }
            }
        }
        catch (OperationCanceledException) { return Finish(true); }
        finally
        {
            foreach (var dir in scratch) workspace.ReleaseScratchDirectory(dir);
        }
        return Finish(false);

        object Finish(bool timedOut)
        {
            if (revision == _searchRevision && source == _allEntries && ReferenceEquals(frame, CurrentFrame)) _searchResults = (source, hits);
            return new { hits, encrypted, failed, limited, timedOut, partial = timedOut || encrypted + failed + limited > 0 };
        }
    }

    public async Task<string?> LocateFileAsync(int index)
    {
        if (_searchResults is not { } result || result.Source != _allEntries ||
            index < 0 || index >= result.Hits.Count) return null;
        var chain = result.Hits[index];
        foreach (var id in chain.SkipLast(1))
        {
            var nested = _allEntries.Find(e => e.Id == id);
            if (nested is null || await DrillIntoNestedEntryAsync(nested) != DrillOutcome.Entered) return null;
        }
        return ShowInOriginalFolder(chain[^1]);
    }

    public string? ShowInOriginalFolder(string id)
    {
        var file = _allEntries.Find(e => e.Id == id);
        if (file is null) return null;
        ImageScope = 0;
        _searchQuery = string.Empty;
        CurrentDirectoryPath = file.ParentPath;
        RefreshVisibleEntries();
        return file.Id;
    }
}
