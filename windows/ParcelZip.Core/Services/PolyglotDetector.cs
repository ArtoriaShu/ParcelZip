using System.Buffers.Binary;
using System.Text;
using ParcelZip.Core.Constants;
using ParcelZip.Core.Localization;
using ParcelZip.Core.Models;

namespace ParcelZip.Core.Services;

/// <summary>
/// High-speed detector for standard and disguised ("video-seed / image-seed" polyglot) archives.
/// Supports sub-millisecond fast pre-check (Explorer context menu) and deeper scan (open/repair).
/// </summary>
public static class PolyglotDetector
{
    private static readonly byte[] ZipLocalSig = { 0x50, 0x4B, 0x03, 0x04 };
    private static readonly byte[] ZipEmptySig = { 0x50, 0x4B, 0x05, 0x06 };
    private static readonly byte[] ZipCdsSig = { 0x50, 0x4B, 0x01, 0x02 };
    private static readonly byte[] SevenZipSig = { 0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C };
    private static readonly byte[] Rar4Sig = { 0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00 };
    private static readonly byte[] Rar5Sig = { 0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00 };

    private static readonly HashSet<ushort> ValidZipMethods = new()
    {
        0, 1, 6, 8, 9, 12, 14, 93, 95, 96, 97, 98, 99
    };

    public static PolyglotDetectionResult? QuickDetect(string filePath) =>
        Detect(filePath, maxForwardScanBytes: 64 * 1024);

