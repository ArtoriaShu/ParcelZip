using System.Buffers.Binary;
using System.Text;

namespace ParcelZip.Core.Services;

/// <summary>A decoded picture: either straight RGBA pixels or an embedded PNG that can be served as it is.</summary>
internal sealed record DecodedPreviewImage(int Width, int Height, byte[]? Rgba, byte[]? Png);

/// <summary>
/// Pure-C# decoders for mainstream images that neither Chromium nor WIC handles reliably: ICO / CUR (largest entry,
/// AND masks, all-zero alpha, damaged headers), QOI, PCX and XBM. Same behaviour as PreviewImageDecoder on macOS.
/// </summary>
internal static class PreviewFormatDecoders
{
    private const int MaxPixels = 64_000_000;

    public static bool Handles(string ext) => ext is "ico" or "cur" or "qoi" or "pcx" or "xbm";

    /// <param name="targetDimension">Icons only: prefer the smallest entry at least this large (thumbnails).</param>
    public static DecodedPreviewImage? Decode(byte[] data, string ext, int? targetDimension = null)
    {
        try
        {
            return ext switch
            {
                "ico" or "cur" => DecodeIcon(data, targetDimension),
                "qoi" => DecodeQoi(data),
                "pcx" => DecodePcx(data),
                "xbm" => DecodeXbm(Encoding.Latin1.GetString(data)),
                _ => null
            };
        }
        catch (Exception ex) when (ex is ArgumentException or IndexOutOfRangeException or OverflowException or FormatException)
        {
            return null; // truncated or malformed file
        }
    }

    /// <summary>True for SVG markup, whatever the file is called.</summary>
    public static bool LooksLikeSvg(ReadOnlySpan<byte> head)
    {
        var text = Encoding.UTF8.GetString(head[..Math.Min(head.Length, 1024)]);
        return text.TrimStart('﻿', ' ', '\t', '\r', '\n').StartsWith('<') && text.Contains("<svg", StringComparison.OrdinalIgnoreCase);
    }

    // ---- ICO / CUR ---------------------------------------------------------------------------------------------

    private readonly record struct IconEntry(int Start, int End, int Width, int Height, int Bits, bool IsPng);

    private static DecodedPreviewImage? DecodeIcon(byte[] b, int? targetDimension)
    {
        // Some writers leave junk in the reserved / type words; the directory below is what matters.
        if (b.Length < 22 || b[1] != 0 || b[2] > 2 || b[3] != 0) return null;
        int count = Math.Min(U16(b, 4), (b.Length - 6) / 16);
        var entries = new List<IconEntry>();
        for (int i = 0; i < count; i++)
        {
            int entry = 6 + i * 16;
            uint declared = U32(b, entry + 8), offset = U32(b, entry + 12);
            if (offset < 22 || offset + 24L > b.Length) continue;
            int start = (int)offset;
            // The declared size may be zero or run past the end of the file.
            int end = declared > 0 ? (int)Math.Min(b.Length, offset + (long)declared) : b.Length;
            if (end - start < 24) continue;
            if (b[start] == 0x89 && b[start + 1] == 0x50 && b[start + 2] == 0x4E && b[start + 3] == 0x47)
            {
                int pw = BinaryPrimitives.ReadInt32BigEndian(b.AsSpan(start + 16, 4));
                int ph = BinaryPrimitives.ReadInt32BigEndian(b.AsSpan(start + 20, 4));
                if (pw is > 0 and <= 16384 && ph is > 0 and <= 16384) entries.Add(new IconEntry(start, end, pw, ph, 32, true));
                continue;
            }
            uint header = U32(b, start);
            if (!(header == 12 || header is >= 40 and <= 256) || start + header >= end) continue;
            int width = header == 12 ? U16(b, start + 4) : I32(b, start + 4);
            long rawHeight = header == 12 ? U16(b, start + 6) : Math.Abs((long)I32(b, start + 8));
            int bits = header == 12 ? U16(b, start + 10) : U16(b, start + 14);
            // The DIB height covers the colour and mask bitmaps, except in files that forgot to double it.
            int listed = b[entry + 1] == 0 ? 256 : b[entry + 1];
            long height = rawHeight == listed && rawHeight == width ? rawHeight : rawHeight / 2;
            if (width is > 0 and <= 4096 && height is > 0 and <= 4096)
                entries.Add(new IconEntry(start, end, width, (int)height, bits, false));
        }

        var ordered = entries.OrderByDescending(e => (long)e.Width * e.Height).ThenByDescending(e => e.Bits).ToList();
        if (targetDimension is { } target)
        {
            // A thumbnail needs no 256 px entry: the smallest that is large enough first, then the rest by size.
            var enough = ordered.Where(e => Math.Max(e.Width, e.Height) >= target)
                .OrderBy(e => (long)e.Width * e.Height).ThenByDescending(e => e.Bits).ToList();
            ordered = enough.Concat(ordered.Except(enough)).ToList();
        }
        foreach (var e in ordered)
        {
            if (e.IsPng)
            {
                if (IsValidPngPayload(b.AsSpan(e.Start, e.End - e.Start)))
                    return new DecodedPreviewImage(e.Width, e.Height, null, b[e.Start..e.End]);
                continue;
            }
            if (DecodeIconBitmap(b, e) is { } rgba) return new DecodedPreviewImage(e.Width, e.Height, rgba, null);
        }
        return null;
    }

