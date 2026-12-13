using System.Buffers.Binary;
using System.Globalization;
using System.Text;
using ParcelZip.Core.Localization;
using ParcelZip.Core.Models;

namespace ParcelZip.Core.Services;

/// <summary>
/// Reads and writes archive-level comments.
/// ZIP comments live in the end-of-central-directory (EOCD) record and carry no encoding flag, so they are read
/// natively as raw bytes and decoded with UTF-8 first, then the selected / system legacy code page. Writing is only
/// supported for plain ZIP archives whose EOCD ends exactly at end-of-file; the update rewrites at most
/// 22 + 65,535 trailing bytes in place and restores the original tail if anything fails.
/// </summary>
public static class ArchiveCommentService
{
    public const int MaxZipCommentBytes = 65_535;
    private const int EocdFixedSize = 22;
    private static readonly byte[] EocdSignature = [0x50, 0x4B, 0x05, 0x06];
    private static readonly int[] LegacyCjkCodePages = [936, 932, 950, 949];

    static ArchiveCommentService()
    {
        Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
    }

    internal readonly record struct ZipEocdLocation(long Offset, int CommentLength);

    // ---- Reading -------------------------------------------------------------------------------------------

    /// <summary>
    /// Returns the raw ZIP comment bytes, an empty array when the archive has no comment, or null when no EOCD
    /// record can be located. Tolerates a small amount of trailing data after the EOCD (disguised archives).
    /// </summary>
    public static byte[]? ReadZipCommentBytes(string path)
    {
        try
        {
            using var stream = new FileStream(WindowsPathSanitizer.ToLongPath(path), FileMode.Open, FileAccess.Read,
                FileShare.ReadWrite | FileShare.Delete);
            var location = LocateZipEocd(stream, requireExactEnd: false);
            if (location is not { } eocd) return null;
            if (eocd.CommentLength == 0) return [];
            var buffer = new byte[eocd.CommentLength];
            stream.Seek(eocd.Offset + EocdFixedSize, SeekOrigin.Begin);
            stream.ReadExactly(buffer);
            return buffer;
        }
        catch (IOException)
        {
            return null;
        }
        catch (UnauthorizedAccessException)
        {
            return null;
        }
    }

    /// <summary>
    /// Decodes raw comment bytes. UTF-8 wins when valid; otherwise the requested code page, then the system ANSI
    /// code page when it is a CJK one, then GBK. Line endings are normalised to <c>\n</c>.
    /// </summary>
    public static string DecodeComment(ReadOnlySpan<byte> data, CodePageOption codePage)
    {
        if (data.StartsWith((ReadOnlySpan<byte>)[0xEF, 0xBB, 0xBF])) data = data[3..];
        while (data.Length > 0 && data[^1] == 0) data = data[..^1];
        if (data.IsEmpty) return string.Empty;

        if (codePage is not CodePageOption.Auto and not CodePageOption.Utf8 &&
            TryDecodeStrict(data, int.Parse(codePage.WireValue(), CultureInfo.InvariantCulture), out var explicitText))
        {
            return NormalizeLineEndings(explicitText);
        }
        if (TryDecodeStrict(data, 65001, out var utf8))
        {
            return NormalizeLineEndings(utf8);
        }
        int ansi = CultureInfo.CurrentCulture.TextInfo.ANSICodePage;
        var candidates = LegacyCjkCodePages.Contains(ansi)
            ? new[] { ansi }.Concat(LegacyCjkCodePages.Where(cp => cp != ansi))
            : LegacyCjkCodePages;
        foreach (var cp in candidates)
        {
            if (TryDecodeStrict(data, cp, out var legacy)) return NormalizeLineEndings(legacy);
        }
        return NormalizeLineEndings(Encoding.Latin1.GetString(data));
    }

    /// <summary>
    /// Resolves the display comment for an archive listing. ZIP comments are read natively; other formats (RAR)
    /// use the <c>Comment</c> property reported by 7-Zip.
    /// </summary>
    public static string? ResolveComment(string archivePath, string archiveType, string? listedComment, CodePageOption codePage)
    {
        string? comment = null;
        if (archiveType.Equals("zip", StringComparison.OrdinalIgnoreCase) && ReadZipCommentBytes(archivePath) is { } raw)
        {
            comment = DecodeComment(raw, codePage);
        }
        else if (listedComment is not null)
        {
            comment = NormalizeLineEndings(listedComment);
        }
        return string.IsNullOrWhiteSpace(comment) ? null : comment;
    }

    // ---- Writing -------------------------------------------------------------------------------------------

    /// <summary>Validates and encodes a comment for a ZIP EOCD record (UTF-8, CRLF line endings).</summary>
    public static byte[] EncodeZipComment(string comment)
    {
        var normalized = NormalizeLineEndings(comment ?? string.Empty);
        if (normalized.Any(c => (c < 0x20 && c != '\n' && c != '\t') || c == 0x7F))
        {
            throw ArchiveEngineException.UnsupportedOperation(L10n.S("注释不能包含控制字符。"));
        }
        var data = new UTF8Encoding(false).GetBytes(normalized.Replace("\n", "\r\n", StringComparison.Ordinal));
        if (data.Length > MaxZipCommentBytes)
        {
            throw ArchiveEngineException.UnsupportedOperation(
                L10n.F("注释过长：ZIP 注释最多 %d 字节（UTF-8 编码后）。", MaxZipCommentBytes));
        }
        return data;
    }

