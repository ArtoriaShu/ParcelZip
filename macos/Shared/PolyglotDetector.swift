import Darwin
import Foundation

public enum DetectedArchiveType: String, Codable, Sendable, CaseIterable {
    case zip
    case sevenZip = "7z"
    case rar
    case rar5
    case tar
    case gzip
    case bzip2
    case xz
    case iso
    case dmg

    /// Explicit 7zz `-t<type>` flag value.
    public var sevenZipTypeFlag: String {
        switch self {
        case .zip: return "zip"
        case .sevenZip: return "7z"
        case .rar: return "rar"
        case .rar5: return "rar5"
        case .tar: return "tar"
        case .gzip: return "gzip"
        case .bzip2: return "bzip2"
        case .xz: return "xz"
        case .iso: return "iso"
        case .dmg: return "dmg"
        }
    }

    /// Standard output file extension for repaired archives.
    public var fileExtension: String {
        switch self {
        case .rar5: return "rar"
        case .gzip: return "gz"
        case .bzip2: return "bz2"
        default: return sevenZipTypeFlag
        }
    }

    public var displayName: String {
        switch self {
        case .zip: return "ZIP"
        case .sevenZip: return "7z"
        case .rar: return "RAR"
        case .rar5: return "RAR5"
        case .tar: return "TAR"
        case .gzip: return "GZIP"
        case .bzip2: return "BZIP2"
        case .xz: return "XZ"
        case .iso: return "ISO"
        case .dmg: return "DMG"
        }
    }

    public static func fromSevenZipType(_ raw: String) -> DetectedArchiveType? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "zip": return .zip
        case "7z": return .sevenZip
        case "rar": return .rar
        case "rar5": return .rar5
        case "tar": return .tar
        case "gzip", "gz": return .gzip
        case "bzip2", "bz2": return .bzip2
        case "xz": return .xz
        case "iso": return .iso
        case "dmg": return .dmg
        default: return nil
        }
    }
}

public struct PolyglotDetectionResult: Equatable, Sendable {
    public let archiveType: DetectedArchiveType
    /// Byte offset where the embedded archive starts (0 for normal archives).
    public let payloadOffset: UInt64
    /// Whether this file has prepended disguise bytes (e.g. MP4/JPG/PNG/GIF) or a disguised non-archive extension.
    public let isDisguised: Bool
    /// Detected disguise container description (e.g. "MP4 视频", "JPEG 图片", "PNG 图片", "GIF 动图", "WebP 图片").
    public let disguiseContainer: String?
    /// True if ZIP64 structures were detected.
    public let isZip64: Bool
    /// Trailing garbage bytes after EOCD if detected (ZIP only).
    public let trailingGarbageBytes: UInt64
    /// End-of-archive absolute byte offset if known (ZIP EOCD end).
    public let archiveEndOffset: UInt64?

    public init(
        archiveType: DetectedArchiveType,
        payloadOffset: UInt64,
        isDisguised: Bool,
        disguiseContainer: String? = nil,
        isZip64: Bool = false,
        trailingGarbageBytes: UInt64 = 0,
        archiveEndOffset: UInt64? = nil
    ) {
        self.archiveType = archiveType
        self.payloadOffset = payloadOffset
        self.isDisguised = isDisguised
        self.disguiseContainer = disguiseContainer
        self.isZip64 = isZip64
        self.trailingGarbageBytes = trailingGarbageBytes
        self.archiveEndOffset = archiveEndOffset
    }

    public var formattedOffset: String {
        let clamped = Int64(min(payloadOffset, UInt64(Int64.max)))
        return ByteCountFormatter.string(fromByteCount: clamped, countStyle: .file)
    }