    private static bool IsValidPngPayload(ReadOnlySpan<byte> png)
    {
        if (png.Length < 45) return false;
        ReadOnlySpan<byte> sig = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
        if (!png[..8].SequenceEqual(sig)) return false;
        int pos = 8;
        bool sawIhdr = false, sawIdat = false, sawIend = false;
        while (pos + 12 <= png.Length)
        {
            uint len = BinaryPrimitives.ReadUInt32BigEndian(png.Slice(pos, 4));
            if (len > (uint)(png.Length - pos - 12)) return false;
            var type = png.Slice(pos + 4, 4);
            if (!sawIhdr)
            {
                if (!type.SequenceEqual("IHDR"u8) || len != 13) return false;
                sawIhdr = true;
            }
            else if (type.SequenceEqual("IDAT"u8))
            {
                if (len > 0) sawIdat = true;
            }
            else if (type.SequenceEqual("IEND"u8))
            {
                if (len != 0) return false;
                sawIend = true;
                break;
            }
            pos += 12 + (int)len;
        }
        return sawIhdr && sawIdat && sawIend;
    }

    private static byte[]? DecodeIconBitmap(byte[] b, IconEntry e)
    {
        if (e.Bits is not (1 or 4 or 8 or 16 or 24 or 32)) return null;
        int header = (int)U32(b, e.Start);
        uint compression = header >= 40 ? U32(b, e.Start + 16) : 0;
        if (compression != 0 && !(compression == 3 && e.Bits is 16 or 32)) return null;
        bool topDown = header >= 40 && I32(b, e.Start + 8) < 0;

        int pos = e.Start + header;
        uint[] masks = e.Bits == 16 ? [0x7C00, 0x03E0, 0x001F] : [0xFF0000, 0x00FF00, 0x0000FF];
        if (compression == 3)
        {
            int at = e.Start + 40; // V4 / V5 headers hold the masks at the same place
            if (at + 12 > e.End) return null;
            masks = [U32(b, at), U32(b, at + 4), U32(b, at + 8)];
            if (header == 40) pos += 12;
        }
        int palette = pos, paletteStride = header == 12 ? 3 : 4, paletteCount = 0;
        if (e.Bits <= 8)
        {
            uint used = header >= 40 ? U32(b, e.Start + 32) : 0;
            paletteCount = used > 0 && used <= 1u << e.Bits ? (int)used : 1 << e.Bits;
            pos += paletteCount * paletteStride;
        }
        int rowBytes = (e.Width * e.Bits + 31) / 32 * 4, maskRowBytes = (e.Width + 31) / 32 * 4;
        if ((long)pos + (long)rowBytes * e.Height > e.End) return null;
        int mask = pos + rowBytes * e.Height;
        bool hasMask = (long)mask + (long)maskRowBytes * e.Height <= e.End;

        var rgba = new byte[e.Width * e.Height * 4];
        bool hasAlpha = false;
        for (int y = 0; y < e.Height; y++)
        {
            int row = pos + (topDown ? y : e.Height - 1 - y) * rowBytes;
            for (int x = 0; x < e.Width; x++)
            {
                int o = (y * e.Width + x) * 4;
                if (e.Bits == 24 || (e.Bits == 32 && compression == 0))
                {
                    int p = row + x * (e.Bits / 8);
                    rgba[o] = b[p + 2]; rgba[o + 1] = b[p + 1]; rgba[o + 2] = b[p];
                    if (e.Bits == 32) hasAlpha |= (rgba[o + 3] = b[p + 3]) != 0;
                }
                else if (e.Bits >= 16)
                {
                    uint value = e.Bits == 16 ? (uint)U16(b, row + x * 2) : U32(b, row + x * 4);
                    for (int c = 0; c < 3; c++) rgba[o + c] = Channel(value, masks[c]);
                }
                else
                {
                    int index = (b[row + x * e.Bits / 8] >> (8 - e.Bits - x * e.Bits % 8)) & ((1 << e.Bits) - 1);
                    if (index >= paletteCount) continue;
                    int p = palette + index * paletteStride;
                    rgba[o] = b[p + 2]; rgba[o + 1] = b[p + 1]; rgba[o + 2] = b[p];
                }
            }
        }
        if (hasAlpha) return rgba;

        bool visible = false;
        for (int y = 0; y < e.Height; y++)
        {
            int row = mask + (topDown ? y : e.Height - 1 - y) * maskRowBytes;
            for (int x = 0; x < e.Width; x++)
            {
                bool transparent = hasMask && ((b[row + x / 8] >> (7 - x % 8)) & 1) == 1;
                rgba[(y * e.Width + x) * 4 + 3] = transparent ? (byte)0 : (byte)255;
                visible |= !transparent;
            }
        }
        if (!visible)
        {
            // Pure "invert the screen" cursors (the classic I-beam) have no opaque pixel: draw them in black.
            for (int o = 0; o < rgba.Length; o += 4)
            {
                if ((rgba[o] | rgba[o + 1] | rgba[o + 2]) == 0) continue;
                rgba[o] = rgba[o + 1] = rgba[o + 2] = 0;
                rgba[o + 3] = 255;
            }
        }
        return rgba;
    }

