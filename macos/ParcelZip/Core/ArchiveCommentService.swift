import Foundation

/// Reads and writes archive-level comments.
///
/// ZIP comments live in the end-of-central-directory (EOCD) record and carry no encoding flag, so they are read
/// natively as raw bytes and decoded with the same legacy code-page heuristics used for filenames. Writing is only
/// supported for plain ZIP archives whose EOCD ends exactly at end-of-file; the update rewrites at most
/// 22 + 65,535 trailing bytes in place and restores the original tail if anything fails.
public enum ArchiveCommentService {
    public static let maxZipCommentBytes = 65_535

    private static let eocdSignature: [UInt8] = [0x50, 0x4B, 0x05, 0x06]
    private static let eocdFixedSize = 22

    struct ZipEOCDLocation: Equatable {
        let offset: UInt64
        let commentLength: Int
    }

    // MARK: - Reading

    /// Returns the raw ZIP archive comment bytes, an empty `Data` when the archive has no comment, or nil when no
    /// EOCD record can be located. Tolerates a small amount of trailing data after the EOCD (disguised archives).
    static func readZipCommentBytes(at url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(),
              let location = try? locateZipEOCD(handle: handle, fileSize: size, requireExactEnd: false) else {
            return nil
        }
        guard location.commentLength > 0 else { return Data() }
        do {
            try handle.seek(toOffset: location.offset + UInt64(eocdFixedSize))
            return try handle.read(upToCount: location.commentLength) ?? Data()
        } catch {
            return nil
        }
    }

    /// Decodes raw comment bytes. UTF-8 wins when valid; otherwise the requested code page (or the auto-detected
    /// legacy CJK code page) is used. Line endings are normalised to `\n`.
    static func decodeComment(_ data: Data, codePage: CodePageOption) -> String {
        var bytes = data
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        while let last = bytes.last, last == 0 { bytes.removeLast() }
        guard !bytes.isEmpty else { return "" }
        let decoded: String
        if codePage != .auto, codePage != .utf8, let encoding = codePage.stringEncoding,
           let text = String(data: bytes, encoding: encoding) {
            decoded = text
        } else if let text = String(data: bytes, encoding: .utf8) {
            decoded = text
        } else if let encoding = LegacyCodePageDecoder.resolveEncoding(for: [bytes], requested: .auto),
                  let text = String(data: bytes, encoding: encoding) {
            decoded = text
        } else {
            decoded = String(decoding: bytes, as: UTF8.self)
        }
        return normalizeLineEndings(decoded)
    }

    /// Resolves the display comment for an archive listing. ZIP comments are read natively; other formats (RAR)
    /// use the `Comment` property reported by 7-Zip.
    static func resolveComment(
        archiveURL: URL, archiveType: String, listedComment: String?, codePage: CodePageOption
    ) -> String? {
        var comment: String?
        if archiveType.caseInsensitiveCompare("zip") == .orderedSame,
           let raw = readZipCommentBytes(at: archiveURL) {
            comment = decodeComment(raw, codePage: codePage)
        } else if let listedComment {
            var text = listedComment
            if LegacyCodePageDecoder.hasSevenZipEscapedBytes(text) {
                let raw = LegacyCodePageDecoder.rawBytes(fromSevenZipPath: text)
                text = decodeComment(raw, codePage: codePage)
            }
            comment = normalizeLineEndings(text)
        }
        guard let comment, !comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return comment
    }

    // MARK: - Writing

    /// Validates and encodes a comment for storage in a ZIP EOCD record (UTF-8, CRLF line endings).
    static func encodeZipComment(_ comment: String) throws -> Data {
        let normalized = normalizeLineEndings(comment)
        let disallowed = normalized.unicodeScalars.contains { scalar in
            (scalar.value < 0x20 && scalar != "\n" && scalar != "\t") || scalar.value == 0x7F
        }
        guard !disallowed else {
            throw ArchiveEngineError.unsupportedOperation(L10n.s("注释不能包含控制字符。"))
        }
        let data = Data(normalized.replacingOccurrences(of: "\n", with: "\r\n").utf8)
        guard data.count <= maxZipCommentBytes else {
            throw ArchiveEngineError.unsupportedOperation(
                L10n.f("注释过长：ZIP 注释最多 %d 字节（UTF-8 编码后）。", maxZipCommentBytes)
            )
        }
        return data
    }