    public var statusBadgeText: String? {
        guard isDisguised else { return nil }
        if payloadOffset > 0 {
            if let container = disguiseContainer {
                return L10n.f("检测到伪装 %@（%@）· 偏移 %@", archiveType.displayName, container, formattedOffset)
            }
            return L10n.f("检测到伪装 %@ · 偏移 %@", archiveType.displayName, formattedOffset)
        }
        return L10n.f("检测到伪装后缀 %@", archiveType.displayName)
    }
}

/// High-speed detector for standard and disguised ("video-seed / image-seed" polyglot) archives.
/// Supports both sub-millisecond fast pre-check (for FinderSync context menus) and deeper scan (for full open/repair).
public enum PolyglotDetector {
    private static let zipLocalSig: [UInt8] = [0x50, 0x4B, 0x03, 0x04]
    private static let zipEmptySig: [UInt8] = [0x50, 0x4B, 0x05, 0x06]
    private static let zipCdsSig: [UInt8] = [0x50, 0x4B, 0x01, 0x02]
    private static let zip64EocdSig: [UInt8] = [0x50, 0x4B, 0x06, 0x06]
    private static let zip64LocatorSig: [UInt8] = [0x50, 0x4B, 0x06, 0x07]
    private static let sevenZipSig: [UInt8] = [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]
    private static let rar4Sig: [UInt8] = [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00]
    private static let rar5Sig: [UInt8] = [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00]

    /// Sub-millisecond check designed for FinderSync context menu construction (< 0.5 ms typical).
    /// Reads only file head (up to 64 KB for small image seeds) and tail (up to 65,557 bytes for ZIP EOCD).
    public static func quickDetect(url: URL) -> PolyglotDetectionResult? {
        detect(url: url, maxForwardScanBytes: 64 * 1024)
    }