    private static byte Channel(uint value, uint mask)
    {
        if (mask == 0) return 0;
        int shift = System.Numerics.BitOperations.TrailingZeroCount(mask);
        return (byte)Math.Min(255UL, (ulong)((value & mask) >> shift) * 255 / (mask >> shift));
    }

    // ---- QOI ---------------------------------------------------------------------------------------------------

    private static DecodedPreviewImage? DecodeQoi(byte[] b)
    {
        if (b.Length < 22 || !b.AsSpan(0, 4).SequenceEqual("qoif"u8)) return null;
        int width = BinaryPrimitives.ReadInt32BigEndian(b.AsSpan(4, 4)), height = BinaryPrimitives.ReadInt32BigEndian(b.AsSpan(8, 4));
        if (!ValidSize(width, height)) return null;
        var rgba = new byte[width * height * 4];
        var seen = new (byte R, byte G, byte B, byte A)[64];
        (byte R, byte G, byte B, byte A) px = (0, 0, 0, 255);
        int pos = 14, run = 0;
        for (int o = 0; o < rgba.Length; o += 4)
        {
            if (run > 0)
            {
                run--;
            }
            else
            {
                byte tag = b[pos++];
                if (tag >= 0xFE)
                {
                    px = (b[pos], b[pos + 1], b[pos + 2], tag == 0xFF ? b[pos + 3] : px.A);
                    pos += tag == 0xFF ? 4 : 3;
                }
                else if (tag >> 6 == 0)
                {
                    px = seen[tag];
                }
                else if (tag >> 6 == 1)
                {
                    px = ((byte)(px.R + (tag >> 4 & 3) - 2), (byte)(px.G + (tag >> 2 & 3) - 2), (byte)(px.B + (tag & 3) - 2), px.A);
                }
                else if (tag >> 6 == 2)
                {
                    byte next = b[pos++];
                    int green = (tag & 0x3F) - 32;
                    px = ((byte)(px.R + green - 8 + (next >> 4)), (byte)(px.G + green), (byte)(px.B + green - 8 + (next & 0x0F)), px.A);
                }
                else
                {
                    run = tag & 0x3F;
                }
                seen[(px.R * 3 + px.G * 5 + px.B * 7 + px.A * 11) % 64] = px;
            }
            rgba[o] = px.R; rgba[o + 1] = px.G; rgba[o + 2] = px.B; rgba[o + 3] = px.A;
        }
        return new DecodedPreviewImage(width, height, rgba, null);
    }

