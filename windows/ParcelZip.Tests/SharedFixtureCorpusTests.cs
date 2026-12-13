using System.Diagnostics;
using System.Security.Cryptography;
using System.Text.Json;
using ParcelZip.Core.Models;
using ParcelZip.Core.Services;
using Xunit;

namespace ParcelZip.Tests;

public sealed class SharedCorpusFixture : IDisposable
{
    public string CorpusDir { get; }
    public JsonElement Fixtures { get; }

    private readonly JsonDocument _manifestDoc;
    private readonly bool _ownsDirectory;

    public SharedCorpusFixture()
    {
        var envDir = Environment.GetEnvironmentVariable("PARCELZIP_CORPUS_DIR");
        if (!string.IsNullOrWhiteSpace(envDir))
        {
            var manifestPath = Path.Combine(envDir, "manifest.json");
            if (!File.Exists(manifestPath))
            {
                throw new InvalidOperationException($"PARCELZIP_CORPUS_DIR is set but missing manifest.json: {manifestPath}");
            }
            CorpusDir = Path.GetFullPath(envDir);
            _ownsDirectory = false;
        }
        else
        {
            var generator = LocateGenerator();
            CorpusDir = Path.Combine(Path.GetTempPath(), $"ParcelZipCorpus_{Guid.NewGuid():N}");
            Directory.CreateDirectory(CorpusDir);
            _ownsDirectory = true;

            try
            {
                RunGenerator(generator, CorpusDir);
            }
            catch
            {
                WindowsPathSanitizer.SafeDeleteDirectory(CorpusDir);
                throw;
            }
        }

        _manifestDoc = JsonDocument.Parse(File.ReadAllText(Path.Combine(CorpusDir, "manifest.json")));
        Fixtures = _manifestDoc.RootElement.GetProperty("fixtures");
    }

    public void Dispose()
    {
        _manifestDoc.Dispose();
        if (_ownsDirectory)
        {
            WindowsPathSanitizer.SafeDeleteDirectory(CorpusDir);
        }
    }

    public string GetFixturePath(JsonElement spec) =>
        Path.Combine(CorpusDir, spec.GetProperty("file").GetString()!);

    private static string LocateGenerator()
    {
        foreach (var start in new[] { AppContext.BaseDirectory, Directory.GetCurrentDirectory() })
        {
            var dir = new DirectoryInfo(start);
            while (dir is not null)
            {
                var candidate = Path.Combine(dir.FullName, "shared", "tools", "generate-test-corpus.py");
                if (File.Exists(candidate))
                {
                    return candidate;
                }
                dir = dir.Parent;
            }
        }
        throw new FileNotFoundException("Could not locate shared/tools/generate-test-corpus.py from test directory.");
    }

    private static string? LocateSevenZip(string generatorPath)
    {
        var baseBin = Path.Combine(AppContext.BaseDirectory, "Bin", "7z.exe");
        if (File.Exists(baseBin)) return baseBin;

        var repoRoot = Directory.GetParent(Path.GetDirectoryName(generatorPath)!)?.Parent?.FullName;
        if (!string.IsNullOrEmpty(repoRoot))
        {
            var winBin = Path.Combine(repoRoot, "windows", "ParcelZip.App", "Bin", "7z.exe");
            if (File.Exists(winBin)) return winBin;
        }
        return null;
    }

