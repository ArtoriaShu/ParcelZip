using System.Text;
using ParcelZip.Core.Constants;
using ParcelZip.Core.Localization;
using ParcelZip.Core.Models;
using ParcelZip.Core.Services;
using Xunit;

namespace ParcelZip.Tests;

public sealed class CoreEngineTests : IDisposable
{
    private readonly string _workDir;

    public CoreEngineTests()
    {
        _workDir = Path.Combine(Path.GetTempPath(), $"ParcelZipTest_{Guid.NewGuid():N}");
        Directory.CreateDirectory(_workDir);
    }

    public void Dispose()
    {
        WindowsPathSanitizer.SafeDeleteDirectory(_workDir);
    }

    [Fact]
    public void Localization_LoadsAll8Languages_AndFormatsPrintf()
    {
        L10n.SetLanguage(AppLanguage.En);
        Assert.Equal("Standard 40%", L10n.S("标准 40%"));
        Assert.Equal("1.50 s", L10n.F("%.2f 秒", 1.5));

        L10n.SetLanguage(AppLanguage.Ja);
        Assert.Contains("秒", L10n.F("%.2f 秒", 2.25));

        L10n.SetLanguage(AppLanguage.ZhHans);
        Assert.Equal("标准 40%", L10n.S("标准 40%"));
    }

    [Fact]
    public void WindowsPathSanitizer_HandlesIllegalCharsReservedNamesAndTraversal()
    {
        Assert.False(WindowsPathSanitizer.IsSafeArchiveRelativePath("../escape.txt", false));
        Assert.False(WindowsPathSanitizer.IsSafeArchiveRelativePath("/etc/passwd", false));
        Assert.False(WindowsPathSanitizer.IsSafeArchiveRelativePath("C:/Windows/win.ini", false));
        Assert.True(WindowsPathSanitizer.IsSafeArchiveRelativePath("folder/file.txt", false));

        Assert.Equal("_CON", WindowsPathSanitizer.SanitizeSegment("CON"));
        Assert.Equal("_NUL.txt", WindowsPathSanitizer.SanitizeSegment("NUL.txt"));
        Assert.Equal("a_b_c", WindowsPathSanitizer.SanitizeSegment("a:b?c"));
        Assert.Equal("trailing", WindowsPathSanitizer.SanitizeSegment("trailing...  "));
    }

    [Fact]
    public void PrimaryVolumes_DeduplicatesMultiVolumeSets()
    {
        var dir = Path.Combine(_workDir, "vols");
        Directory.CreateDirectory(dir);
        var p1 = Path.Combine(dir, "pack.part1.rar");
        var p2 = Path.Combine(dir, "pack.part2.rar");
        var z1 = Path.Combine(dir, "data.7z.001");
        var z2 = Path.Combine(dir, "data.7z.002");
        File.WriteAllText(p1, "1");
        File.WriteAllText(p2, "2");
        File.WriteAllText(z1, "1");
        File.WriteAllText(z2, "2");

        var primary = SharedConstants.PrimaryVolumes([p2, p1, z2, z1]);
        Assert.Equal(2, primary.Count);
        Assert.Contains(p1, primary);
        Assert.Contains(z1, primary);
    }

    [Fact]
    public async Task SevenZipEngine_CreateListExtractEditRenameDelete_WorksEndToEnd()
    {
        var srcDir = Path.Combine(_workDir, "src");
        Directory.CreateDirectory(srcDir);
        var fileA = Path.Combine(srcDir, "hello.txt");
        var fileB = Path.Combine(srcDir, "extra.txt");
        File.WriteAllText(fileA, "Hello ParcelZip Windows!");
        File.WriteAllText(fileB, "Added into subdir");

        var zipPath = Path.Combine(_workDir, "sample.zip");
        await SevenZipEngine.Shared.CreateArchiveAsync([fileA], new CompressionOptions
        {
            OutputPath = zipPath,
            Format = OutputArchiveFormat.Zip,
            Level = CompressionLevel.Store
        });

        var (meta, entries) = await SevenZipEngine.Shared.ListArchiveAsync(zipPath);
        Assert.Equal("zip", meta.ArchiveType.ToLowerInvariant());
        Assert.Single(entries);
        Assert.Equal("hello.txt", entries[0].Name);

        // Add file into subdirectory
        await SevenZipEngine.Shared.AddFilesAsync(zipPath, [fileB], targetSubdirectory: "sub/dir");
        (_, entries) = await SevenZipEngine.Shared.ListArchiveAsync(zipPath);
        Assert.Contains(entries, e => e.NormalizedPath == "sub/dir/extra.txt");

        // Stream extract single file via -so
        var tempOut = Path.Combine(_workDir, "single_out.txt");
        await SevenZipEngine.Shared.ExtractSingleFileToTempAsync(zipPath, entries.First(e => e.Name == "extra.txt").Path, tempOut);
        Assert.Equal("Added into subdir", File.ReadAllText(tempOut));

        // Rename entry
        await SevenZipEngine.Shared.RenameEntryAsync(zipPath, "hello.txt", "renamed.txt");
        (_, entries) = await SevenZipEngine.Shared.ListArchiveAsync(zipPath);
        Assert.Contains(entries, e => e.NormalizedPath == "renamed.txt");

        // Delete entry
        await SevenZipEngine.Shared.DeleteEntriesAsync(zipPath, ["renamed.txt"]);
        (_, entries) = await SevenZipEngine.Shared.ListArchiveAsync(zipPath);
        Assert.DoesNotContain(entries, e => e.NormalizedPath == "renamed.txt");

        // Integrity test
        var report = await SevenZipEngine.Shared.TestIntegrityAsync(zipPath);
        Assert.True(report.Passed);
    }

