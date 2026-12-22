using System.Drawing;
using System.Text;
using ParcelZip.App.Interop;
using Xunit;

namespace ParcelZip.Tests;

public sealed class NativeMediaInteropTests : IDisposable
{
    private readonly string _workDir;

    public NativeMediaInteropTests()
    {
        _workDir = Path.Combine(Path.GetTempPath(), $"ParcelZip-media-{Guid.NewGuid():N}");
        Directory.CreateDirectory(_workDir);
    }

    public void Dispose()
    {
        try { Directory.Delete(_workDir, recursive: true); } catch { }
    }

    [Fact]
    public async Task RendersValidPdfFirstPageToPngWithoutWinRtProjection()
    {
        var pdfPath = Path.Combine(_workDir, "sample.pdf");
        WriteMinimalSinglePagePdf(pdfPath);
        var pngPath = Path.Combine(_workDir, "page0.png");

        bool ok = await NativeMediaInterop.TryRenderPdfFirstPageToPngAsync(pdfPath, 180, pngPath);
        Assert.True(ok);
        Assert.True(File.Exists(pngPath));

        var bytes = File.ReadAllBytes(pngPath);
        Assert.True(bytes.Length > 64);
        // PNG magic signature
        Assert.Equal([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], bytes[..8]);

        using var img = Image.FromFile(pngPath);
        Assert.Equal(180, img.Width);
        Assert.True(img.Height > 0);
    }

    [Fact]
    public async Task RejectsCorruptPdfCleanly()
    {
        var badPdf = Path.Combine(_workDir, "corrupt.pdf");
        File.WriteAllText(badPdf, "not a pdf");
        var pngPath = Path.Combine(_workDir, "bad.png");

        bool ok = await NativeMediaInterop.TryRenderPdfFirstPageToPngAsync(badPdf, 128, pngPath);
        Assert.False(ok);
    }

    [Fact]
    public void FormatsDurationTicksAndHandlesNonMediaFiles()
    {
        Assert.Null(NativeMediaInterop.FormatDuration100Ns(0));
        Assert.Equal("0:03", NativeMediaInterop.FormatDuration100Ns(25_000_000UL)); // 2.5s -> 0:03
        Assert.Equal("1:05", NativeMediaInterop.FormatDuration100Ns(650_000_000UL));
    }

    [Fact]
    public async Task ReadsShellMediaDurationForSyntheticWavAndReturnsNullForText()
    {
        var txtPath = Path.Combine(_workDir, "plain.txt");
        File.WriteAllText(txtPath, "hello");
        Assert.Null(await NativeMediaInterop.TryGetVideoDurationAsync(txtPath, default));

        // 3-second PCM WAV so Windows Shell Property System reports PKEY_Media_Duration = 30_000_000
        var wavPath = Path.Combine(_workDir, "three_sec.wav");
        WriteSilentPcmWav(wavPath, sampleRate: 8000, seconds: 3);
        var duration = await NativeMediaInterop.TryGetVideoDurationAsync(wavPath, default);
        Assert.Equal("0:03", duration);
    }

    private static void WriteMinimalSinglePagePdf(string path)
    {
        using var ms = new MemoryStream();
        void WriteAscii(string s) => ms.Write(Encoding.ASCII.GetBytes(s));

        WriteAscii("%PDF-1.4\n");
        var offsets = new List<long>();

        void AddObject(string body)
        {
            offsets.Add(ms.Position);
            WriteAscii(body);
        }

        AddObject("1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n");
        AddObject("2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n");
        AddObject("3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 300] /Contents 4 0 R >>\nendobj\n");
        const string streamContent = "0.9 0.2 0.1 rg 20 20 160 260 re f\n";
        AddObject($"4 0 obj\n<< /Length {streamContent.Length} >>\nstream\n{streamContent}endstream\nendobj\n");

        long xrefPos = ms.Position;
        WriteAscii($"xref\n0 {offsets.Count + 1}\n0000000000 65535 f \n");
        foreach (long off in offsets)
            WriteAscii($"{off:D10} 00000 n \n");

        WriteAscii($"trailer\n<< /Size {offsets.Count + 1} /Root 1 0 R >>\nstartxref\n{xrefPos}\n%%EOF\n");
        File.WriteAllBytes(path, ms.ToArray());
    }

    private static void WriteSilentPcmWav(string path, int sampleRate, int seconds)
    {
        int dataBytes = sampleRate * seconds * 2; // 16-bit mono
        using var fs = File.Create(path);
        using var bw = new BinaryWriter(fs);
        bw.Write("RIFF"u8);
        bw.Write(36 + dataBytes);
        bw.Write("WAVE"u8);
        bw.Write("fmt "u8);
        bw.Write(16);
        bw.Write((ushort)1); // PCM
        bw.Write((ushort)1); // mono
        bw.Write(sampleRate);
        bw.Write(sampleRate * 2);
        bw.Write((ushort)2);
        bw.Write((ushort)16);
        bw.Write("data"u8);
        bw.Write(dataBytes);
        bw.Write(new byte[dataBytes]);
    }
}
