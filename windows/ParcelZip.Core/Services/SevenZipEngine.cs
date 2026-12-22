using System.Diagnostics;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using ParcelZip.Core.Localization;
using ParcelZip.Core.Models;

namespace ParcelZip.Core.Services;

/// <summary>Why a source folder was left out while staging items for "add to archive".</summary>
public enum SkippedSourceReason
{
    /// <summary>NTFS junction, directory symlink or other reparse point (not followed).</summary>
    LinkedFolder,
    /// <summary>Nested deeper than the staging depth limit.</summary>
    TooDeep,
    /// <summary>Attributes could not be read (access denied, vanished while enumerating).</summary>
    Unreadable
}

public sealed record SkippedSourceItem(string Path, SkippedSourceReason Reason);

public sealed record AddFilesReport(IReadOnlyList<SkippedSourceItem> Skipped)
{
    public static AddFilesReport Empty { get; } = new(Array.Empty<SkippedSourceItem>());
}

public sealed class ArchiveTaskHandle
{
    private readonly object _lock = new();
    private Process? _process;
    private bool _cancelled;

    public bool IsCancelled
    {
        get { lock (_lock) return _cancelled; }
    }

    public void Attach(Process process)
    {
        lock (_lock)
        {
            _process = process;
            if (_cancelled)
            {
                TryKill(process);
            }
        }
    }

    public void Detach(Process process)
    {
        lock (_lock)
        {
            if (ReferenceEquals(_process, process))
            {
                _process = null;
            }
        }
    }

    public void Cancel()
    {
        lock (_lock)
        {
            if (_cancelled) return;
            _cancelled = true;
            if (_process is not null)
            {
                TryKill(_process);
            }
        }
    }

    public void CheckCancellation()
    {
        if (IsCancelled) throw ArchiveEngineException.Cancelled();
    }

    private static void TryKill(Process process)
    {
        try
        {
            if (!process.HasExited)
            {
                process.Kill(entireProcessTree: true);
            }
        }
        catch
        {
            // Ignore race if process already exited
        }
    }
}

/// <summary>
/// Decides how a password reaches 7-Zip. Passwords are written to 7-Zip's interactive prompt over stdin so they never
/// appear on the command line, where any local process (and process-creation auditing such as Sysmon / event 4688)
/// can read them. Read commands omit <c>-p</c> to make 7-Zip prompt; write commands pass an empty <c>-p</c>, which
/// makes 7-Zip prompt for the new password. Without a password, read commands keep <c>-p</c> with an empty value so
/// 7-Zip fails fast instead of waiting for input. Passwords that cannot be sent as a single line fall back to argv.
/// </summary>
internal readonly record struct PasswordTransport(string? Flag, string? Stdin)
{
    private const int PromptRepeats = 4;    // update commands may prompt more than once (open + write)

    public static PasswordTransport ForRead(string? password) =>
        string.IsNullOrEmpty(password) ? new("-p", null) : Create(password, flag: null);

    public static PasswordTransport ForWrite(string? password) =>
        string.IsNullOrEmpty(password) ? new(null, null) : Create(password, flag: "-p");

    private static PasswordTransport Create(string password, string? flag)
    {
        bool singleLine = password.IndexOfAny(['\r', '\n']) < 0;
        if (!singleLine)
        {
            return new($"-p{password}", null);
        }
        var stdin = string.Concat(Enumerable.Repeat(password + "\n", PromptRepeats));
        return new(flag, stdin);
    }

    public void AddFlag(List<string> arguments)
    {
        if (Flag is not null) arguments.Add(Flag);
    }
}

internal sealed class ArchiveProcessResult
{
    public int ExitCode { get; init; }
    public string Stdout { get; init; } = string.Empty;
    public string Stderr { get; init; } = string.Empty;
    public List<string> TypeArguments { get; set; } = new();

    public bool Succeeded => ExitCode == 0;
    public string CombinedOutput => string.Join("\n", new[] { Stdout, Stderr }.Where(s => !string.IsNullOrEmpty(s)));

    private static readonly Regex PasswordPromptRegex = new(
        @"^[ \t]*(?:enter|verify) password[^:\n]*:[ \t]*", RegexOptions.Compiled | RegexOptions.IgnoreCase);

    /// <summary>Removes 7-Zip's interactive password prompts so they are not mistaken for password failures.</summary>
    public ArchiveProcessResult WithoutPasswordPrompts() => new()
    {
        ExitCode = ExitCode,
        Stdout = StripPrompts(Stdout),
        Stderr = StripPrompts(Stderr),
        TypeArguments = TypeArguments
    };

    // Only lines that carried a prompt are touched; blank lines are record separators in `l -slt` output.
    private static string StripPrompts(string text)
    {
        if (!text.Contains(" password", StringComparison.OrdinalIgnoreCase)) return text;
        var kept = new List<string>();
        foreach (var line in text.Split('\n'))
        {
            var match = PasswordPromptRegex.Match(line);
            if (!match.Success)
            {
                kept.Add(line);
                continue;
            }
            var rest = line[match.Length..];
            if (rest.Length > 0) kept.Add(rest);
        }
        return string.Join("\n", kept);
    }
    public ArchiveEngineException Failure => ArchiveEngineException.CommandFailed(ExitCode, FailureMessage);

    public string FailureMessage
    {
        get
        {
            var lines = Diagnostics;
            if (lines.Count > 0) return string.Join("\n", lines);
            return string.IsNullOrEmpty(Stderr) ? Stdout : Stderr;
        }
    }

    private static readonly string[] DiagnosticMarkers =
    {
        "error:", "open error:", "warning:", "cannot open", "can not open", "unexpected end",
        "headers error", "crc failed", "data error", "enter password", "wrong password",
        "break signaled", "is not archive"
    };

    public List<string> Diagnostics
    {
        get
        {
            var seen = new HashSet<string>(StringComparer.Ordinal);
            var list = new List<string>();
            foreach (var rawLine in CombinedOutput.Split('\n'))
            {
                var value = rawLine.TrimStart();
                var lower = value.ToLowerInvariant();
                if (DiagnosticMarkers.Any(m => lower.StartsWith(m, StringComparison.Ordinal)) && seen.Add(value))
                {
                    list.Add(value);
                }
            }
            return list;
        }
    }

    public bool PasswordFailure
    {
        get
        {
            if (Succeeded) return false;
            foreach (var line in Diagnostics)
            {
                var lower = line.ToLowerInvariant();
                var message = lower.StartsWith("error: ", StringComparison.Ordinal) ? lower[7..] : lower;
                if (message.StartsWith("enter password", StringComparison.Ordinal) ||
                    message.StartsWith("wrong password", StringComparison.Ordinal) ||
                    message.StartsWith("data error in encrypted file", StringComparison.Ordinal) ||
                    message.StartsWith("crc failed in encrypted file", StringComparison.Ordinal) ||
                    message.StartsWith("cannot open encrypted archive", StringComparison.Ordinal) ||
                    message.StartsWith("can not open encrypted archive", StringComparison.Ordinal))
                {
                    return true;
                }
                if (!message.StartsWith("crc failed", StringComparison.Ordinal) &&
                    !message.StartsWith("data error", StringComparison.Ordinal))
                {
                    var sep = message.LastIndexOf(" : ", StringComparison.Ordinal);
                    if (sep >= 0)
                    {
                        var tail = message[(sep + 3)..];
                        if (tail.StartsWith("cannot open encrypted archive", StringComparison.Ordinal) ||
                            tail.StartsWith("can not open encrypted archive", StringComparison.Ordinal))
                        {
                            return true;
                        }
                    }
                }
            }
            return false;
        }
    }

    public bool CannotOpenAsArchive => Diagnostics.Any(line =>
    {
        var msg = line.ToLowerInvariant();
        if (msg == "is not archive") return true;
        return (msg.Contains("cannot open", StringComparison.Ordinal) || msg.Contains("can not open", StringComparison.Ordinal)) &&
               (msg.Contains("as archive", StringComparison.Ordinal) || msg.Contains("as [", StringComparison.Ordinal));
    });

    public void CheckPassword(string? password)
    {
        if (PasswordFailure)
        {
            throw string.IsNullOrEmpty(password)
                ? ArchiveEngineException.PasswordRequired()
                : ArchiveEngineException.WrongPassword();
        }
    }

    public void CheckSuccess(string? password)
    {
        CheckPassword(password);
        if (!Succeeded) throw Failure;
    }
}

internal sealed class ArchiveProgressReporter
{
    public string Title { get; }
    private readonly ulong _totalBytes;
    private readonly double _rangeStart;
    private readonly double _rangeEnd;
    private readonly Action<ArchiveTaskProgress>? _callback;
    private readonly Stopwatch _stopwatch = Stopwatch.StartNew();
    private readonly object _progressLock = new();
    private long _nextUpdate;
    private long _bytesCompleted;
    private double _lastFraction = -1;
    private string _lastItem = "";