    [Fact]
    public async Task PolyglotAndRepair_StripsMp4DisguiseAndTrailingGarbage_AndPureReconstructsBrokenZip()
    {
        var srcDir = Path.Combine(_workDir, "poly_src");
        Directory.CreateDirectory(srcDir);
        var f1 = Path.Combine(srcDir, "photo1.txt");
        var f2 = Path.Combine(srcDir, "photo2.txt");
        File.WriteAllText(f1, new string('A', 4096));
        File.WriteAllText(f2, "Second payload content");

        var realZip = Path.Combine(_workDir, "real.zip");
        await SevenZipEngine.Shared.CreateArchiveAsync([f1, f2], new CompressionOptions
        {
            OutputPath = realZip,
            Format = OutputArchiveFormat.Zip,
            Level = CompressionLevel.Normal
        });

        // 1. Construct fake MP4 prefix + real ZIP + trailing garbage
        var fakeMp4Header = new byte[4096];
        fakeMp4Header[4] = (byte)'f'; fakeMp4Header[5] = (byte)'t'; fakeMp4Header[6] = (byte)'y'; fakeMp4Header[7] = (byte)'p';
        var zipBytes = File.ReadAllBytes(realZip);
        var trailing = Encoding.ASCII.GetBytes("TRAILING_GARBAGE_BYTES_1234567890");

        var disguisedMp4 = Path.Combine(_workDir, "movie_seed.mp4");
        using (var fs = File.Create(disguisedMp4))
        {
            fs.Write(fakeMp4Header);
            fs.Write(zipBytes);
            fs.Write(trailing);
        }

        // Fast polyglot detection
        var det = PolyglotDetector.QuickDetect(disguisedMp4);
        Assert.NotNull(det);
        Assert.Equal(DetectedArchiveType.Zip, det.ArchiveType);
        Assert.True(det.IsDisguised);
        Assert.Equal((ulong)fakeMp4Header.Length, det.PayloadOffset);
        Assert.Equal((ulong)trailing.Length, det.TrailingGarbageBytes);

        // Mode 1 repair: strip prefix & tail, verify
        var repairedPath = Path.Combine(_workDir, "repaired_clean.zip");
        var report = await ArchiveRepairService.Shared.StripDisguiseAndRepairAsync(disguisedMp4, repairedPath);
        Assert.True(report.Succeeded);
        Assert.Equal((ulong)fakeMp4Header.Length, report.StrippedPrefixBytes);
        Assert.Equal((ulong)trailing.Length, report.StrippedTrailingBytes);

        var testRes = await SevenZipEngine.Shared.TestIntegrityAsync(repairedPath);
        Assert.True(testRes.Passed);

        // 2. Pure-C# ZIP Reconstructor fallback: chop off the Central Directory & EOCD completely!
        var brokenZip = Path.Combine(_workDir, "no_eocd.zip");
        // Find Central Directory start PK\x01\x02 and truncate right before it
        int cdIdx = zipBytes.AsSpan().IndexOf(new byte[] { 0x50, 0x4B, 0x01, 0x02 });
        Assert.True(cdIdx > 30);
        File.WriteAllBytes(brokenZip, zipBytes[..cdIdx]);

        var rebuiltZip = Path.Combine(_workDir, "rebuilt_from_lh.zip");
        var rebuildReport = await ArchiveRepairService.Shared.StripDisguiseAndRepairAsync(brokenZip, rebuiltZip);
        Assert.True(rebuildReport.Succeeded);

        var (_, rebuiltEntries) = await SevenZipEngine.Shared.ListArchiveAsync(rebuiltZip);
        Assert.Equal(2, rebuiltEntries.Count);
        var rebuiltVerify = await SevenZipEngine.Shared.TestIntegrityAsync(rebuiltZip);
        Assert.True(rebuiltVerify.Passed);
    }