    private static void RunGenerator(string generatorPath, string outDir)
    {
        var sevenZip = LocateSevenZip(generatorPath);
        var candidates = new (string FileName, string[] PrefixArgs)[]
        {
            ("python", Array.Empty<string>()),
            ("python3", Array.Empty<string>()),
            ("py", new[] { "-3" }),
        };

        Exception? lastError = null;
        foreach (var (fileName, prefixArgs) in candidates)
        {
            try
            {
                var psi = new ProcessStartInfo
                {
                    FileName = fileName,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    UseShellExecute = false,
                    CreateNoWindow = true,
                };
                foreach (var arg in prefixArgs) psi.ArgumentList.Add(arg);
                psi.ArgumentList.Add(generatorPath);
                psi.ArgumentList.Add("--out");
                psi.ArgumentList.Add(outDir);
                if (!string.IsNullOrEmpty(sevenZip))
                {
                    psi.ArgumentList.Add("--7z");
                    psi.ArgumentList.Add(sevenZip);
                }

                using var proc = Process.Start(psi);
                if (proc is null) continue;
                var stdoutTask = proc.StandardOutput.ReadToEndAsync();
                var stderrTask = proc.StandardError.ReadToEndAsync();
                proc.WaitForExit();
                _ = stdoutTask.GetAwaiter().GetResult();
                var stderr = stderrTask.GetAwaiter().GetResult();
                if (proc.ExitCode == 0 && File.Exists(Path.Combine(outDir, "manifest.json")))
                {
                    return;
                }
                lastError = new InvalidOperationException(
                    $"Corpus generator exited with code {proc.ExitCode} via '{fileName}': {stderr}");
            }
            catch (Exception ex)
            {
                lastError = ex;
            }
        }

        throw new InvalidOperationException(
            "Unable to run shared/tools/generate-test-corpus.py (set PARCELZIP_CORPUS_DIR or install Python 3).",
            lastError);
    }
}

public sealed class SharedFixtureCorpusTests : IClassFixture<SharedCorpusFixture>, IDisposable
{
    private readonly SharedCorpusFixture _corpus;
    private readonly string _workDir;

    public SharedFixtureCorpusTests(SharedCorpusFixture corpus)
    {
        _corpus = corpus;
        _workDir = Path.Combine(Path.GetTempPath(), $"PzSharedCorpus_{Guid.NewGuid():N}");
        Directory.CreateDirectory(_workDir);
    }

    public void Dispose()
    {
        WindowsPathSanitizer.SafeDeleteDirectory(_workDir);
    }

    [Theory]
    [InlineData("harmless_sample")]
    [InlineData("zip64_explicit")]
    public async Task NativeListingMatchesSevenZip(string fixture)
    {
        var path = _corpus.GetFixturePath(_corpus.Fixtures.GetProperty(fixture));
        var engine = SevenZipEngine.Shared;
        var reference = await engine.ListArchiveAsync(path, explicitType: DetectedArchiveType.Zip);
        var native = FastZipExtractor.Shared.TryList(reference.Metadata, new ArchiveTaskHandle());
        Assert.NotNull(native);
        var automatic = await engine.ListArchiveAsync(path);
        Assert.Equal(reference.Metadata, automatic.Metadata);
        // ArchiveEntry.Equals compares IDs only. Include the actual listing data.
        static object Fields(ArchiveEntry e) => new
        {
            e.Id, e.Path, e.NormalizedPath, e.IsDirectory, e.UncompressedSize, e.PackedSize,
            e.ModifiedDate, e.IsEncrypted, e.Crc, e.Method, e.Attributes
        };
        Assert.Equal(reference.Entries.Select(Fields), native.Select(Fields));
        Assert.Equal(reference.Entries.Select(Fields), automatic.Entries.Select(Fields));
    }

    [Fact]
    public async Task HarmlessSample_ListsPreviewsAndExtractsWithExpectedHashes()
    {
        var spec = _corpus.Fixtures.GetProperty("harmless_sample");
        var archivePath = _corpus.GetFixturePath(spec);

        var (meta, entries) = await SevenZipEngine.Shared.ListArchiveAsync(archivePath);
        Assert.Equal("zip", meta.ArchiveType.ToLowerInvariant());
        Assert.NotEmpty(entries);

        var outDir = Path.Combine(_workDir, "harmless_out");
        var usedFast = await FastZipExtractor.Shared.TryExtractAllAsync(
            archivePath, outDir, password: null, codePage: CodePageOption.Auto, skipMacJunk: true,
            expectedBytes: 0, taskHandle: null, onProgress: null, ct: default, listedArchive: meta);
        Assert.True(usedFast);

        VerifyExpectedFiles(outDir, spec.GetProperty("expectedFiles"));

        foreach (var dirElem in spec.GetProperty("emptyDirs").EnumerateArray())
        {
            var rel = dirElem.GetString()!.Replace('/', Path.DirectorySeparatorChar);
            Assert.True(Directory.Exists(Path.Combine(outDir, rel)), $"Expected empty dir missing: {rel}");
        }

        foreach (var junkElem in spec.GetProperty("macJunkEntries").EnumerateArray())
        {
            var rel = junkElem.GetString()!.Replace('/', Path.DirectorySeparatorChar);
            Assert.False(File.Exists(Path.Combine(outDir, rel)), $"macOS junk should have been excluded: {rel}");
        }

        var previewPath = spec.GetProperty("previewEntry").GetString()!;
        var expectedPreviewSha = spec.GetProperty("expectedFiles").GetProperty(previewPath).GetProperty("sha256").GetString()!;
        var previewEntry = Assert.Single(entries, e => e.NormalizedPath == previewPath);
        var previewCache = new PreviewCacheManager(cacheDirectory: Path.Combine(_workDir, "preview-cache"));
        var previewBytes = await previewCache.ReadCachedBytesAsync(
            archivePath, previewEntry, password: null, CodePageOption.Auto, meta.PolyglotDetection?.ArchiveType);
        Assert.Equal(expectedPreviewSha, Sha256Hex(previewBytes));
    }