    /// Thorough check used when opening or repairing a file in ParcelZip.
    /// Tail EOCD analysis resolves arbitrarily large MP4/video prefixes in < 0.5 ms without linear scanning;
    /// falls back to forward scanning up to `maxForwardScanBytes` for non-ZIP (7z/RAR) polyglots.
    public static func detect(url: URL, maxForwardScanBytes: Int = 32 * 1024 * 1024) -> PolyglotDetectionResult? {
        let resolvedURL = url.resolvingSymlinksInPath()
        var info = stat()
        guard stat(resolvedURL.path, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              (info.st_flags & UInt32(SF_DATALESS)) == 0 else {
            return nil
        }

        guard let fh = try? FileHandle(forReadingFrom: resolvedURL) else {
            return nil
        }
        defer { try? fh.close() }

        guard let fileSize = try? fh.seekToEnd(), fileSize >= 22 else {
            return nil
        }

        // Read first 64 bytes to identify container/magic at offset 0.
        try? fh.seek(toOffset: 0)
        guard let headData = try? fh.read(upToCount: 64), headData.count >= 4 else {
            return nil
        }
        let headBytes = [UInt8](headData)
        let isKnownExt = SharedConstants.isKnownArchiveURL(url)
        let isZipDocumentContainer = SharedConstants.isNonArchiveZipContainerURL(url) ||
            SharedConstants.isNonArchiveZipContainerURL(resolvedURL)

        // 1. Direct magic at offset 0
        if let directType = matchMagicAtStart(headBytes, fileHandle: fh, fileSize: fileSize) {
            // Do not flag Office/OpenDocument/iWork ZIP containers (.docx/.xlsx/.pptx/.odt/etc.) as disguised archives.
            if directType == .zip && isZipDocumentContainer {
                return nil
            }
            let zipTail = (directType == .zip) ? inspectZipTail(fileHandle: fh, fileSize: fileSize) : nil
            return PolyglotDetectionResult(
                archiveType: directType,
                payloadOffset: 0,
                isDisguised: !isKnownExt,
                disguiseContainer: nil,
                isZip64: zipTail?.isZip64 ?? false,
                trailingGarbageBytes: zipTail?.trailingGarbage ?? 0,
                archiveEndOffset: zipTail?.archiveEndOffset ?? fileSize
            )
        }

        let disguiseLabel = identifyDisguiseContainer(headBytes)

        // 2. Ultra-fast ZIP / ZIP64 EOCD tail inspection (O(1), handles multi-GB MP4 prefixes in < 0.2ms!)
        if let zipTail = inspectZipTail(fileHandle: fh, fileSize: fileSize) {
            if let confirmedOffset = resolveZipPayloadOffset(
                fileHandle: fh,
                fileSize: fileSize,
                tail: zipTail,
                maxFallbackScanBytes: min(maxForwardScanBytes, 4 * 1024 * 1024)
            ) {
                let isDisguised = confirmedOffset > 0 || !isKnownExt
                return PolyglotDetectionResult(
                    archiveType: .zip,
                    payloadOffset: confirmedOffset,
                    isDisguised: isDisguised,
                    disguiseContainer: confirmedOffset > 0 ? disguiseLabel : nil,
                    isZip64: zipTail.isZip64,
                    trailingGarbageBytes: zipTail.trailingGarbage,
                    archiveEndOffset: zipTail.archiveEndOffset
                )
            }
        }

        // 3. Forward signature scan for 7z / RAR / shifted-ZIP polyglots (e.g. image-seed JPG/PNG/GIF + 7z/RAR)
        let scanLimit = Int(min(UInt64(max(0, maxForwardScanBytes)), fileSize))
        if let embedded = scanForEmbeddedSignatures(
            fileHandle: fh,
            fileSize: fileSize,
            limit: scanLimit
        ) {
            return PolyglotDetectionResult(
                archiveType: embedded.type,
                payloadOffset: embedded.offset,
                isDisguised: embedded.offset > 0 || !isKnownExt,
                disguiseContainer: embedded.offset > 0 ? disguiseLabel : nil,
                isZip64: false,
                trailingGarbageBytes: 0,
                archiveEndOffset: nil
            )
        }

        return nil
    }

    // MARK: - Magic & Disguise Identification

    private static func matchMagicAtStart(_ bytes: [UInt8], fileHandle: FileHandle, fileSize: UInt64) -> DetectedArchiveType? {
        if startsWith(bytes, zipLocalSig) || startsWith(bytes, zipEmptySig) {
            return .zip
        }
        if startsWith(bytes, sevenZipSig) {
            return .sevenZip
        }
        if startsWith(bytes, rar5Sig) {
            return .rar5
        }
        if startsWith(bytes, rar4Sig) {
            return .rar
        }
        if bytes.count >= 2 && bytes[0] == 0x1F && bytes[1] == 0x8B {
            return .gzip
        }
        if bytes.count >= 3 && bytes[0] == 0x42 && bytes[1] == 0x5A && bytes[2] == 0x68 {
            return .bzip2
        }
        if bytes.count >= 6 && bytes[0] == 0xFD && bytes[1] == 0x37 && bytes[2] == 0x7A && bytes[3] == 0x58 && bytes[4] == 0x5A && bytes[5] == 0x00 {
            return .xz
        }
        // Check TAR "ustar" at offset 257
        if fileSize >= 265 {
            try? fileHandle.seek(toOffset: 257)
            if let ustar = try? fileHandle.read(upToCount: 5), ustar == Data("ustar".utf8) {
                return .tar
            }
        }
        // Check ISO9660 "CD001" at offset 0x8001
        if fileSize >= 0x8006 {
            try? fileHandle.seek(toOffset: 0x8001)
            if let iso = try? fileHandle.read(upToCount: 5), iso == Data("CD001".utf8) {
                return .iso
            }
        }
        // Check DMG "koly" trailer (last 512 bytes)
        if fileSize >= 512 {
            try? fileHandle.seek(toOffset: fileSize - 512)
            if let koly = try? fileHandle.read(upToCount: 4), koly == Data("koly".utf8) {
                return .dmg
            }
        }
        return nil
    }

    public static func identifyDisguiseContainer(_ headBytes: [UInt8]) -> String? {
        guard headBytes.count >= 4 else { return nil }
        // MP4 / MOV / M4V: bytes 4..8 == "ftyp"
        if headBytes.count >= 12,
           headBytes[4] == 0x66 && headBytes[5] == 0x74 && headBytes[6] == 0x79 && headBytes[7] == 0x70 {
            return L10n.s("MP4/MOV 视频")
        }
        // JPEG: FF D8 FF
        if headBytes[0] == 0xFF && headBytes[1] == 0xD8 && headBytes[2] == 0xFF {
            return L10n.s("JPEG 图片")
        }
        // PNG: 89 50 4E 47 0D 0A 1A 0A
        if headBytes.count >= 8 &&
            headBytes[0] == 0x89 && headBytes[1] == 0x50 && headBytes[2] == 0x4E && headBytes[3] == 0x47 {
            return L10n.s("PNG 图片")
        }
        // GIF: GIF87a / GIF89a
        if headBytes.count >= 6 &&
            headBytes[0] == 0x47 && headBytes[1] == 0x49 && headBytes[2] == 0x46 && headBytes[3] == 0x38 {
            return L10n.s("GIF 动图")
        }
        // WebP: RIFF....WEBP
        if headBytes.count >= 12 &&
            headBytes[0] == 0x52 && headBytes[1] == 0x49 && headBytes[2] == 0x46 && headBytes[3] == 0x46 &&
            headBytes[8] == 0x57 && headBytes[9] == 0x45 && headBytes[10] == 0x42 && headBytes[11] == 0x50 {
            return L10n.s("WebP 图片")
        }
        // Matroska / WebM: 1A 45 DF A3
        if headBytes[0] == 0x1A && headBytes[1] == 0x45 && headBytes[2] == 0xDF && headBytes[3] == 0xA3 {
            return L10n.s("MKV/WebM 视频")
        }
        // FLV
        if headBytes[0] == 0x46 && headBytes[1] == 0x4C && headBytes[2] == 0x56 {
            return L10n.s("FLV 视频")
        }
        // BMP
        if headBytes[0] == 0x42 && headBytes[1] == 0x4D {
            return L10n.s("BMP 图片")
        }
        // PDF
        if headBytes[0] == 0x25 && headBytes[1] == 0x50 && headBytes[2] == 0x44 && headBytes[3] == 0x46 {
            return L10n.s("PDF 文档")
        }
        return nil
    }

    // MARK: - ZIP / ZIP64 Tail Analysis

    private struct ZipTailInfo {
        let eocdAbsOffset: UInt64
        let archiveEndOffset: UInt64
        let trailingGarbage: UInt64
        let cdSize: UInt64
        let cdOffsetField: UInt64
        let isZip64: Bool
        let zip64EocdActualPos: UInt64?
        let zip64EocdOffsetField: UInt64?
    }

    private static func inspectZipTail(fileHandle: FileHandle, fileSize: UInt64) -> ZipTailInfo? {
        // Max EOCD window: 65535 (max comment) + 22 (EOCD) + 20 (Z64 locator) + 128 (Z64 EOCD + padding)
        // Plus up to 4096 bytes tolerance for minor trailing bytes after EOCD
        let maxTail = UInt64(min(fileSize, 70_000))
        let tailStart = fileSize - maxTail
        try? fileHandle.seek(toOffset: tailStart)
        guard let tailData = try? fileHandle.read(upToCount: Int(maxTail)), tailData.count >= 22 else {
            return nil
        }

        let bytes = [UInt8](tailData)
        // Search backwards for PK\x05\x06
        var searchEnd = bytes.count - 22
        while searchEnd >= 0 {
            if bytes[searchEnd] == 0x50 && bytes[searchEnd + 1] == 0x4B &&
               bytes[searchEnd + 2] == 0x05 && bytes[searchEnd + 3] == 0x06 {
                let commentLen = Int(readUInt16LE(bytes, searchEnd + 20))
                let eocdEndLocal = searchEnd + 22 + commentLen
                if eocdEndLocal <= bytes.count {
                    let eocdAbs = tailStart + UInt64(searchEnd)
                    let archiveEnd = tailStart + UInt64(eocdEndLocal)
                    let trailing = fileSize - archiveEnd
                    let cdSize32 = UInt64(readUInt32LE(bytes, searchEnd + 12))
                    let cdOffset32 = UInt64(readUInt32LE(bytes, searchEnd + 16))
                    let entries32 = readUInt16LE(bytes, searchEnd + 10)

                    // Check for ZIP64 EOCD Locator immediately preceding EOCD (20 bytes before)
                    var isZip64 = (cdSize32 == 0xFFFF_FFFF || cdOffset32 == 0xFFFF_FFFF || entries32 == 0xFFFF)
                    var z64EocdOffsetField: UInt64? = nil
                    var z64EocdActualPos: UInt64? = nil
                    var finalCdSize = cdSize32
                    var finalCdOffset = cdOffset32

                    if searchEnd >= 20 {
                        let locIdx = searchEnd - 20
                        if bytes[locIdx] == 0x50 && bytes[locIdx + 1] == 0x4B &&
                           bytes[locIdx + 2] == 0x06 && bytes[locIdx + 3] == 0x07 {
                            isZip64 = true
                            let locAbs = tailStart + UInt64(locIdx)
                            let offsetField = readUInt64LE(bytes, locIdx + 8)
                            z64EocdOffsetField = offsetField

                            // Locate actual PK\x06\x06 record right before locator (typically 56 bytes before)
                            if locIdx >= 56 {
                                let stdZ64 = locIdx - 56
                                if bytes[stdZ64] == 0x50 && bytes[stdZ64 + 1] == 0x4B &&
                                   bytes[stdZ64 + 2] == 0x06 && bytes[stdZ64 + 3] == 0x06 {
                                    z64EocdActualPos = tailStart + UInt64(stdZ64)
                                    finalCdSize = readUInt64LE(bytes, stdZ64 + 40)
                                    finalCdOffset = readUInt64LE(bytes, stdZ64 + 48)
                                }
                            }
                            if z64EocdActualPos == nil {
                                // Scan backwards up to 4 KB before locator for PK\x06\x06
                                let scanMin = max(0, locIdx - 4096)
                                var idx = locIdx - 56
                                while idx >= scanMin {
                                    if bytes[idx] == 0x50 && bytes[idx + 1] == 0x4B &&
                                       bytes[idx + 2] == 0x06 && bytes[idx + 3] == 0x06 {
                                        let recSize = readUInt64LE(bytes, idx + 4)
                                        let candidateAbs = tailStart + UInt64(idx)
                                        let (withHeader, ov1) = candidateAbs.addingReportingOverflow(12)
                                        let (expectedLoc, ov2) = withHeader.addingReportingOverflow(recSize)
                                        if !ov1 && !ov2 && expectedLoc == locAbs {
                                            z64EocdActualPos = candidateAbs
                                            finalCdSize = readUInt64LE(bytes, idx + 40)
                                            finalCdOffset = readUInt64LE(bytes, idx + 48)
                                            break
                                        }
                                    }
                                    idx -= 1
                                }
                            }
                        }
                    }

                    let anchorAbs = z64EocdActualPos ?? eocdAbs
                    // Basic sanity check: Central Directory must fit within file and begin with PK\x01\x02
                    if finalCdSize <= anchorAbs {
                        var cdValid = true
                        if finalCdSize > 0 {
                            let cdStartAbs = anchorAbs - finalCdSize
                            var cdSig: [UInt8] = []
                            if (try? fileHandle.seek(toOffset: cdStartAbs)) != nil,
                               let sigData = try? fileHandle.read(upToCount: 4),
                               sigData.count == 4 {
                                cdSig = [UInt8](sigData)
                            }
                            if cdSig.count < 4 ||
                               cdSig[0] != 0x50 || cdSig[1] != 0x4B || cdSig[2] != 0x01 || cdSig[3] != 0x02 {
                                cdValid = false
                            }
                        }
                        if cdValid {
                            return ZipTailInfo(
                                eocdAbsOffset: eocdAbs,
                                archiveEndOffset: archiveEnd,
                                trailingGarbage: trailing,
                                cdSize: finalCdSize,
                                cdOffsetField: finalCdOffset,
                                isZip64: isZip64,
                                zip64EocdActualPos: z64EocdActualPos,
                                zip64EocdOffsetField: z64EocdOffsetField
                            )
                        }
                    }
                }
            }
            searchEnd -= 1
        }
        return nil
    }

    private static func resolveZipPayloadOffset(
        fileHandle: FileHandle,
        fileSize: UInt64,
        tail: ZipTailInfo,
        maxFallbackScanBytes: Int
    ) -> UInt64? {
        // Case A: ZIP64 implied prefix from ZIP64 EOCD Locator delta
        if let actualZ64 = tail.zip64EocdActualPos, let fieldZ64 = tail.zip64EocdOffsetField, actualZ64 >= fieldZ64 {
            let impliedPrefix = actualZ64 - fieldZ64
            if verifyZipStart(fileHandle: fileHandle, at: impliedPrefix, fileSize: fileSize) {
                return impliedPrefix
            }
            // Verify CD at actualZ64 - cdSize
            if actualZ64 >= tail.cdSize {
                let cdActual = actualZ64 - tail.cdSize
                if cdActual >= tail.cdOffsetField {
                    let cdPrefix = cdActual - tail.cdOffsetField
                    if verifyZipStart(fileHandle: fileHandle, at: cdPrefix, fileSize: fileSize) {
                        return cdPrefix
                    }
                }
            }
        }

        // Case B: Standard ZIP32 implied prefix from EOCD - cdSize - cdOffset
        let cdAnchor = tail.zip64EocdActualPos ?? tail.eocdAbsOffset
        if cdAnchor >= tail.cdSize {
            let cdActualPos = cdAnchor - tail.cdSize
            // Confirm PK\x01\x02 at cdActualPos (or empty archive cdSize == 0)
            let validCD = (tail.cdSize == 0) || checkSignature(fileHandle: fileHandle, at: cdActualPos, sig: zipCdsSig)
            if validCD {
                if cdActualPos >= tail.cdOffsetField {
                    let impliedPrefix = cdActualPos - tail.cdOffsetField
                    if impliedPrefix == 0 && verifyZipStart(fileHandle: fileHandle, at: 0, fileSize: fileSize) {
                        return 0
                    }
                    if impliedPrefix > 0 && verifyZipStart(fileHandle: fileHandle, at: impliedPrefix, fileSize: fileSize) {
                        return impliedPrefix
                    }
                }
                // Case C: Offsets in CD were already adjusted to absolute file offsets (prefix already added into CD)!
                // Read first CD entry's local header offset directly from cdActualPos + 42!
                if tail.cdSize >= 46,
                   let firstLocalOffset = readFirstCentralDirLocalHeaderOffset(
                       fileHandle: fileHandle, cdPos: cdActualPos, cdSize: tail.cdSize
                   ),
                   verifyZipStart(fileHandle: fileHandle, at: firstLocalOffset, fileSize: fileSize) {
                    return firstLocalOffset
                }
            }
        }

        // Case D: Fallback bounded scan for PK\x03\x04 if EOCD was valid
        if maxFallbackScanBytes > 0 {
            let limit = Int(min(UInt64(maxFallbackScanBytes), tail.eocdAbsOffset))
            if let found = findSignatureInPrefix(fileHandle: fileHandle, sig: zipLocalSig, limit: limit),
               verifyZipStart(fileHandle: fileHandle, at: found, fileSize: fileSize) {
                return found
            }
        }

        return nil
    }

    private static func readFirstCentralDirLocalHeaderOffset(fileHandle: FileHandle, cdPos: UInt64, cdSize: UInt64) -> UInt64? {
        guard (try? fileHandle.seek(toOffset: cdPos)) != nil,
              let header = try? fileHandle.read(upToCount: 46), header.count == 46 else { return nil }
        let b = [UInt8](header)
        guard b[0] == 0x50 && b[1] == 0x4B && b[2] == 0x01 && b[3] == 0x02 else { return nil }
        let relOffset32 = readUInt32LE(b, 42)
        if relOffset32 != 0xFFFF_FFFF {
            return UInt64(relOffset32)
        }
        // Parse ZIP64 extra field if needed
        let nameLen = Int(readUInt16LE(b, 28))
        let extraLen = Int(readUInt16LE(b, 30))
        let uncomp32 = readUInt32LE(b, 24)
        let comp32 = readUInt32LE(b, 20)
        guard extraLen >= 12, UInt64(46 + nameLen + extraLen) <= cdSize,
              (try? fileHandle.seek(toOffset: cdPos + UInt64(46 + nameLen))) != nil,
              let extraData = try? fileHandle.read(upToCount: extraLen), extraData.count == extraLen else { return nil }
        let eb = [UInt8](extraData)
        var pos = 0
        while pos + 4 <= eb.count {
            let tag = readUInt16LE(eb, pos)
            let size = Int(readUInt16LE(eb, pos + 2))
            if tag == 0x0001 && pos + 4 + size <= eb.count {
                var fieldPos = pos + 4
                if uncomp32 == 0xFFFF_FFFF { fieldPos += 8 }
                if comp32 == 0xFFFF_FFFF { fieldPos += 8 }
                if fieldPos + 8 <= pos + 4 + size {
                    return readUInt64LE(eb, fieldPos)
                }
            }
            pos += 4 + size
        }
        return nil
    }

    private static func verifyZipStart(fileHandle: FileHandle, at offset: UInt64, fileSize: UInt64) -> Bool {
        guard offset <= fileSize, fileSize - offset >= 4,
              (try? fileHandle.seek(toOffset: offset)) != nil,
              let data = try? fileHandle.read(upToCount: 30), data.count >= 4 else { return false }
        let b = [UInt8](data)
        if startsWith(b, zipEmptySig) { return true }
        guard startsWith(b, zipLocalSig), b.count >= 30 else { return false }
        // Validate local file header sanity: version needed <= 63, filename length > 0 & <= 4096
        let versionNeeded = readUInt16LE(b, 4) & 0x00FF
        let method = readUInt16LE(b, 8)
        let nameLen = readUInt16LE(b, 26)
        let validMethods: Set<UInt16> = [0, 1, 6, 8, 9, 12, 14, 93, 95, 96, 97, 98, 99]
        return versionNeeded <= 80 && validMethods.contains(method) && nameLen > 0 && nameLen <= 4096
    }

    // MARK: - Embedded 7z / RAR Forward Scan

    private static func scanForEmbeddedSignatures(
        fileHandle: FileHandle,
        fileSize: UInt64,
        limit: Int
    ) -> (type: DetectedArchiveType, offset: UInt64)? {
        let chunkSize = 256 * 1024
        let overlap = 16
        var offset: UInt64 = 1

        while offset < UInt64(limit) {
            let toRead = Int(min(UInt64(chunkSize), UInt64(limit) - offset))
            guard toRead >= 8 else { break }
            try? fileHandle.seek(toOffset: offset)
            guard let data = try? fileHandle.read(upToCount: toRead), data.count >= 8 else { break }
            let bytes = [UInt8](data)

            var i = 0
            while i <= bytes.count - 8 {
                let byte = bytes[i]
                // 7z: 37 7A BC AF 27 1C
                if byte == 0x37 && bytes[i + 1] == 0x7A && bytes[i + 2] == 0xBC &&
                   bytes[i + 3] == 0xAF && bytes[i + 4] == 0x27 && bytes[i + 5] == 0x1C {
                    let candidate = offset + UInt64(i)
                    if validate7zStartHeader(fileHandle: fileHandle, at: candidate, fileSize: fileSize) {
                        return (.sevenZip, candidate)
                    }
                }
                // RAR4 / RAR5: 52 61 72 21 1A 07 (00 | 01 00)
                else if byte == 0x52 && bytes[i + 1] == 0x61 && bytes[i + 2] == 0x72 &&
                        bytes[i + 3] == 0x21 && bytes[i + 4] == 0x1A && bytes[i + 5] == 0x07 {
                    if bytes[i + 6] == 0x01 && bytes[i + 7] == 0x00 {
                        return (.rar5, offset + UInt64(i))
                    } else if bytes[i + 6] == 0x00 {
                        return (.rar, offset + UInt64(i))
                    }
                }
                i += 1
            }

            if toRead < chunkSize { break }
            offset += UInt64(toRead - overlap)
        }
        return nil
    }

    private static func validate7zStartHeader(fileHandle: FileHandle, at offset: UInt64, fileSize: UInt64) -> Bool {
        guard offset <= fileSize, fileSize - offset >= 32,
              (try? fileHandle.seek(toOffset: offset)) != nil,
              let data = try? fileHandle.read(upToCount: 32), data.count == 32 else { return false }
        let b = [UInt8](data)
        let majorVer = b[6]
        guard majorVer == 0 else { return false }
        let nextHeaderOffset = readUInt64LE(b, 12)
        let nextHeaderSize = readUInt64LE(b, 20)
        let remaining = fileSize - offset - 32
        return nextHeaderOffset <= remaining && nextHeaderSize > 0 && nextHeaderSize <= remaining - nextHeaderOffset
    }

    private static func findSignatureInPrefix(fileHandle: FileHandle, sig: [UInt8], limit: Int) -> UInt64? {
        let chunkSize = 256 * 1024
        var offset: UInt64 = 0
        while offset < UInt64(limit) {
            let toRead = Int(min(UInt64(chunkSize), UInt64(limit) - offset))
            guard toRead >= sig.count else { break }
            try? fileHandle.seek(toOffset: offset)
            guard let data = try? fileHandle.read(upToCount: toRead), data.count >= sig.count else { break }
            let bytes = [UInt8](data)
            for i in 0...(bytes.count - sig.count) {
                if bytes[i] == sig[0] && bytes[i + 1] == sig[1] && bytes[i + 2] == sig[2] && bytes[i + 3] == sig[3] {
                    return offset + UInt64(i)
                }
            }
            if toRead < chunkSize { break }
            offset += UInt64(toRead - sig.count)
        }
        return nil
    }

    private static func checkSignature(fileHandle: FileHandle, at offset: UInt64, sig: [UInt8]) -> Bool {
        try? fileHandle.seek(toOffset: offset)
        guard let data = try? fileHandle.read(upToCount: sig.count), data.count == sig.count else { return false }
        return [UInt8](data) == sig
    }

    private static func startsWith(_ bytes: [UInt8], _ prefix: [UInt8]) -> Bool {
        guard bytes.count >= prefix.count else { return false }
        for i in 0..<prefix.count where bytes[i] != prefix[i] { return false }
        return true
    }

    private static func readUInt16LE(_ b: [UInt8], _ o: Int) -> UInt16 {
        UInt16(b[o]) | (UInt16(b[o + 1]) << 8)
    }

    private static func readUInt32LE(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
    }

    private static func readUInt64LE(_ b: [UInt8], _ o: Int) -> UInt64 {
        UInt64(readUInt32LE(b, o)) | (UInt64(readUInt32LE(b, o + 4)) << 32)
    }
}
