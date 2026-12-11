using System.Text;
using ParcelZip.Core.Models;
using ParcelZip.Core.Services;
using Xunit;

namespace ParcelZip.Tests;

public sealed class ArchiveCommentAndSfxTests : IDisposable
{
    private readonly string _workDir;
    private readonly string[] _sources;

    public ArchiveCommentAndSfxTests()
    {
        _workDir = Path.Combine(Path.GetTempPath(), $"ParcelZipCommentTest_{Guid.NewGuid():N}");
        Directory.CreateDirectory(_workDir);
        var hello = Path.Combine(_workDir, "hello.txt");
        var chinese = Path.Combine(_workDir, "中文测试.txt");
        File.WriteAllText(hello, "Hello ParcelZip!");
        File.WriteAllText(chinese, "你好，ParcelZip 压缩测试！");
        _sources = [hello, chinese];
    }

    public void Dispose() => WindowsPathSanitizer.SafeDeleteDirectory(_workDir);

    private async Task<string> CreateZipAsync(string name, string? comment = null) =>
        await SevenZipEngine.Shared.CreateArchiveAsync(_sources, new CompressionOptions
        {
            OutputPath = Path.Combine(_workDir, name),
            Format = OutputArchiveFormat.Zip,
            Level = CompressionLevel.Fast,
            Comment = comment
        });

    [Fact]
    public async Task ZipComment_WrittenOnCreate_SurvivesListingWithSeparatorLookingLines()
    {
        // "--" used to reset the archive properties while parsing `7z l -slt`, making the archive unopenable.
        const string tricky = "第一行注释 line1\n--\n----------\nKey = value\n}\nlast line";
        var zip = await CreateZipAsync("commented.zip", tricky);

        var (meta, entries) = await SevenZipEngine.Shared.ListArchiveAsync(zip);
        Assert.Equal("zip", meta.ArchiveType, ignoreCase: true);
        Assert.Equal(_sources.Length, entries.Count);
        Assert.Equal(tricky, meta.Comment);
        Assert.True(meta.SupportsCommentEditing);
        Assert.EndsWith("last line", Encoding.UTF8.GetString(File.ReadAllBytes(zip)), StringComparison.Ordinal);
    }

    [Fact]
    public async Task ZipComment_EditAndRemoveInPlace_KeepsArchiveValid()
    {
        var zip = await CreateZipAsync("edit.zip");
        ArchiveCommentService.WriteZipComment(zip, "Edited 注释\nSecond");
        var (edited, entries) = await SevenZipEngine.Shared.ListArchiveAsync(zip);
        Assert.Equal("Edited 注释\nSecond", edited.Comment);
        Assert.Equal(_sources.Length, entries.Count);
        var report = await SevenZipEngine.Shared.TestIntegrityAsync(zip);
        Assert.True(report.Passed, string.Join("\n", report.Errors));

        ArchiveCommentService.WriteZipComment(zip, "");
        var (cleared, _) = await SevenZipEngine.Shared.ListArchiveAsync(zip);
        Assert.Null(cleared.Comment);
    }

    [Fact]
    public async Task ZipComment_LegacyGbkBytes_AreDecoded()
    {
        var zip = await CreateZipAsync("gbk.zip");
        var bytes = File.ReadAllBytes(zip).ToList();
        Assert.Equal(0, bytes[^1]);
        Assert.Equal(0, bytes[^2]);
        Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
        const string text = "这是一个中文注释";
        var gbk = Encoding.GetEncoding(936).GetBytes(text);
        bytes[^2] = (byte)(gbk.Length & 0xFF);
        bytes[^1] = (byte)(gbk.Length >> 8);
        bytes.AddRange(gbk);
        File.WriteAllBytes(zip, bytes.ToArray());

        var (meta, _) = await SevenZipEngine.Shared.ListArchiveAsync(zip, codePage: CodePageOption.Gbk);
        Assert.Equal(text, meta.Comment);
        Assert.Equal(text, ArchiveCommentService.DecodeComment(gbk, CodePageOption.Auto));
    }

    [Fact]
    public async Task ZipComment_UnsafeEdits_AreRefusedWithoutTouchingTheFile()
    {
        var zip = await CreateZipAsync("trailing.zip");
        File.AppendAllText(zip, new string('A', 32));
        var before = File.ReadAllBytes(zip);
        var ex = Assert.Throws<ArchiveEngineException>(() => ArchiveCommentService.WriteZipComment(zip, "x"));
        Assert.Equal(ArchiveEngineErrorKind.UnsupportedOperation, ex.Kind);
        Assert.Equal(before, File.ReadAllBytes(zip));

        Assert.Throws<ArchiveEngineException>(() =>
            ArchiveCommentService.EncodeZipComment(new string('a', ArchiveCommentService.MaxZipCommentBytes + 1)));
        Assert.Throws<ArchiveEngineException>(() => ArchiveCommentService.EncodeZipComment("bad\u0001char"));
    }