    public ArchiveProgressReporter(
        string title,
        ulong totalBytes = 0,
        double rangeStart = 0,
        double rangeEnd = 1,
        Action<ArchiveTaskProgress>? callback = null)
    {
        Title = title;
        _totalBytes = totalBytes;
        _rangeStart = rangeStart;
        _rangeEnd = rangeEnd;
        _callback = callback;
    }

    public bool Consume(string line)
    {
        var trimmed = line.TrimStart(' ', '\t');
        var pctIdx = trimmed.IndexOf('%');
        if (pctIdx <= 0) return false;
        if (!int.TryParse(trimmed[..pctIdx], NumberStyles.Integer, CultureInfo.InvariantCulture, out var pct)) return false;
        if (pct < 0 || pct > 100) return false;

        var item = trimmed[(pctIdx + 1)..].TrimStart();
        int digitCount = 0;
        while (digitCount < item.Length && char.IsDigit(item[digitCount])) digitCount++;
        if (digitCount > 0)
        {
            item = item[digitCount..].TrimStart();
        }
        if (item.Length >= 2 && (item[0] is '-' or '+' or 'T' or 'U' or '=') && item[1] == ' ')
        {
            item = item[2..];
        }

        if (pct < 100) Emit(pct / 100.0, item);
        return true;
    }

    public void AddBytes(int count, string currentItem)
    {
        if (_callback is null || _totalBytes == 0) return;
        var completed = unchecked((ulong)Interlocked.Add(ref _bytesCompleted, count));
        Emit(Math.Min((double)completed / _totalBytes, Math.BitDecrement(1.0)), currentItem);
    }

    public void Start() => Emit(0);

    public void Emit(double fraction, string currentItem = "")
    {
        if (_callback is null) return;
        fraction = Math.Clamp(fraction, 0, 1);
        if (fraction is > 0 and < 1 && _stopwatch.ElapsedTicks < Volatile.Read(ref _nextUpdate)) return;

        lock (_progressLock)
        {
            if (_lastFraction < 0) PublishLocked(0, "");
            if (fraction < _lastFraction ||
                (fraction == _lastFraction && (currentItem.Length == 0 || currentItem == _lastItem))) return;
            if (fraction < 1 && _stopwatch.ElapsedTicks < _nextUpdate) return;
            PublishLocked(fraction, currentItem);
        }
    }

    private void PublishLocked(double fraction, string currentItem)
    {
        _lastFraction = fraction;
        _lastItem = currentItem;
        Volatile.Write(ref _nextUpdate, _stopwatch.ElapsedTicks + Stopwatch.Frequency / 20);
        var elapsed = _stopwatch.Elapsed.TotalSeconds;
        double? speed = _totalBytes > 0 && fraction > 0 && elapsed > 0
            ? _totalBytes * fraction / elapsed
            : null;
        double? remaining = speed is > 0 ? _totalBytes * (1 - fraction) / speed.Value : null;
        _callback!(new ArchiveTaskProgress(
            Title: Title,
            FractionCompleted: _rangeStart + fraction * (_rangeEnd - _rangeStart),
            CurrentItem: currentItem,
            BytesPerSecond: speed,
            EstimatedRemainingSeconds: remaining));
    }

    public void Finish() => Emit(1.0);
}

public sealed class SevenZipEngine
{
    public static readonly SevenZipEngine Shared = new();
    private readonly object _listingLock = new();
    private (FastZipExtractor.ArchiveFileStamp Stamp, ArchiveMetadata Metadata, ArchiveEntry[] Entries)? _recentZipListing;
    private static readonly object PolyglotCacheLock = new();
    private static readonly Dictionary<string, (FastZipExtractor.ArchiveFileStamp Stamp, PolyglotDetectionResult? Result)> PolyglotCache =
        new(StringComparer.OrdinalIgnoreCase);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CreateHardLinkW(string lpFileName, string lpExistingFileName, IntPtr lpSecurityAttributes);

    private static readonly string[] MacJunkExclusions =
    {
        "-xr!__MACOSX", "-xr!.DS_Store", "-xr!*/__MACOSX", "-xr!*/.DS_Store",
        "-xr!._*", "-xr!*/._*"
    };

    public string? BinaryPath
    {
        get
        {
            var baseDir = AppContext.BaseDirectory;
            var candidates = new[]
            {
                Path.Combine(baseDir, "Bin", "7z.exe"),
                Path.Combine(baseDir, "7z.exe"),
                Path.Combine(baseDir, "..", "ParcelZip.App", "Bin", "7z.exe"),
                Path.Combine(Environment.CurrentDirectory, "Bin", "7z.exe"),
                Path.Combine(Environment.CurrentDirectory, "ParcelZip.App", "Bin", "7z.exe"),
            };
            return candidates.Select(Path.GetFullPath).FirstOrDefault(File.Exists);
        }
    }

    public Task<(ArchiveMetadata Metadata, List<ArchiveEntry> Entries)> ListArchiveAsync(
        string archivePath,
        string? password = null,
        CodePageOption codePage = CodePageOption.Auto,
        DetectedArchiveType? explicitType = null,
        ArchiveTaskHandle? taskHandle = null,
        CancellationToken cancellationToken = default)
    {
        return RunAsync(taskHandle, cancellationToken, handle =>
            ListArchiveSync(archivePath, password, codePage, explicitType, handle));
    }

    private (ArchiveMetadata Metadata, List<ArchiveEntry> Entries) ListArchiveSync(
        string archivePath,
        string? password,
        CodePageOption codePage,
        DetectedArchiveType? explicitType,
        ArchiveTaskHandle handle)
    {
        var fullPath = Path.GetFullPath(archivePath);
        var stamp = explicitType is null && codePage == CodePageOption.Auto && string.IsNullOrEmpty(password) &&
            FastZipExtractor.HasFastZipPreviewExtension(fullPath)
            ? FastZipExtractor.GetArchiveStamp(fullPath) : null;
        if (stamp is { } current)
        {
            lock (_listingLock)
            {
                if (_recentZipListing is { } cached && cached.Stamp == current &&
                    string.Equals(cached.Metadata.FilePath, fullPath, StringComparison.Ordinal))
                    return (cached.Metadata, new List<ArchiveEntry>(cached.Entries));
            }
        }
        var detection = DetectForRead(fullPath, explicitType);
        if (stamp is { Size: >= 22 } source &&
            detection is { ArchiveType: DetectedArchiveType.Zip, PayloadOffset: 0, TrailingGarbageBytes: 0 } &&
            detection.ArchiveEndOffset == (ulong)source.Size)
        {
            var meta = new ArchiveMetadata(fullPath, "zip", (ulong)source.Size, 0, detection.IsZip64,
                PolyglotDetection: detection);
            if (FastZipExtractor.Shared.TryList(meta, handle) is { } native &&
                FastZipExtractor.GetArchiveStamp(fullPath) == source)
            {
                if (native.Count <= 200_000)
                {
                    lock (_listingLock) _recentZipListing = (source, meta, native.ToArray());
                }
                return (meta, native);
            }
            handle.CheckCancellation();
        }
        var switches = new List<string> { "l", "-slt" };
        AddCodePage(switches, codePage);

        var result = ReadArchive(password, explicitType, detection, handle, null, null, flags =>
        {
            var args = new List<string>(switches);
            args.AddRange(flags);
            args.Add("--");
            args.Add(fullPath);
            return args;
        });

        result.CheckPassword(password);
        if (!result.Succeeded)
        {
            if (result.CannotOpenAsArchive)
                throw ArchiveEngineException.NotAnArchive(Path.GetFileName(fullPath));
            throw result.Failure;
        }

        var (props, entries, isSplitVolume, hasZip64Entry) = ParseListing(result.Stdout, fullPath);
        if (!props.TryGetValue("Type", out var type) || string.IsNullOrEmpty(type))
        {
            throw ArchiveEngineException.NotAnArchive(Path.GetFileName(fullPath));
        }

        bool headerEncrypted =
            props.GetValueOrDefault("Encrypted") == "+" ||
            props.GetValueOrDefault("Headers Encrypted") == "+";
        if (!headerEncrypted && DetectedArchiveTypeExtensions.FromSevenZipType(type) == DetectedArchiveType.SevenZip && !string.IsNullOrEmpty(password))
        {
            var probeArgs = new List<string>(switches);
            probeArgs.AddRange(result.TypeArguments);
            probeArgs.Add("-p");
            probeArgs.Add("--");
            probeArgs.Add(fullPath);
            var probe = RunSevenZip(probeArgs, handle);
            headerEncrypted = probe.PasswordFailure;
        }

        ulong payloadOffset = ulong.TryParse(props.GetValueOrDefault("Offset"), out var parsedOffset)
            ? parsedOffset
            : (detection?.PayloadOffset ?? 0);
        if (!ulong.TryParse(props.GetValueOrDefault("Physical Size"), out var physicalSize) &&
            payloadOffset == 0 && !isSplitVolume &&
            (type.Equals("bzip2", StringComparison.OrdinalIgnoreCase) || type.Equals("gzip", StringComparison.OrdinalIgnoreCase)))
        {
            try { physicalSize = (ulong)new FileInfo(WindowsPathSanitizer.ToLongPath(fullPath)).Length; }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                // The file can become unavailable after listing. Leave the fallback size at zero.
            }
        }
        bool isZip64 = props.GetValueOrDefault("64-bit") == "+" ||
                       (props.GetValueOrDefault("Characteristics")?.Contains("Zip64", StringComparison.OrdinalIgnoreCase) ?? false) ||
                       (detection?.IsZip64 ?? false) ||
                       hasZip64Entry;