    // ---- PCX ---------------------------------------------------------------------------------------------------

    private static DecodedPreviewImage? DecodePcx(byte[] b)
    {
        if (b.Length <= 128 || b[0] != 0x0A) return null;
        int bits = b[3], planes = b[65], rowBytes = U16(b, 66);
        int width = U16(b, 8) - U16(b, 4) + 1, height = U16(b, 10) - U16(b, 6) + 1;
        if (!ValidSize(width, height) || !((bits == 8 && planes is 1 or 3 or 4) || (bits == 1 && planes is >= 1 and <= 4))) return null;
        if ((long)rowBytes * 8 < (long)width * bits || (long)rowBytes * planes * height > MaxPixels * 4L) return null;
        int lineBytes = rowBytes * planes;
        var raw = new byte[lineBytes * height];
        int pos = 128, written = 0;
        while (written < raw.Length && pos < b.Length)
        {
            byte value = b[pos++];
            int count = 1;
            if (b[2] == 1 && value >= 0xC0)
            {
                if (pos >= b.Length) break;
                count = value & 0x3F;
                value = b[pos++];
            }
            count = Math.Min(count, raw.Length - written);
            raw.AsSpan(written, count).Fill(value);
            written += count;
        }
        if (written < raw.Length) return null;
        int palette = b.Length >= 128 + 769 && b[^769] == 0x0C ? b.Length - 768 : -1;
        var rgba = new byte[width * height * 4];
        for (int y = 0; y < height; y++)
        {
            int line = y * lineBytes;
            for (int x = 0; x < width; x++)
            {
                int o = (y * width + x) * 4;
                rgba[o + 3] = 255;
                if (bits == 8 && planes >= 3)
                {
                    for (int c = 0; c < 3; c++) rgba[o + c] = raw[line + c * rowBytes + x];
                }
                else if (bits == 8)
                {
                    int index = raw[line + x];
                    for (int c = 0; c < 3; c++) rgba[o + c] = palette < 0 ? (byte)index : b[palette + index * 3 + c];
                }
                else
                {
                    int index = 0;
                    for (int plane = 0; plane < planes; plane++) index |= ((raw[line + plane * rowBytes + x / 8] >> (7 - x % 8)) & 1) << plane;
                    for (int c = 0; c < 3; c++) rgba[o + c] = planes == 1 ? (byte)(index * 255) : b[16 + index * 3 + c];
                }
            }
        }
        return new DecodedPreviewImage(width, height, rgba, null);
    }

    // ---- XBM ---------------------------------------------------------------------------------------------------