    [Fact]
    public async Task SelfExtracting7z_PrependsOfficialModule_AndRoundTrips()
    {
        var module = SevenZipEngine.Shared.SfxModulePath;
        Assert.NotNull(module);
        var exe = await SevenZipEngine.Shared.CreateArchiveAsync(_sources, new CompressionOptions
        {
            OutputPath = Path.Combine(_workDir, "payload.7z"),
            Format = OutputArchiveFormat.SevenZip,
            Password = "sfx-pw",
            EncryptFileNames = true,
            SelfExtracting = true
        });
        Assert.Equal("payload.exe", Path.GetFileName(exe));
        var moduleBytes = File.ReadAllBytes(module!);
        var exeBytes = File.ReadAllBytes(exe);
        Assert.Equal((byte)'M', exeBytes[0]);
        Assert.Equal((byte)'Z', exeBytes[1]);
        Assert.True(exeBytes.AsSpan(0, moduleBytes.Length).SequenceEqual(moduleBytes));
        Assert.True(exeBytes.AsSpan(moduleBytes.Length, 6).SequenceEqual(new byte[] { 0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C }));

        var (meta, entries) = await SevenZipEngine.Shared.ListArchiveAsync(exe, "sfx-pw");
        Assert.Equal("7z", meta.ArchiveType, ignoreCase: true);
        Assert.Equal(_sources.Length, entries.Count);
        var outDir = Path.Combine(_workDir, "sfx-out");
        await SevenZipEngine.Shared.ExtractEntriesAsync(exe, null, outDir, "sfx-pw");
        foreach (var source in _sources)
        {
            Assert.Equal(File.ReadAllBytes(source), File.ReadAllBytes(Path.Combine(outDir, Path.GetFileName(source))));
        }
    }

    [Fact]
    public async Task CreateArchive_NeverOverwritesExistingFile_AndRejectsInvalidCombinations()
    {
        var target = Path.Combine(_workDir, "existing.zip");
        File.WriteAllText(target, "precious");
        var created = await CreateZipAsync("existing.zip");
        Assert.Equal("existing (2).zip", Path.GetFileName(created));
        Assert.Equal("precious", File.ReadAllText(target));
        Assert.Empty(Directory.GetDirectories(_workDir, ".parcelzip-staging-*"));

        await Assert.ThrowsAsync<ArchiveEngineException>(() => SevenZipEngine.Shared.CreateArchiveAsync(_sources, new CompressionOptions
        {
            OutputPath = Path.Combine(_workDir, "bad.7z"),
            Format = OutputArchiveFormat.SevenZip,
            SplitVolumeSizeMB = 1,
            SelfExtracting = true
        }));
        await Assert.ThrowsAsync<ArchiveEngineException>(() => SevenZipEngine.Shared.CreateArchiveAsync(_sources, new CompressionOptions
        {
            OutputPath = Path.Combine(_workDir, "bad.zip"),
            Format = OutputArchiveFormat.Zip,
            SplitVolumeSizeMB = 1,
            Comment = "note"
        }));
        Assert.False(File.Exists(Path.Combine(_workDir, "bad.exe")));
        Assert.Empty(Directory.GetDirectories(_workDir, ".parcelzip-staging-*"));
    }

    [Fact]
    public async Task Passwords_TravelOverStdin_NeverOnTheCommandLine()
    {
        const string secret = "中文密码Ab1😀 ü";
        foreach (var transport in new[] { PasswordTransport.ForRead(secret), PasswordTransport.ForWrite(secret) })
        {
            Assert.DoesNotContain(secret, transport.Flag ?? string.Empty, StringComparison.Ordinal);
            Assert.StartsWith(secret + "\n", transport.Stdin, StringComparison.Ordinal);
        }
        Assert.Equal("-p", PasswordTransport.ForRead(null).Flag);
        Assert.Null(PasswordTransport.ForWrite(null).Flag);
        Assert.Null(PasswordTransport.ForRead("a\nb").Stdin);

        var archive = await SevenZipEngine.Shared.CreateArchiveAsync(_sources, new CompressionOptions
        {
            OutputPath = Path.Combine(_workDir, "stdin-password.7z"),
            Format = OutputArchiveFormat.SevenZip,
            Password = secret,
            EncryptFileNames = true
        });
        var wrong = await Assert.ThrowsAsync<ArchiveEngineException>(() => SevenZipEngine.Shared.ListArchiveAsync(archive, "wrong"));
        Assert.Contains(wrong.Kind, new[] { ArchiveEngineErrorKind.WrongPassword, ArchiveEngineErrorKind.PasswordRequired });
        var (_, entries) = await SevenZipEngine.Shared.ListArchiveAsync(archive, secret);
        Assert.Equal(_sources.Length, entries.Count);

        await SevenZipEngine.Shared.AddFilesAsync(archive, [_sources[0]], "copy", secret);
        await SevenZipEngine.Shared.RenameEntryAsync(archive, "copy", "renamed", secret);
        await SevenZipEngine.Shared.DeleteEntriesAsync(archive, ["renamed"], secret);
        var report = await SevenZipEngine.Shared.TestIntegrityAsync(archive, secret);
        Assert.True(report.Passed, string.Join("\n", report.Errors));
        var (_, after) = await SevenZipEngine.Shared.ListArchiveAsync(archive, secret);
        Assert.Equal(_sources.Length, after.Count);
    }

