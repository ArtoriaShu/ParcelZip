using System.Diagnostics;
using System.Text;
using ParcelZip.Core.Constants;
using ParcelZip.Core.Models;
using ParcelZip.Core.Services;
using Xunit;

namespace ParcelZip.Tests;

public sealed class WindowsHardeningTests : IDisposable
{
    private readonly string _workDir;

    public WindowsHardeningTests()
    {
        _workDir = Path.Combine(Path.GetTempPath(), $"ParcelZipHardening_{Guid.NewGuid():N}");
        Directory.CreateDirectory(_workDir);
    }

    public void Dispose()
    {
        WindowsPathSanitizer.SafeDeleteDirectory(_workDir);
    }

    [Theory]
    [InlineData("COM0")]
    [InlineData("LPT0")]
    [InlineData("CONIN$")]
    [InlineData("CONOUT$")]
    [InlineData("conin$")]
    [InlineData("com0")]
    public void SanitizeSegment_EscapesNewlyCoveredReservedDeviceNames(string name)
    {
        Assert.Equal("_" + name, WindowsPathSanitizer.SanitizeSegment(name));
    }

    [Theory]
    [InlineData("COM0.txt", "_COM0.txt")]
    [InlineData("LPT0.tar.gz", "_LPT0.tar.gz")]
    [InlineData("CONOUT$ .log", "_CONOUT$ .log")]
    [InlineData("CONIN$.dat", "_CONIN$.dat")]
    public void SanitizeSegment_EscapesReservedDeviceNamesWithExtensions(string name, string expected)
    {
        Assert.Equal(expected, WindowsPathSanitizer.SanitizeSegment(name));
    }

    [Theory]
    [InlineData("COM10")]
    [InlineData("LPT00")]
    [InlineData("CONSOLE")]
    [InlineData("CONIN")]
    [InlineData("xCONOUT$")]
    public void SanitizeSegment_LeavesLookalikeNamesUntouched(string name)
    {
        Assert.Equal(name, WindowsPathSanitizer.SanitizeSegment(name));
    }

    [Fact]
    public void SanitizeSegment_KeepsNamesAtExactlyTheComponentLimit()
    {
        var name = new string('a', WindowsPathSanitizer.MaxSegmentLength - 4) + ".txt";
        Assert.Equal(WindowsPathSanitizer.MaxSegmentLength, name.Length);
        Assert.Equal(name, WindowsPathSanitizer.SanitizeSegment(name));
    }

    [Fact]
    public void SanitizeSegment_TruncatesLongNamesTo255AndKeepsExtension()
    {
        var name = new string('b', 400) + ".docx";
        var sanitized = WindowsPathSanitizer.SanitizeSegment(name);
        Assert.Equal(WindowsPathSanitizer.MaxSegmentLength, sanitized.Length);
        Assert.EndsWith(".docx", sanitized);
        Assert.StartsWith("bbbb", sanitized);
    }

    [Fact]
    public void SanitizeSegment_TruncationNeverSplitsSurrogatePairs()
    {
        // 😀 is U+1F600 (two UTF-16 units). Place a pair so it straddles the cut point.
        var name = new string('c', WindowsPathSanitizer.MaxSegmentLength - 5) + string.Concat(Enumerable.Repeat("\U0001F600", 40)) + ".png";
        var sanitized = WindowsPathSanitizer.SanitizeSegment(name);
        Assert.True(sanitized.Length <= WindowsPathSanitizer.MaxSegmentLength);
        Assert.EndsWith(".png", sanitized);
        for (int i = 0; i < sanitized.Length; i++)
        {
            if (char.IsHighSurrogate(sanitized[i]))
                Assert.True(i + 1 < sanitized.Length && char.IsLowSurrogate(sanitized[i + 1]), $"Dangling high surrogate at {i}");
            if (char.IsLowSurrogate(sanitized[i]))
                Assert.True(i > 0 && char.IsHighSurrogate(sanitized[i - 1]), $"Dangling low surrogate at {i}");
        }
        // The result must be encodable (no lone surrogates) and therefore usable as a real file name.
        Assert.Equal(sanitized, Encoding.UTF8.GetString(Encoding.UTF8.GetBytes(sanitized)));
    }