    private static DecodedPreviewImage? DecodeXbm(string text)
    {
        int open = text.IndexOf('{');
        if (open < 0) return null;
        int headerLen = Math.Min(open, 8192);
        var header = text.AsSpan(0, headerLen);
        int width = 0, height = 0;
        int lineStart = 0, linesChecked = 0;
        while (lineStart < header.Length && linesChecked < 64)
        {
            int nl = header[lineStart..].IndexOf('\n');
            var line = nl >= 0 ? header.Slice(lineStart, nl) : header[lineStart..];
            lineStart = nl >= 0 ? lineStart + nl + 1 : header.Length;
            linesChecked++;
            var words = line.ToString().Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
            if (words.Length < 3 || words[0] != "#define" || !int.TryParse(words[2], out int value)) continue;
            if (words[1].EndsWith("width", StringComparison.Ordinal)) width = value;
            else if (words[1].EndsWith("height", StringComparison.Ordinal)) height = value;
        }
        if (!ValidSize(width, height)) return null;
        int unit = header.Contains("short".AsSpan(), StringComparison.Ordinal) ? 2 : 1; // X10 files use 16-bit words
        int rowBytes = (width + unit * 8 - 1) / (unit * 8) * unit;
        var raw = new byte[rowBytes * height];
        int filled = 0;
        var body = text.AsSpan(open + 1);
        int idx = 0;
        while (idx < body.Length && filled < raw.Length)
        {
            char c = body[idx];
            if (c == '}') break;
            if (c is ',' or ';' or ' ' or '\t' or '\r' or '\n') { idx++; continue; }
            int start = idx;
            while (idx < body.Length && body[idx] is not (',' or '}' or ';' or ' ' or '\t' or '\r' or '\n')) idx++;
            var token = body.Slice(start, idx - start);
            bool ok = token.StartsWith("0x".AsSpan(), StringComparison.OrdinalIgnoreCase)
                ? int.TryParse(token[2..], System.Globalization.NumberStyles.HexNumber, System.Globalization.CultureInfo.InvariantCulture, out int value)
                : int.TryParse(token, System.Globalization.NumberStyles.Integer, System.Globalization.CultureInfo.InvariantCulture, out value);
            if (!ok) return null;
            raw[filled++] = (byte)value;
            if (unit == 2 && filled < raw.Length) raw[filled++] = (byte)(value >> 8);
        }
        if (filled < raw.Length) return null;
        var rgba = new byte[width * height * 4];
        for (int y = 0; y < height; y++)
        {
            for (int x = 0; x < width; x++)
            {
                byte gray = ((raw[y * rowBytes + x / 8] >> (x % 8)) & 1) == 1 ? (byte)0 : (byte)255;
                rgba.AsSpan((y * width + x) * 4, 3).Fill(gray);
                rgba[(y * width + x) * 4 + 3] = 255;
            }
        }
        return new DecodedPreviewImage(width, height, rgba, null);
    }

    private static bool ValidSize(int width, int height) =>
        width is > 0 and <= 32768 && height is > 0 and <= 32768 && (long)width * height <= MaxPixels;

    private static int U16(byte[] b, int i) => BinaryPrimitives.ReadUInt16LittleEndian(b.AsSpan(i, 2));
    private static uint U32(byte[] b, int i) => BinaryPrimitives.ReadUInt32LittleEndian(b.AsSpan(i, 4));
    private static int I32(byte[] b, int i) => BinaryPrimitives.ReadInt32LittleEndian(b.AsSpan(i, 4));
}

/// <summary>
/// Decides which audio files Chromium's &lt;audio&gt; element cannot play, and converts AIFF without any codec.
/// Everything else on that list goes through Media Foundation in the app.
/// </summary>
public static class AudioPreviewConverter
{
    public static bool NeedsConversion(string path, string extension)
    {
        var ext = extension.TrimStart('.').ToLowerInvariant();
        if (ext is "aiff" or "aif" or "aifc" or "wma" or "amr" or "ac3" or "alac" or "caf" or "ape" or "wv" or "mpc" or "dts") return true;
        return ext == "wav" && !IsBrowserPlayableWav(path);
    }