    [Fact]
    public async Task Zip64ExplicitFixture_DetectsZip64AndExtractsViaFastPath()
    {
        var spec = _corpus.Fixtures.GetProperty("zip64_explicit");
        var archivePath = _corpus.GetFixturePath(spec);

        var det = PolyglotDetector.Detect(archivePath);
        Assert.NotNull(det);
        Assert.Equal(DetectedArchiveType.Zip, det!.ArchiveType);
        Assert.True(det.IsZip64);
        Assert.False(det.IsDisguised);
        Assert.Equal(0UL, det.PayloadOffset);

        var outDir = Path.Combine(_workDir, "zip64_out");
        var usedFast = await FastZipExtractor.Shared.TryExtractAllAsync(
            archivePath, outDir, password: null, codePage: CodePageOption.Auto, skipMacJunk: true,
            expectedBytes: 0, taskHandle: null, onProgress: null, ct: default);
        Assert.True(usedFast);

        VerifyExpectedFiles(outDir, spec.GetProperty("expectedFiles"));

        var integrity = await SevenZipEngine.Shared.TestIntegrityAsync(archivePath);
        Assert.True(integrity.Passed);
    }

    [Fact]
    public async Task DisguisedMp4Zip64Fixture_DetectsPreviewsExtractsAndRepairsCleanly()
    {
        var spec = _corpus.Fixtures.GetProperty("disguised_video_zip64");
        var archivePath = _corpus.GetFixturePath(spec);
        var expectedOffset = spec.GetProperty("payloadOffset").GetUInt64();
        var expectedTrailing = spec.GetProperty("trailingGarbageBytes").GetUInt64();

        var det = PolyglotDetector.QuickDetect(archivePath);
        Assert.NotNull(det);
        Assert.Equal(DetectedArchiveType.Zip, det!.ArchiveType);
        Assert.True(det.IsDisguised);
        Assert.True(det.IsZip64);
        Assert.Equal(expectedOffset, det.PayloadOffset);
        Assert.Equal(expectedTrailing, det.TrailingGarbageBytes);

        var (meta, entries) = await SevenZipEngine.Shared.ListArchiveAsync(archivePath);
        Assert.Equal(expectedOffset, meta.PayloadOffset);

        var previewPath = spec.GetProperty("previewEntry").GetString()!;
        var expectedPreviewSha = spec.GetProperty("expectedFiles").GetProperty(previewPath).GetProperty("sha256").GetString()!;
        var previewEntry = Assert.Single(entries, e => e.NormalizedPath == previewPath);
        var previewCache = new PreviewCacheManager(cacheDirectory: Path.Combine(_workDir, "preview-cache"));
        var previewBytes = await previewCache.ReadCachedBytesAsync(
            archivePath, previewEntry, password: null, CodePageOption.Auto, meta.PolyglotDetection?.ArchiveType);
        Assert.Equal(expectedPreviewSha, Sha256Hex(previewBytes));

        var outDir = Path.Combine(_workDir, "disguised_out");
        var usedFast = await FastZipExtractor.Shared.TryExtractAllAsync(
            archivePath, outDir, password: null, codePage: CodePageOption.Auto, skipMacJunk: true,
            expectedBytes: 0, taskHandle: null, onProgress: null, ct: default, listedArchive: meta);
        Assert.True(usedFast);
        VerifyExpectedFiles(outDir, spec.GetProperty("expectedFiles"));

        var repairedPath = Path.Combine(_workDir, "disguised_repaired.zip");
        var repair = await ArchiveRepairService.Shared.StripDisguiseAndRepairAsync(archivePath, repairedPath);
        Assert.True(repair.Succeeded);
        Assert.Equal(expectedOffset, repair.StrippedPrefixBytes);
        Assert.Equal(expectedTrailing, repair.StrippedTrailingBytes);

        var cleanDet = PolyglotDetector.Detect(repairedPath);
        Assert.NotNull(cleanDet);
        Assert.Equal(0UL, cleanDet!.PayloadOffset);
        Assert.False(cleanDet.IsDisguised);
        Assert.True(cleanDet.IsZip64);

        var integrity = await SevenZipEngine.Shared.TestIntegrityAsync(repairedPath);
        Assert.True(integrity.Passed);
    }