    [Fact]
    public void PromptStripping_KeepsBlankRecordSeparators()
    {
        var raw = new ArchiveProcessResult
        {
            ExitCode = 2,
            Stdout = "Listing archive: a.7z\nEnter password (will not be echoed):\n\nPath = x\n\nPath = y\n",
            Stderr = "Enter password (will not be echoed):ERROR: Wrong password : x"
        };
        var cleaned = raw.WithoutPasswordPrompts();
        Assert.Equal("Listing archive: a.7z\n\nPath = x\n\nPath = y\n", cleaned.Stdout);
        Assert.Equal("ERROR: Wrong password : x", cleaned.Stderr);
        Assert.True(cleaned.PasswordFailure);
        var nonPassword = new ArchiveProcessResult { ExitCode = 2, Stderr = "Enter password (will not be echoed):\nERROR: Disk full" };
        Assert.False(nonPassword.WithoutPasswordPrompts().PasswordFailure);
    }

    [Fact]
    public async Task MarkOfTheWeb_PropagatesToEverythingExtracted()
    {
        var modifiedUtc = new DateTime(2003, 2, 4, 5, 6, 8, DateTimeKind.Utc);
        foreach (var source in _sources)
        {
            File.SetLastWriteTimeUtc(source, modifiedUtc);
        }
        var zip = await CreateZipAsync("downloaded.zip");
        const string zone = "[ZoneTransfer]\r\nZoneId=3\r\nHostUrl=https://example.invalid/downloaded.zip\r\n";
        File.WriteAllText(zip + ":Zone.Identifier", zone);

        var smartParent = Path.Combine(_workDir, "motw-smart");
        Directory.CreateDirectory(smartParent);
        await SmartExtractService.Shared.ExtractAsync(zip, ExtractMode.ToCustom(smartParent));
        var extracted = Directory.GetFiles(smartParent, "*", SearchOption.AllDirectories);
        Assert.Equal(_sources.Length, extracted.Length);
        foreach (var file in extracted)
        {
            Assert.Equal(zone, File.ReadAllText(file + ":Zone.Identifier"));
            Assert.Equal(modifiedUtc, File.GetLastWriteTimeUtc(file));
        }

        // Raw extraction into an empty staging folder (drag-out / nested layers) is marked too…
        var staging = Path.Combine(_workDir, "motw-staging");
        await SevenZipEngine.Shared.ExtractEntriesAsync(zip, null, staging);
        Assert.All(Directory.GetFiles(staging), file =>
        {
            Assert.Equal(zone, File.ReadAllText(file + ":Zone.Identifier"));
            Assert.Equal(modifiedUtc, File.GetLastWriteTimeUtc(file));
        });

        // …but pre-existing unrelated files in a non-empty destination are never touched.
        var shared = Path.Combine(_workDir, "motw-shared");
        Directory.CreateDirectory(shared);
        var unrelated = Path.Combine(shared, "unrelated.txt");
        File.WriteAllText(unrelated, "mine");
        await SevenZipEngine.Shared.ExtractEntriesAsync(zip, null, shared);
        Assert.False(File.Exists(unrelated + ":Zone.Identifier"));

        // Archives without Mark-of-the-Web never produce it.
        var clean = await CreateZipAsync("clean.zip");
        var cleanParent = Path.Combine(_workDir, "motw-clean");
        Directory.CreateDirectory(cleanParent);
        await SmartExtractService.Shared.ExtractAsync(clean, ExtractMode.ToCustom(cleanParent));
        Assert.All(Directory.GetFiles(cleanParent, "*", SearchOption.AllDirectories), f => Assert.False(File.Exists(f + ":Zone.Identifier")));
    }

    [Fact]
    public void ListingParser_FoldsMultiLineBlockValues()
    {
        var lines = new[]
        {
            "--", "Path = a.zip", "Type = zip", "Comment = ", "{", "x", "--", "----------", "}", "",
            "----------", "Path = a.txt", "Size = 1", ""
        };
        var folded = SevenZipEngine.CoalesceBlockValues(lines);
        Assert.Contains("Comment = x\n--\n----------", folded);
        Assert.Contains("----------", folded);
        Assert.Contains("Path = a.txt", folded);
    }
}
