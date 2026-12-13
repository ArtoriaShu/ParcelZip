using System.Globalization;
using ParcelZip.Core.Models;
using ParcelZip.Core.Services;

namespace ParcelZip.App.ViewModels;

public sealed partial class ArchiveDocumentViewModel
{
    private long _searchRevision;
    private (List<ArchiveEntry> Source, List<string[]> Hits)? _searchResults;

    public async Task<object> FindFilesAsync(int scope, string query, string extension, string? minMB,
        string? since, CancellationToken token, CancellationToken timeoutToken = default)
    {
        var revision = ++_searchRevision;
        var source = _allEntries;
        var frame = CurrentFrame;
        var directory = _currentDirectoryPath;
        var cp = CodePage;
        var skipJunk = _settings.SkipMacJunkOnExtract;
        var explicitType = Metadata?.PolyglotDetection is { } det && (det.PayloadOffset > 0 || det.IsDisguised)
            ? det.ArchiveType
            : (DetectedArchiveType?)null;
        _searchResults = null;
        if (frame is null) return new { hits = Array.Empty<string[]>(), partial = false };

        var ext = extension.Trim().TrimStart('.');
        var normalizedMin = minMB?.Trim().Replace(',', '.');
        double.TryParse(normalizedMin, NumberStyles.Float, CultureInfo.InvariantCulture, out var mb);
        if (!double.IsFinite(mb) || mb < 0) mb = 0;
        DateTime.TryParseExact(since, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var start);

        var (hits, encrypted, failed, limited, timedOut) = await Task.Run(async () =>
        {
            var localHits = new List<string[]>();
            int localEncrypted = 0, localFailed = 0, localLimited = 0;
            bool localTimedOut = false;
            var workspace = NestedWorkspaceManager.Shared;
            var scratch = new List<string>();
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
                        if (++count % 1024 == 0) token.ThrowIfCancellationRequested();
                        if (source != _allEntries || revision != _searchRevision)
                            return (localHits, localEncrypted, localFailed, localLimited, false);
                        if (count > 150000 || localHits.Count >= 1000)
                        {
                            localLimited++;
                            return (localHits, localEncrypted, localFailed, localLimited, false);
                        }
                        if (e.IsDirectory || skipJunk && IsMacJunk(e) || scope == 0 && e.ParentPath != directory) continue;
                        if (e.NormalizedPath.Contains(query, StringComparison.OrdinalIgnoreCase)
                            && (ext.Length == 0 || e.FileExtension.Equals(ext, StringComparison.OrdinalIgnoreCase))
                            && (mb <= 0 || e.UncompressedSize >= mb * 1048576)
                            && (start == default || e.ModifiedDate >= start))
                            localHits.Add([.. current.Path, e.Id]);
                        if (scope != 2 || !e.IsKnownArchiveFile) continue;
                        var password = current.Path.Length == 0 ? frame.Password : null;
                        if (e.IsEncrypted && password is null) { localEncrypted++; continue; }
                        if (current.Path.Length >= 4 || archives >= 48 || e.UncompressedSize is not { } size ||
                            size > left) { localLimited++; continue; }
                        left -= size;
                        archives++;
                        try
                        {
                            var dir = workspace.AllocateScratchDirectory(size);
                            scratch.Add(dir);
                            var safeName = WindowsPathSanitizer.SanitizeSegment(e.Name);
                            if (string.IsNullOrEmpty(safeName) || safeName is "." or "..") safeName = "inner";
                            var child = await SevenZipEngine.Shared.ExtractSingleFileToTempAsync(
                                current.File, e.Path, Path.Combine(dir, safeName), password, cp,
                                explicitType: current.Path.Length == 0 ? explicitType : null,
                                maxOutputBytes: size, cancellationToken: token).ConfigureAwait(false);
                            var listing = await SevenZipEngine.Shared.ListArchiveAsync(child, codePage: cp, cancellationToken: token).ConfigureAwait(false);
                            stack.Push((child, listing.Entries, [.. current.Path, e.Id]));
                        }
                        catch (OperationCanceledException)
                        {
                            throw;
                        }
                        catch (ArchiveEngineException ex) when (ex.Kind == ArchiveEngineErrorKind.Cancelled)
                        {
                            throw new OperationCanceledException(token);
                        }
                        catch (ArchiveEngineException ex) when (ex.Kind is ArchiveEngineErrorKind.PasswordRequired or ArchiveEngineErrorKind.WrongPassword)
                        { localEncrypted++; }
                        catch (Exception ex) when (ex is ArchiveEngineException or IOException or UnauthorizedAccessException)
                        { localFailed++; }
                    }
                }
            }
            catch (OperationCanceledException)
            {
                localTimedOut = timeoutToken.IsCancellationRequested;
            }
            finally
            {
                foreach (var dir in scratch) workspace.ReleaseScratchDirectory(dir);
            }
            return (localHits, localEncrypted, localFailed, localLimited, localTimedOut);
        }, CancellationToken.None);

        if (revision == _searchRevision && source == _allEntries && ReferenceEquals(frame, CurrentFrame))
            _searchResults = (source, hits);
        return new { hits, encrypted, failed, limited, timedOut, partial = timedOut || encrypted + failed + limited > 0 };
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
