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

    [Theory]
    [InlineData(ExtractModeKind.Smart, "root")]
    [InlineData(ExtractModeKind.Here, "")]
    [InlineData(ExtractModeKind.ToNamedFolder, "multi")]
    [InlineData(ExtractModeKind.ToCustom, "chosen")]
    public async Task DestinationModesPreservePathsAndBytes(ExtractModeKind kind, string prefix)
    {
        var single = kind == ExtractModeKind.Smart;
        var archive = Path.Combine(_workDir, single ? "single.zip" : "multi.zip");
        var files = new Dictionary<string, string> { [single ? "root/a.txt" : "a.txt"] = "alpha" };
        if (!single) files["sub/b.txt"] = "beta";
        using (var zip = System.IO.Compression.ZipFile.Open(archive, System.IO.Compression.ZipArchiveMode.Create))
        {
            foreach (var (name, value) in files)
            {
                using var stream = zip.CreateEntry(name).Open();
                stream.Write(Encoding.UTF8.GetBytes(value));
            }
        }
        var before = File.ReadAllBytes(archive);
        var parent = Directory.CreateDirectory(Path.Combine(_workDir, "output")).FullName;
        var mode = kind == ExtractModeKind.ToCustom
            ? ExtractMode.ToCustom(Directory.CreateDirectory(Path.Combine(parent, prefix)).FullName)
            : new ExtractMode(kind);
        await SmartExtractService.Shared.ExtractAsync(archive, mode, parent);
        Assert.Equal(files.Count, Directory.GetFiles(parent, "*", SearchOption.AllDirectories).Length);
        foreach (var (name, value) in files)
        {
            var path = Path.Combine(parent, prefix, single ? "a.txt" : name);
            Assert.Equal(Encoding.UTF8.GetBytes(value), File.ReadAllBytes(path));
        }
        Assert.Equal(before, File.ReadAllBytes(archive));
    }

    [Fact]
    public void Localization_LoadsAll8Languages_AndFormatsPrintf()
    {
        var previous = L10n.CurrentLanguage;
        try
        {
            L10n.SetLanguage(AppLanguage.En);
            Assert.Equal("Standard 40%", L10n.S("标准 40%"));
            Assert.Equal("1.50 s", L10n.F("%.2f 秒", 1.5));

            L10n.SetLanguage(AppLanguage.Ja);
            Assert.Contains("秒", L10n.F("%.2f 秒", 2.25));

            L10n.SetLanguage(AppLanguage.ZhHans);
            Assert.Equal("标准 40%", L10n.S("标准 40%"));
        }
        finally
        {
            L10n.SetLanguage(previous);
        }
    }

    [Fact]
    public void WindowsPathSanitizer_HandlesIllegalCharsReservedNamesAndTraversal()
    {
        Assert.False(WindowsPathSanitizer.IsSafeArchiveRelativePath("../escape.txt", false));
        Assert.False(WindowsPathSanitizer.IsSafeArchiveRelativePath(".. /escape.txt", false));
        Assert.False(WindowsPathSanitizer.IsSafeArchiveRelativePath("a/.. /b.txt", false));
        Assert.False(WindowsPathSanitizer.IsSafeArchiveRelativePath(".../escape.txt", false));
        Assert.False(WindowsPathSanitizer.IsSafeArchiveRelativePath("/etc/passwd", false));
        Assert.False(WindowsPathSanitizer.IsSafeArchiveRelativePath("C:/Windows/win.ini", false));
        Assert.True(WindowsPathSanitizer.IsSafeArchiveRelativePath("folder/file.txt", false));

        Assert.Equal("_CON", WindowsPathSanitizer.SanitizeSegment("CON"));
        Assert.Equal("_NUL.txt", WindowsPathSanitizer.SanitizeSegment("NUL.txt"));
        Assert.Equal("_COM\u00B9", WindowsPathSanitizer.SanitizeSegment("COM\u00B9"));
        Assert.Equal("_LPT\u00B2.log", WindowsPathSanitizer.SanitizeSegment("LPT\u00B2.log"));
        Assert.Equal("a_b_c", WindowsPathSanitizer.SanitizeSegment("a:b?c"));
        Assert.Equal("trailing", WindowsPathSanitizer.SanitizeSegment("trailing...  "));
    }

    [Fact]
    public void SafeDeleteDirectory_DoesNotFollowDirectorySymlinks()
    {
        var outsideDir = Path.Combine(_workDir, "outside-target");
        Directory.CreateDirectory(outsideDir);
        var outsideFile = Path.Combine(outsideDir, "precious.txt");
        File.WriteAllText(outsideFile, "do-not-delete");

        var stagingDir = Path.Combine(_workDir, "staging-with-link");
        Directory.CreateDirectory(stagingDir);
        var linkPath = Path.Combine(stagingDir, "escape-link");
        try
        {
            Directory.CreateSymbolicLink(linkPath, outsideDir);
        }
        catch (UnauthorizedAccessException)
        {
            // Non-elevated Windows without Developer Mode may disallow symlink creation
            return;
        }
        catch (IOException)
        {
            return;
        }

        WindowsPathSanitizer.SafeDeleteDirectory(stagingDir);

        Assert.False(Directory.Exists(stagingDir));
        Assert.True(File.Exists(outsideFile));
        Assert.Equal("do-not-delete", File.ReadAllText(outsideFile));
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
    public async Task PolyglotZip_OpensMp4WithPrefixBeyondDefaultScanWindow()
    {
        var source = Path.Combine(_workDir, "large-prefix.txt");
        const string content = "ZIP payload after a large video prefix";
        File.WriteAllText(source, content);
        var zip = Path.Combine(_workDir, "large-prefix.zip");
        var engine = SevenZipEngine.Shared;
        await engine.CreateArchiveAsync([source], new CompressionOptions
        {
            OutputPath = zip,
            Format = OutputArchiveFormat.Zip
        });

        var mp4 = Path.Combine(_workDir, "long-video-seed.mp4");
        const int offset = 16 * 1024 * 1024;
        using (var output = File.Create(mp4))
        {
            output.Write([0, 0, 0, 16, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6f, 0x6d, 0, 0, 0, 0]);
            output.Position = offset;
            output.Write(File.ReadAllBytes(zip));
        }

        Assert.Equal((ulong)offset, PolyglotDetector.QuickDetect(mp4)?.PayloadOffset);
        var (metadata, entries) = await engine.ListArchiveAsync(mp4);
        Assert.Equal((ulong)offset, metadata.PayloadOffset);
        var entry = Assert.Single(entries);
        Assert.True((await engine.TestIntegrityAsync(mp4, explicitType: DetectedArchiveType.Zip)).Passed);
        var preview = Path.Combine(_workDir, "large-prefix-preview.txt");
        await engine.ExtractSingleFileToTempAsync(mp4, entry.Path, preview, explicitType: DetectedArchiveType.Zip);
        Assert.Equal(content, File.ReadAllText(preview));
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
            passwordProvider: async (_, _, verify) =>
            {
                await verify("open-sesame", default);
                return "open-sesame";
            });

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
        var previewCache = new PreviewCacheManager(cacheDirectory: Path.Combine(_workDir, "preview-cache"));
        var bytes = await previewCache.ReadCachedBytesAsync(zip, entries[0], null, CodePageOption.Auto, null);
        Assert.Equal(payload, bytes);

        // Clearing cache immediately must succeed with zero file-lock errors
        previewCache.ClearCache();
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

    [Fact]
    public async Task CreateArchive_TarBz2_SucceedsAndValidates()
    {
        var f = Path.Combine(_workDir, "sample.txt");
        File.WriteAllText(f, "Tar.bz2 cross-platform parity test");
        var outArchive = Path.Combine(_workDir, "bundle.tar.bz2");
        var created = await SevenZipEngine.Shared.CreateArchiveAsync([f], new CompressionOptions
        {
            OutputPath = outArchive,
            Format = OutputArchiveFormat.TarBz2,
            Level = CompressionLevel.Fast
        });
        Assert.True(File.Exists(created));
        var rep = await SevenZipEngine.Shared.TestIntegrityAsync(created);
        Assert.True(rep.Passed);
    }

    [Fact]
    public void PreviewImageTranscoder_DecodesTgaPpmAndHexDump()
    {
        // 2x2 uncompressed 24-bit top-origin TGA
        var tgaPath = Path.Combine(_workDir, "tiny.tga");
        var tga = new byte[18 + 2 * 2 * 3];
        tga[2] = 2;  // uncompressed RGB
        tga[12] = 2; // width = 2
        tga[14] = 2; // height = 2
        tga[16] = 24;
        tga[17] = 0x20; // top-origin
        tga[18] = 255; tga[19] = 0; tga[20] = 0;
        File.WriteAllBytes(tgaPath, tga);

        var tgaRes = PreviewImageTranscoder.PrepareForWebPreview(tgaPath, "tga");
        Assert.True(tgaRes.Supported);
        Assert.True(tgaRes.IsTranscoded);
        Assert.Equal(2, tgaRes.Width);
        Assert.Equal(2, tgaRes.Height);
        Assert.True(File.Exists(tgaRes.DisplayFilePath));

        // 2x1 ASCII PPM (P3)
        var ppmPath = Path.Combine(_workDir, "tiny.ppm");
        File.WriteAllText(ppmPath, "P3\n2 1\n255\n255 0 0  0 255 0\n");
        var ppmRes = PreviewImageTranscoder.PrepareForWebPreview(ppmPath, "ppm");
        Assert.True(ppmRes.Supported);
        Assert.Equal(2, ppmRes.Width);
        Assert.Equal(1, ppmRes.Height);

        // Hex dump & signature detection
        var (hex, sig) = PreviewImageTranscoder.BuildHexPreview(new byte[] { 0x4D, 0x5A, 0x90, 0x00, 0x41, 0x42 }, 6);
        Assert.Contains("Windows PE", sig);
        Assert.Contains("4D 5A 90 00", hex);
        Assert.Contains("AB", hex);
    }

    [Fact]
    public void OfficeDocumentPreviewer_RendersDocxXlsxPptxAndRtf()
    {
        // Minimal DOCX
        var docxPath = Path.Combine(_workDir, "test.docx");
        using (var zip = System.IO.Compression.ZipFile.Open(docxPath, System.IO.Compression.ZipArchiveMode.Create))
        {
            var e = zip.CreateEntry("word/document.xml");
            using var sw = new StreamWriter(e.Open());
            sw.Write("""<?xml version="1.0"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>Hello ParcelZip DOCX</w:t></w:r></w:p></w:body></w:document>""");
        }
        var docxRes = OfficeDocumentPreviewer.RenderDocument(docxPath, "docx");
        Assert.True(docxRes.Supported);
        Assert.Contains("Hello ParcelZip DOCX", docxRes.RenderedHtml);

        // Minimal XLSX
        var xlsxPath = Path.Combine(_workDir, "test.xlsx");
        using (var zip = System.IO.Compression.ZipFile.Open(xlsxPath, System.IO.Compression.ZipArchiveMode.Create))
        {
            var e = zip.CreateEntry("xl/worksheets/sheet1.xml");
            using var sw = new StreamWriter(e.Open());
            sw.Write("""<?xml version="1.0"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>Header1</t></is></c><c r="B1"><v>42</v></c></row></sheetData></worksheet>""");
        }
        var xlsxRes = OfficeDocumentPreviewer.RenderDocument(xlsxPath, "xlsx");
        Assert.True(xlsxRes.Supported);
        Assert.Contains("Header1", xlsxRes.RenderedHtml);
        Assert.Contains("42", xlsxRes.RenderedHtml);

        // Minimal RTF
        var rtfPath = Path.Combine(_workDir, "note.rtf");
        File.WriteAllText(rtfPath, @"{\rtf1\ansi{\fonttbl\f0 Arial;}Hello \b ParcelZip\b0\par Second Line}");
        var rtfRes = OfficeDocumentPreviewer.RenderDocument(rtfPath, "rtf");
        Assert.True(rtfRes.Supported);
        Assert.Contains("Hello ParcelZip", rtfRes.PlainText);
        Assert.Contains("Second Line", rtfRes.PlainText);
    }

    [Fact]
    public void DoubleClickArchiveAction_AndCliDirectOpenParsing_DistinguishDoubleClickFromContextMenu()
    {
        // Enum wire round-trip & default fallback
        Assert.Equal(DoubleClickArchiveAction.OpenUI, DoubleClickArchiveActionExtensions.Parse(null));
        Assert.Equal(DoubleClickArchiveAction.OpenUI, DoubleClickArchiveActionExtensions.Parse("open_ui"));
        Assert.Equal(DoubleClickArchiveAction.OpenUI, DoubleClickArchiveActionExtensions.Parse("unknown_mode"));
        Assert.Equal(DoubleClickArchiveAction.SmartExtract, DoubleClickArchiveActionExtensions.Parse("smart_extract"));
        Assert.Equal(DoubleClickArchiveAction.ExtractToFolder, DoubleClickArchiveActionExtensions.Parse("extract_to_folder"));
        Assert.Equal("open_ui", DoubleClickArchiveAction.OpenUI.WireValue());
        Assert.Equal("smart_extract", DoubleClickArchiveAction.SmartExtract.WireValue());
        Assert.Equal("extract_to_folder", DoubleClickArchiveAction.ExtractToFolder.WireValue());

        // Bare file path (Explorer double-click) -> IsDirectFileOpen == true
        var direct = ExplorerCommandPayload.FromCommandLineArgs([@"C:\temp\sample.zip"]);
        Assert.NotNull(direct);
        Assert.Equal(ExplorerCommandAction.Open, direct!.Action);
        Assert.True(direct.IsDirectFileOpen);
        var roundTripped = ExplorerCommandPayload.FromJson(direct.ToJson());
        Assert.NotNull(roundTripped);
        Assert.True(roundTripped!.IsDirectFileOpen);

        // Explicit context menu "--command open" -> IsDirectFileOpen == false (always opens UI)
        var explicitOpen = ExplorerCommandPayload.FromCommandLineArgs(["--command", "open", @"C:\temp\sample.zip"]);
        Assert.NotNull(explicitOpen);
        Assert.Equal(ExplorerCommandAction.Open, explicitOpen!.Action);
        Assert.False(explicitOpen.IsDirectFileOpen);
        var explicitRoundTripped = ExplorerCommandPayload.FromJson(explicitOpen.ToJson());
        Assert.NotNull(explicitRoundTripped);
        Assert.False(explicitRoundTripped!.IsDirectFileOpen);
    }

    [Fact]
    public void SecurityHardening_RejectsUnauthenticatedUri_BlocksColonAndNulPaths_SkipsOfficeZipContainers()
    {
        // 1. Unauthenticated parcelzip:// URI must be rejected on Windows
        Assert.Null(ExplorerCommandPayload.FromCommandLineArgs(["parcelzip://smart_extract?path=C%3A%5Ctest.zip"]));

        // 2. --paths-file must NOT delete arbitrary non-temp files
        var userFile = Path.Combine(_workDir, "keep-me.txt");
        File.WriteAllText(userFile, Path.Combine(_workDir, "a.zip") + "\n");
        var parsed = ExplorerCommandPayload.FromCommandLineArgs(["--command", "open", "--paths-file", userFile]);
        Assert.NotNull(parsed);
        Assert.True(File.Exists(userFile));

        // 3. Path sanitizer blocks ':' anywhere (./C:/... and NTFS ADS) and NUL bytes
        Assert.False(WindowsPathSanitizer.IsSafeArchiveRelativePath("./C:/Windows/evil.txt", isDirectory: false));
        Assert.False(WindowsPathSanitizer.IsSafeArchiveRelativePath("folder/file.txt:Zone.Identifier", isDirectory: false));
        Assert.False(WindowsPathSanitizer.IsSafeArchiveRelativePath("folder/file\0.txt", isDirectory: false));
        Assert.True(WindowsPathSanitizer.IsSafeArchiveRelativePath("folder/sub/file.txt", isDirectory: false));

        // 4. Office OpenXML .docx must NOT be misclassified as a disguised archive
        var docxPath = Path.Combine(_workDir, "report.docx");
        using (var zip = System.IO.Compression.ZipFile.Open(docxPath, System.IO.Compression.ZipArchiveMode.Create))
        {
            var e = zip.CreateEntry("word/document.xml");
            using var sw = new StreamWriter(e.Open());
            sw.Write("<w:document/>");
        }
        Assert.True(SharedConstants.IsNonArchiveZipContainerPath(docxPath));
        Assert.Null(PolyglotDetector.QuickDetect(docxPath));
        Assert.Null(PolyglotDetector.Detect(docxPath));

        // 5. Real file extensions (never raw 7z type flags like .rar5 / .gzip / .bzip2)
        Assert.Equal("rar", DetectedArchiveType.Rar5.FileExtension());
        Assert.Equal("gz", DetectedArchiveType.Gzip.FileExtension());
        Assert.Equal("bz2", DetectedArchiveType.Bzip2.FileExtension());
        Assert.Equal("zip", DetectedArchiveType.Zip.FileExtension());
    }

    [Fact]
    public async Task RealWorldRegressions_SplitVolumes_SingleStreamTar_NotAnArchive_SalvagePruning_AndZipPasswordGuard()
    {
        var engine = SevenZipEngine.Shared;
        var regDir = Path.Combine(_workDir, "rw-regressions");
        Directory.CreateDirectory(regDir);

        // 1. Single-stream tar formats synthesize an inner .tar entry and unpack recursively
        var projDir = Path.Combine(regDir, "proj");
        Directory.CreateDirectory(projDir);
        var readmePath = Path.Combine(projDir, "README.txt");
        File.WriteAllText(readmePath, "hello-tar-stream");
        foreach (var fmt in new[] { OutputArchiveFormat.TarGz, OutputArchiveFormat.TarBz2, OutputArchiveFormat.TarXz })
        {
            var archive = Path.Combine(regDir, $"pkg.{fmt.FileExtension()}");
            await engine.CreateArchiveAsync([projDir], new CompressionOptions { OutputPath = archive, Format = fmt });
            var (metadata, entries) = await engine.ListArchiveAsync(archive);
            Assert.Single(entries);
            Assert.EndsWith(".tar", entries[0].NormalizedPath, StringComparison.OrdinalIgnoreCase);
            if (fmt is OutputArchiveFormat.TarGz or OutputArchiveFormat.TarBz2)
                Assert.Equal((ulong)new FileInfo(archive).Length, metadata.PhysicalSize);

            var outDir = Path.Combine(regDir, $"out_{fmt}");
            var rep = await NestedWorkspaceManager.Shared.RecursiveExtractAsync(
                archive, outDir, passwordProvider: (_, _, _) => Task.FromResult<string?>(null));
            Assert.Equal(2, rep.LayersTraversed.Count);
            Assert.True(File.Exists(Path.Combine(outDir, "proj", "README.txt")));
        }

        // 2. Multi-volume .7z.001 sets IsSplitVolume=true and extracts via SmartExtractService
        var splitSrc = Path.Combine(regDir, "split_payload.bin");
        var payload = new byte[1_300_000];
        for (int i = 0; i < payload.Length; i++) payload[i] = (byte)((i * 131 + i / 257) & 0xFF);
        File.WriteAllBytes(splitSrc, payload);
        var splitBase = Path.Combine(regDir, "voltest.7z");
        var splitPrimary = await engine.CreateArchiveAsync([splitSrc], new CompressionOptions
        {
            OutputPath = splitBase,
            Format = OutputArchiveFormat.SevenZip,
            Level = CompressionLevel.Store,
            SplitVolumeSizeMB = 1
        });
        var (splitMeta, _) = await engine.ListArchiveAsync(splitPrimary);
        Assert.True(splitMeta.IsSplitVolume);
        Assert.False(splitMeta.IsEditable);
        var splitOut = Path.Combine(regDir, "split_out");
        var extracted = await SmartExtractService.Shared.ExtractAsync(splitPrimary, ExtractMode.Smart, splitOut);
        var extractedFile = File.Exists(extracted) ? extracted : Path.Combine(extracted, "split_payload.bin");
        Assert.Equal(payload, File.ReadAllBytes(extractedFile));

        // 3. Fake .zip maps to ArchiveEngineErrorKind.NotAnArchive
        var fakeZip = Path.Combine(regDir, "fake.zip");
        File.WriteAllText(fakeZip, "definitely not a zip file");
        var notArchiveEx = await Assert.ThrowsAsync<ArchiveEngineException>(() => engine.ListArchiveAsync(fakeZip));
        Assert.Equal(ArchiveEngineErrorKind.NotAnArchive, notArchiveEx.Kind);

        // 4. SalvageDamagedArchiveAsync must NOT publish CRC-corrupted files onto disk
        var corruptZip = Path.Combine(regDir, "corrupt_salvage.zip");
        var goodBytes = System.Text.Encoding.UTF8.GetBytes("intact-content-12345");
        var badBytes = System.Text.Encoding.UTF8.GetBytes("corrupt-me-123456789");
        using (var z = System.IO.Compression.ZipFile.Open(corruptZip, System.IO.Compression.ZipArchiveMode.Create))
        {
            using (var s = z.CreateEntry("good.txt", System.IO.Compression.CompressionLevel.NoCompression).Open()) s.Write(goodBytes);
            using (var s = z.CreateEntry("bad.txt", System.IO.Compression.CompressionLevel.NoCompression).Open()) s.Write(badBytes);
        }
        var raw = File.ReadAllBytes(corruptZip);
        int idx = raw.AsSpan().IndexOf(badBytes);
        Assert.True(idx >= 0);
        raw[idx] ^= 0xFF;
        File.WriteAllBytes(corruptZip, raw);
        var salvageOut = Path.Combine(regDir, "salvage_out");
        var salvageRep = await ArchiveRepairService.Shared.SalvageDamagedArchiveAsync(corruptZip, salvageOut);
        Assert.Equal(1, salvageRep.SalvagedFileCount);
        Assert.True(File.Exists(Path.Combine(salvageOut, "good.txt")));
        Assert.False(File.Exists(Path.Combine(salvageOut, "bad.txt")));

        // 5. ZIP creation with non-ASCII password throws UnsupportedOperation
        var pwEx = await Assert.ThrowsAsync<ArchiveEngineException>(() => engine.CreateArchiveAsync(
            [readmePath],
            new CompressionOptions { OutputPath = Path.Combine(regDir, "unicode_pw.zip"), Format = OutputArchiveFormat.Zip, Password = "密码🔑" }));
        Assert.Equal(ArchiveEngineErrorKind.UnsupportedOperation, pwEx.Kind);
    }

    [Fact]
    public async Task AuditSecurityRegressions_ReadOnlyMotw_RepairMotw_LongStdinPassword()
    {
        var secDir = Path.Combine(_workDir, "audit_security_reg");
        Directory.CreateDirectory(secDir);
        var engine = SevenZipEngine.Shared;
        const string motw = "[ZoneTransfer]\r\nZoneId=3\r\n";

        // 1. DownloadProvenance.Propagate must write :Zone.Identifier onto a ReadOnly target and preserve ReadOnly
        var srcArchive = Path.Combine(secDir, "downloaded.zip");
        var roTarget = Path.Combine(secDir, "readonly_extracted.txt");
        File.WriteAllText(srcArchive, "dummy");
        File.WriteAllText(srcArchive + ":Zone.Identifier", motw);
        File.WriteAllText(roTarget, "payload");
        File.SetAttributes(roTarget, File.GetAttributes(roTarget) | FileAttributes.ReadOnly);
        try
        {
            DownloadProvenance.Propagate(srcArchive, [roTarget]);
            Assert.True((File.GetAttributes(roTarget) & FileAttributes.ReadOnly) != 0);
            Assert.Contains("ZoneId=3", File.ReadAllText(roTarget + ":Zone.Identifier"));
        }
        finally
        {
            File.SetAttributes(roTarget, FileAttributes.Normal);
        }

        // 2. ArchiveRepairService Mode 1 (strip) and Mode 2 (salvage) must preserve :Zone.Identifier
        var sample = Path.Combine(secDir, "q_sample.txt");
        File.WriteAllText(sample, "motw-repair-check");
        var innerZip = Path.Combine(secDir, "inner.zip");
        await engine.CreateArchiveAsync([sample], new CompressionOptions
        {
            OutputPath = innerZip,
            Format = OutputArchiveFormat.Zip,
            Level = CompressionLevel.Store
        });
        var disguisedJpg = Path.Combine(secDir, "disguised_motw.jpg");
        using (var fs = File.Create(disguisedJpg))
        {
            fs.Write(new byte[] { 0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01 });
            fs.Write(File.ReadAllBytes(innerZip));
        }
        File.WriteAllText(disguisedJpg + ":Zone.Identifier", motw);
        var repairedZip = Path.Combine(secDir, "repaired_motw.zip");
        var stripRep = await ArchiveRepairService.Shared.StripDisguiseAndRepairAsync(disguisedJpg, repairedZip);
        Assert.True(stripRep.Succeeded);
        Assert.Contains("ZoneId=3", File.ReadAllText(repairedZip + ":Zone.Identifier"));

        var corruptZip = Path.Combine(secDir, "corrupt_motw.zip");
        var goodBytes = System.Text.Encoding.UTF8.GetBytes("intact-motw-12345");
        var badBytes = System.Text.Encoding.UTF8.GetBytes("corrupt-motw-123456789");
        using (var z = System.IO.Compression.ZipFile.Open(corruptZip, System.IO.Compression.ZipArchiveMode.Create))
        {
            using (var s = z.CreateEntry("good.txt", System.IO.Compression.CompressionLevel.NoCompression).Open()) s.Write(goodBytes);
            using (var s = z.CreateEntry("bad.txt", System.IO.Compression.CompressionLevel.NoCompression).Open()) s.Write(badBytes);
        }
        var raw = File.ReadAllBytes(corruptZip);
        int idx = raw.AsSpan().IndexOf(badBytes);
        Assert.True(idx >= 0);
        raw[idx] ^= 0xFF;
        File.WriteAllBytes(corruptZip, raw);
        File.WriteAllText(corruptZip + ":Zone.Identifier", motw);

        var salvageOut = Path.Combine(secDir, "salvage_motw_out");
        var salvageRep = await ArchiveRepairService.Shared.SalvageDamagedArchiveAsync(corruptZip, salvageOut);
        Assert.Equal(1, salvageRep.SalvagedFileCount);
        Assert.Contains("ZoneId=3", File.ReadAllText(Path.Combine(salvageOut, "good.txt") + ":Zone.Identifier"));

        // 3. Long single-line password (> 512 bytes) uses stdin transport cleanly
        var longPw = string.Concat(Enumerable.Repeat("PzLongSecret9!", 50)); // 700 ASCII bytes
        var longPw7z = Path.Combine(secDir, "long_pw.7z");
        await engine.CreateArchiveAsync([sample], new CompressionOptions
        {
            OutputPath = longPw7z,
            Format = OutputArchiveFormat.SevenZip,
            Level = CompressionLevel.Store,
            Password = longPw,
            EncryptFileNames = true
        });
        var (_, entries) = await engine.ListArchiveAsync(longPw7z, longPw);
        Assert.Contains(entries, e => e.Name == "q_sample.txt");
        var longOut = Path.Combine(secDir, "long_pw_out");
        var extracted = await SmartExtractService.Shared.ExtractAsync(longPw7z, ExtractMode.Smart, longOut, password: longPw);
        var extractedFile = File.Exists(extracted) ? extracted : Path.Combine(extracted, "q_sample.txt");
        Assert.Equal("motw-repair-check", File.ReadAllText(extractedFile));
    }
}