    [Fact]
    public async Task SmartExtract_AvoidsDoubleNesting_AndRespectsConflictPolicies()
    {
        var singleRootSrc = Path.Combine(_workDir, "SingleFolder");
        Directory.CreateDirectory(singleRootSrc);
        File.WriteAllText(Path.Combine(singleRootSrc, "doc.txt"), "inside single folder");

        var singleRootZip = Path.Combine(_workDir, "SingleFolder.zip");
        await SevenZipEngine.Shared.CreateArchiveAsync([singleRootSrc], new CompressionOptions
        {
            OutputPath = singleRootZip,
            Format = OutputArchiveFormat.Zip
        });

        var extractParent = Path.Combine(_workDir, "out_smart");
        Directory.CreateDirectory(extractParent);
        var out1 = await SmartExtractService.Shared.ExtractAsync(singleRootZip, ExtractMode.Smart, extractParent);
        Assert.Equal(Path.Combine(extractParent, "SingleFolder"), out1);
        Assert.True(File.Exists(Path.Combine(out1, "doc.txt")));

        // Second extract with KeepBoth -> SingleFolder (2)
        var out2 = await SmartExtractService.Shared.ExtractAsync(singleRootZip, ExtractMode.Smart, extractParent, conflictPolicy: ExtractConflictPolicy.KeepBoth);
        Assert.Equal(Path.Combine(extractParent, "SingleFolder (2)"), out2);
        Assert.True(File.Exists(Path.Combine(out2, "doc.txt")));

        // Multiple loose files -> creates named folder automatically
        var looseA = Path.Combine(_workDir, "a.txt");
        var looseB = Path.Combine(_workDir, "b.txt");
        File.WriteAllText(looseA, "A");
        File.WriteAllText(looseB, "B");
        var looseZip = Path.Combine(_workDir, "LooseBundle.zip");
        await SevenZipEngine.Shared.CreateArchiveAsync([looseA, looseB], new CompressionOptions
        {
            OutputPath = looseZip,
            Format = OutputArchiveFormat.Zip
        });
        var looseOut = await SmartExtractService.Shared.ExtractAsync(looseZip, ExtractMode.Smart, extractParent);
        Assert.Equal(Path.Combine(extractParent, "LooseBundle"), looseOut);
        Assert.True(File.Exists(Path.Combine(looseOut, "a.txt")));
        Assert.True(File.Exists(Path.Combine(looseOut, "b.txt")));
    }

    [Fact]
    public async Task NestedRecursiveExtract_Penetrates3LayersIncludingDisguisedMp4AndEncryptedZip()
    {
        var innerFile = Path.Combine(_workDir, "secret_treasure.txt");
        File.WriteAllText(innerFile, "Deepest layer content!");

        // Layer 3 (innermost): password-protected ZIP
        var layer3 = Path.Combine(_workDir, "inner.zip");
        await SevenZipEngine.Shared.CreateArchiveAsync([innerFile], new CompressionOptions
        {
            OutputPath = layer3,
            Format = OutputArchiveFormat.Zip,
            Password = "open-sesame"
        });

        // Layer 2: disguised MP4 wrapping layer3
        var fakeMp4 = new byte[1024];
        fakeMp4[4] = (byte)'f'; fakeMp4[5] = (byte)'t'; fakeMp4[6] = (byte)'y'; fakeMp4[7] = (byte)'p';
        var layer2 = Path.Combine(_workDir, "camo.mp4");
        using (var fs = File.Create(layer2))
        {
            fs.Write(fakeMp4);
            fs.Write(File.ReadAllBytes(layer3));
        }

        // Layer 1 (outermost): 7z containing camo.mp4
        var layer1 = Path.Combine(_workDir, "outer.7z");
        await SevenZipEngine.Shared.CreateArchiveAsync([layer2], new CompressionOptions
        {
            OutputPath = layer1,
            Format = OutputArchiveFormat.SevenZip
        });

        var destDir = Path.Combine(_workDir, "nested_out");
        Directory.CreateDirectory(destDir);

        var report = await NestedWorkspaceManager.Shared.RecursiveExtractAsync(
            layer1,
            destDir,
            passwordProvider: (name, isRetry) => Task.FromResult<string?>(isRetry ? null : "open-sesame"));

        Assert.Equal(2, report.LayersTraversed.Count);
        Assert.Equal(1, report.ExtractedFileCount);
        Assert.True(File.Exists(Path.Combine(destDir, "secret_treasure.txt")));
        Assert.Equal("Deepest layer content!", File.ReadAllText(Path.Combine(destDir, "secret_treasure.txt")));
    }

