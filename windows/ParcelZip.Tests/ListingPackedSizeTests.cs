using System.Diagnostics;
using ParcelZip.Core.Models;
using ParcelZip.Core.Services;
using Xunit;

namespace ParcelZip.Tests;

/// <summary>7-Zip lists a solid block's whole packed size on its first file; that must not become a per-file ratio.</summary>
public sealed class ListingPackedSizeTests : IDisposable
{
    private static readonly string[] Names = ["a.txt", "b.txt", "solo.log", "tiny.bin", "empty.dat"];
    private readonly string _workDir;
    private readonly string _sourceDir;

    public ListingPackedSizeTests()
    {
        _workDir = Path.Combine(Path.GetTempPath(), $"ParcelZipPackedSizeTest_{Guid.NewGuid():N}");
        _sourceDir = Path.Combine(_workDir, "src");
        Directory.CreateDirectory(_sourceDir);
        File.WriteAllText(Path.Combine(_sourceDir, "a.txt"), string.Concat(Enumerable.Repeat("alpha ", 40)));
        File.WriteAllText(Path.Combine(_sourceDir, "b.txt"), string.Concat(Enumerable.Repeat("bravo ", 400)));
        File.WriteAllText(Path.Combine(_sourceDir, "solo.log"), string.Concat(Enumerable.Repeat("solo ", 100)));
        File.WriteAllText(Path.Combine(_sourceDir, "tiny.bin"), "x");
        File.WriteAllText(Path.Combine(_sourceDir, "empty.dat"), "");
    }

    public void Dispose() => WindowsPathSanitizer.SafeDeleteDirectory(_workDir);

    private async Task<Dictionary<string, ArchiveEntry>> ListAsync(
        string name, string[] arguments, string? password = null, string[]? names = null)
    {
        var archive = Path.Combine(_workDir, name);
        var info = new ProcessStartInfo(SevenZipEngine.Shared.BinaryPath!)
        {
            WorkingDirectory = _sourceDir,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true
        };
        foreach (var argument in (string[])["a", .. arguments, archive, .. (names ?? Names)]) info.ArgumentList.Add(argument);
        using var process = Process.Start(info)!;
        await process.StandardOutput.ReadToEndAsync();
        await process.WaitForExitAsync();
        Assert.Equal(0, process.ExitCode);
        var (_, entries) = await SevenZipEngine.Shared.ListArchiveAsync(archive, password);
        return entries.ToDictionary(e => e.Name);
    }

    [Fact]
    public async Task SharedSolidBlock_HasNoPerFilePackedSizeOrRatio()
    {
        var entries = await ListAsync("solid.7z", ["-ms=on"]);
        foreach (var name in new[] { "a.txt", "b.txt", "solo.log", "tiny.bin" })
        {
            Assert.Null(entries[name].PackedSize);
            Assert.Null(entries[name].CompressionRatio);
            Assert.Equal("—", entries[name].FormattedPackedSize);
            Assert.Equal("—", entries[name].FormattedRatio);
        }
        Assert.Equal(0UL, entries["empty.dat"].PackedSize);
    }

    [Fact]
    public async Task SolitaryAndNonSolidBlocks_KeepTheirPackedSizes()
    {
        // One block per extension: a.txt + b.txt share one, solo.log and tiny.bin are alone in theirs.
        var mixed = await ListAsync("by-extension.7z", ["-ms=e"]);
        Assert.Null(mixed["a.txt"].PackedSize);
        Assert.Null(mixed["b.txt"].PackedSize);
        Assert.NotNull(mixed["solo.log"].CompressionRatio);
        Assert.NotNull(mixed["tiny.bin"].CompressionRatio);

        var separate = await ListAsync("non-solid.7z", ["-ms=off"]);
        foreach (var name in new[] { "a.txt", "b.txt", "solo.log", "tiny.bin" })
        {
            Assert.NotNull(separate[name].CompressionRatio);
        }
    }

    [Fact]
    public async Task Zip_KeepsZeroByteAndAboveHundredPercentResults()
    {
        var plain = await ListAsync("plain.zip", ["-tzip"]);
        Assert.Equal(0UL, plain["empty.dat"].PackedSize);
        Assert.Equal(0UL, plain["empty.dat"].UncompressedSize);
        Assert.Equal("0 B", plain["empty.dat"].FormattedSize);
        Assert.Null(plain["empty.dat"].CompressionRatio);
        Assert.True(plain["b.txt"].CompressionRatio < 1);

        var encrypted = await ListAsync("encrypted.zip", ["-tzip", "-ppw", "-mem=AES256"], "pw");
        Assert.True(encrypted["tiny.bin"].CompressionRatio > 1);
    }

    [Fact]
    public async Task Bzip2_ListsUnknownOriginalSizeAndExtractsContents()
    {
        var entries = await ListAsync("a.txt.bz2", ["-tbzip2"], names: ["a.txt"]);
        var entry = Assert.Single(entries).Value;
        Assert.Equal("a.txt", entry.Name);
        Assert.Null(entry.UncompressedSize);
        Assert.Equal("—", entry.FormattedSize);
        Assert.Null(entry.CompressionRatio);

        var extracted = await SevenZipEngine.Shared.ExtractSingleFileToTempAsync(
            Path.Combine(_workDir, "a.txt.bz2"), entry.Path, Path.Combine(_workDir, "extracted.txt"));
        Assert.Equal(File.ReadAllBytes(Path.Combine(_sourceDir, "a.txt")), File.ReadAllBytes(extracted));
    }
}