        var metadata = new ArchiveMetadata(
            FilePath: fullPath,
            ArchiveType: type,
            PhysicalSize: physicalSize,
            PayloadOffset: payloadOffset,
            IsZip64: isZip64,
            IsSolid: props.GetValueOrDefault("Solid") == "+",
            IsHeaderEncrypted: headerEncrypted,
            PolyglotDetection: detection,
            IsSplitVolume: isSplitVolume,
            Comment: ArchiveCommentService.ResolveComment(fullPath, type, props.GetValueOrDefault("Comment"), codePage));

        if (stamp is { } observed && !isSplitVolume && type.Equals("zip", StringComparison.OrdinalIgnoreCase) &&
            payloadOffset == 0 && entries.Count <= 200_000 && FastZipExtractor.GetArchiveStamp(fullPath) == observed)
        {
            lock (_listingLock) _recentZipListing = (observed, metadata, entries.ToArray());
        }
        return (metadata, entries);
    }

    public Task ExtractEntriesAsync(
        string archivePath,
        IReadOnlyList<string>? entries,
        string destinationDirectory,
        string? password = null,
        CodePageOption codePage = CodePageOption.Auto,
        DetectedArchiveType? explicitType = null,
        bool skipMacJunk = true,
        bool keepDirectoryStructure = true,
        ulong totalExpectedBytes = 0,
        ArchiveTaskHandle? taskHandle = null,
        Action<ArchiveTaskProgress>? onProgress = null,
        CancellationToken cancellationToken = default,
        bool renameCollisions = false,
        bool propagateProvenance = true)
    {
        return RunAsync(taskHandle, cancellationToken, handle =>
        {
            var listFile = MakeListFile(entries);
            try
            {
                // Only mark trees this call created, never pre-existing unrelated files in the destination.
                var longDestination = WindowsPathSanitizer.ToLongPath(destinationDirectory);
                bool destinationWasEmpty = propagateProvenance &&
                    (!Directory.Exists(longDestination) || !Directory.EnumerateFileSystemEntries(longDestination).Any());
                var progress = new ArchiveProgressReporter(L10n.S("正在解压"), totalExpectedBytes, 0, 1, onProgress);
                var result = ExtractSync(
                    archivePath, destinationDirectory, password, codePage, explicitType,
                    command: keepDirectoryStructure ? "x" : "e",
                    renameCollisions: renameCollisions,
                    skipMacJunk: skipMacJunk,
                    listFile: listFile,
                    logEntries: false,
                    handle: handle,
                    progress: progress);
                result.CheckSuccess(password);
                if (propagateProvenance && destinationWasEmpty)
                {
                    DownloadProvenance.Propagate(archivePath, Directory.EnumerateFileSystemEntries(longDestination).ToList(), handle);
                }
                progress.Finish();
                return true;
            }
            finally
            {
                if (listFile is not null) WindowsPathSanitizer.SafeDeleteFile(listFile);
            }
        });
    }

    internal ArchiveProcessResult ExtractSync(
        string archivePath,
        string destinationDirectory,
        string? password,
        CodePageOption codePage,
        DetectedArchiveType? explicitType,
        string command,
        bool skipMacJunk,
        string? listFile,
        bool logEntries,
        ArchiveTaskHandle handle,
        ArchiveProgressReporter progress,
        bool renameCollisions = false)
    {
        var fullArchive = Path.GetFullPath(archivePath);
        var fullDest = Path.GetFullPath(destinationDirectory);
        Directory.CreateDirectory(WindowsPathSanitizer.ToLongPath(fullDest));

        var detection = DetectForRead(fullArchive, explicitType);
        var switches = new List<string> { command, "-y", "-mmt=on", "-bsp1", $"-o{fullDest}" };
        if (renameCollisions) switches.Add("-aou");
        AddCodePage(switches, codePage);
        if (skipMacJunk)
        {
            switches.AddRange(MacJunkExclusions);
        }
        if (logEntries) switches.Add("-bb1");
        if (listFile is not null)
        {
            switches.Add("-spd");
            switches.Add("-ssc");
            switches.Add("-scsUTF-8");
        }

        return ReadArchive(password, explicitType, detection, handle, progress, null, flags =>
        {
            var args = new List<string>(switches);
            args.AddRange(flags);
            if (listFile is not null)
            {
                args.Add(fullArchive);
                args.Add($"@{listFile}");
            }
            else
            {
                args.Add("--");
                args.Add(fullArchive);
            }
            return args;
        });
    }

    public Task<string> ExtractSingleFileToTempAsync(
        string archivePath,
        string entryPath,
        string destinationFile,
        string? password = null,
        CodePageOption codePage = CodePageOption.Auto,
        DetectedArchiveType? explicitType = null,
        ArchiveTaskHandle? taskHandle = null,
        ulong? maxOutputBytes = null,
        CancellationToken cancellationToken = default)
    {
        return RunAsync(taskHandle, cancellationToken, handle =>
        {
            var fullArchive = Path.GetFullPath(archivePath);
            var fullDest = Path.GetFullPath(destinationFile);
            if (string.Equals(fullArchive, fullDest, StringComparison.OrdinalIgnoreCase))
            {
                throw ArchiveEngineException.UnsupportedOperation(L10n.S("请选择不同于原压缩包的临时文件位置。"));
            }

            Directory.CreateDirectory(Path.GetDirectoryName(fullDest)!);
            if (maxOutputBytes is { } maxBytes && FastZipExtractor.Shared.TryExtractPreview(
                fullArchive, entryPath, WindowsPathSanitizer.ToLongPath(fullDest), password,
                codePage, explicitType, maxBytes, handle))
            {
                DownloadProvenance.Propagate(fullArchive, [fullDest], handle);
                return fullDest;
            }
            handle.CheckCancellation();
            bool extracted = false;
            string? listFile = MakeListFile([entryPath]);
            try
            {
                using (var output = new FileStream(WindowsPathSanitizer.ToLongPath(fullDest), FileMode.Create, FileAccess.Write, FileShare.None))
                {
                    var detection = DetectForRead(fullArchive, explicitType);
                    var switches = new List<string> { "x", "-so", "-y", "-bso2", "-bsp0", "-spd", "-ssc", "-scsUTF-8" };
                    AddCodePage(switches, codePage);

                    var result = ReadArchive(password, explicitType, detection, handle, null, output, flags =>
                    {
                        var args = new List<string>(switches);
                        args.AddRange(flags);
                        args.Add(fullArchive);
                        args.Add($"@{listFile}");
                        return args;
                    }, maxOutputBytes);
                    result.CheckSuccess(password);
                    if (result.Stderr.Split('\n').Any(l => l.Trim() == "No files to process"))
                    {
                        throw ArchiveEngineException.UnsupportedOperation(L10n.F("压缩包中找不到文件「%@」。", entryPath));
                    }
                }
                DownloadProvenance.Propagate(fullArchive, [fullDest], handle);
                extracted = true;
                return fullDest;
            }
            finally
            {
                if (listFile is not null) WindowsPathSanitizer.SafeDeleteFile(listFile);
                if (!extracted) WindowsPathSanitizer.SafeDeleteFile(fullDest);
            }
        });
    }

    public Task<IntegrityTestReport> TestIntegrityAsync(
        string archivePath,
        string? password = null,
        DetectedArchiveType? explicitType = null,
        ulong totalExpectedBytes = 0,
        ArchiveTaskHandle? taskHandle = null,
        Action<ArchiveTaskProgress>? onProgress = null,
        CancellationToken cancellationToken = default)
    {
        return RunAsync(taskHandle, cancellationToken, handle =>
        {
            var fullArchive = Path.GetFullPath(archivePath);
            var sw = Stopwatch.StartNew();
            var progress = new ArchiveProgressReporter(L10n.S("正在验证压缩包"), totalExpectedBytes, 0, 1, onProgress);
            var detection = DetectForRead(fullArchive, explicitType);

            var result = ReadArchive(password, explicitType, detection, handle, progress, null, flags =>
            {
                var args = new List<string> { "t", "-y", "-mmt=on", "-bsp1", "-bb1" };
                args.AddRange(flags);
                args.Add("--");
                args.Add(fullArchive);
                return args;
            });

            result.CheckPassword(password);
            var lines = result.Stdout.Split('\n');
            var declaredSize = ParseSummaryNumber("Size:", lines);
            var declaredFiles = ParseSummaryNumber("Files:", lines);
            int fileCount = declaredFiles is { } f && f <= int.MaxValue
                ? (int)f
                : lines.Count(l => l.StartsWith("T ", StringComparison.Ordinal) && !l.EndsWith('/') && !l.EndsWith('\\'));

            if (result.Succeeded) progress.Finish();
            var errors = result.Succeeded || result.Diagnostics.Count > 0
                ? result.Diagnostics
                : new List<string> { result.FailureMessage };

            return new IntegrityTestReport(
                ArchivePath: fullArchive,
                Passed: result.Succeeded,
                TestedFilesCount: fileCount,
                TotalUncompressedBytes: declaredSize ?? totalExpectedBytes,
                DurationSeconds: sw.Elapsed.TotalSeconds,
                Errors: errors,
                RawSummary: result.CombinedOutput);
        });
    }

    public Task VerifyEntryPasswordAsync(
        string archivePath,
        string entryPath,
        string? password,
        CodePageOption codePage,
        DetectedArchiveType? explicitType,
        ArchiveTaskHandle? taskHandle,
        CancellationToken ct)
    {
        return RunAsync(taskHandle, ct, handle =>
        {
            if (string.IsNullOrEmpty(password)) throw ArchiveEngineException.PasswordRequired();

            var fullArchive = Path.GetFullPath(archivePath);
            var detection = DetectForRead(fullArchive, explicitType);
            var switches = new List<string> { "t", "-y", "-mmt=on", "-spd", "-ssc" };
            AddCodePage(switches, codePage);
            var result = ReadArchive(password, explicitType, detection, handle, null, null, flags =>
            {
                var args = new List<string>(switches);
                args.AddRange(flags);
                args.Add("--");
                args.Add(fullArchive);
                args.Add(entryPath);
                return args;
            });

            result.CheckSuccess(password);
            if (result.CombinedOutput.Split('\n').Any(line => line.Trim() == "No files to process"))
            {
                throw ArchiveEngineException.UnsupportedOperation(L10n.F("压缩包中找不到文件「%@」。", entryPath));
            }
            return true;
        });
    }

    public Task<string> CreateArchiveAsync(
        IReadOnlyList<string> sources,
        CompressionOptions options,
        ArchiveTaskHandle? taskHandle = null,
        Action<ArchiveTaskProgress>? onProgress = null,
        CancellationToken cancellationToken = default)
    {
        return RunAsync(taskHandle, cancellationToken, handle =>
        {
            if (sources.Count == 0)
            {
                throw ArchiveEngineException.UnsupportedOperation(L10n.S("请选择要压缩的文件。"));
            }

            bool selfExtracting = options.SelfExtracting && options.Format.SupportsSelfExtracting();
            var requested = Path.GetFullPath(options.OutputPath);
            if (selfExtracting && !requested.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
            {
                requested = Path.ChangeExtension(requested, ".exe");
            }
            var outputDir = Path.GetDirectoryName(requested)!;
            Directory.CreateDirectory(WindowsPathSanitizer.ToLongPath(outputDir));
            var progress = new ArchiveProgressReporter(L10n.S("正在压缩"), 0, 0, 1, onProgress);

            var password = string.IsNullOrEmpty(options.Password) ? null : options.Password;
            if (options.Format == OutputArchiveFormat.Zip && password is not null && !password.All(char.IsAscii))
            {
                throw ArchiveEngineException.UnsupportedOperation(
                    L10n.S("ZIP 格式仅支持 ASCII 字符密码（英文、数字和常用符号）；如需使用中文或表情密码，请改用 7z 格式。"));
            }
            var comment = options.Format.SupportsComment() && !string.IsNullOrWhiteSpace(options.Comment) ? options.Comment : null;
            int? splitMb = options.SplitVolumeSizeMB is > 0 && options.Format.SupportsSplitVolumes()
                ? options.SplitVolumeSizeMB
                : null;
            if (splitMb is not null && selfExtracting)
            {
                throw ArchiveEngineException.UnsupportedOperation(L10n.S("自解压包不支持分卷压缩。"));
            }
            if (splitMb is not null && comment is not null)
            {
                throw ArchiveEngineException.UnsupportedOperation(L10n.S("分卷压缩包暂不支持写入注释。"));
            }
            if (comment is not null) ArchiveCommentService.EncodeZipComment(comment);
            string? sfxModule = null;
            if (selfExtracting)
            {
                sfxModule = SfxModulePath ?? throw ArchiveEngineException.BinaryNotFound("Bin\\7z.sfx");
            }

            // Build inside a hidden staging directory on the destination volume, then publish under a
            // collision-free name so an existing archive with the same name is never overwritten or appended to.
            var staging = Path.Combine(outputDir, $".parcelzip-staging-{Guid.NewGuid():N}");
            var stagingInfo = Directory.CreateDirectory(WindowsPathSanitizer.ToLongPath(staging));
            try { stagingInfo.Attributes |= FileAttributes.Hidden; } catch (IOException) { } catch (UnauthorizedAccessException) { }
            try
            {
                var stagedOutput = Path.Combine(staging, "output." + options.OutputFileExtension);
                if (options.Format is OutputArchiveFormat.TarGz or OutputArchiveFormat.TarBz2 or OutputArchiveFormat.TarXz)
                {
                    var innerTarName = Path.GetFileNameWithoutExtension(requested);
                    if (!innerTarName.EndsWith(".tar", StringComparison.OrdinalIgnoreCase)) innerTarName += ".tar";
                    var tarDir = Path.Combine(staging, "tar");
                    Directory.CreateDirectory(WindowsPathSanitizer.ToLongPath(tarDir));
                    var tarPath = Path.Combine(tarDir, innerTarName);

                    var tarSwitches = new List<string> { "-ttar", "-mx=0" };
                    if (options.ExcludeMacJunk) tarSwitches.AddRange(MacJunkExclusions);
                    var first = new ArchiveProgressReporter(progress.Title, 0, 0, 0.5, onProgress);
                    AddSourcesSync(sources, tarPath, tarSwitches, null, handle, first);
                    first.Finish();

                    var compressType = options.Format switch
                    {
                        OutputArchiveFormat.TarGz => "gzip",
                        OutputArchiveFormat.TarBz2 => "bzip2",
                        _ => "xz"
                    };
                    var second = new ArchiveProgressReporter(progress.Title, 0, 0.5, 1.0, onProgress);
                    int outerLevel = Math.Max(1, (int)options.Level);
                    AddSourcesSync([tarPath], stagedOutput, [$"-t{compressType}", $"-mx={outerLevel}"], null, handle, second);
                    second.Finish();
                    return PublishCreatedArchive(stagedOutput, requested, options.OutputFileExtension, isSplit: false, handle);
                }

                var switches = new List<string>
                {
                    $"-t{options.Format.FileExtension()}",
                    $"-mx={(int)options.Level}"
                };
                if (password is not null)
                {
                    if (options.Format == OutputArchiveFormat.Zip && options.UseAes256)
                        switches.Add("-mem=AES256");
                    if (options.Format == OutputArchiveFormat.SevenZip && options.EncryptFileNames)
                        switches.Add("-mhe=on");
                }
                if (splitMb is { } mb) switches.Add($"-v{mb}m");
                if (options.ExcludeMacJunk) switches.AddRange(MacJunkExclusions);

                var archiveOutput = sfxModule is null ? stagedOutput : Path.Combine(staging, "payload.7z");
                AddSourcesSync(sources, archiveOutput, switches, password, handle, progress);
                if (sfxModule is not null)
                {
                    AssembleSelfExtractor(sfxModule, archiveOutput, stagedOutput, handle);
                }
                if (comment is not null)
                {
                    ArchiveCommentService.WriteZipComment(stagedOutput, comment);
                }
                var published = PublishCreatedArchive(stagedOutput, requested, options.OutputFileExtension, splitMb is not null, handle);
                progress.Finish();
                return published;
            }
            finally
            {
                WindowsPathSanitizer.SafeDeleteDirectory(staging);
            }
        });
    }

    /// <summary>Official 7-Zip Windows GUI self-extractor module (<c>7z.sfx</c>) bundled next to <c>7z.exe</c>.</summary>
    public string? SfxModulePath
    {
        get
        {
            var binary = BinaryPath;
            if (binary is null) return null;
            var candidate = Path.Combine(Path.GetDirectoryName(binary)!, "7z.sfx");
            return File.Exists(candidate) ? candidate : null;
        }
    }

    /// <summary>Writes <c>module + payload</c> (the documented <c>copy /b 7z.sfx + archive.7z archive.exe</c> layout).</summary>
    private static void AssembleSelfExtractor(string module, string payload, string output, ArchiveTaskHandle handle)
    {
        using var writer = new FileStream(WindowsPathSanitizer.ToLongPath(output), FileMode.CreateNew, FileAccess.Write, FileShare.None);
        var buffer = new byte[4 << 20];
        foreach (var source in new[] { module, payload })
        {
            using var reader = new FileStream(WindowsPathSanitizer.ToLongPath(source), FileMode.Open, FileAccess.Read, FileShare.Read);
            int read;
            while ((read = reader.Read(buffer, 0, buffer.Length)) > 0)
            {
                handle.CheckCancellation();
                writer.Write(buffer, 0, read);
            }
        }
        writer.Flush(flushToDisk: true);
    }

    /// <summary>
    /// Moves a staged archive (or every staged split volume) next to the requested path, picking the first free
    /// "name (n).ext" so existing files are never replaced. The primary .001 volume is published last.
    /// </summary>
    private static string PublishCreatedArchive(string staged, string requested, string fileExtension, bool isSplit, ArchiveTaskHandle handle)
    {
        var stagedDir = Path.GetDirectoryName(staged)!;
        var stagedName = Path.GetFileName(staged);
        List<string> volumeSuffixes;
        if (isSplit)
        {
            var prefix = stagedName + ".";
            var volumes = Directory.EnumerateFiles(WindowsPathSanitizer.ToLongPath(stagedDir))
                .Select(Path.GetFileName)
                .Where(n => n is not null && n.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
                .Select(n => n![stagedName.Length..])
                .ToList();
            if (!volumes.Contains(".001")) throw new FileNotFoundException(staged + ".001");
            volumeSuffixes = volumes.Where(v => v != ".001").Order(StringComparer.Ordinal).Append(".001").ToList();
        }
        else
        {
            volumeSuffixes = [""];
        }

        var parent = Path.GetDirectoryName(requested)!;
        var name = Path.GetFileName(requested);
        var formatExtension = "." + fileExtension;
        var ext = name.EndsWith(formatExtension, StringComparison.OrdinalIgnoreCase)
            ? name[^formatExtension.Length..]
            : Path.GetExtension(name);
        var stem = name[..^ext.Length];
        var reserved = isSplit ? volumeSuffixes.Prepend("").ToList() : ["", ".001"];

        for (int suffix = 1; suffix < 10_000; suffix++)
        {
            handle.CheckCancellation();
            var candidate = suffix == 1 ? name : $"{stem} ({suffix}){ext}";
            if (reserved.Any(v => Path.Exists(WindowsPathSanitizer.ToLongPath(Path.Combine(parent, candidate + v))))) continue;
            var published = new List<string>();
            try
            {
                foreach (var volume in volumeSuffixes)
                {
                    handle.CheckCancellation();
                    var target = Path.Combine(parent, candidate + volume);
                    File.Move(WindowsPathSanitizer.ToLongPath(Path.Combine(stagedDir, stagedName + volume)),
                        WindowsPathSanitizer.ToLongPath(target), overwrite: false);
                    published.Add(target);
                }
                return Path.Combine(parent, candidate + (isSplit ? ".001" : ""));
            }
            catch (IOException) when (published.Count == 0 && reserved.Any(v => Path.Exists(Path.Combine(parent, candidate + v))))
            {
                // Lost a race with another writer for this name; try the next suffix.
            }
            catch
            {
                // Only files this call just created under a fresh name are removed.
                foreach (var target in published) WindowsPathSanitizer.SafeDeleteFile(target);
                throw;
            }
        }
        throw ArchiveEngineException.UnsupportedOperation(L10n.F("无法写入「%@」：%@", name, "too many name collisions"));
    }

    /// <summary>
    /// Adds files/folders to an existing archive. The returned report lists every source folder that was deliberately
    /// left out (NTFS junctions / symlinked folders, or nesting deeper than <see cref="MaxStagedDirectoryDepth"/>) so
    /// callers can tell the user instead of the content silently going missing.
    /// </summary>
    public Task<AddFilesReport> AddFilesAsync(
        string archivePath,
        IReadOnlyList<string> files,
        string targetSubdirectory = "",
        string? password = null,
        ArchiveTaskHandle? taskHandle = null,
        Action<ArchiveTaskProgress>? onProgress = null,
        CancellationToken cancellationToken = default)
    {
        if (files.Count == 0) return Task.FromResult(AddFilesReport.Empty);
        return RunAsync(taskHandle, cancellationToken, handle =>
        {
            var skipped = new List<SkippedSourceItem>();
            var fullArchive = Path.GetFullPath(archivePath);
            var progress = new ArchiveProgressReporter(L10n.S("正在添加文件"), 0, 0, 1, onProgress);
            if (string.IsNullOrEmpty(targetSubdirectory))
            {
                AddSourcesSync(files, fullArchive, Array.Empty<string>(), password, handle, progress);
            }
            else
            {
                var segments = targetSubdirectory.Replace('\\', '/').Split('/', StringSplitOptions.RemoveEmptyEntries);
                if (targetSubdirectory.StartsWith('/') ||
                    targetSubdirectory.StartsWith('\\') ||
                    Path.IsPathRooted(targetSubdirectory) ||
                    segments.Length == 0 ||
                    segments.Any(s => s is "." or ".." || s.Contains(':')))
                {
                    throw ArchiveEngineException.UnsupportedOperation(L10n.F("无效的压缩包目录「%@」。", targetSubdirectory));
                }

                var staging = MakeTempDirectory();
                string? listFile = null;
                try
                {
                    var folderRel = Path.Combine(segments);
                    var targetDir = Path.Combine(staging, folderRel);
                    Directory.CreateDirectory(WindowsPathSanitizer.ToLongPath(targetDir));
                    var stagedRelative = new List<string>();

                    foreach (var src in files)
                    {
                        handle.CheckCancellation();
                        var fullSrc = Path.GetFullPath(src);
                        var name = Path.GetFileName(fullSrc.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar));
                        var dest = Path.Combine(targetDir, name);
                        StageItemForAdd(fullSrc, dest, handle, skipped, progress);
                        stagedRelative.Add(string.Join("/", segments) + "/" + name);
                    }

                    listFile = MakeListFile(stagedRelative);
                    var args = new List<string> { "a", "-y", "-bsp1", "-spd", "-scsUTF-8" };
                    var transport = PasswordTransport.ForWrite(password);
                    transport.AddFlag(args);
                    args.Add(fullArchive);
                    args.Add($"@{listFile}");
                    var result = RunSevenZip(args, handle, currentDirectory: staging, progress: progress, stdinPassword: transport.Stdin);
                    result.CheckSuccess(password);
                }
                finally
                {
                    if (listFile is not null) WindowsPathSanitizer.SafeDeleteFile(listFile);
                    WindowsPathSanitizer.SafeDeleteDirectory(staging);
                }
            }
            progress.Finish();
            return new AddFilesReport(skipped);
        });
    }

    public Task DeleteEntriesAsync(
        string archivePath,
        IReadOnlyList<string> entryPaths,
        string? password = null,
        ArchiveTaskHandle? taskHandle = null,
        CancellationToken cancellationToken = default)
    {
        return RunAsync(taskHandle, cancellationToken, handle =>
        {
            var listFile = MakeListFile(entryPaths);
            if (listFile is null) return true;
            try
            {
                var args = new List<string> { "d", "-y", "-spd", "-ssc", "-scsUTF-8" };
                var transport = PasswordTransport.ForWrite(password);
                transport.AddFlag(args);
                args.Add(Path.GetFullPath(archivePath));
                args.Add($"@{listFile}");
                var result = RunSevenZip(args, handle, stdinPassword: transport.Stdin);
                result.CheckSuccess(password);
                return true;
            }
            finally
            {
                WindowsPathSanitizer.SafeDeleteFile(listFile);
            }
        });
    }

    public Task RenameEntryAsync(
        string archivePath,
        string oldPath,
        string newPath,
        string? password = null,
        ArchiveTaskHandle? taskHandle = null,
        CancellationToken cancellationToken = default)
    {
        return RunAsync(taskHandle, cancellationToken, handle =>
        {
            var args = new List<string> { "rn", "-y", "-spd", "-ssc" };
            var transport = PasswordTransport.ForWrite(password);
            transport.AddFlag(args);
            args.Add("--");
            args.Add(Path.GetFullPath(archivePath));
            args.Add(oldPath);
            args.Add(newPath);
            var result = RunSevenZip(args, handle, stdinPassword: transport.Stdin);
            result.CheckSuccess(password);
            return true;
        });
    }

    // --- Internals ---

    private void AddSourcesSync(
        IReadOnlyList<string> sources,
        string outputPath,
        IEnumerable<string> switches,
        string? password,
        ArchiveTaskHandle handle,
        ArchiveProgressReporter progress)
    {
        var fullSources = sources.Select(s => Path.GetFullPath(s).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar)).ToList();
        var firstParent = Path.GetDirectoryName(fullSources[0]);
        bool shareParent = !string.IsNullOrEmpty(firstParent) &&
                           fullSources.All(s => string.Equals(Path.GetDirectoryName(s), firstParent, StringComparison.OrdinalIgnoreCase));
        var argPaths = fullSources.Select(s => shareParent ? Path.GetFileName(s) : s).ToList();

        // Use a UTF-8 listfile so @-prefixed names and large multi-file selections (>32 KB) never fail CLI parsing
        var listFile = MakeListFile(argPaths);
        try
        {
            var args = new List<string> { "a", "-y", "-bsp1", "-spd", "-scsUTF-8" };
            args.AddRange(switches);
            var transport = PasswordTransport.ForWrite(password);
            transport.AddFlag(args);
            args.Add(outputPath);
            args.Add($"@{listFile}");

            var result = RunSevenZip(args, handle, currentDirectory: shareParent ? firstParent : null, progress: progress,
                stdinPassword: transport.Stdin);
            result.CheckSuccess(password);
        }
        finally
        {
            if (listFile is not null) WindowsPathSanitizer.SafeDeleteFile(listFile);
        }
    }

    /// <summary>Staged folder nesting limit; also stops runaway recursion through unexpected cycles.</summary>
    internal const int MaxStagedDirectoryDepth = 64;

    private static void StageItemForAdd(string source, string destination, ArchiveTaskHandle handle,
        List<SkippedSourceItem> skipped, ArchiveProgressReporter? progress)
    {
        handle.CheckCancellation();
        var longSrc = WindowsPathSanitizer.ToLongPath(source);
        var longDst = WindowsPathSanitizer.ToLongPath(destination);
        if (Directory.Exists(longSrc))
        {
            CopyDirectoryRecursive(source, destination, depth: 0, handle: handle, skipped: skipped, progress: progress);
        }
        else if (File.Exists(longSrc))
        {
            StageFileForAdd(longSrc, longDst);
        }
    }

    private static void StageFileForAdd(string longSrc, string longDst)
    {
        if (OperatingSystem.IsWindows())
        {
            try
            {
                if (File.Exists(longDst)) File.Delete(longDst);
                if (CreateHardLinkW(longDst, longSrc, IntPtr.Zero)) return;
            }
            catch
            {
                // Cross-volume or non-NTFS: fall back to copy below.
            }
        }
        File.Copy(longSrc, longDst, overwrite: true);
    }

    private static void RecordSkipped(List<SkippedSourceItem> skipped, ArchiveProgressReporter? progress,
        string path, SkippedSourceReason reason)
    {
        var item = new SkippedSourceItem(path, reason);
        skipped.Add(item);
        Trace.WriteLine($"[ParcelZip] Add-to-archive skipped {reason}: {path}");
        progress?.Emit(0, L10n.F("已跳过「%@」", Path.GetFileName(path.TrimEnd(Path.DirectorySeparatorChar))));
    }

    private static void CopyDirectoryRecursive(string sourceDir, string destDir, int depth, ArchiveTaskHandle handle,
        List<SkippedSourceItem> skipped, ArchiveProgressReporter? progress)
    {
        handle.CheckCancellation();
        if (depth > MaxStagedDirectoryDepth)
        {
            RecordSkipped(skipped, progress, sourceDir, SkippedSourceReason.TooDeep);
            return;
        }
        var longSrcDir = WindowsPathSanitizer.ToLongPath(sourceDir);
        var longDestDir = WindowsPathSanitizer.ToLongPath(destDir);
        Directory.CreateDirectory(longDestDir);
        foreach (var file in Directory.EnumerateFiles(longSrcDir))
        {
            handle.CheckCancellation();
            var destFile = Path.Combine(destDir, Path.GetFileName(file));
            StageFileForAdd(file, WindowsPathSanitizer.ToLongPath(destFile));
        }
        foreach (var dir in Directory.EnumerateDirectories(longSrcDir))
        {
            handle.CheckCancellation();
            var displayDir = WindowsPathSanitizer.StripLongPathPrefix(dir);
            try
            {
                // Junctions / directory symlinks are not followed (they may point outside the selection or loop).
                if ((File.GetAttributes(dir) & FileAttributes.ReparsePoint) != 0)
                {
                    RecordSkipped(skipped, progress, displayDir, SkippedSourceReason.LinkedFolder);
                    continue;
                }
            }
            catch
            {
                RecordSkipped(skipped, progress, displayDir, SkippedSourceReason.Unreadable);
                continue;
            }
            CopyDirectoryRecursive(dir, Path.Combine(destDir, Path.GetFileName(dir)), depth + 1, handle, skipped, progress);
        }
    }

    private static PolyglotDetectionResult? DetectForRead(string path, DetectedArchiveType? explicitType)
    {
        if (explicitType is not (null or DetectedArchiveType.Zip)) return null;
        PolyglotDetectionResult? detection;
        var stamp = FastZipExtractor.GetArchiveStamp(path);
        if (stamp is { } current)
        {
            lock (PolyglotCacheLock)
            {
                if (PolyglotCache.TryGetValue(path, out var cached) && cached.Stamp == current)
                {
                    detection = cached.Result;
                    return explicitType is null || detection?.ArchiveType == explicitType ? detection : null;
                }
            }
            detection = PolyglotDetector.Detect(path);
            if (FastZipExtractor.GetArchiveStamp(path) == current)
            {
                lock (PolyglotCacheLock)
                {
                    if (PolyglotCache.Count >= 16) PolyglotCache.Clear();
                    PolyglotCache[path] = (current, detection);
                }
            }
        }
        else
        {
            detection = PolyglotDetector.Detect(path);
        }
        return explicitType is null || detection?.ArchiveType == explicitType ? detection : null;
    }

    private ArchiveProcessResult ReadArchive(
        string? password,
        DetectedArchiveType? explicitType,
        PolyglotDetectionResult? detection,
        ArchiveTaskHandle handle,
        ArchiveProgressReporter? progress,
        Stream? binaryStdout,
        Func<List<string>, List<string>> buildArgs,
        ulong? maxOutputBytes = null)
    {
        var detectedType = detection?.ArchiveType;
        bool forceDetected = detection is not null && (detection.PayloadOffset > 0 || detection.IsDisguised);
        var type = explicitType ?? (forceDetected ? detectedType : null);
        var transport = PasswordTransport.ForRead(password);

        ArchiveProcessResult RunWith(DetectedArchiveType? t)
        {
            var flags = new List<string>();
            if (t == DetectedArchiveType.Zip &&
                detection is { ArchiveType: DetectedArchiveType.Zip, PayloadOffset: >= 8UL * 1024 * 1024 })
            {
                // Extend 7-Zip's 8 MiB search only as far as the ZIP header we located.
                flags.Add(FormattableString.Invariant($"-tzip:s{detection.PayloadOffset + 1}b"));
            }
            else if (t is { } dt) flags.Add($"-t{dt.SevenZipTypeFlag()}");
            var runFlags = new List<string>(flags);
            transport.AddFlag(runFlags);
            var res = RunSevenZip(buildArgs(runFlags), handle, binaryStdout: binaryStdout, progress: progress,
                maxOutputBytes: maxOutputBytes, stdinPassword: transport.Stdin);
            res.TypeArguments = flags;
            return res;
        }

        var result = RunWith(type);
        if (result.Succeeded || result.PasswordFailure) return result;

        DetectedArchiveType? fallbackType = type switch
        {
            null when detectedType is not null => detectedType,
            DetectedArchiveType.Rar when result.CannotOpenAsArchive => DetectedArchiveType.Rar5,
            _ => null
        };
        if (fallbackType is null) return result;

        if (binaryStdout is { CanSeek: true })
        {
            binaryStdout.SetLength(0);
            binaryStdout.Seek(0, SeekOrigin.Begin);
        }

        var fallback = RunWith(fallbackType);
        return fallback.CannotOpenAsArchive && type == DetectedArchiveType.Rar ? result : fallback;
    }

    internal ArchiveProcessResult RunSevenZip(
        List<string> arguments,
        ArchiveTaskHandle handle,
        string? currentDirectory = null,
        Stream? binaryStdout = null,
        ArchiveProgressReporter? progress = null,
        ulong? maxOutputBytes = null,
        string? stdinPassword = null)
    {
        var binary = BinaryPath ?? throw ArchiveEngineException.BinaryNotFound("Bin\\7z.exe");
        var finalArgs = new List<string>(arguments);
        finalArgs.Insert(1, "-sccUTF-8");
        progress?.Start();
        var result = RunProcess(binary, finalArgs, handle, currentDirectory, binaryStdout, progress, maxOutputBytes, stdinPassword);
        return stdinPassword is null ? result : result.WithoutPasswordPrompts();
    }

    internal static ArchiveProcessResult RunProcess(
        string executablePath,
        IReadOnlyList<string> arguments,
        ArchiveTaskHandle handle,
        string? currentDirectory = null,
        Stream? binaryStdout = null,
        ArchiveProgressReporter? progress = null,
        ulong? maxOutputBytes = null,
        string? stdinText = null)
    {
        handle.CheckCancellation();

        var psi = new ProcessStartInfo
        {
            FileName = executablePath,
            WorkingDirectory = string.IsNullOrEmpty(currentDirectory) ? string.Empty : currentDirectory,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = binaryStdout is null ? Encoding.UTF8 : null,
            StandardErrorEncoding = Encoding.UTF8,
            StandardInputEncoding = new UTF8Encoding(false)
        };
        foreach (var arg in arguments)
        {
            psi.ArgumentList.Add(arg);
        }

        using var process = new Process { StartInfo = psi };
        process.Start();
        handle.Attach(process);
        Task? stdinTask = null;
        Task<string>? stderrTask = null;
        try
        {
            stderrTask = Task.Run(() =>
            {
                try { return process.StandardError.ReadToEnd(); }
                catch { return string.Empty; }
            });

            // Secrets travel over stdin (7-Zip's interactive prompt), never the command line that other
            // processes and process-auditing logs can read. Write asynchronously so even large single-line
            // passwords never deadlock on the pipe buffer and fast-exiting 7z.exe never causes broken-pipe crashes.
            if (stdinText is not null)
            {
                var payload = stdinText;
                stdinTask = Task.Run(() =>
                {
                    try
                    {
                        process.StandardInput.Write(payload);
                        process.StandardInput.Flush();
                    }
                    catch (IOException) { }
                    catch (ObjectDisposedException) { }
                    finally
                    {
                        try { process.StandardInput.Close(); } catch { }
                    }
                });
            }
            else
            {
                try { process.StandardInput.Close(); } catch { }
            }

            string stdoutText = string.Empty;
            if (binaryStdout is not null)
            {
                var buffer = new byte[65536];
                ulong totalWritten = 0;
                int bytesRead;
                while ((bytesRead = process.StandardOutput.BaseStream.Read(buffer, 0, buffer.Length)) > 0)
                {
                    handle.CheckCancellation();
                    if (maxOutputBytes is { } cap && (ulong)bytesRead > cap - totalWritten)
                    {
                        try { if (!process.HasExited) process.Kill(entireProcessTree: true); } catch { }
                        var msg = cap == 512UL * 1024 * 1024
                            ? L10n.S("此文件超过 512 MB 的预览大小上限。")
                            : L10n.F("此文件超过 %@ 的预览大小上限。", ByteCountFormatter.Format(cap));
                        throw ArchiveEngineException.UnsupportedOperation(msg);
                    }
                    binaryStdout.Write(buffer, 0, bytesRead);
                    totalWritten += (ulong)bytesRead;
                }
            }
            else if (progress is not null)
            {
                stdoutText = ReadProgressStream(process.StandardOutput.BaseStream, progress);
            }
            else
            {
                stdoutText = process.StandardOutput.ReadToEnd();
            }

            process.WaitForExit();
            var stderrText = stderrTask.GetAwaiter().GetResult();
            handle.CheckCancellation();

            return new ArchiveProcessResult
            {
                ExitCode = process.ExitCode,
                Stdout = stdoutText.Replace("\r\n", "\n"),
                Stderr = stderrText.Replace("\r\n", "\n")
            };
        }
        finally
        {
            try { if (!process.HasExited) process.Kill(entireProcessTree: true); } catch { }
            if (stdinTask is not null)
            {
                try { stdinTask.Wait(500); } catch { }
            }
            if (stderrTask is not null)
            {
                try { stderrTask.Wait(1000); } catch { }
            }
            handle.Detach(process);
        }
    }

    private static string ReadProgressStream(Stream stream, ArchiveProgressReporter progress)
    {
        var captured = new MemoryStream();
        var pending = new MemoryStream();
        var buffer = new byte[4096];
        string? lastProvisionalLine = null;
        int read;
        while ((read = stream.Read(buffer, 0, buffer.Length)) > 0)
        {
            for (int i = 0; i < read; i++)
            {
                byte b = buffer[i];
                if (b is 8 or 10 or 13)
                {
                    if (pending.Length > 0)
                    {
                        var span = pending.GetBuffer().AsSpan(0, (int)pending.Length);
                        var line = Encoding.UTF8.GetString(span);
                        bool consumed = string.Equals(line, lastProvisionalLine, StringComparison.Ordinal) || progress.Consume(line);
                        if (!consumed && !string.IsNullOrWhiteSpace(line))
                        {
                            captured.Write(span);
                            captured.WriteByte(10);
                        }
                        pending.SetLength(0);
                        lastProvisionalLine = null;
                    }
                }
                else
                {
                    pending.WriteByte(b);
                }
            }
            // 7-Zip prints progress updates without a trailing delimiter; emit a provisional update
            // without clearing `pending` so split reads never leak filename fragments into captured output.
            if (pending.Length > 0)
            {
                var span = pending.GetBuffer().AsSpan(0, (int)pending.Length);
                if (span.IndexOf((byte)'%') >= 0)
                {
                    var line = Encoding.UTF8.GetString(span);
                    if (!string.Equals(line, lastProvisionalLine, StringComparison.Ordinal) && progress.Consume(line))
                    {
                        lastProvisionalLine = line;
                    }
                }
            }
        }
        if (pending.Length > 0)
        {
            var span = pending.GetBuffer().AsSpan(0, (int)pending.Length);
            var line = Encoding.UTF8.GetString(span);
            bool consumed = string.Equals(line, lastProvisionalLine, StringComparison.Ordinal) || progress.Consume(line);
            if (!consumed && !string.IsNullOrWhiteSpace(line))
            {
                captured.Write(span);
            }
        }
        return Encoding.UTF8.GetString(captured.ToArray());
    }

    private static void AddCodePage(List<string> switches, CodePageOption codePage)
    {
        if (codePage.SevenZipFlag() is { } flag) switches.Add(flag);
    }


    private static string? MakeListFile(IReadOnlyList<string>? paths)
    {
        if (paths is null || paths.Count == 0) return null;
        foreach (var p in paths)
        {
            if (string.IsNullOrEmpty(p) || p.Contains('\r') || p.Contains('\n') || p.Contains('"'))
            {
                throw ArchiveEngineException.UnsupportedOperation(L10n.S("文件列表不能包含空路径、引号或换行符。"));
            }
        }
        var tempFile = Path.Combine(Path.GetTempPath(), $"pz-list-{Guid.NewGuid():N}.txt");
        var sb = new StringBuilder();
        foreach (var p in paths)
        {
            sb.Append('"').Append(p).Append("\"\n");
        }
        File.WriteAllText(tempFile, sb.ToString(), new UTF8Encoding(encoderShouldEmitUTF8Identifier: false));
        return tempFile;
    }

    internal static string MakeTempDirectory()
    {
        var dir = Path.Combine(Path.GetTempPath(), $"pz-tmp-{Guid.NewGuid():N}");
        Directory.CreateDirectory(dir);
        return dir;
    }

    internal static Task<T> RunAsync<T>(ArchiveTaskHandle? externalHandle, CancellationToken cancellationToken, Func<ArchiveTaskHandle, T> work)
    {
        var handle = externalHandle ?? new ArchiveTaskHandle();
        var reg = cancellationToken.Register(handle.Cancel);
        return Task.Run(() =>
        {
            try
            {
                handle.CheckCancellation();
                return work(handle);
            }
            finally
            {
                reg.Dispose();
            }
        });
    }

    private static readonly HashSet<string> SingleStreamArchiveTypes = new(StringComparer.OrdinalIgnoreCase)
    {
        "bzip2", "xz", "gzip", "lzma", "zstd", "lz4", "brotli", "compress"
    };

    private static string SynthesizeSingleStreamEntryName(string archivePath)
    {
        var filename = Path.GetFileName(archivePath);
        string[] tarAliases = [".tar.bz2", ".tar.xz", ".tar.gz", ".tar.lzma", ".tar.zst", ".tar.lz4", ".tar.br"];
        foreach (var suffix in tarAliases)
        {
            if (filename.EndsWith(suffix, StringComparison.OrdinalIgnoreCase) && filename.Length > suffix.Length)
                return filename[..(filename.Length - (suffix.Length - 4))];
        }
        string[] compoundTar = [".tbz2", ".tbz", ".txz", ".tgz", ".tlz", ".tzst", ".taz"];
        foreach (var suffix in compoundTar)
        {
            if (filename.EndsWith(suffix, StringComparison.OrdinalIgnoreCase) && filename.Length > suffix.Length)
                return filename[..(filename.Length - suffix.Length)] + ".tar";
        }
        string[] singleExts = [".bz2", ".xz", ".gz", ".lzma", ".zst", ".lz4", ".br", ".z"];
        foreach (var suffix in singleExts)
        {
            if (filename.EndsWith(suffix, StringComparison.OrdinalIgnoreCase) && filename.Length > suffix.Length)
                return filename[..(filename.Length - suffix.Length)];
        }
        return filename;
    }

    private static (Dictionary<string, string> Properties, List<ArchiveEntry> Entries, bool IsSplitVolume, bool HasZip64Entry) ParseListing(string output, string archivePath)
    {
        int section = 0; // 0 = preamble, 1 = metadata, 2 = entries
        var properties = new Dictionary<string, string>(StringComparer.Ordinal);
        bool isSplitVolume = false;
        bool hasZip64Entry = false;
        var fields = new Dictionary<string, string>(StringComparer.Ordinal);
        var entries = new List<ArchiveEntry>();
        var seenCounts = new Dictionary<string, int>(StringComparer.Ordinal);
        // 7-Zip reports a shared (solid) block's whole packed size on its first file and leaves the others blank,
        // so no file in such a block has a size of its own. A block holding a single file reports a real one.
        var blockMembers = new List<(int Index, string Block)>();
        var sharedBlocks = new HashSet<string>(StringComparer.Ordinal);
        string? previousDateText = null;
        DateTime? previousDate = null;
        // Multi-line values (archive / entry comments) are printed as a `{ … }` block and may contain
        // separator-looking lines such as `--`, so they are folded into single logical lines first.
        var lines = ListingLines(output);
        HashSet<string>? naturalIds = null;
        HashSet<string> ReadNaturalIds()
        {
            var paths = new HashSet<string>(StringComparer.Ordinal);
            bool afterSep = false;
            foreach (var line in lines)
            {
                if (!afterSep) afterSep = line == "----------";
                else if (line.StartsWith("Path = ", StringComparison.Ordinal))
                    paths.Add(line[7..].Replace('\\', '/').Trim('/'));
            }
            return paths;
        }

        void RecordSplitState()
        {
            if (string.Equals(properties.GetValueOrDefault("Type"), "Split", StringComparison.OrdinalIgnoreCase))
            {
                isSplitVolume = true;
            }
            else if (int.TryParse(properties.GetValueOrDefault("Volumes"), out var volCount) && volCount > 1)
            {
                isSplitVolume = true;
            }
        }

        void FinishEntry()
        {
            if (fields.Count == 0) return;
            if (!fields.TryGetValue("Path", out var path) || string.IsNullOrEmpty(path))
            {
                if (entries.Count == 0 &&
                    properties.TryGetValue("Type", out var archiveType) &&
                    SingleStreamArchiveTypes.Contains(archiveType))
                {
                    path = SynthesizeSingleStreamEntryName(archivePath);
                }
                else
                {
                    fields.Clear();
                    return;
                }
            }
            if (fields.TryGetValue("Characteristics", out var chars) &&
                chars.Contains("Zip64", StringComparison.OrdinalIgnoreCase))
            {
                hasZip64Entry = true;
            }
            var attributes = fields.GetValueOrDefault("Attributes") ?? fields.GetValueOrDefault("Mode");
            bool isDir;
            if (fields.TryGetValue("Folder", out var folderFlag))
            {
                isDir = folderFlag == "+";
            }
            else
            {
                var firstAttr = attributes?.Split(' ', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault();
                isDir = (firstAttr?.StartsWith('D') ?? false) ||
                        (attributes?.StartsWith('d') ?? false) ||
                        path.EndsWith('/') || path.EndsWith('\\');
            }

            var modifiedText = fields.GetValueOrDefault("Modified");
            if (!string.Equals(previousDateText, modifiedText, StringComparison.Ordinal))
            {
                previousDateText = modifiedText;
                previousDate = modifiedText is { Length: >= 19 } &&
                    DateTime.TryParseExact(modifiedText.AsSpan(0, 19), "yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture,
                        DateTimeStyles.None, out var parsed) ? parsed : null;
            }

            var normalized = path.Replace('\\', '/').Trim('/');
            int count = seenCounts.GetValueOrDefault(normalized) + 1;
            string uniqueId = normalized;
            if (count > 1)
            {
                uniqueId = $"{normalized}#{count}";
                // Only archives with duplicates need a second pass to reserve real "#2" names.
                naturalIds ??= ReadNaturalIds();
                while (naturalIds.Contains(uniqueId))
                {
                    count++;
                    uniqueId = $"{normalized}#{count}";
                }
            }
            seenCounts[normalized] = count;

            ulong? size = ulong.TryParse(fields.GetValueOrDefault("Size"), out var listedSize) ? listedSize : null;
            ulong? packedSize = ulong.TryParse(fields.GetValueOrDefault("Packed Size"), out var listedPacked) ? listedPacked : null;
            if (size > uint.MaxValue || packedSize > uint.MaxValue)
            {
                hasZip64Entry = true;
            }
            var crc = fields.GetValueOrDefault("CRC");
            var method = fields.GetValueOrDefault("Method");

            if (fields.GetValueOrDefault("Block") is { Length: > 0 } block)
            {
                blockMembers.Add((entries.Count, block));
                if (packedSize is null && size > 0) sharedBlocks.Add(block);
            }

            entries.Add(new ArchiveEntry(
                path: path,
                isDirectory: isDir,
                size: size,
                packedSize: packedSize,
                modifiedDate: previousDate,
                isEncrypted: fields.GetValueOrDefault("Encrypted") == "+",
                id: uniqueId,
                crc: string.IsNullOrEmpty(crc) ? null : crc,
                method: string.IsNullOrEmpty(method) ? null : method,
                attributes: attributes));

            fields.Clear();
        }

        foreach (var line in lines)
        {
            if (section != 2)
            {
                if (line == "--")
                {
                    RecordSplitState();
                    section = 1;
                    properties.Clear();
                }
                else if (line == "----------")
                {
                    RecordSplitState();
                    section = 2;
                }
                else if (section == 1)
                {
                    var sep = line.IndexOf(" = ", StringComparison.Ordinal);
                    if (sep > 0)
                    {
                        properties[line[..sep]] = line[(sep + 3)..];
                    }
                }
            }
            else if (line.Length == 0)
            {
                FinishEntry();
            }
            else
            {
                var sep = line.IndexOf(" = ", StringComparison.Ordinal);
                if (sep > 0)
                {
                    fields[line[..sep]] = line[(sep + 3)..];
                }
            }
        }
        RecordSplitState();
        FinishEntry();
        foreach (var (index, block) in blockMembers)
        {
            if (sharedBlocks.Contains(block)) entries[index] = entries[index].WithoutPackedSize();
        }
        return (properties, entries, isSplitVolume, hasZip64Entry);
    }

    private static IEnumerable<string> ListingLines(string output)
    {
        // Preserve the exact multiline grammar (including malformed block recovery).
        // In the common case there is no need for either an array or a list of lines.
        if (output.Contains("\n{\n", StringComparison.Ordinal) ||
            output.Contains("\n{\r\n", StringComparison.Ordinal))
        {
            foreach (var line in CoalesceBlockValues(output.Split('\n'))) yield return line;
            yield break;
        }
        int start = 0;
        while (start < output.Length)
        {
            int end = output.IndexOf('\n', start);
            if (end < 0) end = output.Length;
            int stop = end;
            while (stop > start && output[stop - 1] == '\r') stop--;
            yield return output[start..stop];
            start = end + 1;
        }
    }

    /// <summary>
    /// 7-Zip prints multi-line property values as <c>Key = </c> followed by a <c>{</c> … <c>}</c> block.
    /// Folds each block into one logical <c>Key = value</c> line whose value keeps <c>\n</c> separators.
    /// </summary>
    internal static List<string> CoalesceBlockValues(string[] rawLines)
    {
        var result = new List<string>(rawLines.Length);
        for (int i = 0; i < rawLines.Length; i++)
        {
            var line = rawLines[i].TrimEnd('\r');
            if (line.EndsWith(" = ", StringComparison.Ordinal) && i + 1 < rawLines.Length && rawLines[i + 1].TrimEnd('\r') == "{")
            {
                int end = i + 2;
                while (end < rawLines.Length &&
                       !(rawLines[end].TrimEnd('\r') == "}" &&
                         IsBlockTerminator(end + 1 < rawLines.Length ? rawLines[end + 1].TrimEnd('\r') : null)))
                {
                    end++;
                }
                if (end < rawLines.Length)
                {
                    result.Add(line + string.Join('\n', rawLines[(i + 2)..end].Select(l => l.TrimEnd('\r'))));
                    i = end;
                    continue;
                }
            }
            result.Add(line);
        }
        return result;
    }

    private static bool IsBlockTerminator(string? next)
    {
        if (next is null || next.Length == 0 || next == "--" || next == "----------") return true;
        int sep = next.IndexOf(" = ", StringComparison.Ordinal);
        if (sep <= 0 || sep > 48 || !char.IsAsciiLetterUpper(next[0])) return false;
        return next.AsSpan(0, sep).IndexOfAnyExcept("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 -") < 0;
    }

    private static ulong? ParseSummaryNumber(string prefix, string[] lines)
    {
        for (int i = lines.Length - 1; i >= 0; i--)
        {
            var line = lines[i].TrimEnd('\r');
            if (line.StartsWith(prefix, StringComparison.Ordinal) &&
                ulong.TryParse(line[prefix.Length..].Trim(), out var val))
            {
                return val;
            }
        }
        return null;
    }
}