    public static PolyglotDetectionResult? Detect(string filePath, int maxForwardScanBytes = 32 * 1024 * 1024)
    {
        if (string.IsNullOrWhiteSpace(filePath)) return null;
        var longPath = WindowsPathSanitizer.ToLongPath(filePath);
        if (!File.Exists(longPath)) return null;

        // Skip cloud-only OneDrive/Cloud Files placeholders so inspecting doesn't trigger hydration downloads!
        try
        {
            const int cloudPlaceholderFlags = 0x00001000 | 0x00040000 | 0x00400000; // OFFLINE | RECALL_ON_OPEN | RECALL_ON_DATA_ACCESS
            int attrs = (int)File.GetAttributes(longPath);
            if ((attrs & cloudPlaceholderFlags) != 0) return null;
        }
        catch { }

        try
        {
            using var stream = new FileStream(longPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var fileSize = (ulong)stream.Length;
            if (fileSize < 22) return null;

            Span<byte> head = stackalloc byte[64];
            var headRead = ReadExactAtMost(stream, 0, head);
            if (headRead < 4) return null;
            var headSlice = head[..headRead];

            var isKnownExt = SharedConstants.IsKnownArchivePath(filePath);
            var isZipDocumentContainer = SharedConstants.IsNonArchiveZipContainerPath(filePath);

            // 1. Direct magic at offset 0
            var directType = MatchMagicAtStart(headSlice, stream, fileSize);
            if (directType is { } dt)
            {
                if (dt == DetectedArchiveType.Zip && isZipDocumentContainer)
                {
                    return null;
                }
                var zipTailDirect = dt == DetectedArchiveType.Zip ? InspectZipTail(stream, fileSize) : null;
                return new PolyglotDetectionResult(
                    ArchiveType: dt,
                    PayloadOffset: 0,
                    IsDisguised: !isKnownExt,
                    DisguiseContainer: null,
                    IsZip64: zipTailDirect?.IsZip64 ?? false,
                    TrailingGarbageBytes: zipTailDirect?.TrailingGarbage ?? 0,
                    ArchiveEndOffset: zipTailDirect?.ArchiveEndOffset ?? fileSize);
            }

            var disguiseLabel = IdentifyDisguiseContainer(headSlice);

            // 2. O(1) ZIP / ZIP64 EOCD tail inspection (handles multi-GB MP4 prefixes in < 0.2ms)
            var zipTail = InspectZipTail(stream, fileSize);
            if (zipTail is not null)
            {
                var confirmedOffset = ResolveZipPayloadOffset(
                    stream,
                    fileSize,
                    zipTail,
                    Math.Min(maxForwardScanBytes, 4 * 1024 * 1024));
                if (confirmedOffset is { } off)
                {
                    bool isDisguised = off > 0 || !isKnownExt;
                    return new PolyglotDetectionResult(
                        ArchiveType: DetectedArchiveType.Zip,
                        PayloadOffset: off,
                        IsDisguised: isDisguised,
                        DisguiseContainer: off > 0 ? disguiseLabel : null,
                        IsZip64: zipTail.IsZip64,
                        TrailingGarbageBytes: zipTail.TrailingGarbage,
                        ArchiveEndOffset: zipTail.ArchiveEndOffset);
                }
            }

            // 3. Forward signature scan for 7z / RAR polyglots
            var scanLimit = (int)Math.Min((ulong)maxForwardScanBytes, fileSize);
            var embedded = ScanForEmbeddedSignatures(stream, fileSize, scanLimit);
            if (embedded is { } emb)
            {
                return new PolyglotDetectionResult(
                    ArchiveType: emb.Type,
                    PayloadOffset: emb.Offset,
                    IsDisguised: emb.Offset > 0 || !isKnownExt,
                    DisguiseContainer: emb.Offset > 0 ? disguiseLabel : null,
                    IsZip64: false,
                    TrailingGarbageBytes: 0,
                    ArchiveEndOffset: null);
            }

            return null;
        }
        catch
        {
            return null;
        }
    }

    private static DetectedArchiveType? MatchMagicAtStart(ReadOnlySpan<byte> bytes, FileStream stream, ulong fileSize)
    {
        if (bytes.StartsWith(ZipLocalSig) || bytes.StartsWith(ZipEmptySig)) return DetectedArchiveType.Zip;
        if (bytes.StartsWith(SevenZipSig)) return DetectedArchiveType.SevenZip;
        if (bytes.StartsWith(Rar5Sig)) return DetectedArchiveType.Rar5;
        if (bytes.StartsWith(Rar4Sig)) return DetectedArchiveType.Rar;
        if (bytes.Length >= 2 && bytes[0] == 0x1F && bytes[1] == 0x8B) return DetectedArchiveType.Gzip;
        if (bytes.Length >= 3 && bytes[0] == 0x42 && bytes[1] == 0x5A && bytes[2] == 0x68) return DetectedArchiveType.Bzip2;
        if (bytes.Length >= 6 && bytes[0] == 0xFD && bytes[1] == 0x37 && bytes[2] == 0x7A && bytes[3] == 0x58 && bytes[4] == 0x5A && bytes[5] == 0x00)
            return DetectedArchiveType.Xz;

        // TAR "ustar" at offset 257
        if (fileSize >= 265)
        {
            Span<byte> ustar = stackalloc byte[5];
            if (ReadExactAtMost(stream, 257, ustar) == 5 && ustar.SequenceEqual("ustar"u8))
                return DetectedArchiveType.Tar;
        }
        // ISO9660 "CD001" at 0x8001
        if (fileSize >= 0x8006)
        {
            Span<byte> iso = stackalloc byte[5];
            if (ReadExactAtMost(stream, 0x8001, iso) == 5 && iso.SequenceEqual("CD001"u8))
                return DetectedArchiveType.Iso;
        }
        // DMG "koly" trailer (last 512 bytes)
        if (fileSize >= 512)
        {
            Span<byte> koly = stackalloc byte[4];
            if (ReadExactAtMost(stream, (long)(fileSize - 512), koly) == 4 && koly.SequenceEqual("koly"u8))
                return DetectedArchiveType.Dmg;
        }
        return null;
    }

    public static string? IdentifyDisguiseContainer(ReadOnlySpan<byte> head)
    {
        if (head.Length < 4) return null;
        if (head.Length >= 12 && head[4] == 0x66 && head[5] == 0x74 && head[6] == 0x79 && head[7] == 0x70)
            return L10n.S("MP4/MOV 视频");
        if (head[0] == 0xFF && head[1] == 0xD8 && head[2] == 0xFF)
            return L10n.S("JPEG 图片");
        if (head.Length >= 8 && head[0] == 0x89 && head[1] == 0x50 && head[2] == 0x4E && head[3] == 0x47)
            return L10n.S("PNG 图片");
        if (head.Length >= 6 && head[0] == 0x47 && head[1] == 0x49 && head[2] == 0x46 && head[3] == 0x38)
            return L10n.S("GIF 动图");
        if (head.Length >= 12 && head[0] == 0x52 && head[1] == 0x49 && head[2] == 0x46 && head[3] == 0x46 &&
            head[8] == 0x57 && head[9] == 0x45 && head[10] == 0x42 && head[11] == 0x50)
            return L10n.S("WebP 图片");
        if (head[0] == 0x1A && head[1] == 0x45 && head[2] == 0xDF && head[3] == 0xA3)
            return L10n.S("MKV/WebM 视频");
        if (head[0] == 0x46 && head[1] == 0x4C && head[2] == 0x56)
            return L10n.S("FLV 视频");
        if (head[0] == 0x42 && head[1] == 0x4D)
            return L10n.S("BMP 图片");
        if (head[0] == 0x25 && head[1] == 0x50 && head[2] == 0x44 && head[3] == 0x46)
            return L10n.S("PDF 文档");
        return null;
    }

    private sealed record ZipTailInfo(
        ulong EocdAbsOffset,
        ulong ArchiveEndOffset,
        ulong TrailingGarbage,
        ulong CdSize,
        ulong CdOffsetField,
        bool IsZip64,
        ulong? Zip64EocdActualPos,
        ulong? Zip64EocdOffsetField);

    private static ZipTailInfo? InspectZipTail(FileStream stream, ulong fileSize)
    {
        var maxTail = (int)Math.Min(fileSize, 70_000UL);
        var tailStart = fileSize - (ulong)maxTail;
        var bytes = new byte[maxTail];
        var read = ReadExactAtMost(stream, (long)tailStart, bytes);
        if (read < 22) return null;

        for (int searchEnd = read - 22; searchEnd >= 0; searchEnd--)
        {
            if (bytes[searchEnd] != 0x50 || bytes[searchEnd + 1] != 0x4B ||
                bytes[searchEnd + 2] != 0x05 || bytes[searchEnd + 3] != 0x06)
                continue;

            int commentLen = BinaryPrimitives.ReadUInt16LittleEndian(bytes.AsSpan(searchEnd + 20, 2));
            int eocdEndLocal = searchEnd + 22 + commentLen;
            if (eocdEndLocal > read) continue;

            ulong eocdAbs = tailStart + (ulong)searchEnd;
            ulong archiveEnd = tailStart + (ulong)eocdEndLocal;
            ulong trailing = fileSize - archiveEnd;
            ulong cdSize32 = BinaryPrimitives.ReadUInt32LittleEndian(bytes.AsSpan(searchEnd + 12, 4));
            ulong cdOffset32 = BinaryPrimitives.ReadUInt32LittleEndian(bytes.AsSpan(searchEnd + 16, 4));
            ushort entries32 = BinaryPrimitives.ReadUInt16LittleEndian(bytes.AsSpan(searchEnd + 10, 2));

            bool isZip64 = cdSize32 == 0xFFFF_FFFF || cdOffset32 == 0xFFFF_FFFF || entries32 == 0xFFFF;
            ulong? z64EocdOffsetField = null;
            ulong? z64EocdActualPos = null;
            ulong finalCdSize = cdSize32;
            ulong finalCdOffset = cdOffset32;

            if (searchEnd >= 20)
            {
                int locIdx = searchEnd - 20;
                if (bytes[locIdx] == 0x50 && bytes[locIdx + 1] == 0x4B &&
                    bytes[locIdx + 2] == 0x06 && bytes[locIdx + 3] == 0x07)
                {
                    isZip64 = true;
                    ulong locAbs = tailStart + (ulong)locIdx;
                    z64EocdOffsetField = BinaryPrimitives.ReadUInt64LittleEndian(bytes.AsSpan(locIdx + 8, 8));

                    if (locIdx >= 56)
                    {
                        int stdZ64 = locIdx - 56;
                        if (bytes[stdZ64] == 0x50 && bytes[stdZ64 + 1] == 0x4B &&
                            bytes[stdZ64 + 2] == 0x06 && bytes[stdZ64 + 3] == 0x06)
                        {
                            z64EocdActualPos = tailStart + (ulong)stdZ64;
                            finalCdSize = BinaryPrimitives.ReadUInt64LittleEndian(bytes.AsSpan(stdZ64 + 40, 8));
                            finalCdOffset = BinaryPrimitives.ReadUInt64LittleEndian(bytes.AsSpan(stdZ64 + 48, 8));
                        }
                    }

                    if (z64EocdActualPos is null)
                    {
                        int scanMin = Math.Max(0, locIdx - 4096);
                        for (int idx = locIdx - 56; idx >= scanMin; idx--)
                        {
                            if (bytes[idx] == 0x50 && bytes[idx + 1] == 0x4B &&
                                bytes[idx + 2] == 0x06 && bytes[idx + 3] == 0x06)
                            {
                                ulong recSize = BinaryPrimitives.ReadUInt64LittleEndian(bytes.AsSpan(idx + 4, 8));
                                ulong candidateAbs = tailStart + (ulong)idx;
                                if (ulong.MaxValue - candidateAbs >= 12 &&
                                    ulong.MaxValue - (candidateAbs + 12) >= recSize &&
                                    candidateAbs + 12 + recSize == locAbs)
                                {
                                    z64EocdActualPos = candidateAbs;
                                    finalCdSize = BinaryPrimitives.ReadUInt64LittleEndian(bytes.AsSpan(idx + 40, 8));
                                    finalCdOffset = BinaryPrimitives.ReadUInt64LittleEndian(bytes.AsSpan(idx + 48, 8));
                                    break;
                                }
                            }
                        }
                    }
                }
            }

            ulong anchorAbs = z64EocdActualPos ?? eocdAbs;
            if (finalCdSize <= anchorAbs)
            {
                if (finalCdSize > 0)
                {
                    ulong cdStartAbs = anchorAbs - finalCdSize;
                    var cdSig = new byte[4];
                    if (ReadExactAtMost(stream, (long)cdStartAbs, cdSig) < 4 ||
                        cdSig[0] != 0x50 || cdSig[1] != 0x4B || cdSig[2] != 0x01 || cdSig[3] != 0x02)
                    {
                        continue;
                    }
                }
                return new ZipTailInfo(
                    eocdAbs, archiveEnd, trailing, finalCdSize, finalCdOffset,
                    isZip64, z64EocdActualPos, z64EocdOffsetField);
            }
        }

        return null;
    }

    private static ulong? ResolveZipPayloadOffset(FileStream stream, ulong fileSize, ZipTailInfo tail, int maxFallbackScanBytes)
    {
        // Case A: ZIP64 locator delta
        if (tail.Zip64EocdActualPos is { } actualZ64 && tail.Zip64EocdOffsetField is { } fieldZ64 && actualZ64 >= fieldZ64)
        {
            ulong impliedPrefix = actualZ64 - fieldZ64;
            if (VerifyZipStart(stream, impliedPrefix, fileSize)) return impliedPrefix;

            if (actualZ64 >= tail.CdSize)
            {
                ulong cdActual = actualZ64 - tail.CdSize;
                if (cdActual >= tail.CdOffsetField)
                {
                    ulong cdPrefix = cdActual - tail.CdOffsetField;
                    if (VerifyZipStart(stream, cdPrefix, fileSize)) return cdPrefix;
                }
            }
        }

        // Case B & C: Standard CD anchor
        ulong cdAnchor = tail.Zip64EocdActualPos ?? tail.EocdAbsOffset;
        if (cdAnchor >= tail.CdSize)
        {
            ulong cdActualPos = cdAnchor - tail.CdSize;
            bool validCd = tail.CdSize == 0 || CheckSignature(stream, cdActualPos, ZipCdsSig);
            if (validCd)
            {
                if (cdActualPos >= tail.CdOffsetField)
                {
                    ulong impliedPrefix = cdActualPos - tail.CdOffsetField;
                    if (VerifyZipStart(stream, impliedPrefix, fileSize)) return impliedPrefix;
                }
                if (tail.CdSize >= 46 &&
                    ReadFirstCentralDirLocalHeaderOffset(stream, cdActualPos) is { } firstLocal &&
                    VerifyZipStart(stream, firstLocal, fileSize))
                {
                    return firstLocal;
                }
            }
        }

        // Case D: Bounded multi-occurrence scan for valid PK\x03\x04
        if (maxFallbackScanBytes > 0)
        {
            var limit = (int)Math.Min((ulong)maxFallbackScanBytes, tail.EocdAbsOffset);
            if (FindVerifiedZipStartInPrefix(stream, fileSize, limit) is { } found)
            {
                return found;
            }
        }

        return null;
    }

    private static ulong? ReadFirstCentralDirLocalHeaderOffset(FileStream stream, ulong cdPos)
    {
        Span<byte> header = stackalloc byte[46];
        if (ReadExactAtMost(stream, (long)cdPos, header) != 46) return null;
        if (!header[..4].SequenceEqual(ZipCdsSig)) return null;

        uint relOffset32 = BinaryPrimitives.ReadUInt32LittleEndian(header.Slice(42, 4));
        if (relOffset32 != 0xFFFF_FFFF) return relOffset32;

        int nameLen = BinaryPrimitives.ReadUInt16LittleEndian(header.Slice(28, 2));
        int extraLen = BinaryPrimitives.ReadUInt16LittleEndian(header.Slice(30, 2));
        uint uncomp32 = BinaryPrimitives.ReadUInt32LittleEndian(header.Slice(24, 4));
        uint comp32 = BinaryPrimitives.ReadUInt32LittleEndian(header.Slice(20, 4));
        if (extraLen < 12) return null;

        var extra = new byte[extraLen];
        if (ReadExactAtMost(stream, (long)(cdPos + 46 + (ulong)nameLen), extra) != extraLen) return null;

        int pos = 0;
        while (pos + 4 <= extra.Length)
        {
            ushort tag = BinaryPrimitives.ReadUInt16LittleEndian(extra.AsSpan(pos, 2));
            int size = BinaryPrimitives.ReadUInt16LittleEndian(extra.AsSpan(pos + 2, 2));
            if (tag == 0x0001 && pos + 4 + size <= extra.Length)
            {
                int fieldPos = pos + 4;
                if (uncomp32 == 0xFFFF_FFFF) fieldPos += 8;
                if (comp32 == 0xFFFF_FFFF) fieldPos += 8;
                if (fieldPos + 8 <= pos + 4 + size)
                {
                    return BinaryPrimitives.ReadUInt64LittleEndian(extra.AsSpan(fieldPos, 8));
                }
            }
            pos += 4 + size;
        }
        return null;
    }

    private static bool VerifyZipStart(FileStream stream, ulong offset, ulong fileSize)
    {
        if (offset > fileSize || fileSize - offset < 4) return false;
        Span<byte> b = stackalloc byte[30];
        var read = ReadExactAtMost(stream, (long)offset, b);
        if (read < 4) return false;
        if (b[..4].SequenceEqual(ZipEmptySig)) return true;
        if (read < 30 || !b[..4].SequenceEqual(ZipLocalSig)) return false;

        int versionNeeded = BinaryPrimitives.ReadUInt16LittleEndian(b.Slice(4, 2)) & 0x00FF;
        ushort method = BinaryPrimitives.ReadUInt16LittleEndian(b.Slice(8, 2));
        ushort nameLen = BinaryPrimitives.ReadUInt16LittleEndian(b.Slice(26, 2));
        return versionNeeded <= 80 && ValidZipMethods.Contains(method) && nameLen > 0 && nameLen <= 4096;
    }

    private static (DetectedArchiveType Type, ulong Offset)? ScanForEmbeddedSignatures(FileStream stream, ulong fileSize, int limit)
    {
        const int chunkSize = 256 * 1024;
        const int overlap = 16;
        var buffer = new byte[chunkSize];
        ulong offset = 1;

        while (offset < (ulong)limit)
        {
            int toRead = (int)Math.Min((ulong)chunkSize, (ulong)limit - offset);
            if (toRead < 8) break;
            int read = ReadExactAtMost(stream, (long)offset, buffer.AsSpan(0, toRead));
            if (read < 8) break;

            for (int i = 0; i <= read - 8; i++)
            {
                byte b = buffer[i];
                if (b == 0x37 && buffer[i + 1] == 0x7A && buffer[i + 2] == 0xBC &&
                    buffer[i + 3] == 0xAF && buffer[i + 4] == 0x27 && buffer[i + 5] == 0x1C)
                {
                    ulong candidate = offset + (ulong)i;
                    if (Validate7zStartHeader(stream, candidate, fileSize))
                    {
                        return (DetectedArchiveType.SevenZip, candidate);
                    }
                }
                else if (b == 0x52 && buffer[i + 1] == 0x61 && buffer[i + 2] == 0x72 &&
                         buffer[i + 3] == 0x21 && buffer[i + 4] == 0x1A && buffer[i + 5] == 0x07)
                {
                    if (buffer[i + 6] == 0x01 && buffer[i + 7] == 0x00)
                        return (DetectedArchiveType.Rar5, offset + (ulong)i);
                    if (buffer[i + 6] == 0x00)
                        return (DetectedArchiveType.Rar, offset + (ulong)i);
                }
            }

            if (read < chunkSize) break;
            offset += (ulong)(read - overlap);
        }
        return null;
    }

    private static bool Validate7zStartHeader(FileStream stream, ulong offset, ulong fileSize)
    {
        if (offset > fileSize || fileSize - offset < 32) return false;
        Span<byte> b = stackalloc byte[32];
        if (ReadExactAtMost(stream, (long)offset, b) != 32) return false;
        if (b[6] != 0) return false; // majorVer == 0
        uint expectedCrc = BinaryPrimitives.ReadUInt32LittleEndian(b.Slice(8, 4));
        if (ComputeCrc32(b.Slice(12, 20)) != expectedCrc) return false;
        ulong nextHeaderOffset = BinaryPrimitives.ReadUInt64LittleEndian(b.Slice(12, 8));
        ulong nextHeaderSize = BinaryPrimitives.ReadUInt64LittleEndian(b.Slice(20, 8));
        if (nextHeaderSize == 0) return false;
        ulong afterHeader = offset + 32;
        if (nextHeaderOffset > fileSize - afterHeader) return false;
        ulong nextPos = afterHeader + nextHeaderOffset;
        return nextHeaderSize <= fileSize - nextPos;
    }

    private static uint ComputeCrc32(ReadOnlySpan<byte> data)
    {
        uint crc = 0xFFFF_FFFFu;
        foreach (byte b in data)
        {
            crc ^= b;
            for (int bit = 0; bit < 8; bit++)
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320u : (crc >> 1);
        }
        return ~crc;
    }

    private static ulong? FindVerifiedZipStartInPrefix(FileStream stream, ulong fileSize, int limit)
    {
        const int chunkSize = 256 * 1024;
        var buffer = new byte[chunkSize];
        ulong offset = 0;
        while (offset < (ulong)limit)
        {
            int toRead = (int)Math.Min((ulong)chunkSize, (ulong)limit - offset);
            if (toRead < ZipLocalSig.Length) break;
            int read = ReadExactAtMost(stream, (long)offset, buffer.AsSpan(0, toRead));
            if (read < ZipLocalSig.Length) break;
            int searchStart = 0;
            while (searchStart <= read - ZipLocalSig.Length)
            {
                int rel = buffer.AsSpan(searchStart, read - searchStart).IndexOf(ZipLocalSig);
                if (rel < 0) break;
                ulong candidate = offset + (ulong)(searchStart + rel);
                if (VerifyZipStart(stream, candidate, fileSize)) return candidate;
                searchStart += rel + 1;
            }
            if (read < chunkSize) break;
            offset += (ulong)(read - ZipLocalSig.Length);
        }
        return null;
    }

    private static bool CheckSignature(FileStream stream, ulong offset, ReadOnlySpan<byte> sig)
    {
        Span<byte> buf = stackalloc byte[sig.Length];
        return ReadExactAtMost(stream, (long)offset, buf) == sig.Length && buf.SequenceEqual(sig);
    }

    internal static int ReadExactAtMost(FileStream stream, long offset, Span<byte> destination)
    {
        stream.Seek(offset, SeekOrigin.Begin);
        int total = 0;
        while (total < destination.Length)
        {
            int n = stream.Read(destination[total..]);
            if (n <= 0) break;
            total += n;
        }
        return total;
    }
}