    /// <summary>
    /// A WAV is only a container: Chromium plays PCM, float, A-law and mu-law, but not ADPCM, GSM or MP3 inside it.
    /// Files that are not really RIFF are left to the browser, which identifies them by content.
    /// </summary>
    internal static bool IsBrowserPlayableWav(string path)
    {
        try
        {
            using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            Span<byte> head = stackalloc byte[12];
            if (fs.ReadAtLeast(head, 12, throwOnEndOfStream: false) < 12 || !head[..4].SequenceEqual("RIFF"u8) || !head[8..].SequenceEqual("WAVE"u8))
                return !head[..4].SequenceEqual("RF64"u8);
            Span<byte> chunk = stackalloc byte[8];
            Span<byte> format = stackalloc byte[26];
            for (int i = 0; i < 64 && fs.ReadAtLeast(chunk, 8, throwOnEndOfStream: false) == 8; i++)
            {
                uint size = BinaryPrimitives.ReadUInt32LittleEndian(chunk[4..]);
                if (chunk[..4].SequenceEqual("fmt "u8))
                {
                    int read = fs.ReadAtLeast(format[..(int)Math.Min(size, 26)], (int)Math.Min(size, 26), throwOnEndOfStream: false);
                    if (read < 2) return true;
                    int tag = BinaryPrimitives.ReadUInt16LittleEndian(format);
                    if (tag == 0xFFFE && read == 26) tag = BinaryPrimitives.ReadUInt16LittleEndian(format[24..]);
                    return tag is 1 or 3 or 6 or 7;
                }
                fs.Seek(size + (size & 1), SeekOrigin.Current);
            }
        }
        catch (IOException) { }
        return true;
    }

