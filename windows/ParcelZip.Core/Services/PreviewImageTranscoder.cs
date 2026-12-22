using System.Buffers.Binary;
using System.IO.Compression;
using System.Runtime.InteropServices;
using System.Text;

namespace ParcelZip.Core.Services;

public sealed record ImagePreviewResult(
    string DisplayFilePath,
    int? Width,
    int? Height,
    string? CameraModel,
    bool IsTranscoded,
    bool Supported);

/// <summary>
/// Cross-format Windows image transcoder &amp; metadata reader.
/// Handles Chromium-native formats (fast EXIF/dimension read), SVGZ decompression,
/// Windows Imaging Component (WIC) decoding (TIFF, HEIC/HEIF, JXR/WDP, DDS, RAW codecs),
/// plus pure-C# fallbacks for Camera RAW embedded JPEGs, PSD thumbnails, TGA, PPM/PGM/PBM, and ICNS.
/// Zero external NuGet dependencies.
/// </summary>
public static class PreviewImageTranscoder
{
    private static readonly HashSet<string> BrowserNativeImageExts = new(StringComparer.OrdinalIgnoreCase)
    {
        "jpg", "jpeg", "jfif", "jpe", "pjpeg", "pjp",
        "png", "gif", "webp", "apng", "bmp", "dib", "ico", "avif", "svg"
    };

    private static readonly HashSet<string> CameraRawExts = new(StringComparer.OrdinalIgnoreCase)
    {
        "dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2",
        "raf", "orf", "rw2", "pef", "srw", "3fr", "fff", "iiq", "rwl",
        "x3f", "erf", "mrw", "dcr", "kdc", "gpr", "raw", "mos", "mef"
    };

    public static ImagePreviewResult PrepareForWebPreview(string cachedFilePath, string originalExtension)
    {
        var ext = originalExtension.TrimStart('.').ToLowerInvariant();
        var (exifCamera, exifW, exifH) = TryReadQuickMetadata(cachedFilePath, ext);

        // ICO / CUR / QOI / PCX / XBM: our own decoder picks the best icon entry and honours masks. An icon it cannot
        // read still goes to the browser below, in case the file is really a PNG or GIF.
        if (PreviewFormatDecoders.Handles(ext) && TryDecodeKnownFormat(cachedFilePath, ext, cachedFilePath + ".preview.png", null) is { } decoded)
        {
            return decoded;
        }

        // 1. Browser-native formats: pass directly through without transcoding
        if (BrowserNativeImageExts.Contains(ext))
        {
            return new ImagePreviewResult(cachedFilePath, exifW, exifH, exifCamera, IsTranscoded: false, Supported: true);
        }

        // 2. Compressed SVG (.svgz) -> gunzip into sibling .svg
        if (ext == "svgz")
        {
            var outSvg = cachedFilePath + ".preview.svg";
            if (File.Exists(outSvg))
            {
                Touch(outSvg);
            }
            else
            {
                try
                {
                    using var fs = OpenSharedRead(cachedFilePath);
                    using var gz = new GZipStream(fs, CompressionMode.Decompress);
                    using var ms = new MemoryStream();
                    CopyBounded(gz, ms, 16 * 1024 * 1024);
                    WriteAtomic(outSvg, ms.ToArray());
                }
                catch
                {
                    return new ImagePreviewResult(cachedFilePath, null, null, null, false, false);
                }
            }
            return new ImagePreviewResult(outSvg, null, null, null, IsTranscoded: true, Supported: true);
        }

        // Check existing transcoded cache hit first
        var pngOut = cachedFilePath + ".preview.png";
        var jpgOut = cachedFilePath + ".preview.jpg";
        if (File.Exists(pngOut))
        {
            Touch(pngOut);
            var (pw, ph) = TryReadPngDimensions(pngOut);
            return new ImagePreviewResult(pngOut, exifW ?? pw, exifH ?? ph, exifCamera, IsTranscoded: true, Supported: true);
        }
        if (File.Exists(jpgOut))
        {
            Touch(jpgOut);
            var (jw, jh) = TryReadJpegDimensions(jpgOut);
            return new ImagePreviewResult(jpgOut, exifW ?? jw, exifH ?? jh, exifCamera, IsTranscoded: true, Supported: true);
        }

        // 3. Pure-C# fast decoders for ICNS, PSD/PSB, TGA, Netpbm (PPM/PGM/PBM/PNM)
        if (ext == "icns" && TryExtractIcnsPng(cachedFilePath, pngOut, out int icW, out int icH))
        {
            return new ImagePreviewResult(pngOut, icW, icH, null, IsTranscoded: true, Supported: true);
        }

        if (ext is "psd" or "psb" && TryExtractPsdPreview(cachedFilePath, jpgOut, out int psdW, out int psdH))
        {
            return new ImagePreviewResult(jpgOut, psdW > 0 ? psdW : null, psdH > 0 ? psdH : null, exifCamera, IsTranscoded: true, Supported: true);
        }

        if (ext == "tga" && TryDecodeTgaToPng(cachedFilePath, pngOut, out int tgaW, out int tgaH))
        {
            return new ImagePreviewResult(pngOut, tgaW, tgaH, null, IsTranscoded: true, Supported: true);
        }

        if (ext is "ppm" or "pgm" or "pbm" or "pnm" && TryDecodeNetpbmToPng(cachedFilePath, pngOut, out int pnmW, out int pnmH))
        {
            return new ImagePreviewResult(pngOut, pnmW, pnmH, null, IsTranscoded: true, Supported: true);
        }

        // 4. Windows Imaging Component (WIC) native decode -> PNG (handles TIFF, WDP/JXR, DDS, CUR, HEIC/RAW when OS codecs present)
        if (OperatingSystem.IsWindows() && TryDecodeViaWic(cachedFilePath, pngOut, maxDimension: 2400, out int wicW, out int wicH))
        {
            return new ImagePreviewResult(pngOut, exifW ?? wicW, exifH ?? wicH, exifCamera, IsTranscoded: true, Supported: true);
        }

        // 5. Pure-C# Embedded JPEG Preview Extractor for Camera RAW (works even with ZERO codecs installed!)
        if (CameraRawExts.Contains(ext) && TryExtractLargestEmbeddedJpeg(cachedFilePath, jpgOut, out int rawW, out int rawH))
        {
            return new ImagePreviewResult(jpgOut, exifW ?? rawW, exifH ?? rawH, exifCamera, IsTranscoded: true, Supported: true);
        }

        // Fallback: hand original path back (Chromium may still render if a future codec supports it, else clean error card)
        return new ImagePreviewResult(cachedFilePath, exifW, exifH, exifCamera, IsTranscoded: false, Supported: false);
    }