    /// <summary>Replaces (or removes, when <paramref name="comment"/> is empty) the comment of a plain ZIP file in place.</summary>
    public static void WriteZipComment(string path, string comment)
    {
        var data = EncodeZipComment(comment);
        FileStream stream;
        try
        {
            stream = new FileStream(WindowsPathSanitizer.ToLongPath(path), FileMode.Open, FileAccess.ReadWrite, FileShare.Read);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            throw ArchiveEngineException.UnsupportedOperation(L10n.F("无法写入「%@」：%@", Path.GetFileName(path), ex.Message));
        }

        using (stream)
        {
            long originalSize = stream.Length;
            var location = LocateZipEocd(stream, requireExactEnd: true)
                ?? throw ArchiveEngineException.UnsupportedOperation(
                    L10n.S("无法定位 ZIP 目录结尾记录，或文件尾部带有额外数据，无法安全修改注释。"));

            var originalTail = new byte[originalSize - location.Offset];
            stream.Seek(location.Offset, SeekOrigin.Begin);
            stream.ReadExactly(originalTail);
            if (originalTail.Length != EocdFixedSize + location.CommentLength)
            {
                throw ArchiveEngineException.UnsupportedOperation(L10n.S("ZIP 目录结尾记录已损坏，无法修改注释。"));
            }
            ushort diskNumber = BinaryPrimitives.ReadUInt16LittleEndian(originalTail.AsSpan(4));
            ushort centralDirectoryDisk = BinaryPrimitives.ReadUInt16LittleEndian(originalTail.AsSpan(6));
            if (diskNumber is not (0 or 0xFFFF) || centralDirectoryDisk is not (0 or 0xFFFF))
            {
                throw ArchiveEngineException.UnsupportedOperation(L10n.S("分卷 ZIP 不支持修改注释。"));
            }

            var newTail = new byte[EocdFixedSize + data.Length];
            originalTail.AsSpan(0, EocdFixedSize - 2).CopyTo(newTail);
            BinaryPrimitives.WriteUInt16LittleEndian(newTail.AsSpan(EocdFixedSize - 2), (ushort)data.Length);
            data.CopyTo(newTail, EocdFixedSize);
            if (newTail.AsSpan().SequenceEqual(originalTail)) return;

            try
            {
                stream.Seek(location.Offset, SeekOrigin.Begin);
                stream.Write(newTail);
                stream.SetLength(location.Offset + newTail.Length);
                stream.Flush(flushToDisk: true);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                // Best-effort rollback so a failed write never leaves a half-updated EOCD record behind.
                try
                {
                    stream.Seek(location.Offset, SeekOrigin.Begin);
                    stream.Write(originalTail);
                    stream.SetLength(originalSize);
                    stream.Flush(flushToDisk: true);
                }
                catch
                {
                    // Rollback is best effort; the original error is reported below.
                }
                throw ArchiveEngineException.UnsupportedOperation(L10n.F("无法写入「%@」：%@", Path.GetFileName(path), ex.Message));
            }
        }
    }

    // ---- EOCD location -------------------------------------------------------------------------------------

    /// <summary>
    /// Finds the ZIP EOCD record by scanning backwards from end-of-file. With <paramref name="requireExactEnd"/> the
    /// record (plus its comment) must end exactly at EOF, which rejects stray signatures inside comments and trailing junk.
    /// </summary>
    internal static ZipEocdLocation? LocateZipEocd(Stream stream, bool requireExactEnd)
    {
        long fileSize = stream.Length;
        if (fileSize < EocdFixedSize) return null;
        long window = EocdFixedSize + MaxZipCommentBytes + (requireExactEnd ? 0 : 4096);
        long tailStart = Math.Max(0, fileSize - window);
        var bytes = new byte[fileSize - tailStart];
        stream.Seek(tailStart, SeekOrigin.Begin);
        stream.ReadExactly(bytes);

        ZipEocdLocation? fallback = null;
        for (int position = bytes.Length - EocdFixedSize; position >= 0; position--)
        {
            if (!bytes.AsSpan(position, 4).SequenceEqual(EocdSignature)) continue;
            int commentLength = BinaryPrimitives.ReadUInt16LittleEndian(bytes.AsSpan(position + 20));
            int recordEnd = position + EocdFixedSize + commentLength;
            var location = new ZipEocdLocation(tailStart + position, commentLength);
            if (!IsPlausibleEocd(stream, bytes, position, tailStart, location.Offset)) continue;
            if (recordEnd == bytes.Length) return location;
            if (!requireExactEnd && fallback is null && recordEnd <= bytes.Length) fallback = location;
        }
        return fallback;
    }