    /// <summary>AIFF, and AIFC holding plain or byte-swapped PCM, rewritten as WAV. False for anything else.</summary>
    public static bool TryConvertAiff(string path, string outputPath, CancellationToken cancellationToken = default)
    {
        try
        {
            cancellationToken.ThrowIfCancellationRequested();
            using var input = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var head = new byte[12];
            if (input.ReadAtLeast(head, 12, throwOnEndOfStream: false) < 12 || !head.AsSpan(0, 4).SequenceEqual("FORM"u8)) return false;
            bool isAifc = head.AsSpan(8).SequenceEqual("AIFC"u8);
            if (!isAifc && !head.AsSpan(8).SequenceEqual("AIFF"u8)) return false;

            int channels = 0, bits = 0;
            uint rate = 0;
            bool littleEndian = false;
            long dataStart = 0, dataLength = 0;
            var chunk = new byte[8];
            while (input.ReadAtLeast(chunk, 8, throwOnEndOfStream: false) == 8)
            {
                uint size = BinaryPrimitives.ReadUInt32BigEndian(chunk.AsSpan(4));
                long body = input.Position;
                if (chunk.AsSpan(0, 4).SequenceEqual("COMM"u8))
                {
                    var comm = new byte[Math.Min(size, 22)];
                    if (input.ReadAtLeast(comm, comm.Length, throwOnEndOfStream: false) < 18) return false;
                    channels = BinaryPrimitives.ReadUInt16BigEndian(comm);
                    bits = BinaryPrimitives.ReadUInt16BigEndian(comm.AsSpan(6));
                    // 80-bit extended float; sample rates are integers well inside 32 bits.
                    int exponent = (BinaryPrimitives.ReadUInt16BigEndian(comm.AsSpan(8)) & 0x7FFF) - 16383;
                    if (exponent is < 0 or > 31) return false;
                    rate = (uint)(BinaryPrimitives.ReadUInt64BigEndian(comm.AsSpan(10)) >> (63 - exponent));
                    if (isAifc)
                    {
                        if (comm.Length < 22) return false;
                        littleEndian = comm.AsSpan(18, 4).SequenceEqual("sowt"u8);
                        if (!littleEndian && !comm.AsSpan(18, 4).SequenceEqual("NONE"u8) && !comm.AsSpan(18, 4).SequenceEqual("twos"u8)) return false;
                    }
                }
                else if (chunk.AsSpan(0, 4).SequenceEqual("SSND"u8))
                {
                    var offset = new byte[4];
                    if (input.ReadAtLeast(offset, 4, throwOnEndOfStream: false) < 4) return false;
                    dataStart = body + 8 + BinaryPrimitives.ReadUInt32BigEndian(offset);
                    dataLength = Math.Min(body + size, input.Length) - dataStart;
                }
                input.Seek(body + size + (size & 1), SeekOrigin.Begin);
            }
            int sample = (bits + 7) / 8;
            if (channels is < 1 or > 32 || sample is < 1 or > 4 || rate == 0 || dataLength <= 0) return false;
            dataLength -= dataLength % (sample * channels);

            var temp = $"{outputPath}.tmp.{Guid.NewGuid():N}";
            try
            {
                using (var output = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    output.Write(WavHeader(channels, rate, sample * 8, (uint)dataLength));
                    input.Seek(dataStart, SeekOrigin.Begin);
                    var buffer = new byte[sample * channels * 8192];
                    for (long remaining = dataLength; remaining > 0;)
                    {
                        cancellationToken.ThrowIfCancellationRequested();
                        int read = input.ReadAtLeast(buffer.AsSpan(0, (int)Math.Min(buffer.Length, remaining)), (int)Math.Min(buffer.Length, remaining), throwOnEndOfStream: false);
                        if (read == 0) break;
                        if (sample == 1)
                        {
                            for (int i = 0; i < read; i++) buffer[i] ^= 0x80; // signed in AIFF, unsigned in WAV
                        }
                        else if (!littleEndian)
                        {
                            for (int i = 0; i + sample <= read; i += sample) buffer.AsSpan(i, sample).Reverse();
                        }
                        output.Write(buffer, 0, read);
                        remaining -= read;
                    }
                }
                cancellationToken.ThrowIfCancellationRequested();
                File.Move(temp, outputPath, overwrite: true);
            }
            finally
            {
                WindowsPathSanitizer.SafeDeleteFile(temp, maxRetries: 1);
            }
            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    public static byte[] WavHeader(int channels, uint sampleRate, int bitsPerSample, uint dataLength)
    {
        var h = new byte[44];
        int block = channels * bitsPerSample / 8;
        "RIFF"u8.CopyTo(h);
        BinaryPrimitives.WriteUInt32LittleEndian(h.AsSpan(4), 36 + dataLength);
        "WAVEfmt "u8.CopyTo(h.AsSpan(8));
        BinaryPrimitives.WriteUInt32LittleEndian(h.AsSpan(16), 16);
        BinaryPrimitives.WriteUInt16LittleEndian(h.AsSpan(20), 1);
        BinaryPrimitives.WriteUInt16LittleEndian(h.AsSpan(22), (ushort)channels);
        BinaryPrimitives.WriteUInt32LittleEndian(h.AsSpan(24), sampleRate);
        BinaryPrimitives.WriteUInt32LittleEndian(h.AsSpan(28), sampleRate * (uint)block);
        BinaryPrimitives.WriteUInt16LittleEndian(h.AsSpan(32), (ushort)block);
        BinaryPrimitives.WriteUInt16LittleEndian(h.AsSpan(34), (ushort)bitsPerSample);
        "data"u8.CopyTo(h.AsSpan(36));
        BinaryPrimitives.WriteUInt32LittleEndian(h.AsSpan(40), dataLength);
        return h;
    }
}

/// <summary>Decides whether a file with an unknown name is readable text (same rules as macOS).</summary>
public static class PreviewTextSniffer
{
    private static readonly UTF8Encoding StrictUtf8 = new(false, throwOnInvalidBytes: true);

    /// <summary>Strict on purpose: valid UTF-8 without control characters, or a UTF-16 / UTF-32 byte order mark.</summary>
    public static bool IsLikelyText(ReadOnlySpan<byte> bytes, bool truncated)
    {
        if (bytes.IsEmpty) return false;
        if (bytes.Length >= 4 &&
            ((bytes[0] == 0xFF && bytes[1] == 0xFE) ||
             (bytes[0] == 0xFE && bytes[1] == 0xFF) ||
             (bytes[0] == 0x00 && bytes[1] == 0x00 && bytes[2] == 0xFE && bytes[3] == 0xFF)))
            return true;
        foreach (var b in bytes)
        {
            if ((b < 0x20 && b is not (0x09 or 0x0A or 0x0C or 0x0D or 0x1B)) || b == 0x7F) return false;
        }
        // A cut in the middle of a character may leave up to three stray bytes at the end.
        for (int drop = 0; drop <= (truncated ? 3 : 0) && drop < bytes.Length; drop++)
        {
            try
            {
                StrictUtf8.GetCharCount(bytes[..^drop]);
                return true;
            }
            catch (DecoderFallbackException) { }
        }
        return false;
    }
}