    [Fact]
    public void SanitizeSegment_TruncationTreatsAbsurdExtensionAsPartOfName()
    {
        var name = "report." + new string('x', 300);
        var sanitized = WindowsPathSanitizer.SanitizeSegment(name);
        Assert.Equal(WindowsPathSanitizer.MaxSegmentLength, sanitized.Length);
        Assert.StartsWith("report.", sanitized);
    }

    [Fact]
    public void SanitizeSegment_TruncatedStemDoesNotEndWithDotOrSpace()
    {
        var stem = new string('d', WindowsPathSanitizer.MaxSegmentLength - 6) + " . . . " + new string('e', 50);
        var sanitized = WindowsPathSanitizer.SanitizeSegment(stem + ".zip");
        Assert.True(sanitized.Length <= WindowsPathSanitizer.MaxSegmentLength);
        Assert.EndsWith(".zip", sanitized);
        var stemPart = sanitized[..^4];
        Assert.False(stemPart.EndsWith(' ') || stemPart.EndsWith('.'));
    }

    [Fact]
    public void SanitizeRelativePath_LimitsEverySegment()
    {
        var longSegment = new string('f', 300);
        var sanitized = WindowsPathSanitizer.SanitizeRelativePath($"{longSegment}/{longSegment}.txt");
        foreach (var part in sanitized.Split(Path.DirectorySeparatorChar))
            Assert.True(part.Length <= WindowsPathSanitizer.MaxSegmentLength);
        Assert.EndsWith(".txt", sanitized);
    }

    [Fact]
    public void PathsFile_DeferredDeletionKeepsListUntilOwnerConfirms()
    {
        var target = Path.Combine(_workDir, "a.zip");
        var listFile = Path.Combine(Path.GetTempPath(), $"pz-cmd-{Guid.NewGuid():N}.txt");
        File.WriteAllText(listFile, target + "\n", new UTF8Encoding(false));
        try
        {
            var deferred = new List<string>();
            var parsed = ExplorerCommandPayload.FromCommandLineArgs(["--command", "smart_extract", "--paths-file", listFile], deferred);
            Assert.NotNull(parsed);
            Assert.Equal(new[] { target }, parsed!.Paths);
            // Not deleted yet: a secondary instance may still need to relaunch/forward with it.
            Assert.True(File.Exists(listFile));
            Assert.Equal(new[] { listFile }, deferred);

            ExplorerCommandPayload.DeleteOwnedTempListFile(listFile);
            Assert.False(File.Exists(listFile));
        }
        finally
        {
            try { File.Delete(listFile); } catch { }
        }
    }

    [Fact]
    public void PathsFile_DefaultOverloadStillDeletesOwnedTempList()
    {
        var listFile = Path.Combine(Path.GetTempPath(), $"pz-cmd-{Guid.NewGuid():N}.txt");
        File.WriteAllText(listFile, Path.Combine(_workDir, "b.zip") + "\n", new UTF8Encoding(false));
        try
        {
            var parsed = ExplorerCommandPayload.FromCommandLineArgs(["--command", "open", "--paths-file", listFile]);
            Assert.NotNull(parsed);
            Assert.False(File.Exists(listFile));
        }
        finally
        {
            try { File.Delete(listFile); } catch { }
        }
    }

