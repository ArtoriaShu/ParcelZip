using System.Buffers.Binary;
using System.IO.Compression;
using System.Text;
using ParcelZip.Core.Models;
using ParcelZip.Core.Services;
using Xunit;
using ZipCompressionLevel = System.IO.Compression.CompressionLevel;

namespace ParcelZip.Tests;

/// <summary>Mainstream formats that used to preview blank, wrong or not at all.</summary>
public sealed class PreviewFormatTests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), $"PzFormatTests_{Guid.NewGuid():N}");

    public PreviewFormatTests() => Directory.CreateDirectory(_dir);
    public void Dispose() => WindowsPathSanitizer.SafeDeleteDirectory(_dir);

    // ---- Icon fixtures: every picture is RGB (200, 30, 60); the AND mask hides the upper half. -------------------

    private static byte[] Png(int size)
    {
        static byte[] Chunk(string type, byte[] data)
        {
            var body = Encoding.ASCII.GetBytes(type).Concat(data).ToArray();
            uint crc = 0xFFFFFFFF;
            foreach (byte b in body)
            {
                crc ^= b;
                for (int k = 0; k < 8; k++) crc = (crc & 1) != 0 ? 0xEDB88320 ^ (crc >> 1) : crc >> 1;
            }
            var result = new byte[body.Length + 8];
            BinaryPrimitives.WriteInt32BigEndian(result, data.Length);
            body.CopyTo(result, 4);
            BinaryPrimitives.WriteUInt32BigEndian(result.AsSpan(body.Length + 4), ~crc);
            return result;
        }
        var header = new byte[13];
        BinaryPrimitives.WriteInt32BigEndian(header, size);
        BinaryPrimitives.WriteInt32BigEndian(header.AsSpan(4), size);
        header[8] = 8;
        header[9] = 2;
        using var raw = new MemoryStream();
        using (var zlib = new ZLibStream(raw, ZipCompressionLevel.Fastest, leaveOpen: true))
        {
            for (int y = 0; y < size; y++)
            {
                zlib.WriteByte(0);
                for (int x = 0; x < size; x++) zlib.Write([200, 30, 60]);
            }
        }
        return [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, .. Chunk("IHDR", header), .. Chunk("IDAT", raw.ToArray()), .. Chunk("IEND", [])];
    }

    private static byte[] Dib(int size, int bits, byte alpha = 255)
    {
        int rowBytes = (size * bits + 31) / 32 * 4, maskRow = (size + 31) / 32 * 4;
        var header = new byte[40];
        header[0] = 40;
        BinaryPrimitives.WriteInt32LittleEndian(header.AsSpan(4), size);
        BinaryPrimitives.WriteInt32LittleEndian(header.AsSpan(8), size * 2);
        header[12] = 1;
        header[14] = (byte)bits;
        var palette = new byte[bits <= 8 ? 4 << bits : 0];
        for (int i = 4; i + 3 < palette.Length; i += 4) (palette[i], palette[i + 1], palette[i + 2]) = (60, 30, 200);
        var pixels = new byte[rowBytes * size];
        for (int y = 0; y < size; y++)
        {
            var row = pixels.AsSpan(y * rowBytes, rowBytes);
            if (bits <= 8) row.Fill(bits == 8 ? (byte)1 : bits == 4 ? (byte)0x11 : (byte)0xFF);
            for (int x = 0; bits > 8 && x < size; x++)
            {
                if (bits == 16) BinaryPrimitives.WriteUInt16LittleEndian(row[(x * 2)..], 25 << 10 | 4 << 5 | 7);
                else
                {
                    row[x * bits / 8] = 60; row[x * bits / 8 + 1] = 30; row[x * bits / 8 + 2] = 200;
                    if (bits == 32) row[x * 4 + 3] = alpha;
                }
            }
        }
        var mask = new byte[maskRow * size];
        mask.AsSpan(maskRow * (size / 2)).Fill(0xFF); // bottom-up: the later rows are the upper half
        return [.. header, .. palette, .. pixels, .. mask];
    }

    private static byte[] Icon(int type, params (int Size, int Bits, byte[] Data)[] entries)
    {
        var file = new List<byte> { 0, 0, (byte)type, 0, (byte)entries.Length, 0 };
        int offset = 6 + 16 * entries.Length;
        foreach (var (size, bits, data) in entries)
        {
            var entry = new byte[16];
            entry[0] = entry[1] = (byte)size;
            entry[4] = 1;
            entry[6] = (byte)bits;
            BinaryPrimitives.WriteInt32LittleEndian(entry.AsSpan(8), data.Length);
            BinaryPrimitives.WriteInt32LittleEndian(entry.AsSpan(12), offset);
            file.AddRange(entry);
            offset += data.Length;
        }
        foreach (var e in entries) file.AddRange(e.Data);
        return [.. file];
    }

    private string Write(string name, byte[] data)
    {
        var path = Path.Combine(_dir, name);
        File.WriteAllBytes(path, data);
        return path;
    }

    [Fact]
    public void Icon_UsesLargestEntry_ForPreview_AndSmallestSufficientEntry_ForThumbnail()
    {
        var path = Write("app.ico", Icon(1, (16, 32, Dib(16, 32)), (32, 32, Dib(32, 32)), (48, 32, Dib(48, 32)), (0, 32, Png(256))));
        var preview = PreviewImageTranscoder.PrepareForWebPreview(path, "ico");
        Assert.True(preview.Supported);
        Assert.EndsWith(".png", preview.DisplayFilePath);
        Assert.Equal((256, 256), (preview.Width, preview.Height));
        Assert.Equal(Png(256), File.ReadAllBytes(preview.DisplayFilePath));

        var thumbnail = PreviewImageTranscoder.PrepareThumbnailForWeb(path, "ico", 40);
        Assert.Equal((40, 40), (thumbnail.Width, thumbnail.Height)); // from the 48 px entry, not the 16 px first one
    }

    [Theory]
    [InlineData(1)]
    [InlineData(4)]
    [InlineData(8)]
    [InlineData(16)]
    [InlineData(24)]
    [InlineData(32)]
    public void Icon_DecodesEveryBitDepth_WithMask(int bits)
    {
        // Alpha 0 everywhere is how pre-XP tools wrote 32-bit icons: the mask decides, not an invisible picture.
        var image = PreviewFormatDecoders.Decode(Icon(1, (32, bits, Dib(32, bits, alpha: 0))), "ico");
        Assert.NotNull(image);
        Assert.Equal((32, 32), (image.Width, image.Height));
        Assert.Equal(0, image.Rgba![3]);
        var bottom = image.Rgba.AsSpan(31 * 32 * 4, 4);
        Assert.Equal(255, bottom[3]);
        Assert.InRange(bottom[0], 195, 210);
        Assert.InRange(bottom[1], 25, 35);
        Assert.InRange(bottom[2], 55, 65);
    }

    [Fact]
    public void Icon_PrefersDeepestOfEqualSizes_AndSkipsDamagedEntries()
    {
        var image = PreviewFormatDecoders.Decode(
            Icon(1, (48, 32, new byte[60]), (32, 4, Dib(32, 4)), (32, 32, Dib(32, 32))), "ico");
        Assert.Equal(32, image!.Width);
        Assert.Equal(255, image.Rgba![3]); // 32-bit entry with its own alpha, not the masked 4-bit one
        Assert.Null(PreviewFormatDecoders.Decode(Icon(1, (32, 32, new byte[60])), "ico"));
        Assert.Null(PreviewFormatDecoders.Decode([0, 0, 1, 0], "ico"));
    }

    [Fact]
    public void Cursor_NonstandardHeader_AndMislabelledSvg_Preview()
    {
        var cursor = PreviewImageTranscoder.PrepareForWebPreview(Write("a.cur", Icon(2, (32, 32, Dib(32, 32)), (48, 32, Dib(48, 32)))), "cur");
        Assert.True(cursor.Supported);
        Assert.Equal(48, cursor.Width);

        var odd = Icon(0, (32, 32, Dib(32, 32)));
        odd[0] = 1;
        Assert.Equal(32, PreviewFormatDecoders.Decode(odd, "ico")!.Width);

        var svg = PreviewImageTranscoder.PrepareForWebPreview(Write("favicon.ico", "<svg xmlns=\"http://www.w3.org/2000/svg\"/>"u8.ToArray()), "ico");
        Assert.True(svg.Supported);
        Assert.EndsWith(".svg", svg.DisplayFilePath);

        // A PNG named .ico is left to the browser, which goes by content.
        var png = PreviewImageTranscoder.PrepareForWebPreview(Write("real.ico", Png(20)), "ico");
        Assert.True(png.Supported);
        Assert.Equal(20, png.Width);

        // A truncated 256x256 PNG frame inside an ICO must be skipped in favour of a smaller valid frame.
        var truncatedPng = Png(256)[..24];
        var damagedIco = Icon(1, (0, 32, truncatedPng), (32, 32, Dib(32, 32)));
        var fallback = PreviewFormatDecoders.Decode(damagedIco, "ico");
        Assert.NotNull(fallback);
        Assert.Equal((32, 32), (fallback.Width, fallback.Height));
        Assert.NotNull(fallback.Rgba);
    }

    [Fact]
    public void Qoi_Pcx_Xbm_Decode()
    {
        byte[] qoi = [.. "qoif"u8, 0, 0, 0, 2, 0, 0, 0, 1, 4, 0, 0xFF, 10, 20, 30, 40, 0xC0, 0, 0, 0, 0, 0, 0, 0, 1];
        Assert.Equal(new byte[] { 10, 20, 30, 40, 10, 20, 30, 40 }, PreviewFormatDecoders.Decode(qoi, "qoi")!.Rgba);

        var pcx = new byte[128 + 6];
        (pcx[0], pcx[1], pcx[2], pcx[3], pcx[8], pcx[65], pcx[66]) = (0x0A, 5, 1, 8, 1, 3, 2);
        new byte[] { 0xC2, 9, 0xC2, 8, 0xC2, 7 }.CopyTo(pcx, 128);
        Assert.Equal(new byte[] { 9, 8, 7, 255, 9, 8, 7, 255 }, PreviewFormatDecoders.Decode(pcx, "pcx")!.Rgba);

        var xbm = "#define a_width 8\n#define a_height 1\nstatic char a_bits[] = { 0x01 };"u8.ToArray();
        var pixels = PreviewFormatDecoders.Decode(xbm, "xbm")!.Rgba!;
        Assert.Equal((0, 255), (pixels[0], pixels[4]));
    }

    // ---- Audio --------------------------------------------------------------------------------------------------

    private static byte[] Wav(int formatTag)
    {
        var wav = AudioPreviewConverter.WavHeader(1, 8000, 16, 4).Concat(new byte[] { 1, 0, 2, 0 }).ToArray();
        BinaryPrimitives.WriteUInt16LittleEndian(wav.AsSpan(20), (ushort)formatTag);
        return wav;
    }

    [Theory]
    [InlineData(1, false)]    // PCM
    [InlineData(3, false)]    // float
    [InlineData(7, false)]    // mu-law
    [InlineData(2, true)]     // MS ADPCM
    [InlineData(0x11, true)]  // IMA ADPCM
    [InlineData(0x31, true)]  // GSM
    [InlineData(0x55, true)]  // MP3 in WAV
    public void Wav_IsConverted_OnlyWhenTheBrowserLacksTheCodec(int formatTag, bool converts) =>
        Assert.Equal(converts, AudioPreviewConverter.NeedsConversion(Write($"{formatTag}.wav", Wav(formatTag)), "wav"));

    [Theory]
    [InlineData("mp3", false)]
    [InlineData("m4a", false)]
    [InlineData("flac", false)]
    [InlineData("ogg", false)]
    [InlineData("opus", false)]
    [InlineData("aiff", true)]
    [InlineData("wma", true)]
    [InlineData("amr", true)]
    public void OtherAudio_ConversionFollowsBrowserSupport(string ext, bool converts) =>
        Assert.Equal(converts, AudioPreviewConverter.NeedsConversion("unused." + ext, ext));

    [Fact]
    public void Aiff_IsRewrittenAsWav()
    {
        byte[] aiff =
        [
            .. "FORM"u8, 0, 0, 0, 50, .. "AIFF"u8,
            .. "COMM"u8, 0, 0, 0, 18, 0, 1, 0, 0, 0, 2, 0, 16, 0x40, 0x0E, 0xAC, 0x44, 0, 0, 0, 0, 0, 0, // 44100 Hz
            .. "SSND"u8, 0, 0, 0, 12, 0, 0, 0, 0, 0, 0, 0, 0, 0x12, 0x34, 0x56, 0x78,
        ];
        var output = Path.Combine(_dir, "a.wav");
        Assert.True(AudioPreviewConverter.TryConvertAiff(Write("a.aiff", aiff), output));
        Assert.Equal(AudioPreviewConverter.WavHeader(1, 44100, 16, 4).Concat(new byte[] { 0x34, 0x12, 0x78, 0x56 }), File.ReadAllBytes(output));
        Assert.False(AudioPreviewConverter.TryConvertAiff(Write("b.aiff", Wav(1)), output));

        using var cts = new CancellationTokenSource();
        cts.Cancel();
        var cancelledOut = Path.Combine(_dir, "cancelled.wav");
        Assert.Throws<OperationCanceledException>(() => AudioPreviewConverter.TryConvertAiff(Path.Combine(_dir, "a.aiff"), cancelledOut, cts.Token));
        Assert.False(File.Exists(cancelledOut));
    }

    // ---- Routing ------------------------------------------------------------------------------------------------

    private static ArchiveEntry Entry(string name) =>
        new(name, isDirectory: false, size: 1, packedSize: 1, modifiedDate: null, isEncrypted: false);

    [Fact]
    public void MainstreamExtensions_AreRoutedToAPreview()
    {
        foreach (var ext in "ico cur icns png jpg jpeg jfif gif webp apng svg svgz bmp dib tif tiff heic heif avif psd tga jxl jp2 qoi pcx cr2 nef dng".Split(' '))
            Assert.True(Entry("a." + ext).IsImageFile, ext);
        foreach (var ext in "wav mp3 m4a aac flac ogg opus aiff aif wma caf mid midi amr".Split(' '))
            Assert.True(Entry("a." + ext).IsAudioFile, ext);
        foreach (var ext in "mp4 mov m4v mkv avi webm flv wmv ts mpg 3gp".Split(' '))
            Assert.True(Entry("a." + ext).IsVideoFile, ext);
        foreach (var ext in "docx docm xlsx xlsm pptx ppsx odt ods odp pages numbers key".Split(' '))
            Assert.True(Entry("a." + ext).IsOfficeDocumentFile, ext);
        foreach (var ext in "txt log md json xml yaml toml csv tsv srt vtt ass html py ipynb lock geojson".Split(' '))
            Assert.True(Entry("a." + ext).IsTextLikeFile, ext);
        foreach (var name in new[] { ".env", ".gitignore", "README", "Dockerfile" })
            Assert.True(Entry(name).IsTextLikeFile, name);
        foreach (var ext in "ttf otf ttc woff woff2".Split(' '))
            Assert.True(Entry("a." + ext).IsFontFile, ext);
        Assert.True(Entry("a.pdf").IsPdfFile);
        Assert.True(Entry("a.RTF").IsRtfFile);
    }

    [Fact]
    public void UnknownFiles_AreSniffedForText()
    {
        Assert.True(PreviewTextSniffer.IsLikelyText("纯文本 plain\n"u8, truncated: false));
        Assert.True(PreviewTextSniffer.IsLikelyText([0x00, 0x00, 0xFE, 0xFF, 0x00, 0x00, 0x00, 0x41], truncated: false));
        Assert.True(PreviewTextSniffer.IsLikelyText("纯文本"u8[..8], truncated: true));
        Assert.False(PreviewTextSniffer.IsLikelyText("纯文本"u8[..8], truncated: false));
        Assert.False(PreviewTextSniffer.IsLikelyText([0x41, 0x00, 0x42], truncated: false));
        Assert.False(PreviewTextSniffer.IsLikelyText([0xC8, 0xD5, 0x01], truncated: false));
        Assert.False(PreviewTextSniffer.IsLikelyText([], truncated: false));
    }

    [Fact]
    public void IWorkDocument_ShowsItsEmbeddedPagePicture()
    {
        var path = Path.Combine(_dir, "a.pages");
        using (var zip = ZipFile.Open(path, ZipArchiveMode.Create))
        using (var stream = zip.CreateEntry("preview.jpg").Open()) stream.Write([0xFF, 0xD8, 0xFF, 0xD9]);
        Assert.Equal(new byte[] { 0xFF, 0xD8, 0xFF, 0xD9 }, File.ReadAllBytes(OfficeDocumentPreviewer.TryExtractIWorkPreview(path)!));
        Assert.Null(OfficeDocumentPreviewer.TryExtractIWorkPreview(Write("b.key", [1, 2, 3])));

        var fake = Path.Combine(_dir, "fake.pages");
        using (var zip = ZipFile.Open(fake, ZipArchiveMode.Create))
        using (var stream = zip.CreateEntry("preview.jpg").Open()) stream.Write("not-a-jpeg"u8);
        Assert.Null(OfficeDocumentPreviewer.TryExtractIWorkPreview(fake));
    }
}