    /// <summary>
    /// Produces a genuinely small thumbnail (bounded to <paramref name="maxDimension"/> px on its longest edge)
    /// for filmstrip rendering without forcing WebView2 to decode multi-megapixel originals.
    /// </summary>
    public static ImagePreviewResult PrepareThumbnailForWeb(string cachedFilePath, string originalExtension, int maxDimension = 160)
    {
        maxDimension = Math.Clamp(maxDimension, 32, 512);
        var ext = originalExtension.TrimStart('.').ToLowerInvariant();

        // Vector SVGs are already lightweight and resolution-independent
        if (ext == "svg")
        {
            return new ImagePreviewResult(cachedFilePath, null, null, null, IsTranscoded: false, Supported: true);
        }
        if (ext == "svgz")
        {
            return PrepareForWebPreview(cachedFilePath, ext);
        }

        // Check existing thumbnail cache hit first
        var thumbPng = $"{cachedFilePath}.thumb{maxDimension}.png";
        var thumbJpg = $"{cachedFilePath}.thumb{maxDimension}.jpg";
        if (File.Exists(thumbPng))
        {
            Touch(thumbPng);
            var (pw, ph) = TryReadPngDimensions(thumbPng);
            return new ImagePreviewResult(thumbPng, pw, ph, null, IsTranscoded: true, Supported: true);
        }
        if (File.Exists(thumbJpg))
        {
            Touch(thumbJpg);
            var (jw, jh) = TryReadJpegDimensions(thumbJpg);
            return new ImagePreviewResult(thumbJpg, jw, jh, null, IsTranscoded: true, Supported: true);
        }

        if (PreviewFormatDecoders.Handles(ext) && TryDecodeKnownFormat(cachedFilePath, ext, thumbPng, maxDimension) is { } decoded)
        {
            return decoded;
        }

        var (_, quickW, quickH) = TryReadQuickMetadata(cachedFilePath, ext);

        if (quickW is > 0 && quickH is > 0 && (long)quickW.Value * quickH.Value > 180_000_000)
            return new ImagePreviewResult(cachedFilePath, quickW, quickH, null, IsTranscoded: false, Supported: false);

        // 1. Browser-native formats: reuse original only if already within thumbnail bounds;
        //    otherwise downscale via WIC on Windows to avoid decoding multi-megapixel originals in filmstrip.
        if (BrowserNativeImageExts.Contains(ext))
        {
            if (quickW is > 0 && quickH is > 0 && quickW.Value <= maxDimension && quickH.Value <= maxDimension)
            {
                return new ImagePreviewResult(cachedFilePath, quickW, quickH, null, IsTranscoded: false, Supported: true);
            }

            if (OperatingSystem.IsWindows() &&
                TryDecodeViaWic(cachedFilePath, thumbPng, maxDimension, out _, out _, out int outW, out int outH))
            {
                return new ImagePreviewResult(thumbPng, outW, outH, null, IsTranscoded: true, Supported: true);
            }

            // Fallback when WIC lacks a codec (e.g., AVIF without OS extension) or on non-Windows hosts
            return new ImagePreviewResult(cachedFilePath, quickW, quickH, null, IsTranscoded: false, Supported: true);
        }

        // 2. If a full transcoded preview already exists on disk, downscale from it via WIC (much faster than re-decoding RAW/TIFF)
        if (OperatingSystem.IsWindows())
        {
            var existingPreviewPng = cachedFilePath + ".preview.png";
            var existingPreviewJpg = cachedFilePath + ".preview.jpg";
            var previewSource = File.Exists(existingPreviewPng)
                ? existingPreviewPng
                : (File.Exists(existingPreviewJpg) ? existingPreviewJpg : null);
            if (previewSource is not null &&
                TryDecodeViaWic(previewSource, thumbPng, maxDimension, out _, out _, out int outW, out int outH))
            {
                return new ImagePreviewResult(thumbPng, outW, outH, null, IsTranscoded: true, Supported: true);
            }
        }

        // 3. Pure-C# thumbnail decoders (downscaled to <= maxDimension; use isolated temp files to avoid concurrent read/delete races)
        if (ext == "icns")
        {
            var tempPng = $"{thumbPng}.tmp.{Guid.NewGuid():N}";
            try
            {
                if (TryExtractIcnsPng(cachedFilePath, tempPng, out int icW, out int icH, preferredMaxDimension: maxDimension))
                {
                    if (OperatingSystem.IsWindows() && (icW > maxDimension || icH > maxDimension) &&
                        TryDecodeViaWic(tempPng, thumbPng, maxDimension, out _, out _, out int scaledW, out int scaledH))
                    {
                        return new ImagePreviewResult(thumbPng, scaledW, scaledH, null, IsTranscoded: true, Supported: true);
                    }
                    PublishTempFile(tempPng, thumbPng);
                    return new ImagePreviewResult(thumbPng, icW > 0 ? icW : null, icH > 0 ? icH : null, null, IsTranscoded: true, Supported: true);
                }
            }
            finally
            {
                WindowsPathSanitizer.SafeDeleteFile(tempPng, maxRetries: 1);
            }
        }

        if (ext is "psd" or "psb")
        {
            var tempJpg = $"{thumbJpg}.tmp.{Guid.NewGuid():N}";
            try
            {
                if (TryExtractPsdPreview(cachedFilePath, tempJpg, out _, out _))
                {
                    var (jw, jh) = TryReadJpegDimensions(tempJpg);
                    if (OperatingSystem.IsWindows() && (jw > maxDimension || jh > maxDimension) &&
                        TryDecodeViaWic(tempJpg, thumbPng, maxDimension, out _, out _, out int scaledW, out int scaledH))
                    {
                        return new ImagePreviewResult(thumbPng, scaledW, scaledH, null, IsTranscoded: true, Supported: true);
                    }
                    PublishTempFile(tempJpg, thumbJpg);
                    return new ImagePreviewResult(thumbJpg, jw, jh, null, IsTranscoded: true, Supported: true);
                }
            }
            finally
            {
                WindowsPathSanitizer.SafeDeleteFile(tempJpg, maxRetries: 1);
            }
        }

        if (ext == "tga" && TryDecodeTgaToPng(cachedFilePath, thumbPng, out int tgaW, out int tgaH, maxDimension: maxDimension))
        {
            return new ImagePreviewResult(thumbPng, tgaW, tgaH, null, IsTranscoded: true, Supported: true);
        }

        if (ext is "ppm" or "pgm" or "pbm" or "pnm" &&
            TryDecodeNetpbmToPng(cachedFilePath, thumbPng, out int pnmW, out int pnmH, maxDimension: maxDimension))
        {
            return new ImagePreviewResult(thumbPng, pnmW, pnmH, null, IsTranscoded: true, Supported: true);
        }

        // 4. WIC native decode directly to thumbnail size (TIFF, WDP/JXR, DDS, CUR, HEIC/RAW codecs)
        if (OperatingSystem.IsWindows() &&
            TryDecodeViaWic(cachedFilePath, thumbPng, maxDimension, out _, out _, out int wicOutW, out int wicOutH))
        {
            return new ImagePreviewResult(thumbPng, wicOutW, wicOutH, null, IsTranscoded: true, Supported: true);
        }

        // 5. Camera RAW embedded thumbnail JPEG (prefer smallest suitable embedded JPEG instead of multi-megapixel preview)
        if (CameraRawExts.Contains(ext))
        {
            var tempJpg = $"{thumbJpg}.tmp.{Guid.NewGuid():N}";
            try
            {
                if (TryExtractEmbeddedJpeg(cachedFilePath, tempJpg, preferredMaxDimension: maxDimension, out int rawW, out int rawH))
                {
                    if (OperatingSystem.IsWindows() && (rawW > maxDimension || rawH > maxDimension) &&
                        TryDecodeViaWic(tempJpg, thumbPng, maxDimension, out _, out _, out int scaledW, out int scaledH))
                    {
                        return new ImagePreviewResult(thumbPng, scaledW, scaledH, null, IsTranscoded: true, Supported: true);
                    }
                    PublishTempFile(tempJpg, thumbJpg);
                    return new ImagePreviewResult(thumbJpg, rawW > 0 ? rawW : null, rawH > 0 ? rawH : null, null, IsTranscoded: true, Supported: true);
                }
            }
            finally
            {
                WindowsPathSanitizer.SafeDeleteFile(tempJpg, maxRetries: 1);
            }
        }

        return new ImagePreviewResult(cachedFilePath, quickW, quickH, null, IsTranscoded: false, Supported: false);
    }