    /// Replaces (or removes, when `comment` is empty) the archive comment of a plain ZIP file in place.
    public static func writeZipComment(_ comment: String, to url: URL) throws {
        let data = try encodeZipComment(comment)
        let handle: FileHandle
        do {
            handle = try FileHandle(forUpdating: url)
        } catch {
            throw ArchiveEngineError.unsupportedOperation(L10n.f("无法写入「%@」：%@", url.lastPathComponent, error.localizedDescription))
        }
        defer { try? handle.close() }

        let originalSize = try handle.seekToEnd()
        guard let location = try locateZipEOCD(handle: handle, fileSize: originalSize, requireExactEnd: true) else {
            throw ArchiveEngineError.unsupportedOperation(
                L10n.s("无法定位 ZIP 目录结尾记录，或文件尾部带有额外数据，无法安全修改注释。")
            )
        }
        try handle.seek(toOffset: location.offset)
        let originalTail = try handle.readToEnd() ?? Data()
        guard originalTail.count == eocdFixedSize + location.commentLength else {
            throw ArchiveEngineError.unsupportedOperation(L10n.s("ZIP 目录结尾记录已损坏，无法修改注释。"))
        }
        let diskNumber = UInt16(originalTail[4]) | UInt16(originalTail[5]) << 8
        let centralDirectoryDisk = UInt16(originalTail[6]) | UInt16(originalTail[7]) << 8
        guard diskNumber == 0 || diskNumber == 0xFFFF, centralDirectoryDisk == 0 || centralDirectoryDisk == 0xFFFF else {
            throw ArchiveEngineError.unsupportedOperation(L10n.s("分卷 ZIP 不支持修改注释。"))
        }

        var newTail = Data(originalTail.prefix(eocdFixedSize - 2))
        newTail.append(UInt8(data.count & 0xFF))
        newTail.append(UInt8((data.count >> 8) & 0xFF))
        newTail.append(data)
        guard newTail != originalTail else { return }

        do {
            try handle.seek(toOffset: location.offset)
            try handle.write(contentsOf: newTail)
            try handle.truncate(atOffset: location.offset + UInt64(newTail.count))
            try handle.synchronize()
        } catch {
            // Best-effort rollback so a failed write never leaves a half-updated EOCD record behind.
            try? handle.seek(toOffset: location.offset)
            try? handle.write(contentsOf: originalTail)
            try? handle.truncate(atOffset: originalSize)
            try? handle.synchronize()
            throw ArchiveEngineError.unsupportedOperation(
                L10n.f("无法写入「%@」：%@", url.lastPathComponent, error.localizedDescription)
            )
        }
    }

    // MARK: - EOCD location

    /// Finds the ZIP EOCD record by scanning backwards from end-of-file. With `requireExactEnd` the record (plus
    /// its comment) must end exactly at EOF, which rejects stray signatures inside comments and trailing junk.
    static func locateZipEOCD(handle: FileHandle, fileSize: UInt64, requireExactEnd: Bool) throws -> ZipEOCDLocation? {
        guard fileSize >= UInt64(eocdFixedSize) else { return nil }
        let window = UInt64(eocdFixedSize + maxZipCommentBytes + (requireExactEnd ? 0 : 4_096))
        let tailStart = fileSize > window ? fileSize - window : 0
        try handle.seek(toOffset: tailStart)
        guard let tail = try handle.read(upToCount: Int(fileSize - tailStart)), tail.count >= eocdFixedSize else {
            return nil
        }
        let bytes = [UInt8](tail)
        var fallback: ZipEOCDLocation?
        var position = bytes.count - eocdFixedSize
        while position >= 0 {
            if bytes[position] == eocdSignature[0], bytes[position + 1] == eocdSignature[1],
               bytes[position + 2] == eocdSignature[2], bytes[position + 3] == eocdSignature[3] {
                let commentLength = Int(bytes[position + 20]) | Int(bytes[position + 21]) << 8
                let recordEnd = position + eocdFixedSize + commentLength
                let location = ZipEOCDLocation(offset: tailStart + UInt64(position), commentLength: commentLength)
                if recordEnd == bytes.count, isPlausibleEOCD(bytes, at: position, absoluteOffset: location.offset, handle: handle) {
                    return location
                }
                if !requireExactEnd, fallback == nil, recordEnd <= bytes.count,
                   isPlausibleEOCD(bytes, at: position, absoluteOffset: location.offset, handle: handle) {
                    fallback = location
                }
            }
            position -= 1
        }
        return fallback
    }

    private static func isPlausibleEOCD(_ bytes: [UInt8], at position: Int, absoluteOffset: UInt64, handle: FileHandle) -> Bool {
        func u16(_ offset: Int) -> UInt32 { UInt32(bytes[position + offset]) | UInt32(bytes[position + offset + 1]) << 8 }
        func u32(_ offset: Int) -> UInt32 { u16(offset) | u16(offset + 2) << 16 }
        let diskNumber = u16(4)
        let cdDisk = u16(6)
        let entriesOnDisk = u16(8)
        let totalEntries = u16(10)
        let centralDirectorySize = u32(12)
        if diskNumber != 0xFFFF, cdDisk != 0xFFFF, diskNumber != cdDisk { return false }
        if entriesOnDisk != 0xFFFF, totalEntries != 0xFFFF, entriesOnDisk > totalEntries { return false }
        // ZIP64 archives store 0xFFFFFFFF placeholders here; polyglots shift offsets, so only the size is bounded.
        if centralDirectorySize != 0xFFFF_FFFF, UInt64(centralDirectorySize) > absoluteOffset { return false }
        // For non-ZIP64 archives, verify the Central Directory header signature at `anchor - cdSize`
        // (or a ZIP64 EOCD Locator immediately before EOCD) so fake EOCD bytes inside a comment cannot fool us.
        if centralDirectorySize != 0xFFFF_FFFF && totalEntries != 0xFFFF {
            let hasZip64Locator = position >= 20 &&
                bytes[position - 20] == 0x50 && bytes[position - 19] == 0x4B &&
                bytes[position - 18] == 0x06 && bytes[position - 17] == 0x07
            if !hasZip64Locator {
                if totalEntries == 0 {
                    if centralDirectorySize != 0 { return false }
                } else {
                    if centralDirectorySize < 46 { return false }
                    let cdStart = absoluteOffset - UInt64(centralDirectorySize)
                    do {
                        try handle.seek(toOffset: cdStart)
                        guard let sig = try handle.read(upToCount: 4), sig.count == 4,
                              sig[0] == 0x50, sig[1] == 0x4B, sig[2] == 0x01, sig[3] == 0x02 else {
                            return false
                        }
                    } catch {
                        return false
                    }
                }
            }
        }
        return true
    }

    static func normalizeLineEndings(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }
}