    [Fact]
    public void DeleteOwnedTempListFile_NeverDeletesForeignFiles()
    {
        var foreign = Path.Combine(_workDir, "pz-cmd-not-in-temp.txt");
        File.WriteAllText(foreign, "keep");
        ExplorerCommandPayload.DeleteOwnedTempListFile(foreign);
        Assert.True(File.Exists(foreign));

        var wrongName = Path.Combine(Path.GetTempPath(), $"pz-other-{Guid.NewGuid():N}.txt");
        File.WriteAllText(wrongName, "keep");
        try
        {
            ExplorerCommandPayload.DeleteOwnedTempListFile(wrongName);
            Assert.True(File.Exists(wrongName));
        }
        finally
        {
            try { File.Delete(wrongName); } catch { }
        }
    }

    [Fact]
    public async Task AddFiles_ReportsSkippedJunctionInsteadOfDroppingItSilently()
    {
        var source = Directory.CreateDirectory(Path.Combine(_workDir, "payload")).FullName;
        File.WriteAllText(Path.Combine(source, "kept.txt"), "kept");
        var linkTarget = Directory.CreateDirectory(Path.Combine(_workDir, "elsewhere")).FullName;
        File.WriteAllText(Path.Combine(linkTarget, "outside.txt"), "outside");
        var junction = Path.Combine(source, "linked");
        if (!TryCreateJunction(junction, linkTarget)) return; // Host without mklink (non-NTFS temp): nothing to verify.

        var zipPath = Path.Combine(_workDir, "target.zip");
        var seed = Path.Combine(_workDir, "seed.txt");
        File.WriteAllText(seed, "seed");
        await SevenZipEngine.Shared.CreateArchiveAsync([seed], new CompressionOptions
        {
            OutputPath = zipPath,
            Format = OutputArchiveFormat.Zip,
            Level = CompressionLevel.Store
        });

        var report = await SevenZipEngine.Shared.AddFilesAsync(zipPath, [source], targetSubdirectory: "inner");

        var skipped = Assert.Single(report.Skipped);
        Assert.Equal(SkippedSourceReason.LinkedFolder, skipped.Reason);
        Assert.Equal("linked", Path.GetFileName(skipped.Path.TrimEnd(Path.DirectorySeparatorChar)));
        var (_, entries) = await SevenZipEngine.Shared.ListArchiveAsync(zipPath);
        Assert.Contains(entries, e => e.NormalizedPath == "inner/payload/kept.txt");
        Assert.DoesNotContain(entries, e => e.NormalizedPath.Contains("outside.txt", StringComparison.Ordinal));
    }

    [Fact]
    public async Task AddFiles_PlainFolderReportsNothingSkipped()
    {
        var source = Directory.CreateDirectory(Path.Combine(_workDir, "plain", "nested")).Parent!.FullName;
        File.WriteAllText(Path.Combine(source, "nested", "x.txt"), "x");
        var zipPath = Path.Combine(_workDir, "plain.zip");
        var seed = Path.Combine(_workDir, "seed2.txt");
        File.WriteAllText(seed, "seed");
        await SevenZipEngine.Shared.CreateArchiveAsync([seed], new CompressionOptions
        {
            OutputPath = zipPath,
            Format = OutputArchiveFormat.Zip,
            Level = CompressionLevel.Store
        });

        var report = await SevenZipEngine.Shared.AddFilesAsync(zipPath, [source], targetSubdirectory: "dir");
        Assert.Empty(report.Skipped);
    }

    private static bool TryCreateJunction(string link, string target)
    {
        try
        {
            using var process = Process.Start(new ProcessStartInfo("cmd.exe", $"/c mklink /J \"{link}\" \"{target}\"")
            {
                CreateNoWindow = true,
                UseShellExecute = false,
                RedirectStandardOutput = true,
                RedirectStandardError = true
            });
            if (process is null) return false;
            process.StandardOutput.ReadToEnd();
            process.StandardError.ReadToEnd();
            process.WaitForExit(10_000);
            return process.ExitCode == 0 && Directory.Exists(link)
                && (File.GetAttributes(link) & FileAttributes.ReparsePoint) != 0;
        }
        catch
        {
            return false;
        }
    }
}