    private static ImagePreviewResult? TryDecodeKnownFormat(string path, string ext, string outPng, int? maxDimension)
    {
        try
        {
            if (File.Exists(outPng))
            {
                Touch(outPng);
                var (w, h) = TryReadPngDimensions(outPng);
                return new ImagePreviewResult(outPng, w, h, null, IsTranscoded: true, Supported: true);
            }
            var data = ReadAllBytesShared(path, maxBytes: 64L * 1024 * 1024);
            if (data is null) return null;
            if (PreviewFormatDecoders.Decode(data, ext, maxDimension) is not { } image)
            {
                // Web projects often ship an SVG named favicon.ico; the browser needs the right name to draw it.
                if (!PreviewFormatDecoders.LooksLikeSvg(data)) return null;
                var outSvg = path + ".preview.svg";
                if (!File.Exists(outSvg)) WriteAtomic(outSvg, data);
                return new ImagePreviewResult(outSvg, null, null, null, IsTranscoded: true, Supported: true);
            }

            var (width, height) = (image.Width, image.Height);
            bool shrink = maxDimension is { } limit && (width > limit || height > limit);
            if (image.Png is not null)
            {
                WriteAtomic(outPng, image.Png);
                if (shrink && OperatingSystem.IsWindows() &&
                    TryDecodeViaWic(outPng, outPng, maxDimension!.Value, out _, out _, out int scaledW, out int scaledH))
                {
                    (width, height) = (scaledW, scaledH);
                }
            }
            else
            {
                var rgba = image.Rgba!;
                if (shrink) (rgba, width, height) = DownscaleRgba(rgba, width, height, maxDimension!.Value);
                WriteAtomic(outPng, EncodeRgbaToPng(rgba, width, height));
            }
            return new ImagePreviewResult(outPng, width, height, null, IsTranscoded: true, Supported: true);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    /// <summary>
    /// Formats a classic Hex + ASCII dump for inspecting unknown binary files safely.
    /// </summary>
    public static (string HexText, string SignatureLabel) BuildHexPreview(byte[] data, ulong totalFileSize, int maxDisplayBytes = 8192)
    {
        var sig = DetectBinarySignature(data);
        int len = Math.Min(data.Length, maxDisplayBytes);
        var sb = new StringBuilder(len * 5 + 256);
        for (int offset = 0; offset < len; offset += 16)
        {
            sb.Append(offset.ToString("X8"));
            sb.Append("  ");
            int rowLen = Math.Min(16, len - offset);
            for (int i = 0; i < 16; i++)
            {
                if (i == 8) sb.Append(' ');
                if (i < rowLen)
                {
                    sb.Append(data[offset + i].ToString("X2"));
                    sb.Append(' ');
                }
                else
                {
                    sb.Append("   ");
                }
            }
            sb.Append(" |");
            for (int i = 0; i < rowLen; i++)
            {
                byte b = data[offset + i];
                sb.Append(b is >= 0x20 and <= 0x7E ? (char)b : '.');
            }
            sb.AppendLine("|");
        }
        return (sb.ToString(), sig);
    }

    public static string DetectBinarySignature(byte[] b)
    {
        if (b.Length < 4) return "Binary";
        if (b[0] == 0x4D && b[1] == 0x5A) return "Windows PE / Executable (MZ)";
        if (b[0] == 0x7F && b[1] == 0x45 && b[2] == 0x4C && b[3] == 0x46) return "ELF Executable / Shared Object";
        if ((b[0] == 0xCF && b[1] == 0xFA && b[2] == 0xED && b[3] == 0xFE) ||
            (b[0] == 0xFE && b[1] == 0xED && b[2] == 0xFA && b[3] == 0xCF) ||
            (b[0] == 0xCA && b[1] == 0xFE && b[2] == 0xBA && b[3] == 0xBE)) return "Mach-O / Java Class Binary";
        if (b[0] == 0x00 && b[1] == 0x61 && b[2] == 0x73 && b[3] == 0x6D) return "WebAssembly Module (WASM)";
        if (b.Length >= 16 && Encoding.ASCII.GetString(b, 0, 15) == "SQLite format 3") return "SQLite 3 Database";
        if (b[0] == 0x25 && b[1] == 0x50 && b[2] == 0x44 && b[3] == 0x46) return "PDF Document";
        if (b[0] == 0xD0 && b[1] == 0xCF && b[2] == 0x11 && b[3] == 0xE0) return "Microsoft Compound Document (OLE2)";
        if (b[0] == 0x50 && b[1] == 0x4B && b[2] == 0x03 && b[3] == 0x04) return "ZIP Container";
        if (b[0] == 0x37 && b[1] == 0x7A && b[2] == 0xBC && b[3] == 0xAF) return "7-Zip Archive";
        if (b[0] == 0x52 && b[1] == 0x61 && b[2] == 0x72 && b[3] == 0x21) return "RAR Archive";
        if (b[0] == 0x38 && b[1] == 0x42 && b[2] == 0x50 && b[3] == 0x53) return "Adobe Photoshop Document (PSD)";
        if (b[0] == 0x62 && b[1] == 0x70 && b[2] == 0x6C && b[3] == 0x69) return "Apple Binary Property List";
        if (b[0] == 0x4F && b[1] == 0x67 && b[2] == 0x67 && b[3] == 0x53) return "Ogg Media Container";
        if (b[0] == 0x66 && b[1] == 0x4C && b[2] == 0x61 && b[3] == 0x43) return "FLAC Audio";
        if (b[0] == 0x1A && b[1] == 0x45 && b[2] == 0xDF && b[3] == 0xA3) return "Matroska / WebM Media";
        if (b.Length >= 12 && b[4] == 0x66 && b[5] == 0x74 && b[6] == 0x79 && b[7] == 0x70) return "ISO Base Media (MP4 / HEIF / CR3)";
        return "Binary Data";
    }

    // =========================================================================
    // Quick EXIF Camera Model & Dimensions Reader
    // =========================================================================

    private static (string? CameraModel, int? Width, int? Height) TryReadQuickMetadata(string path, string ext)
    {
        try
        {
            using var fs = OpenSharedRead(path);
            int headerLen = (int)Math.Min(fs.Length, 256 * 1024);
            if (headerLen < 10) return (null, null, null);
            var buf = new byte[headerLen];
            int read = fs.Read(buf, 0, headerLen);
            if (read < 10) return (null, null, null);

            // JPEG: scan APP1 (Exif) and SOF0/SOF2
            if (buf[0] == 0xFF && buf[1] == 0xD8)
            {
                string? camera = null;
                int? w = null, h = null;
                int pos = 2;
                while (pos + 4 < read)
                {
                    if (buf[pos] != 0xFF) break;
                    while (pos < read && buf[pos] == 0xFF) pos++;
                    if (pos >= read) break;
                    byte marker = buf[pos++];
                    if (marker is 0xD9 or 0xDA) break;
                    if (pos + 2 > read) break;
                    int segLen = (buf[pos] << 8) | buf[pos + 1];
                    if (segLen < 2 || pos + segLen > read) break;

                    if (marker == 0xE1 && segLen > 14 &&
                        buf[pos + 2] == (byte)'E' && buf[pos + 3] == (byte)'x' &&
                        buf[pos + 4] == (byte)'i' && buf[pos + 5] == (byte)'f' &&
                        buf[pos + 6] == 0 && buf[pos + 7] == 0)
                    {
                        var (cam, _, _) = ParseTiffIfd0(buf.AsSpan(pos + 8, segLen - 8));
                        if (!string.IsNullOrEmpty(cam)) camera = cam;
                    }
                    else if ((marker is >= 0xC0 and <= 0xC3) || (marker is >= 0xC5 and <= 0xC7) || (marker is >= 0xC9 and <= 0xCB))
                    {
                        if (segLen >= 7)
                        {
                            h = (buf[pos + 3] << 8) | buf[pos + 4];
                            w = (buf[pos + 5] << 8) | buf[pos + 6];
                        }
                    }
                    pos += segLen;
                }
                return (camera, w, h);
            }

            // TIFF / DNG / CR2 / NEF / ARW / ORF / RW2 / PEF
            if ((buf[0] == (byte)'I' && buf[1] == (byte)'I') || (buf[0] == (byte)'M' && buf[1] == (byte)'M'))
            {
                return ParseTiffIfd0(buf.AsSpan(0, read));
            }

            // PNG
            if (read >= 24 && buf[0] == 0x89 && buf[1] == 0x50 && buf[2] == 0x4E && buf[3] == 0x47)
            {
                int w = BinaryPrimitives.ReadInt32BigEndian(buf.AsSpan(16, 4));
                int h = BinaryPrimitives.ReadInt32BigEndian(buf.AsSpan(20, 4));
                return (null, w > 0 ? w : null, h > 0 ? h : null);
            }

            // GIF (GIF87a / GIF89a)
            if (read >= 10 && buf[0] == (byte)'G' && buf[1] == (byte)'I' && buf[2] == (byte)'F' && buf[3] == (byte)'8')
            {
                int w = BinaryPrimitives.ReadUInt16LittleEndian(buf.AsSpan(6, 2));
                int h = BinaryPrimitives.ReadUInt16LittleEndian(buf.AsSpan(8, 2));
                return (null, w > 0 ? w : null, h > 0 ? h : null);
            }

            // BMP (BITMAPINFOHEADER and newer)
            if (read >= 26 && buf[0] == (byte)'B' && buf[1] == (byte)'M')
            {
                int dibSize = BinaryPrimitives.ReadInt32LittleEndian(buf.AsSpan(14, 4));
                if (dibSize >= 40)
                {
                    int w = BinaryPrimitives.ReadInt32LittleEndian(buf.AsSpan(18, 4));
                    int h = Math.Abs(BinaryPrimitives.ReadInt32LittleEndian(buf.AsSpan(22, 4)));
                    return (null, w > 0 ? w : null, h > 0 ? h : null);
                }
            }

            // WebP (VP8 / VP8L / VP8X)
            if (read >= 30 &&
                buf[0] == (byte)'R' && buf[1] == (byte)'I' && buf[2] == (byte)'F' && buf[3] == (byte)'F' &&
                buf[8] == (byte)'W' && buf[9] == (byte)'E' && buf[10] == (byte)'B' && buf[11] == (byte)'P')
            {
                if (buf[12] == (byte)'V' && buf[13] == (byte)'P' && buf[14] == (byte)'8' && buf[15] == (byte)' ' &&
                    buf[23] == 0x9D && buf[24] == 0x01 && buf[25] == 0x2A)
                {
                    int w = BinaryPrimitives.ReadUInt16LittleEndian(buf.AsSpan(26, 2)) & 0x3FFF;
                    int h = BinaryPrimitives.ReadUInt16LittleEndian(buf.AsSpan(28, 2)) & 0x3FFF;
                    return (null, w > 0 ? w : null, h > 0 ? h : null);
                }
                if (buf[12] == (byte)'V' && buf[13] == (byte)'P' && buf[14] == (byte)'8' && buf[15] == (byte)'L' &&
                    buf[20] == 0x2F)
                {
                    uint bits = BinaryPrimitives.ReadUInt32LittleEndian(buf.AsSpan(21, 4));
                    int w = (int)(bits & 0x3FFF) + 1;
                    int h = (int)((bits >> 14) & 0x3FFF) + 1;
                    return (null, w > 0 ? w : null, h > 0 ? h : null);
                }
                if (buf[12] == (byte)'V' && buf[13] == (byte)'P' && buf[14] == (byte)'8' && buf[15] == (byte)'X')
                {
                    int w = 1 + (buf[24] | (buf[25] << 8) | (buf[26] << 16));
                    int h = 1 + (buf[27] | (buf[28] << 8) | (buf[29] << 16));
                    return (null, w > 0 ? w : null, h > 0 ? h : null);
                }
            }

            // PSD / PSB
            if (read >= 26 && buf[0] == (byte)'8' && buf[1] == (byte)'B' && buf[2] == (byte)'P' && buf[3] == (byte)'S')
            {
                int h = BinaryPrimitives.ReadInt32BigEndian(buf.AsSpan(14, 4));
                int w = BinaryPrimitives.ReadInt32BigEndian(buf.AsSpan(18, 4));
                return (null, w > 0 ? w : null, h > 0 ? h : null);
            }
        }
        catch { }
        return (null, null, null);
    }

    private static (string? CameraModel, int? Width, int? Height) ParseTiffIfd0(ReadOnlySpan<byte> tiff)
    {
        if (tiff.Length < 12) return (null, null, null);
        bool le = tiff[0] == (byte)'I' && tiff[1] == (byte)'I';
        bool be = tiff[0] == (byte)'M' && tiff[1] == (byte)'M';
        if (!le && !be) return (null, null, null);

        static ushort ReadU16(ReadOnlySpan<byte> s, int off, bool littleEndian) =>
            littleEndian ? BinaryPrimitives.ReadUInt16LittleEndian(s.Slice(off, 2)) : BinaryPrimitives.ReadUInt16BigEndian(s.Slice(off, 2));
        static uint ReadU32(ReadOnlySpan<byte> s, int off, bool littleEndian) =>
            littleEndian ? BinaryPrimitives.ReadUInt32LittleEndian(s.Slice(off, 4)) : BinaryPrimitives.ReadUInt32BigEndian(s.Slice(off, 4));

        uint ifdOffset = ReadU32(tiff, 4, le);
        if (ifdOffset > (uint)(tiff.Length - 2)) return (null, null, null);
        int pos = (int)ifdOffset;
        int count = ReadU16(tiff, pos, le);
        pos += 2;

        string? make = null, model = null;
        int? width = null, height = null;

        for (int i = 0; i < count && pos + 12 <= tiff.Length; i++, pos += 12)
        {
            ushort tag = ReadU16(tiff, pos, le);
            ushort type = ReadU16(tiff, pos + 2, le);
            uint num = ReadU32(tiff, pos + 4, le);
            if (tag is 0x010F or 0x0110 && type == 2 && num > 0 && num < 256)
            {
                string val;
                if (num <= 4)
                {
                    val = Encoding.ASCII.GetString(tiff.Slice(pos + 8, (int)num)).TrimEnd('\0', ' ');
                }
                else
                {
                    uint valOff = ReadU32(tiff, pos + 8, le);
                    if ((ulong)valOff + num <= (ulong)tiff.Length)
                        val = Encoding.ASCII.GetString(tiff.Slice((int)valOff, (int)num)).TrimEnd('\0', ' ');
                    else
                        continue;
                }
                if (tag == 0x010F) make = val;
                else model = val;
            }
            else if (tag is 0x0100 or 0x0101)
            {
                int dim = type == 3 ? ReadU16(tiff, pos + 8, le) : (int)ReadU32(tiff, pos + 8, le);
                if (dim > 0 && dim < 100000)
                {
                    if (tag == 0x0100) width = dim;
                    else height = dim;
                }
            }
        }

        string? camera = null;
        if (!string.IsNullOrWhiteSpace(model))
        {
            camera = (!string.IsNullOrWhiteSpace(make) && !model.StartsWith(make, StringComparison.OrdinalIgnoreCase))
                ? $"{make} {model}"
                : model;
        }
        return (camera, width, height);
    }

    private static (int? W, int? H) TryReadPngDimensions(string path)
    {
        try
        {
            using var fs = OpenSharedRead(path);
            Span<byte> hdr = stackalloc byte[24];
            if (fs.Read(hdr) == 24 && hdr[0] == 0x89 && hdr[1] == 0x50)
            {
                return (BinaryPrimitives.ReadInt32BigEndian(hdr.Slice(16, 4)), BinaryPrimitives.ReadInt32BigEndian(hdr.Slice(20, 4)));
            }
        }
        catch { }
        return (null, null);
    }

    private static (int? W, int? H) TryReadJpegDimensions(string path)
    {
        var (_, w, h) = TryReadQuickMetadata(path, "jpg");
        return (w, h);
    }

    // =========================================================================
    // Embedded JPEG Extractor for Camera RAW (CR2/CR3/NEF/ARW/DNG/RAF/ORF/RW2...)
    // =========================================================================

    private static bool TryExtractLargestEmbeddedJpeg(string rawPath, string outJpgPath, out int width, out int height) =>
        TryExtractEmbeddedJpeg(rawPath, outJpgPath, preferredMaxDimension: null, out width, out height);

    private static bool TryExtractEmbeddedJpeg(string rawPath, string outJpgPath, int? preferredMaxDimension, out int width, out int height)
    {
        width = 0;
        height = 0;
        try
        {
            using var fs = OpenSharedRead(rawPath);
            long fileLength = fs.Length;
            if (fileLength < 1024 || fileLength > 180L * 1024 * 1024) return false;

            long bestStart = -1, bestLen = 0;
            int bestMaxDim = 0;
            bool bestMeetsMinDim = false;
            int minLength = preferredMaxDimension.HasValue ? 1024 : 8192;

            // Stream-scan with a 256 KB sliding window instead of loading a 180 MB RAW file into RAM.
            const int chunkSize = 256 * 1024;
            var chunk = new byte[chunkSize + 4];
            long fileOffset = 0;
            int carry = 0;

            while (fileOffset < fileLength)
            {
                fs.Seek(fileOffset, SeekOrigin.Begin);
                int toRead = (int)Math.Min(chunkSize, fileLength - fileOffset);
                int read = ReadFully(fs, chunk, carry, toRead);
                if (read <= 0) break;

                int totalInBuf = carry + read;
                long bufBaseOffset = fileOffset - carry;
                int searchLimit = totalInBuf - 3;
                long jumpedTo = -1;

                for (int i = 0; i <= searchLimit; i++)
                {
                    if (chunk[i] != 0xFF || chunk[i + 1] != 0xD8 || chunk[i + 2] != 0xFF) continue;
                    byte next = chunk[i + 3];
                    if (next is not (0xE0 or 0xE1 or 0xDB or 0xC0 or 0xC4 or 0xFE)) continue;

                    long soiOffset = bufBaseOffset + i;
                    long endOffset = WalkJpegEndStream(fs, soiOffset, fileLength, out int? cw, out int? ch);
                    if (endOffset > soiOffset)
                    {
                        long len = endOffset - soiOffset;
                        if (len >= minLength)
                        {
                            if (!preferredMaxDimension.HasValue)
                            {
                                if (len > bestLen)
                                {
                                    bestStart = soiOffset;
                                    bestLen = len;
                                }
                            }
                            else
                            {
                                int candMaxDim = Math.Max(cw ?? 0, ch ?? 0);
                                bool candMeets = candMaxDim >= preferredMaxDimension.Value;
                                bool take = bestStart < 0;
                                if (!take)
                                {
                                    if (candMeets && !bestMeetsMinDim) take = true;
                                    else if (candMeets && bestMeetsMinDim) take = candMaxDim < bestMaxDim || (candMaxDim == bestMaxDim && len < bestLen);
                                    else if (!candMeets && !bestMeetsMinDim) take = candMaxDim > bestMaxDim || (candMaxDim == bestMaxDim && len > bestLen);
                                }
                                if (take)
                                {
                                    bestStart = soiOffset;
                                    bestLen = len;
                                    bestMaxDim = candMaxDim;
                                    bestMeetsMinDim = candMeets;
                                }
                            }
                        }

                        if (endOffset >= bufBaseOffset + totalInBuf - 3)
                        {
                            jumpedTo = endOffset;
                            break;
                        }
                        i = (int)(endOffset - bufBaseOffset) - 1;
                    }
                }

                if (jumpedTo >= 0)
                {
                    fileOffset = jumpedTo;
                    carry = 0;
                }
                else
                {
                    fileOffset += read;
                    if (totalInBuf >= 3)
                    {
                        chunk[0] = chunk[totalInBuf - 3];
                        chunk[1] = chunk[totalInBuf - 2];
                        chunk[2] = chunk[totalInBuf - 1];
                        carry = 3;
                    }
                    else
                    {
                        carry = 0;
                    }
                }
            }

            if (bestStart >= 0 && bestLen >= minLength)
            {
                WriteAtomicFromStreamSlice(outJpgPath, fs, bestStart, bestLen);
                var (w, h) = TryReadJpegDimensions(outJpgPath);
                width = w ?? 0;
                height = h ?? 0;
                return true;
            }
        }
        catch { }
        return false;
    }

    private static int ReadFully(Stream stream, byte[] buffer, int offset, int count)
    {
        int total = 0;
        while (total < count)
        {
            int n = stream.Read(buffer, offset + total, count - total);
            if (n <= 0) break;
            total += n;
        }
        return total;
    }

    private static long WalkJpegEndStream(FileStream fs, long soi, long fileLength, out int? width, out int? height)
    {
        width = null;
        height = null;
        long pos = soi + 2;
        bool sawSof = false;
        Span<byte> hdr = stackalloc byte[10];
        var scanBuf = new byte[65536];

        while (pos + 2 <= fileLength)
        {
            fs.Seek(pos, SeekOrigin.Begin);
            int b = fs.ReadByte();
            if (b != 0xFF) return -1;
            pos++;
            while (pos < fileLength)
            {
                b = fs.ReadByte();
                if (b < 0) return -1;
                pos++;
                if (b != 0xFF) break;
            }
            if (b == 0xFF || b < 0) return -1;
            byte marker = (byte)b;
            if (marker == 0xD9) return sawSof ? pos : -1;
            if (marker is 0x01 or (>= 0xD0 and <= 0xD7)) continue;
            if (pos + 2 > fileLength) return -1;

            int lenRead = fs.Read(hdr[..2]);
            if (lenRead < 2) return -1;
            int segLen = (hdr[0] << 8) | hdr[1];
            if (segLen < 2 || pos + segLen > fileLength) return -1;

            if ((marker is >= 0xC0 and <= 0xC3) || (marker is >= 0xC5 and <= 0xC7) || (marker is >= 0xC9 and <= 0xCB))
            {
                sawSof = true;
                if (segLen >= 7 && width is null)
                {
                    if (fs.Read(hdr[..5]) == 5)
                    {
                        int h = (hdr[1] << 8) | hdr[2];
                        int w = (hdr[3] << 8) | hdr[4];
                        if (w > 0 && h > 0)
                        {
                            width = w;
                            height = h;
                        }
                    }
                }
            }

            pos += segLen;
            if (marker == 0xDA) // Start of Scan: stream-scan entropy data until non-stuffed FF D9 or next marker
            {
                fs.Seek(pos, SeekOrigin.Begin);
                bool prevFF = false;
                while (pos < fileLength)
                {
                    int toRead = (int)Math.Min(scanBuf.Length, fileLength - pos);
                    int n = fs.Read(scanBuf, 0, toRead);
                    if (n <= 0) return -1;

                    bool resumedMarker = false;
                    for (int k = 0; k < n; k++)
                    {
                        byte cur = scanBuf[k];
                        if (prevFF)
                        {
                            if (cur == 0x00 || (cur is >= 0xD0 and <= 0xD7))
                            {
                                prevFF = false;
                                continue;
                            }
                            if (cur == 0xD9)
                            {
                                return sawSof ? pos + k + 1 : -1;
                            }
                            if (cur == 0xFF)
                            {
                                continue;
                            }
                            // Another marker inside scan (e.g. progressive JPEG second SOS): rewind to the 0xFF
                            pos = pos + k - 1;
                            resumedMarker = true;
                            break;
                        }
                        if (cur == 0xFF)
                        {
                            prevFF = true;
                        }
                    }
                    if (resumedMarker) break;
                    pos += n;
                }
            }
        }
        return -1;
    }

    private static void WriteAtomicFromStreamSlice(string destPath, FileStream src, long offset, long length)
    {
        var tmp = destPath + $".tmp.{Guid.NewGuid():N}";
        try
        {
            src.Seek(offset, SeekOrigin.Begin);
            using (var dst = new FileStream(WindowsPathSanitizer.ToLongPath(tmp), FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                var buf = new byte[65536];
                long remaining = length;
                while (remaining > 0)
                {
                    int n = src.Read(buf, 0, (int)Math.Min(buf.Length, remaining));
                    if (n <= 0) break;
                    dst.Write(buf, 0, n);
                    remaining -= n;
                }
            }
            PublishTempFile(tmp, destPath);
        }
        finally
        {
            WindowsPathSanitizer.SafeDeleteFile(tmp, maxRetries: 1);
        }
    }

    // =========================================================================
    // PSD / PSB Embedded Thumbnail Extractor (Resource ID 1036 / 1033)
    // =========================================================================

    private static bool TryExtractPsdPreview(string psdPath, string outJpgPath, out int width, out int height)
    {
        width = 0;
        height = 0;
        try
        {
            using var fs = OpenSharedRead(psdPath);
            using var br = new BinaryReader(fs);
            var sig = br.ReadBytes(4);
            if (sig.Length < 4 || sig[0] != (byte)'8' || sig[1] != (byte)'B' || sig[2] != (byte)'P' || sig[3] != (byte)'S')
                return false;
            ushort version = ReadU16BE(br);
            if (version is not (1 or 2)) return false;
            br.ReadBytes(6); // reserved
            _ = ReadU16BE(br); // channels
            height = (int)ReadU32BE(br);
            width = (int)ReadU32BE(br);
            _ = ReadU16BE(br); // depth
            _ = ReadU16BE(br); // color mode

            // Color mode data section
            uint colorLen = ReadU32BE(br);
            fs.Seek(colorLen, SeekOrigin.Current);

            // Image resources section
            uint resLen = ReadU32BE(br);
            long resEnd = fs.Position + resLen;
            while (fs.Position + 12 <= resEnd && fs.Position + 12 <= fs.Length)
            {
                var rSig = br.ReadBytes(4);
                if (rSig.Length < 4 || rSig[0] != (byte)'8' || rSig[1] != (byte)'B' || rSig[2] != (byte)'I' || rSig[3] != (byte)'M')
                    break;
                ushort resId = ReadU16BE(br);
                byte nameLen = br.ReadByte();
                int namePad = (nameLen % 2 == 0) ? nameLen + 1 : nameLen;
                fs.Seek(namePad, SeekOrigin.Current);
                uint dataLen = ReadU32BE(br);
                long nextPos = fs.Position + dataLen + (dataLen % 2);
                if ((resId == 1036 || resId == 1033) && dataLen > 28 && dataLen < 16 * 1024 * 1024)
                {
                    var thumbBlock = br.ReadBytes((int)dataLen);
                    // 28-byte Photoshop thumbnail header followed by raw JPEG
                    if (thumbBlock.Length > 30 && thumbBlock[28] == 0xFF && thumbBlock[29] == 0xD8)
                    {
                        var jpg = new byte[thumbBlock.Length - 28];
                        Buffer.BlockCopy(thumbBlock, 28, jpg, 0, jpg.Length);
                        WriteAtomic(outJpgPath, jpg);
                        return true;
                    }
                }
                fs.Seek(nextPos, SeekOrigin.Begin);
            }
        }
        catch { }
        return false;
    }

    // =========================================================================
    // macOS ICNS Embedded PNG Extractor
    // =========================================================================

    private static bool TryExtractIcnsPng(string icnsPath, string outPngPath, out int width, out int height, int? preferredMaxDimension = null)
    {
        width = 0;
        height = 0;
        try
        {
            var data = ReadAllBytesShared(icnsPath, maxBytes: 64L * 1024L * 1024L);
            if (data is null) return false;
            if (data.Length < 16 || data[0] != (byte)'i' || data[1] != (byte)'c' || data[2] != (byte)'n' || data[3] != (byte)'s')
                return false;

            byte[]? bestPng = null;
            int bestDim = 0;
            bool bestMeetsTarget = false;
            int pos = 8;
            while (pos + 8 <= data.Length)
            {
                int chunkLen = BinaryPrimitives.ReadInt32BigEndian(data.AsSpan(pos + 4, 4));
                if (chunkLen < 8 || chunkLen > data.Length - pos) break;
                int payloadLen = chunkLen - 8;
                if (payloadLen >= 24 &&
                    data[pos + 8] == 0x89 && data[pos + 9] == 0x50 && data[pos + 10] == 0x4E && data[pos + 11] == 0x47)
                {
                    int cw = BinaryPrimitives.ReadInt32BigEndian(data.AsSpan(pos + 24, 4));
                    int ch = BinaryPrimitives.ReadInt32BigEndian(data.AsSpan(pos + 28, 4));
                    int candDim = Math.Max(cw, ch);
                    bool take;
                    if (!preferredMaxDimension.HasValue)
                    {
                        take = bestPng is null || payloadLen > bestPng.Length;
                    }
                    else
                    {
                        bool candMeets = candDim >= preferredMaxDimension.Value;
                        if (bestPng is null) take = true;
                        else if (candMeets && !bestMeetsTarget) take = true;
                        else if (candMeets && bestMeetsTarget) take = candDim < bestDim || (candDim == bestDim && payloadLen < bestPng.Length);
                        else if (!candMeets && !bestMeetsTarget) take = candDim > bestDim || (candDim == bestDim && payloadLen > bestPng.Length);
                        else take = false;
                    }

                    if (take)
                    {
                        bestPng = new byte[payloadLen];
                        Buffer.BlockCopy(data, pos + 8, bestPng, 0, payloadLen);
                        bestDim = candDim;
                        bestMeetsTarget = preferredMaxDimension.HasValue && candDim >= preferredMaxDimension.Value;
                    }
                }
                pos += chunkLen;
            }
            if (bestPng is not null)
            {
                WriteAtomic(outPngPath, bestPng);
                width = BinaryPrimitives.ReadInt32BigEndian(bestPng.AsSpan(16, 4));
                height = BinaryPrimitives.ReadInt32BigEndian(bestPng.AsSpan(20, 4));
                return true;
            }
        }
        catch { }
        return false;
    }

    // =========================================================================
    // Pure-C# TGA Decoder (Uncompressed & RLE, 8/24/32-bit) -> PNG
    // =========================================================================

    private static bool TryDecodeTgaToPng(string tgaPath, string outPngPath, out int width, out int height, int? maxDimension = null)
    {
        width = 0;
        height = 0;
        try
        {
            var data = ReadAllBytesShared(tgaPath, maxBytes: 64L * 1024L * 1024L);
            if (data is null) return false;
            if (data.Length < 18) return false;
            int idLen = data[0];
            int colorMapType = data[1];
            int imageType = data[2];
            int colorMapLen = BinaryPrimitives.ReadUInt16LittleEndian(data.AsSpan(5, 2));
            int colorMapDepth = data[7];
            width = BinaryPrimitives.ReadUInt16LittleEndian(data.AsSpan(12, 2));
            height = BinaryPrimitives.ReadUInt16LittleEndian(data.AsSpan(14, 2));
            int bpp = data[16];
            byte desc = data[17];
            bool topOrigin = (desc & 0x20) != 0;

            if (width <= 0 || height <= 0 || width > 8192 || height > 8192 || (long)width * height > 25_000_000L) return false;
            if (colorMapType != 0) return false;
            if (imageType is not (2 or 3 or 10 or 11)) return false;
            if (bpp is not (8 or 24 or 32)) return false;

            int bytesPerPixel = bpp / 8;
            // Per TGA spec, color map specification bytes are ignored when colorMapType == 0
            int pos = 18 + idLen;
            if (pos >= data.Length) return false;

            int pixelCount = width * height;
            bool rle = imageType is 10 or 11;
            if (!rle && (long)pos + (long)pixelCount * bytesPerPixel > data.Length) return false;
            var rgba = new byte[pixelCount * 4];

            void WritePixel(int idx, int srcOff)
            {
                int dst = idx * 4;
                if (bytesPerPixel == 1)
                {
                    byte g = data[srcOff];
                    rgba[dst] = g; rgba[dst + 1] = g; rgba[dst + 2] = g; rgba[dst + 3] = 255;
                }
                else if (bytesPerPixel == 3)
                {
                    rgba[dst] = data[srcOff + 2];
                    rgba[dst + 1] = data[srcOff + 1];
                    rgba[dst + 2] = data[srcOff];
                    rgba[dst + 3] = 255;
                }
                else
                {
                    rgba[dst] = data[srcOff + 2];
                    rgba[dst + 1] = data[srcOff + 1];
                    rgba[dst + 2] = data[srcOff];
                    rgba[dst + 3] = data[srcOff + 3];
                }
            }

            if (!rle)
            {
                if (pos + pixelCount * bytesPerPixel > data.Length) return false;
                for (int i = 0; i < pixelCount; i++)
                {
                    WritePixel(i, pos + i * bytesPerPixel);
                }
            }
            else
            {
                int i = 0;
                while (i < pixelCount && pos < data.Length)
                {
                    byte header = data[pos++];
                    int count = (header & 0x7F) + 1;
                    if ((header & 0x80) != 0)
                    {
                        if (pos + bytesPerPixel > data.Length) break;
                        for (int k = 0; k < count && i < pixelCount; k++, i++) WritePixel(i, pos);
                        pos += bytesPerPixel;
                    }
                    else
                    {
                        for (int k = 0; k < count && i < pixelCount && pos + bytesPerPixel <= data.Length; k++, i++)
                        {
                            WritePixel(i, pos);
                            pos += bytesPerPixel;
                        }
                    }
                }
                if (i < pixelCount) return false;
            }

            if (!topOrigin) FlipVerticalRgba(rgba, width, height);
            if (maxDimension is { } limit && (width > limit || height > limit))
            {
                (rgba, width, height) = DownscaleRgba(rgba, width, height, limit);
            }
            var png = EncodeRgbaToPng(rgba, width, height);
            WriteAtomic(outPngPath, png);
            return true;
        }
        catch { return false; }
    }

    // =========================================================================
    // Pure-C# Netpbm Decoder (P1-P6: PBM / PGM / PPM) -> PNG
    // =========================================================================

    private static bool TryDecodeNetpbmToPng(string path, string outPngPath, out int width, out int height, int? maxDimension = null)
    {
        width = 0;
        height = 0;
        try
        {
            var data = ReadAllBytesShared(path, maxBytes: 64L * 1024L * 1024L);
            if (data is null) return false;
            if (data.Length < 7 || data[0] != (byte)'P') return false;
            char magic = (char)data[1];
            if (magic is < '1' or > '6') return false;

            int pos = 2;
            string? NextToken()
            {
                while (pos < data.Length)
                {
                    byte c = data[pos];
                    if (c == (byte)'#')
                    {
                        while (pos < data.Length && data[pos] != (byte)'\n') pos++;
                        continue;
                    }
                    if (c is (byte)' ' or (byte)'\t' or (byte)'\r' or (byte)'\n') { pos++; continue; }
                    break;
                }
                if (pos >= data.Length) return null;
                int start = pos;
                while (pos < data.Length && data[pos] is not ((byte)' ' or (byte)'\t' or (byte)'\r' or (byte)'\n' or (byte)'#')) pos++;
                return Encoding.ASCII.GetString(data, start, pos - start);
            }

            if (!int.TryParse(NextToken(), out width) || !int.TryParse(NextToken(), out height)) return false;
            if (width <= 0 || height <= 0 || width > 8192 || height > 8192 || (long)width * height > 25_000_000L) return false;
            int maxVal = 1;
            if (magic is '2' or '3' or '5' or '6')
            {
                if (!int.TryParse(NextToken(), out maxVal) || maxVal <= 0 || maxVal > 65535) return false;
            }
            // Skip optional comment and single whitespace separator (handling CRLF as one separator) before binary payload
            if (magic is '4' or '5' or '6' && pos < data.Length)
            {
                if (data[pos] == (byte)'#')
                {
                    while (pos < data.Length && data[pos] != (byte)'\n') pos++;
                }
                if (pos < data.Length)
                {
                    if (data[pos] == (byte)'\r' && pos + 1 < data.Length && data[pos + 1] == (byte)'\n') pos += 2;
                    else pos++;
                }
            }

            int totalPixels = width * height;
            if (magic == '6' && maxVal <= 255 && (long)pos + (long)totalPixels * 3 > data.Length) return false;
            if (magic == '5' && maxVal <= 255 && (long)pos + totalPixels > data.Length) return false;
            if (magic == '4' && (long)pos + (long)((width + 7) / 8) * height > data.Length) return false;

            var rgba = new byte[totalPixels * 4];
            if (magic == '6' && maxVal <= 255)
            {
                for (int i = 0; i < totalPixels; i++, pos += 3)
                {
                    rgba[i * 4] = (byte)Math.Clamp(data[pos] * 255 / maxVal, 0, 255);
                    rgba[i * 4 + 1] = (byte)Math.Clamp(data[pos + 1] * 255 / maxVal, 0, 255);
                    rgba[i * 4 + 2] = (byte)Math.Clamp(data[pos + 2] * 255 / maxVal, 0, 255);
                    rgba[i * 4 + 3] = 255;
                }
            }
            else if (magic == '5' && maxVal <= 255)
            {
                for (int i = 0; i < totalPixels; i++, pos++)
                {
                    byte g = (byte)Math.Clamp(data[pos] * 255 / maxVal, 0, 255);
                    rgba[i * 4] = g; rgba[i * 4 + 1] = g; rgba[i * 4 + 2] = g; rgba[i * 4 + 3] = 255;
                }
            }
            else if (magic == '3')
            {
                for (int i = 0; i < totalPixels; i++)
                {
                    if (!int.TryParse(NextToken(), out int r) || !int.TryParse(NextToken(), out int g) || !int.TryParse(NextToken(), out int b)) return false;
                    rgba[i * 4] = (byte)Math.Clamp(r * 255 / maxVal, 0, 255);
                    rgba[i * 4 + 1] = (byte)Math.Clamp(g * 255 / maxVal, 0, 255);
                    rgba[i * 4 + 2] = (byte)Math.Clamp(b * 255 / maxVal, 0, 255);
                    rgba[i * 4 + 3] = 255;
                }
            }
            else if (magic == '2')
            {
                for (int i = 0; i < totalPixels; i++)
                {
                    if (!int.TryParse(NextToken(), out int v)) return false;
                    byte g = (byte)Math.Clamp(v * 255 / maxVal, 0, 255);
                    rgba[i * 4] = g; rgba[i * 4 + 1] = g; rgba[i * 4 + 2] = g; rgba[i * 4 + 3] = 255;
                }
            }
            else if (magic == '4')
            {
                int rowBytes = (width + 7) / 8;
                for (int y = 0; y < height; y++, pos += rowBytes)
                {
                    for (int x = 0; x < width; x++)
                    {
                        bool black = ((data[pos + (x >> 3)] >> (7 - (x & 7))) & 1) != 0;
                        byte g = black ? (byte)0 : (byte)255;
                        int dst = (y * width + x) * 4;
                        rgba[dst] = g; rgba[dst + 1] = g; rgba[dst + 2] = g; rgba[dst + 3] = 255;
                    }
                }
            }
            else if (magic == '1')
            {
                // P1 ASCII bitmap allows dense rows like "010101" without spaces
                for (int i = 0; i < totalPixels; i++)
                {
                    while (pos < data.Length)
                    {
                        byte c = data[pos];
                        if (c == (byte)'#')
                        {
                            while (pos < data.Length && data[pos] != (byte)'\n') pos++;
                            continue;
                        }
                        if (c is (byte)'0' or (byte)'1') break;
                        pos++;
                    }
                    if (pos >= data.Length) return false;
                    byte g = data[pos++] == (byte)'1' ? (byte)0 : (byte)255;
                    rgba[i * 4] = g; rgba[i * 4 + 1] = g; rgba[i * 4 + 2] = g; rgba[i * 4 + 3] = 255;
                }
            }
            else
            {
                return false;
            }

            if (maxDimension is { } limit && (width > limit || height > limit))
            {
                (rgba, width, height) = DownscaleRgba(rgba, width, height, limit);
            }

            WriteAtomic(outPngPath, EncodeRgbaToPng(rgba, width, height));
            return true;
        }
        catch { return false; }
    }

    // =========================================================================
    // Windows Imaging Component (WIC) Native Transcoder -> PNG (Zero NuGet)
    // =========================================================================

    private static bool TryDecodeViaWic(string inputPath, string outPngPath, int maxDimension, out int origWidth, out int origHeight) =>
        TryDecodeViaWic(inputPath, outPngPath, maxDimension, out origWidth, out origHeight, out _, out _);

    private static bool TryDecodeViaWic(
        string inputPath,
        string outPngPath,
        int maxDimension,
        out int origWidth,
        out int origHeight,
        out int outputWidth,
        out int outputHeight)
    {
        origWidth = 0;
        origHeight = 0;
        outputWidth = 0;
        outputHeight = 0;
        if (!OperatingSystem.IsWindows()) return false;

        IWICImagingFactory? factory = null;
        IWICBitmapDecoder? decoder = null;
        IWICBitmapFrameDecode? frame = null;
        var comObjects = new List<object>();
        byte[]? rgba = null;
        uint targetW = 0, targetH = 0;
        try
        {
            var clsid = new Guid("CACAF262-9370-4615-A13B-9F5539DA4C0A"); // CLSID_WICImagingFactory
            var factoryType = Type.GetTypeFromCLSID(clsid);
            if (factoryType is null) return false;
            factory = Activator.CreateInstance(factoryType) as IWICImagingFactory;
            if (factory is null) return false;

            const uint GENERIC_READ = 0x80000000;
            int hr = factory.CreateDecoderFromFilename(WindowsPathSanitizer.ToLongPath(inputPath), IntPtr.Zero, GENERIC_READ, 0 /*WICDecodeMetadataCacheOnDemand*/, out decoder);
            if (hr != 0 || decoder is null) return false;

            hr = decoder.GetFrame(0, out frame);
            if (hr != 0 || frame is null) return false;

            hr = frame.GetSize(out uint w, out uint h);
            if (hr != 0 || w == 0 || h == 0 || w > 65536 || h > 65536) return false;
            origWidth = (int)w;
            origHeight = (int)h;

            targetW = w;
            targetH = h;
            bool needsScale = w > (uint)maxDimension || h > (uint)maxDimension;
            if (needsScale)
            {
                var (scaledW, scaledH) = ComputeScaledDimensions((int)w, (int)h, maxDimension);
                targetW = (uint)scaledW;
                targetH = (uint)scaledH;
            }

            ulong stride64 = (ulong)targetW * 4UL;
            ulong bufferSize64 = stride64 * (ulong)targetH;
            if (bufferSize64 == 0 || bufferSize64 > 128UL * 1024UL * 1024UL) return false;
            uint stride = (uint)stride64;
            uint bufferSize = (uint)bufferSize64;
            rgba = new byte[bufferSize];
            var guidRgba32 = new Guid("F5C7AD2D-6A8D-43DD-A7A8-A29935261AE9"); // GUID_WICPixelFormat32bppRGBA

            // Fast path: scale straight from the decoder so JPEG can decode at a reduced size
            // (WIC uses the codec's IWICBitmapSourceTransform) instead of inflating every pixel of a
            // 30+ megapixel photo first, then convert the small result to RGBA.
            // Fallback: convert to RGBA first (exotic formats such as CMYK, indexed or float), scale,
            // then convert again, since the Fant scaler hands back BGRA rather than keeping RGBA.
            hr = -1;
            if (needsScale)
            {
                hr = TryWicCopy(factory, frame, scaleFirst: true, targetW, targetH, ref guidRgba32, stride, bufferSize, rgba, comObjects);
            }
            if (hr != 0)
            {
                hr = TryWicCopy(factory, frame, scaleFirst: false, needsScale ? targetW : 0, needsScale ? targetH : 0, ref guidRgba32, stride, bufferSize, rgba, comObjects);
            }
            if (hr != 0) return false;
        }
        catch
        {
            return false;
        }
        finally
        {
            for (int i = comObjects.Count - 1; i >= 0; i--) Marshal.ReleaseComObject(comObjects[i]);
            if (frame is not null) Marshal.ReleaseComObject(frame);
            if (decoder is not null) Marshal.ReleaseComObject(decoder);
            if (factory is not null) Marshal.ReleaseComObject(factory);
        }

        if (rgba is null || targetW == 0 || targetH == 0) return false;
        try
        {
            // Write after releasing WIC COM handles so in-place replacement (inputPath == outPngPath) never hits a Windows lock
            WriteAtomic(outPngPath, EncodeRgbaToPng(rgba, (int)targetW, (int)targetH));
            outputWidth = (int)targetW;
            outputHeight = (int)targetH;
            return true;
        }
        catch
        {
            return false;
        }
    }

    /// <summary>
    /// Builds one WIC pipeline ending in 32bppRGBA at targetW x targetH (0 = no scaling) and copies its
    /// pixels into <paramref name="rgba"/>. Every COM object created is added to <paramref name="comObjects"/>
    /// so the caller releases them. Returns the failing HRESULT, or 0.
    /// </summary>
    private static int TryWicCopy(
        IWICImagingFactory factory,
        IWICBitmapFrameDecode frame,
        bool scaleFirst,
        uint targetW,
        uint targetH,
        ref Guid guidRgba32,
        uint stride,
        uint bufferSize,
        byte[] rgba,
        List<object> comObjects)
    {
        try
        {
            IWICBitmapSource source = frame;
            int hr;
            if (scaleFirst || targetW == 0)
            {
                if (targetW != 0)
                {
                    hr = factory.CreateBitmapScaler(out var scaler);
                    if (hr != 0 || scaler is null) return hr != 0 ? hr : -1;
                    comObjects.Add(scaler);
                    hr = scaler.Initialize(source, targetW, targetH, 3 /*WICBitmapInterpolationModeFant*/);
                    if (hr != 0) return hr;
                    source = scaler;
                }
            }
            else
            {
                hr = factory.CreateFormatConverter(out var pre);
                if (hr != 0 || pre is null) return hr != 0 ? hr : -1;
                comObjects.Add(pre);
                hr = pre.Initialize(source, ref guidRgba32, 0, IntPtr.Zero, 0.0, 0);
                if (hr != 0) return hr;
                hr = factory.CreateBitmapScaler(out var scaler);
                if (hr != 0 || scaler is null) return hr != 0 ? hr : -1;
                comObjects.Add(scaler);
                hr = scaler.Initialize(pre, targetW, targetH, 3 /*WICBitmapInterpolationModeFant*/);
                if (hr != 0) return hr;
                source = scaler;
            }

            hr = factory.CreateFormatConverter(out var converter);
            if (hr != 0 || converter is null) return hr != 0 ? hr : -1;
            comObjects.Add(converter);
            hr = converter.Initialize(source, ref guidRgba32, 0, IntPtr.Zero, 0.0, 0);
            if (hr != 0) return hr;

            // Pass a raw pinned pointer: a byte[] parameter on a [ComImport] interface is marshaled as a
            // SAFEARRAY, so WIC would write the pixels over the SAFEARRAY header and corrupt the native heap.
            unsafe
            {
                fixed (byte* pRgba = rgba)
                {
                    return converter.CopyPixels(IntPtr.Zero, stride, bufferSize, (IntPtr)pRgba);
                }
            }
        }
        catch (Exception ex)
        {
            return ex.HResult != 0 ? ex.HResult : -1;
        }
    }

    [ComImport, Guid("EC5EC8A9-C395-4314-9C77-54D7A935FF70"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IWICImagingFactory
    {
        [PreserveSig]
        int CreateDecoderFromFilename(
            [MarshalAs(UnmanagedType.LPWStr)] string wzFilename,
            IntPtr pguidVendor,
            uint dwDesiredAccess,
            uint metadataOptions,
            out IWICBitmapDecoder ppIDecoder);

        [PreserveSig] int CreateDecoderFromStream(IntPtr pIStream, IntPtr pguidVendor, uint metadataOptions, out IntPtr ppIDecoder);
        [PreserveSig] int CreateDecoderFromFileHandle(IntPtr hFile, IntPtr pguidVendor, uint metadataOptions, out IntPtr ppIDecoder);
        [PreserveSig] int CreateComponentInfo(ref Guid clsidComponent, out IntPtr ppIInfo);
        [PreserveSig] int CreateDecoder(ref Guid guidContainerFormat, IntPtr pguidVendor, out IntPtr ppIDecoder);
        [PreserveSig] int CreateEncoder(ref Guid guidContainerFormat, IntPtr pguidVendor, out IntPtr ppIEncoder);
        [PreserveSig] int CreatePalette(out IntPtr ppIPalette);
        [PreserveSig] int CreateFormatConverter(out IWICFormatConverter ppIFormatConverter);
        [PreserveSig] int CreateBitmapScaler(out IWICBitmapScaler ppIBitmapScaler);
    }

    [ComImport, Guid("9EDDE9E7-8DEE-47EA-99DF-E6FAF2ED44BF"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IWICBitmapDecoder
    {
        [PreserveSig] int QueryCapability(IntPtr pIStream, out uint pdwCapability);
        [PreserveSig] int Initialize(IntPtr pIStream, uint cacheOptions);
        [PreserveSig] int GetContainerFormat(out Guid pguidContainerFormat);
        [PreserveSig] int GetDecoderInfo(out IntPtr ppIDecoderInfo);
        [PreserveSig] int CopyPalette(IntPtr pIPalette);
        [PreserveSig] int GetMetadataQueryReader(out IntPtr ppIMetadataQueryReader);
        [PreserveSig] int GetPreview(out IntPtr ppIBitmapSource);
        [PreserveSig] int GetColorContexts(uint cCount, IntPtr ppIColorContexts, out uint pcActualCount);
        [PreserveSig] int GetThumbnail(out IntPtr ppIThumbnail);
        [PreserveSig] int GetFrameCount(out uint pCount);
        [PreserveSig] int GetFrame(uint index, out IWICBitmapFrameDecode ppIBitmapFrame);
    }

    [ComImport, Guid("00000120-A8F2-4877-BA0A-FD2B6645FB94"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IWICBitmapSource
    {
        [PreserveSig] int GetSize(out uint puiWidth, out uint puiHeight);
        [PreserveSig] int GetPixelFormat(out Guid pPixelFormat);
        [PreserveSig] int GetResolution(out double pDpiX, out double pDpiY);
        [PreserveSig] int CopyPalette(IntPtr pIPalette);
        [PreserveSig] int CopyPixels(IntPtr prc, uint cbStride, uint cbBufferSize, IntPtr pbBuffer);
    }

    [ComImport, Guid("3B16811B-6A43-4EC9-A813-3D930C13B940"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IWICBitmapFrameDecode : IWICBitmapSource
    {
        [PreserveSig] new int GetSize(out uint puiWidth, out uint puiHeight);
        [PreserveSig] new int GetPixelFormat(out Guid pPixelFormat);
        [PreserveSig] new int GetResolution(out double pDpiX, out double pDpiY);
        [PreserveSig] new int CopyPalette(IntPtr pIPalette);
        [PreserveSig] new int CopyPixels(IntPtr prc, uint cbStride, uint cbBufferSize, IntPtr pbBuffer);
    }

    [ComImport, Guid("00000301-A8F2-4877-BA0A-FD2B6645FB94"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IWICFormatConverter : IWICBitmapSource
    {
        [PreserveSig] new int GetSize(out uint puiWidth, out uint puiHeight);
        [PreserveSig] new int GetPixelFormat(out Guid pPixelFormat);
        [PreserveSig] new int GetResolution(out double pDpiX, out double pDpiY);
        [PreserveSig] new int CopyPalette(IntPtr pIPalette);
        [PreserveSig] new int CopyPixels(IntPtr prc, uint cbStride, uint cbBufferSize, IntPtr pbBuffer);
        [PreserveSig]
        int Initialize(IWICBitmapSource pISource, ref Guid dstFormat, uint dither, IntPtr pIPalette, double alphaThresholdPercent, uint paletteTranslate);
    }

    [ComImport, Guid("00000302-A8F2-4877-BA0A-FD2B6645FB94"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IWICBitmapScaler : IWICBitmapSource
    {
        [PreserveSig] new int GetSize(out uint puiWidth, out uint puiHeight);
        [PreserveSig] new int GetPixelFormat(out Guid pPixelFormat);
        [PreserveSig] new int GetResolution(out double pDpiX, out double pDpiY);
        [PreserveSig] new int CopyPalette(IntPtr pIPalette);
        [PreserveSig] new int CopyPixels(IntPtr prc, uint cbStride, uint cbBufferSize, IntPtr pbBuffer);
        [PreserveSig]
        int Initialize(IWICBitmapSource pISource, uint uiWidth, uint uiHeight, uint mode);
    }

    // =========================================================================
    // Pure-C# Minimal RGBA -> PNG Encoder (Zero System.Drawing Dependency)
    // =========================================================================

    private static byte[] EncodeRgbaToPng(byte[] rgba, int width, int height)
    {
        using var ms = new MemoryStream(width * height + 1024);
        ms.Write(new byte[] { 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A });

        var ihdr = new byte[13];
        BinaryPrimitives.WriteInt32BigEndian(ihdr.AsSpan(0, 4), width);
        BinaryPrimitives.WriteInt32BigEndian(ihdr.AsSpan(4, 4), height);
        ihdr[8] = 8; // bit depth
        ihdr[9] = 6; // RGBA
        WritePngChunk(ms, "IHDR", ihdr);

        using (var idatStream = new MemoryStream())
        {
            using (var zlib = new ZLibStream(idatStream, CompressionLevel.Fastest, leaveOpen: true))
            {
                int rowBytes = width * 4;
                var rowBuf = new byte[rowBytes + 1];
                rowBuf[0] = 0; // Filter None
                for (int y = 0; y < height; y++)
                {
                    Buffer.BlockCopy(rgba, y * rowBytes, rowBuf, 1, rowBytes);
                    zlib.Write(rowBuf, 0, rowBuf.Length);
                }
            }
            WritePngChunk(ms, "IDAT", idatStream.ToArray());
        }

        WritePngChunk(ms, "IEND", Array.Empty<byte>());
        return ms.ToArray();
    }

    private static void WritePngChunk(Stream s, string type, byte[] data)
    {
        Span<byte> lenBuf = stackalloc byte[4];
        BinaryPrimitives.WriteInt32BigEndian(lenBuf, data.Length);
        s.Write(lenBuf);
        var typeBytes = Encoding.ASCII.GetBytes(type);
        s.Write(typeBytes);
        if (data.Length > 0) s.Write(data);

        uint crc = 0xFFFFFFFFu;
        crc = UpdateCrc32(crc, typeBytes);
        crc = UpdateCrc32(crc, data);
        crc ^= 0xFFFFFFFFu;
        Span<byte> crcBuf = stackalloc byte[4];
        BinaryPrimitives.WriteUInt32BigEndian(crcBuf, crc);
        s.Write(crcBuf);
    }

    private static readonly uint[] CrcTable = BuildCrcTable();

    private static uint[] BuildCrcTable()
    {
        var table = new uint[256];
        for (uint n = 0; n < 256; n++)
        {
            uint c = n;
            for (int k = 0; k < 8; k++) c = (c & 1) != 0 ? 0xEDB88320u ^ (c >> 1) : c >> 1;
            table[n] = c;
        }
        return table;
    }

    private static uint UpdateCrc32(uint crc, ReadOnlySpan<byte> data)
    {
        foreach (byte b in data) crc = CrcTable[(crc ^ b) & 0xFF] ^ (crc >> 8);
        return crc;
    }

    private static void FlipVerticalRgba(byte[] rgba, int width, int height)
    {
        int stride = width * 4;
        var tmp = new byte[stride];
        for (int y = 0; y < height / 2; y++)
        {
            int top = y * stride;
            int bot = (height - 1 - y) * stride;
            Buffer.BlockCopy(rgba, top, tmp, 0, stride);
            Buffer.BlockCopy(rgba, bot, rgba, top, stride);
            Buffer.BlockCopy(tmp, 0, rgba, bot, stride);
        }
    }

    private static ushort ReadU16BE(BinaryReader br)
    {
        var b = br.ReadBytes(2);
        return b.Length == 2 ? BinaryPrimitives.ReadUInt16BigEndian(b) : (ushort)0;
    }

    private static uint ReadU32BE(BinaryReader br)
    {
        var b = br.ReadBytes(4);
        return b.Length == 4 ? BinaryPrimitives.ReadUInt32BigEndian(b) : 0u;
    }

    private static FileStream OpenSharedRead(string path) =>
        new(WindowsPathSanitizer.ToLongPath(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);

    private static byte[]? ReadAllBytesShared(string path, long maxBytes)
    {
        using var fs = OpenSharedRead(path);
        if (fs.Length > maxBytes) return null;
        var len = (int)fs.Length;
        var buf = new byte[len];
        int read = ReadFully(fs, buf, 0, len);
        return read == len ? buf : buf[..read];
    }

    private static void PublishTempFile(string tempPath, string destPath)
    {
        try
        {
            File.Move(tempPath, destPath, overwrite: true);
        }
        catch (IOException)
        {
            if (!File.Exists(destPath)) throw;
        }
        PreviewCacheManager.Shared.NoteDerivedFileWritten(destPath);
    }

    private static void WriteAtomicSpan(string destPath, ReadOnlySpan<byte> data)
    {
        var tmp = destPath + $".tmp.{Guid.NewGuid():N}";
        try
        {
            using (var fs = new FileStream(tmp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                fs.Write(data);
            }
            PublishTempFile(tmp, destPath);
        }
        finally
        {
            WindowsPathSanitizer.SafeDeleteFile(tmp, maxRetries: 1);
        }
    }

    private static void CopyBounded(Stream src, Stream dst, int maxBytes)
    {
        var buf = new byte[16384];
        int total = 0;
        int read;
        while ((read = src.Read(buf, 0, Math.Min(buf.Length, maxBytes - total))) > 0)
        {
            dst.Write(buf, 0, read);
            total += read;
            if (total >= maxBytes)
            {
                if (src.ReadByte() >= 0)
                    throw new InvalidOperationException("Decompressed preview exceeds safety limit.");
                break;
            }
        }
    }

    internal static (int Width, int Height) ComputeScaledDimensions(int width, int height, int maxDimension)
    {
        if (width <= 0 || height <= 0 || maxDimension <= 0) return (width, height);
        if (width <= maxDimension && height <= maxDimension) return (width, height);
        double scale = Math.Min((double)maxDimension / width, (double)maxDimension / height);
        return (Math.Max(1, (int)Math.Round(width * scale)), Math.Max(1, (int)Math.Round(height * scale)));
    }

    internal static (byte[] Rgba, int Width, int Height) DownscaleRgba(byte[] src, int srcW, int srcH, int maxDimension)
    {
        var (dstW, dstH) = ComputeScaledDimensions(srcW, srcH, maxDimension);
        if (dstW == srcW && dstH == srcH) return (src, srcW, srcH);

        var dst = new byte[dstW * dstH * 4];
        for (int dy = 0; dy < dstH; dy++)
        {
            int y0 = dy * srcH / dstH;
            int y1 = Math.Min(srcH, Math.Max(y0 + 1, (dy + 1) * srcH / dstH));
            for (int dx = 0; dx < dstW; dx++)
            {
                int x0 = dx * srcW / dstW;
                int x1 = Math.Min(srcW, Math.Max(x0 + 1, (dx + 1) * srcW / dstW));
                long r = 0, g = 0, b = 0, a = 0;
                int count = 0;
                for (int sy = y0; sy < y1; sy++)
                {
                    int rowOff = sy * srcW * 4;
                    for (int sx = x0; sx < x1; sx++)
                    {
                        int off = rowOff + sx * 4;
                        r += src[off];
                        g += src[off + 1];
                        b += src[off + 2];
                        a += src[off + 3];
                        count++;
                    }
                }
                int dstOff = (dy * dstW + dx) * 4;
                dst[dstOff] = (byte)(r / count);
                dst[dstOff + 1] = (byte)(g / count);
                dst[dstOff + 2] = (byte)(b / count);
                dst[dstOff + 3] = (byte)(a / count);
            }
        }
        return (dst, dstW, dstH);
    }

    private static void Touch(string path)
    {
        try { File.SetLastWriteTimeUtc(path, DateTime.UtcNow); } catch { }
    }

    private static void WriteAtomic(string path, byte[] bytes) =>
        WriteAtomicSpan(path, bytes);
}