    [Fact]
    public async Task ConflictFixture_HonorsKeepBothSkipAndOverwritePolicies()
    {
        if (!_corpus.Fixtures.TryGetProperty("conflict_sample", out var spec))
        {
            return;
        }

        var archivePath = _corpus.GetFixturePath(spec);
        var rootFolder = spec.GetProperty("singleRootFolder").GetString()!;

        // 1. KeepBoth
        var kbParent = Path.Combine(_workDir, "conflict_keepboth");
        var kbExisting = Path.Combine(kbParent, rootFolder);
        Directory.CreateDirectory(kbExisting);
        File.WriteAllText(Path.Combine(kbExisting, "item.txt"), "existing-keepboth");

        var kbOut = await SmartExtractService.Shared.ExtractAsync(
            archivePath, ExtractMode.Smart, destinationOverrideParent: kbParent,
            conflictPolicy: ExtractConflictPolicy.KeepBoth);
        Assert.Equal(Path.Combine(kbParent, $"{rootFolder} (2)"), kbOut);
        Assert.Equal("existing-keepboth", File.ReadAllText(Path.Combine(kbExisting, "item.txt")));
        Assert.Equal("archive-conflict-payload-v1\n", File.ReadAllText(Path.Combine(kbOut, "item.txt")));

        // 2. Skip
        var skipParent = Path.Combine(_workDir, "conflict_skip");
        var skipExisting = Path.Combine(skipParent, rootFolder);
        Directory.CreateDirectory(skipExisting);
        File.WriteAllText(Path.Combine(skipExisting, "item.txt"), "existing-skip");

        await SmartExtractService.Shared.ExtractAsync(
            archivePath, ExtractMode.Smart, destinationOverrideParent: skipParent,
            conflictPolicy: ExtractConflictPolicy.Skip);
        Assert.Equal("existing-skip", File.ReadAllText(Path.Combine(skipExisting, "item.txt")));

        // 3. Overwrite
        var owParent = Path.Combine(_workDir, "conflict_overwrite");
        var owExisting = Path.Combine(owParent, rootFolder);
        Directory.CreateDirectory(owExisting);
        File.WriteAllText(Path.Combine(owExisting, "item.txt"), "existing-overwrite");

        await SmartExtractService.Shared.ExtractAsync(
            archivePath, ExtractMode.Smart, destinationOverrideParent: owParent,
            conflictPolicy: ExtractConflictPolicy.Overwrite);
        Assert.Equal("archive-conflict-payload-v1\n", File.ReadAllText(Path.Combine(owExisting, "item.txt")));
    }