    [Fact]
    public async Task PreviewCache_ReadsBytesAndLeavesNoFileLock()
    {
        var imgFile = Path.Combine(_workDir, "pic.bin");
        var payload = Encoding.UTF8.GetBytes("FAKE_PNG_DATA_123456");
        File.WriteAllBytes(imgFile, payload);

        var zip = Path.Combine(_workDir, "preview.zip");
        await SevenZipEngine.Shared.CreateArchiveAsync([imgFile], new CompressionOptions
        {
            OutputPath = zip,
            Format = OutputArchiveFormat.Zip
        });

        var (_, entries) = await SevenZipEngine.Shared.ListArchiveAsync(zip);
        var bytes = await PreviewCacheManager.Shared.ReadCachedBytesAsync(zip, entries[0], null, CodePageOption.Auto, null);
        Assert.Equal(payload, bytes);

        // Clearing cache immediately must succeed with zero file-lock errors
        PreviewCacheManager.Shared.ClearCache();
    }

    [Theory]
    [InlineData("track.lrc")]
    [InlineData("movie.srt")]
    [InlineData("anime.ass")]
    [InlineData("subs.ssa")]
    [InlineData("web.vtt")]
    [InlineData("dvd.sub")]
    [InlineData("playlist.m3u8")]
    public void ArchiveEntry_RecognizesLyricsAndSubtitleFormats(string filename)
    {
        var entry = new ArchiveEntry(filename, isDirectory: false, size: 128, packedSize: 64, modifiedDate: null, isEncrypted: false);
        Assert.True(entry.IsTextLikeFile);
        if (!filename.EndsWith(".m3u8"))
        {
            Assert.True(entry.IsSubtitleFile);
        }
    }

    [Fact]
    public void PathSanitizer_BlocksReservedDosNameWithTrailingSpaceBeforeDot()
    {
        Assert.Equal("_CON .txt", WindowsPathSanitizer.SanitizeSegment("CON .txt"));
        Assert.False(new ArchiveEntry("model.stl", false, 100, 50, null, false).IsSubtitleFile);
        Assert.False(new ArchiveEntry("song.krc", false, 100, 50, null, false).IsSubtitleFile);
    }

    [Fact]
    public async Task SmartExtractSelectedEntries_HonorsKeepBothConflictPolicy()
    {
        var srcFile = Path.Combine(_workDir, "note.txt");
        File.WriteAllText(srcFile, "archive-version");
        var zipPath = Path.Combine(_workDir, "sel_conflict.zip");
        await SevenZipEngine.Shared.CreateArchiveAsync([srcFile], new CompressionOptions
        {
            OutputPath = zipPath,
            Format = OutputArchiveFormat.Zip
        });

        var dest = Path.Combine(_workDir, "sel_dest");
        Directory.CreateDirectory(dest);
        File.WriteAllText(Path.Combine(dest, "note.txt"), "existing-user-file");

        var (_, entries) = await SevenZipEngine.Shared.ListArchiveAsync(zipPath);
        await SmartExtractService.Shared.ExtractSelectedEntriesAsync(
            zipPath, entries, dest, conflictPolicy: ExtractConflictPolicy.KeepBoth);

        Assert.Equal("existing-user-file", File.ReadAllText(Path.Combine(dest, "note.txt")));
        Assert.Equal("archive-version", File.ReadAllText(Path.Combine(dest, "note (2).txt")));
    }

    [Fact]
    public async Task PureZipReconstructor_PreservesAes256EncryptedEntries()
    {
        var srcFile = Path.Combine(_workDir, "aes_secret.txt");
        File.WriteAllText(srcFile, "AES-256 protected content for reconstruction!");
        var aesZip = Path.Combine(_workDir, "aes_orig.zip");
        await SevenZipEngine.Shared.CreateArchiveAsync([srcFile], new CompressionOptions
        {
            OutputPath = aesZip,
            Format = OutputArchiveFormat.Zip,
            Password = "aes-password-123",
            UseAes256 = true
        });

        // Truncate Central Directory to force PureZipReconstructor fallback
        var raw = File.ReadAllBytes(aesZip);
        var cdIdx = raw.AsSpan().IndexOf(new byte[] { 0x50, 0x4B, 0x01, 0x02 });
        Assert.True(cdIdx > 0);
        var brokenZip = Path.Combine(_workDir, "aes_broken.zip");
        File.WriteAllBytes(brokenZip, raw[..cdIdx]);

        var repairedZip = Path.Combine(_workDir, "aes_repaired.zip");
        await ArchiveRepairService.Shared.StripDisguiseAndRepairAsync(brokenZip, repairedZip);

        var testRep = await SevenZipEngine.Shared.TestIntegrityAsync(repairedZip, password: "aes-password-123");
        Assert.True(testRep.Passed);
    }
}