    private static bool IsPlausibleEocd(Stream stream, byte[] bytes, int position, long tailStart, long absoluteOffset)
    {
        ushort diskNumber = BinaryPrimitives.ReadUInt16LittleEndian(bytes.AsSpan(position + 4));
        ushort centralDirectoryDisk = BinaryPrimitives.ReadUInt16LittleEndian(bytes.AsSpan(position + 6));
        if (!((diskNumber == 0 && centralDirectoryDisk == 0) || (diskNumber == 0xFFFF && centralDirectoryDisk == 0xFFFF)))
            return false;

        ushort entriesOnDisk = BinaryPrimitives.ReadUInt16LittleEndian(bytes.AsSpan(position + 8));
        ushort totalEntries = BinaryPrimitives.ReadUInt16LittleEndian(bytes.AsSpan(position + 10));
        uint centralDirectorySize32 = BinaryPrimitives.ReadUInt32LittleEndian(bytes.AsSpan(position + 12));
        if (entriesOnDisk != 0xFFFF && totalEntries != 0xFFFF && entriesOnDisk > totalEntries) return false;

        long anchor = absoluteOffset;
        ulong cdSize = centralDirectorySize32;
        ulong entryCount = totalEntries;

        // Handle ZIP64 End of Central Directory Locator (PK\x06\x07) immediately preceding EOCD
        if (position >= 20 &&
            bytes[position - 20] == 0x50 && bytes[position - 19] == 0x4B &&
            bytes[position - 18] == 0x06 && bytes[position - 17] == 0x07)
        {
            long locatorOffset = absoluteOffset - 20;
            uint locatorDisk = BinaryPrimitives.ReadUInt32LittleEndian(bytes.AsSpan(position - 16));
            uint totalDisks = BinaryPrimitives.ReadUInt32LittleEndian(bytes.AsSpan(position - 4));
            if (locatorDisk != 0 || totalDisks > 1) return false;

            long z64Offset = locatorOffset - 56;
            if (z64Offset < 0) return false;
            Span<byte> z64 = stackalloc byte[56];
            if (!TryReadAt(stream, z64Offset, z64) ||
                z64[0] != 0x50 || z64[1] != 0x4B || z64[2] != 0x06 || z64[3] != 0x06)
            {
                ulong storedZ64 = BinaryPrimitives.ReadUInt64LittleEndian(bytes.AsSpan(position - 12));
                if (storedZ64 > (ulong)(locatorOffset - 56) ||
                    !TryReadAt(stream, (long)storedZ64, z64) ||
                    z64[0] != 0x50 || z64[1] != 0x4B || z64[2] != 0x06 || z64[3] != 0x06)
                {
                    return false;
                }
                z64Offset = (long)storedZ64;
            }
            anchor = z64Offset;
            entryCount = BinaryPrimitives.ReadUInt64LittleEndian(z64.Slice(32, 8));
            cdSize = BinaryPrimitives.ReadUInt64LittleEndian(z64.Slice(40, 8));
        }
        else if (diskNumber != 0 || centralDirectoryDisk != 0 || centralDirectorySize32 == 0xFFFF_FFFF || totalEntries == 0xFFFF)
        {
            return false;
        }

        if (cdSize > (ulong)anchor) return false;
        if (entryCount == 0 && cdSize == 0) return true;
        if (cdSize < 46) return false;

        long cdOffset = anchor - (long)cdSize;
        Span<byte> cdSig = stackalloc byte[4];
        if (cdOffset >= tailStart && cdOffset + 4 <= tailStart + bytes.Length)
        {
            int rel = (int)(cdOffset - tailStart);
            return bytes[rel] == 0x50 && bytes[rel + 1] == 0x4B && bytes[rel + 2] == 0x01 && bytes[rel + 3] == 0x02;
        }
        return TryReadAt(stream, cdOffset, cdSig) &&
               cdSig[0] == 0x50 && cdSig[1] == 0x4B && cdSig[2] == 0x01 && cdSig[3] == 0x02;
    }

    private static bool TryReadAt(Stream stream, long offset, Span<byte> buffer)
    {
        if (offset < 0 || offset + buffer.Length > stream.Length) return false;
        stream.Seek(offset, SeekOrigin.Begin);
        int readTotal = 0;
        while (readTotal < buffer.Length)
        {
            int n = stream.Read(buffer[readTotal..]);
            if (n <= 0) return false;
            readTotal += n;
        }
        return true;
    }

    private static bool TryDecodeStrict(ReadOnlySpan<byte> data, int codePage, out string text)
    {
        try
        {
            var encoding = Encoding.GetEncoding(codePage, EncoderFallback.ExceptionFallback, DecoderFallback.ExceptionFallback);
            text = encoding.GetString(data);
            return true;
        }
        catch (Exception ex) when (ex is DecoderFallbackException or ArgumentException or NotSupportedException)
        {
            text = string.Empty;
            return false;
        }
    }

    public static string NormalizeLineEndings(string text) =>
        text.Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n');
}