    [Fact]
    public async Task CancelFixture_CancelsMidExtractionAndLeavesNoPartialFiles()
    {
        if (!_corpus.Fixtures.TryGetProperty("cancel_sample", out var spec))
        {
            return;
        }

        var archivePath = _corpus.GetFixturePath(spec);
        var destination = Path.Combine(_workDir, "cancel_out");
        var handle = new ArchiveTaskHandle();
        bool cancelledMidRun = false;

        var ex = await Assert.ThrowsAsync<ArchiveEngineException>(() =>
            FastZipExtractor.Shared.TryExtractAllAsync(
                archivePath, destination, password: null, codePage: CodePageOption.Auto,
                skipMacJunk: true, expectedBytes: 0, taskHandle: handle,
                onProgress: p =>
                {
                    if (p.FractionCompleted == 0)
                    {
                        Thread.Sleep(60); // advance past 50ms throttle so first chunk emits mid-extraction progress
                    }
                    else if (p.FractionCompleted < 1.0)
                    {
                        cancelledMidRun = true;
                        handle.Cancel();
                    }
                }, ct: default));

        Assert.True(cancelledMidRun);
        Assert.Equal(ArchiveEngineErrorKind.Cancelled, ex.Kind);
        Assert.False(Directory.Exists(destination));
    }

    [Fact]
    public async Task OptionalPasswordFixtures_RejectWrongPasswordAndExtractWithValidPassword()
    {
        if (!_corpus.Fixtures.TryGetProperty("password_fixtures", out var pwMap))
        {
            return;
        }

        foreach (var prop in pwMap.EnumerateObject())
        {
            var spec = prop.Value;
            var archivePath = _corpus.GetFixturePath(spec);
            var password = spec.GetProperty("password").GetString()!;
            var archiveType = spec.GetProperty("archiveType").GetString()!;
            var expectedFiles = spec.GetProperty("expectedFiles");
            var outDir = Path.Combine(_workDir, $"pw_{prop.Name}");

            if (string.Equals(archiveType, "zip", StringComparison.OrdinalIgnoreCase))
            {
                Assert.Equal(
                    FastZipVerifyResult.PasswordRequired,
                    await FastZipExtractor.Shared.TryVerifyPasswordAsync(archivePath, null, CodePageOption.Auto, true, default));
                Assert.Equal(
                    FastZipVerifyResult.WrongPassword,
                    await FastZipExtractor.Shared.TryVerifyPasswordAsync(archivePath, "definitely-wrong-password", CodePageOption.Auto, true, default));
                Assert.Equal(
                    FastZipVerifyResult.Verified,
                    await FastZipExtractor.Shared.TryVerifyPasswordAsync(archivePath, password, CodePageOption.Auto, true, default));

                var usedFast = await FastZipExtractor.Shared.TryExtractAllAsync(
                    archivePath, outDir, password: password, codePage: CodePageOption.Auto,
                    skipMacJunk: true, expectedBytes: 0, taskHandle: null, onProgress: null, ct: default);
                Assert.True(usedFast);
                VerifyExpectedFiles(outDir, expectedFiles);
            }
            else
            {
                var err = await Assert.ThrowsAsync<ArchiveEngineException>(() =>
                    SevenZipEngine.Shared.ListArchiveAsync(archivePath, password: null));
                Assert.True(
                    err.Kind is ArchiveEngineErrorKind.PasswordRequired or ArchiveEngineErrorKind.WrongPassword,
                    $"Unexpected error kind for {prop.Name}: {err.Kind}");

                await SmartExtractService.Shared.ExtractAsync(
                    archivePath, ExtractMode.Here, destinationOverrideParent: outDir, password: password);
                VerifyExpectedFiles(outDir, expectedFiles);
            }
        }
    }

    private static void VerifyExpectedFiles(string rootDir, JsonElement expectedFiles)
    {
        foreach (var item in expectedFiles.EnumerateObject())
        {
            var relPath = item.Name.Replace('/', Path.DirectorySeparatorChar);
            var fullPath = Path.Combine(rootDir, relPath);
            Assert.True(File.Exists(fullPath), $"Expected extracted file missing: {item.Name}");

            var bytes = File.ReadAllBytes(fullPath);
            if (item.Value.TryGetProperty("size", out var sizeElem))
            {
                Assert.Equal(sizeElem.GetInt32(), bytes.Length);
            }
            if (item.Value.TryGetProperty("sha256", out var shaElem))
            {
                Assert.Equal(shaElem.GetString(), Sha256Hex(bytes));
            }
        }
    }

    private static string Sha256Hex(byte[] data) =>
        Convert.ToHexString(SHA256.HashData(data)).ToLowerInvariant();
}
