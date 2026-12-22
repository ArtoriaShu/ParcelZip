import CommonCrypto
import Darwin
import Foundation
import zlib

public enum FastZipVerifyResult: Sendable {
    case verified
    case notEncrypted
    case passwordRequired
    case wrongPassword
    case fallbackToSevenZip
}

/// Hardened native multi-threaded parallel ZIP extractor for macOS (Store & Deflate, ZIP64,
/// disguised polyglot payload offsets, plus multi-threaded ZipCrypto and WinZip AES-128/192/256).
/// Preflights all central-directory records, local headers, non-overlapping byte ranges,
/// Store/encryption size invariants, and path collisions before writing any file; returns
/// `false` / `.fallbackToSevenZip` for unsupported layouts so SevenZipEngine handles them seamlessly.
public final class FastZipExtractor: @unchecked Sendable {
    public static let shared = FastZipExtractor()
    static let previewExtensions: Set<String> = ["zip", "cbz", "jar", "epub", "apk"]
    private static let fullPasswordVerificationLimit: UInt64 = 16 * 1024 * 1024
    private static let ioBufferSize = 262_144
    private static let progressBatchThreshold: UInt64 = 1_048_576

    private struct ZipEntryRecord: Sendable {
        let rawName: String
        // Legacy names need their original bytes for local-header verification.
        let legacyNameBytes: [UInt8]?
        let listingAttributes: String?
        let listingTime: Date?
        let pathComponents: [String]
        let normalizedPath: String
        let isDirectory: Bool
        let compressionMethod: UInt16
        let generalPurposeFlag: UInt16
        let modTime: UInt16
        let modDate: UInt16
        let crc32: UInt32
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
        let unixPermissions: UInt16?
        let extendedMTime: Date?
        let aesVersion: UInt16?
        let aesStrength: UInt8?
        let aesActualMethod: UInt16?

        var isEncrypted: Bool { (generalPurposeFlag & 0x0001) != 0 || compressionMethod == 99 }
        var isAES: Bool { compressionMethod == 99 }
    }

    private struct ValidatedEntry: Sendable {
        let record: ZipEntryRecord
        let dataOffset: UInt64
        let localHeaderOffset: UInt64
        let dataEndOffset: UInt64
        let effectiveMTime: Date?
    }

    private struct ParsedZipIndex: Sendable {
        let baseOffset: UInt64
        let cdOffset: UInt64
        let fileSize: UInt64
        let entries: [ZipEntryRecord]
        let entryPositions: [String: Int]
        let startsAtFirstHeader: Bool
        let plainDirectory: Bool
        let isZip64: Bool
        let includedWithoutMacJunk: Int
    }

    struct IndexIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanos: Int
        let changedSeconds: Int
        let changedNanos: Int
        let physicalSize: UInt64
        let payloadOffset: UInt64
        let codePage: CodePageOption

        init(_ info: stat, metadata: ArchiveMetadata?, codePage: CodePageOption = .auto) {
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanos = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanos = info.st_ctimespec.tv_nsec
            physicalSize = metadata?.physicalSize ?? 0
            payloadOffset = metadata?.payloadOffset ?? 0
            self.codePage = codePage
        }

        static func readArchive(at url: URL) -> Self? {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            return Self(info, metadata: nil)
        }
    }

    private let indexLock = NSLock()
    private var recentIndex: (identity: IndexIdentity, index: ParsedZipIndex)?

    // Keep the listing path narrower than extraction. Unknown attributes, duplicate
    // IDs, comments and nonstandard encodings require the normal 7-Zip listing.
    private static func listingAttributes(_ system: UInt8, _ bits: UInt32, _ directory: Bool) -> String? {
        switch (system, bits, directory) {
        case (0, 0, false): return ""
        case (0, 0x01800000, false): return " 01800000"
        case (0, 32, false): return "A"
        case (0, 128, false): return "N"
        case (0, 16, true): return "D"
        case (3, 0x01800000, false): return "V 01800000 0rw-------"
        case (3, 0x81a40000, false), (3, 0x81a48020, false): return " -rw-r--r--"
        case (3, 0x81ed0000, false), (3, 0x81ed8020, false): return " -rwxr-xr-x"
        case (3, 0x41ed0010, true), (3, 0x41ed8010, true): return "D drwxr-xr-x"
        case (3, 0x41fd0010, true): return "D drwxrwxr-x"
        default: return nil
        }
    }

    func tryList(_ metadata: ArchiveMetadata, handle: ArchiveTaskHandle) throws -> [ArchiveEntry]? {
        let fd = open(metadata.url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard readExact(fd: fd, offset: 0, length: 4) == [0x50, 0x4b, 0x03, 0x04],
              let index = parseZipIndex(fd: fd, archiveURL: metadata.url, codePage: .auto,
                                        listedMetadata: metadata, taskHandle: handle),
              index.plainDirectory, index.startsAtFirstHeader, index.isZip64 == metadata.isZip64 else { return nil }
        var result: [ArchiveEntry] = []
        result.reserveCapacity(index.entries.count)
        let dates = DOSDateCache()
        for entry in index.entries {
            try handle.checkCancellation()
            guard let attributes = entry.listingAttributes, index.entryPositions[entry.rawName] != -1,
                  !entry.isDirectory || (entry.rawName.hasSuffix("/") && index.entryPositions[entry.normalizedPath] == nil
                      && entry.compressionMethod == 0 && entry.compressedSize == 0) else { return nil }
            let modified: Date?
            if let explicit = entry.listingTime ?? entry.extendedMTime {
                modified = explicit
            } else if entry.modDate == 0 && entry.modTime == 0 {
                modified = nil
            } else if let dos = dates.value(for: entry) {
                modified = dos
            } else {
                return nil
            }
            let hex = String(entry.crc32, radix: 16, uppercase: true)
            let crc = hex.count == 8 ? hex : String(repeating: "0", count: 8 - hex.count) + hex
            let methodName: String = switch (entry.compressionMethod, entry.generalPurposeFlag & 6) {
            case (0, _): "Store"
            case (_, 2): "Deflate:Maximum"
            case (_, 4): "Deflate:Fast"
            case (_, 6): "Deflate:Fastest"
            default: "Deflate"
            }
            result.append(ArchiveEntry(path: entry.normalizedPath, isDirectory: entry.isDirectory,
                                       size: entry.uncompressedSize, packedSize: entry.compressedSize,
                                       modifiedDate: modified, isEncrypted: false, crc: entry.isDirectory ? nil : crc,
                                       method: methodName, attributes: attributes))
        }
        return result
    }

    // MARK: - Public API

    /// Checks the smallest encrypted entry (optionally restricted to `targetEntryPaths`).
    /// Large entries are verified via bounded header probes before full extraction.
    public func tryVerifyPassword(
        archiveURL: URL,
        password: String?,
        codePage: CodePageOption = .auto,
        skipMacJunk: Bool = true,
        listedMetadata: ArchiveMetadata? = nil,
        targetEntryPaths: Set<String>? = nil,
        taskHandle: ArchiveTaskHandle? = nil
    ) async throws -> FastZipVerifyResult {
        try await ArchiveProcess.perform(handle: taskHandle) { handle in
            let result = self.verifyPassword(
                archiveURL: archiveURL, password: password, codePage: codePage,
                skipMacJunk: skipMacJunk, listedMetadata: listedMetadata,
                targetEntryPaths: targetEntryPaths, taskHandle: handle
            )
            try handle.checkCancellation()
            return result
        }
    }

    private func verifyPassword(
        archiveURL: URL, password: String?, codePage: CodePageOption, skipMacJunk: Bool,
        listedMetadata: ArchiveMetadata?, targetEntryPaths: Set<String>?, taskHandle: ArchiveTaskHandle
    ) -> FastZipVerifyResult {
        guard canUseFastPath(codePage: codePage, listedMetadata: listedMetadata) else {
            return .fallbackToSevenZip
        }
        let fd = open(archiveURL.standardizedFileURL.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return .fallbackToSevenZip }
        defer { close(fd) }

        guard let index = parseZipIndex(
            fd: fd,
            archiveURL: archiveURL,
            codePage: codePage,
            listedMetadata: listedMetadata,
            taskHandle: taskHandle
        ) else {
            return .fallbackToSevenZip
        }
        let normalizedTargets: Set<String>? = targetEntryPaths.map { paths in
            let slashes = CharacterSet(charactersIn: "/")
            return Set(paths.map { $0.trimmingCharacters(in: slashes) })
        }
        let encryptedFiles = index.entries.lazy.filter { entry in
            guard !entry.isDirectory && entry.isEncrypted else { return false }
            if let targets = normalizedTargets {
                return targets.contains(entry.normalizedPath) || targets.contains(entry.rawName)
            }
            return !skipMacJunk || !SmartExtractService.isMacJunk(components: entry.pathComponents)
        }
        guard let smallest = encryptedFiles.min(by: { ($0.uncompressedSize, $0.compressedSize) < ($1.uncompressedSize, $1.compressedSize) }) else {
            // If specific target entries were requested and none matched the native index,
            // fall back rather than falsely reporting unencrypted.
            return normalizedTargets == nil ? .notEncrypted : .fallbackToSevenZip
        }
        guard let password, !password.isEmpty else {
            return .passwordRequired
        }
        guard let validated = preflightLocalHeader(fd: fd, index: index, entry: smallest) else {
            return .fallbackToSevenZip
        }
        do {
            if max(smallest.compressedSize, smallest.uncompressedSize) <= Self.fullPasswordVerificationLimit {
                try extractSingleEntry(fd: fd, validated: validated, password: password, destinationURL: nil,
                                       taskHandle: taskHandle, onBytesDecoded: nil)
            } else if smallest.isAES {
                try extractAESEntry(fd: fd, dataOffset: validated.dataOffset, entry: smallest, password: password,
                                    outFD: -1, taskHandle: taskHandle, verifyHeaderOnly: true, onBytesDecoded: nil)
            } else {
                try extractZipCryptoEntry(fd: fd, dataOffset: validated.dataOffset, entry: smallest, password: password,
                                          outFD: -1, taskHandle: taskHandle, verifyHeaderOnly: true, onBytesDecoded: nil)
            }
            return .verified
        } catch ArchiveEngineError.wrongPassword, ArchiveEngineError.passwordRequired {
            return .wrongPassword
        } catch {
            return .fallbackToSevenZip
        }
    }

    /// Use the same validated ZIP index for repeated previews and whole-archive extraction.
    /// The normal engine remains responsible for ambiguous, wrapped, or unsupported layouts.
    func tryExtractPreview(
        archiveURL: URL, entryPath: String, destination: URL, password: String?,
        codePage: CodePageOption, explicitType: DetectedArchiveType?, maxBytes: UInt64,
        taskHandle: ArchiveTaskHandle
    ) throws -> Bool {
        guard explicitType == nil || explicitType == .zip,
              Self.previewExtensions.contains(archiveURL.pathExtension.lowercased()) else { return false }
        let fd = open(archiveURL.standardizedFileURL.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var source = stat()
        var target = stat()
        guard lstat(destination.path, &target) != 0, errno == ENOENT,
              fstat(fd, &source) == 0, source.st_size > 0,
              readExact(fd: fd, offset: 0, length: 4) == [0x50, 0x4b, 0x03, 0x04] else { return false }

        let metadata = ArchiveMetadata(url: archiveURL, archiveType: "zip", physicalSize: UInt64(source.st_size), payloadOffset: 0)
        guard let index = parseZipIndex(fd: fd, archiveURL: archiveURL, codePage: codePage, listedMetadata: metadata, taskHandle: taskHandle),
              index.startsAtFirstHeader,
              let position = index.entryPositions[entryPath], position >= 0 else { return false }
        let entry = index.entries[position]
        guard !entry.isDirectory, entry.rawName.utf8.elementsEqual(entryPath.utf8), entry.uncompressedSize <= maxBytes,
              let validated = preflightLocalHeader(fd: fd, index: index, entry: entry) else { return false }
        if entry.isEncrypted, password == nil || password?.isEmpty == true { throw ArchiveEngineError.passwordRequired }

        do {
            try extractSingleEntry(fd: fd, validated: validated, password: password, destinationURL: destination,
                                   taskHandle: taskHandle, applyArchiveMetadata: false, onBytesDecoded: nil)
            return true
        } catch ArchiveEngineError.cancelled {
            throw ArchiveEngineError.cancelled
        } catch ArchiveEngineError.wrongPassword {
            throw ArchiveEngineError.wrongPassword
        } catch {
            // Let 7-Zip supply the usual diagnostics for a failed native decode.
            return false
        }
    }

    /// Extracts a single file entry (including from disguised polyglot ZIPs, ZIP64, ZipCrypto,
    /// WinZip AES, and Info-ZIP `0x7075` Unicode paths) directly to `destinationFile` with live progress.
    /// Returns `true` when extracted via the native fast path, or `false` (leaving nothing behind) to fall back to 7-Zip.
    public func tryExtractSingleFile(
        archiveURL: URL,
        entryPath: String,
        normalizedEntryPath: String? = nil,
        destinationFile: URL,
        password: String?,
        codePage: CodePageOption = .auto,
        listedMetadata: ArchiveMetadata? = nil,
        propagateProvenance: Bool = true,
        taskHandle: ArchiveTaskHandle? = nil,
        onProgress: (@Sendable (ArchiveTaskProgress) -> Void)? = nil
    ) async throws -> Bool {
        try await ArchiveProcess.perform(handle: taskHandle) { [self] effectiveHandle in
            guard canUseFastPath(codePage: codePage, listedMetadata: listedMetadata) else { return false }
            var target = stat()
            guard lstat(destinationFile.path, &target) != 0, errno == ENOENT else { return false }
            let fd = open(archiveURL.standardizedFileURL.path, O_RDONLY | O_CLOEXEC)
            guard fd >= 0 else { return false }
            defer { close(fd) }

            guard let index = self.parseZipIndex(
                fd: fd,
                archiveURL: archiveURL,
                codePage: codePage,
                listedMetadata: listedMetadata,
                taskHandle: effectiveHandle
            ) else {
                try SmartExtractService.checkCancellation(effectiveHandle)
                return false
            }

            let matchedEntry: ZipEntryRecord?
            if let position = index.entryPositions[entryPath], position >= 0 {
                matchedEntry = index.entries[position]
            } else {
                let slashes = CharacterSet(charactersIn: "/")
                let normA = entryPath.trimmingCharacters(in: slashes)
                let normB = normalizedEntryPath?.trimmingCharacters(in: slashes)
                let matches = index.entries.filter { rec in
                    guard !rec.isDirectory else { return false }
                    if rec.normalizedPath == normA || rec.rawName == entryPath { return true }
                    if let normB, !normB.isEmpty, rec.normalizedPath == normB || rec.rawName == normB { return true }
                    return false
                }
                matchedEntry = matches.count == 1 ? matches[0] : nil
            }
            guard let entry = matchedEntry, !entry.isDirectory,
                  let validated = self.preflightLocalHeader(fd: fd, index: index, entry: entry) else {
                try SmartExtractService.checkCancellation(effectiveHandle)
                return false
            }
            if entry.isEncrypted && (password == nil || password?.isEmpty == true) {
                throw ArchiveEngineError.passwordRequired
            }

            let totalBytes = entry.uncompressedSize
            let title = L10n.s("正在解压")
            let itemName = (entry.normalizedPath as NSString).lastPathComponent
            let startUptime = ProcessInfo.processInfo.systemUptime
            var completedBytes: UInt64 = 0
            var pendingBytes: UInt64 = 0
            var lastReportUptime: TimeInterval = 0

            func emitProgress(force: Bool) {
                guard let onProgress else { return }
                let now = ProcessInfo.processInfo.systemUptime
                if !force && (now - lastReportUptime) < 0.045 { return }
                lastReportUptime = now
                let elapsed = max(0.001, now - startUptime)
                let fraction = totalBytes > 0 ? min(1.0, Double(completedBytes) / Double(totalBytes)) : (force ? 1.0 : -1)
                let speed = completedBytes > 0 ? Double(completedBytes) / elapsed : nil
                let remaining = (speed != nil && speed! > 0 && totalBytes > completedBytes)
                    ? Double(totalBytes - completedBytes) / speed!
                    : nil
                onProgress(ArchiveTaskProgress(
                    title: title,
                    fractionCompleted: fraction,
                    currentItem: itemName,
                    bytesPerSecond: speed,
                    estimatedRemainingSeconds: remaining
                ))
            }

            emitProgress(force: true)
            var createdOwnedFile = false
            do {
                try self.extractSingleEntry(
                    fd: fd,
                    validated: validated,
                    password: password,
                    destinationURL: destinationFile,
                    taskHandle: effectiveHandle,
                    onCreatedFile: { _ in createdOwnedFile = true },
                    onBytesDecoded: { delta in
                        completedBytes &+= delta
                        pendingBytes &+= delta
                        if pendingBytes >= Self.progressBatchThreshold {
                            pendingBytes = 0
                            emitProgress(force: false)
                        }
                    }
                )
                if propagateProvenance {
                    try DownloadProvenance.propagate(from: archiveURL, to: [destinationFile], taskHandle: effectiveHandle)
                }
                completedBytes = totalBytes
                emitProgress(force: true)
                return true
            } catch ArchiveEngineError.cancelled {
                if createdOwnedFile { try? FileManager.default.removeItem(at: destinationFile) }
                throw ArchiveEngineError.cancelled
            } catch ArchiveEngineError.wrongPassword, ArchiveEngineError.passwordRequired {
                throw ArchiveEngineError.wrongPassword
            } catch let posix as POSIXError where posix.code == .EEXIST {
                // Another writer created the target; never delete it.
                return false
            } catch let posix as POSIXError {
                // Propagate real filesystem errors (ENOSPC, EACCES, etc.) instead of wasting a 7-Zip retry.
                throw posix
            } catch {
                // Fall back to 7-Zip for nonstandard decode errors; extractSingleEntry already cleaned up partial writes.
                return false
            }
        }
    }

    /// Multi-threaded parallel extraction into `destinationDirectory`.
    /// Returns `true` if completely extracted via fast path, or `false` (writing nothing) to fall back to 7-Zip.
    public func tryExtractAll(
        archiveURL: URL,
        destinationDirectory: URL,
        password: String?,
        codePage: CodePageOption = .auto,
        skipMacJunk: Bool = true,
        expectedBytes: UInt64 = 0,
        listedMetadata: ArchiveMetadata? = nil,
        expectedIncludedCount: Int? = nil,
        taskHandle: ArchiveTaskHandle? = nil,
        onProgress: (@Sendable (ArchiveTaskProgress) -> Void)? = nil
    ) async throws -> Bool {
        try await ArchiveProcess.perform(handle: taskHandle) { [self] effectiveHandle in
            guard canUseFastPath(codePage: codePage, listedMetadata: listedMetadata) else { return false }
            let fd = open(archiveURL.standardizedFileURL.path, O_RDONLY | O_CLOEXEC)
            guard fd >= 0 else { return false }
            defer { close(fd) }

            guard let index = self.parseZipIndex(
                fd: fd,
                archiveURL: archiveURL,
                codePage: codePage,
                listedMetadata: listedMetadata,
                taskHandle: effectiveHandle
            ) else {
                try SmartExtractService.checkCancellation(effectiveHandle)
                return false
            }

            // Ensure the native ZIP entry inventory matches the listing used by SmartExtractService.
            let includedCount = skipMacJunk ? index.includedWithoutMacJunk : index.entries.count
            if let expectedIncludedCount, includedCount != expectedIncludedCount {
                try SmartExtractService.checkCancellation(effectiveHandle)
                return false
            }

            // Preflight ALL local headers, non-overlapping ranges, and case-insensitive file/dir collisions
            // BEFORE creating a single file or directory on disk!
            guard let (validatedFiles, dirEntries, nativeTotalBytes) = self.preflightExtractionPlan(
                fd: fd,
                index: index,
                skipMacJunk: skipMacJunk,
                taskHandle: effectiveHandle
            ) else {
                try SmartExtractService.checkCancellation(effectiveHandle)
                return false
            }

            let hasEncrypted = validatedFiles.contains { $0.record.isEncrypted }
            if hasEncrypted && (password == nil || password?.isEmpty == true) {
                throw ArchiveEngineError.passwordRequired
            }

            // Verify disk space against the validated native plan before writing.
            let space = NestedWorkspaceManager.shared.checkDiskSpace(
                requiredBytes: nativeTotalBytes,
                at: destinationDirectory
            )
            guard space.isSufficient else {
                throw ArchiveEngineError.insufficientDiskSpace(
                    required: space.requiredBytes,
                    available: space.availableBytes
                )
            }

            let fileManager = FileManager.default
            var createdDirs: [URL] = []
            final class CreatedFileTracker: @unchecked Sendable {
                private let lock = NSLock()
                private var files: [URL] = []
                func record(_ url: URL) { lock.withLock { files.append(url) } }
                func snapshot() -> [URL] { lock.withLock { files } }
            }
            let createdFiles = CreatedFileTracker()

            func rollbackAttemptOwned() {
                for fileURL in createdFiles.snapshot() {
                    try? fileManager.removeItem(at: fileURL)
                }
                for dirURL in createdDirs.reversed() {
                    // Only remove empty directories created by this attempt
                    _ = Darwin.rmdir(dirURL.path)
                }
            }

            do {
                try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

                // Pre-create all needed directories (shortest path first) tracking only dirs created by this attempt.
                var uniqueDirPaths = Set<String>()
                var sortedRelDirs: [String] = []
                for rel in dirEntries.keys {
                    guard let comps = SmartExtractService.safeUTF8PathComponents(of: rel) else { continue }
                    var accum: [String] = []
                    for comp in comps {
                        accum.append(comp)
                        let joined = accum.joined(separator: "/")
                        if uniqueDirPaths.insert(joined).inserted {
                            sortedRelDirs.append(joined)
                        }
                    }
                }
                for item in validatedFiles where item.record.pathComponents.count > 1 {
                    var accum: [String] = []
                    for comp in item.record.pathComponents.dropLast() {
                        accum.append(comp)
                        let joined = accum.joined(separator: "/")
                        if uniqueDirPaths.insert(joined).inserted {
                            sortedRelDirs.append(joined)
                        }
                    }
                }
                sortedRelDirs.sort { $0.utf8.count < $1.utf8.count }

                for relDir in sortedRelDirs {
                    try SmartExtractService.checkCancellation(effectiveHandle)
                    let dirURL = destinationDirectory.appendingPathComponent(relDir, isDirectory: true)
                    var st = stat()
                    if lstat(dirURL.path, &st) == 0 {
                        // Reject symlink or non-directory at target directory location
                        guard (st.st_mode & S_IFMT) == S_IFDIR else {
                            throw ArchiveEngineError.unsupportedOperation(L10n.f("压缩包包含不安全的路径或链接「%@」。", relDir))
                        }
                    } else {
                        guard Darwin.mkdir(dirURL.path, 0o755) == 0 else {
                            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                        }
                        createdDirs.append(dirURL)
                    }
                }

                if validatedFiles.isEmpty {
                    onProgress?(ArchiveTaskProgress(title: L10n.s("正在解压"), fractionCompleted: 1))
                    return true
                }

                let totalBytes = max(expectedBytes, nativeTotalBytes)
                // Keep small files in archive order. Large/mixed workloads still start the largest files first.
                let batchSmallFiles = validatedFiles.count >= 1024 &&
                    validatedFiles.allSatisfy { $0.record.uncompressedSize <= 128 * 1024 }
                let batchSize = batchSmallFiles ? 16 : 1
                let sortedFiles = batchSmallFiles ? validatedFiles :
                    validatedFiles.sorted { $0.record.compressedSize > $1.record.compressedSize }
                let sourceInternal = try? archiveURL.resourceValues(forKeys: [.volumeIsInternalKey]).volumeIsInternal
                let targetInternal = try? destinationDirectory.resourceValues(forKeys: [.volumeIsInternalKey]).volumeIsInternal
                let smallEntries = nativeTotalBytes / UInt64(sortedFiles.count) <= 128 * 1024
                let workerLimit = sourceInternal == false || targetInternal == false ? 2 : (smallEntries ? 8 : 16)
                let workerCount = min(ProcessInfo.processInfo.activeProcessorCount, workerLimit, sortedFiles.count)

                final class ParallelExtractState: @unchecked Sendable {
                    let lock = NSLock()
                    private let failureLock = NSLock()
                    private var failed = false
                    var nextIndex = 0
                    var completedBytes: UInt64 = 0
                    var lastProgressReportUptime: TimeInterval = 0
                    var firstError: Error?
                    let startUptime = ProcessInfo.processInfo.systemUptime
                    var hasFailed: Bool { failureLock.withLock { failed } }
                    func markFailed() { failureLock.withLock { failed = true } }
                }

                let state = ParallelExtractState()
                let title = L10n.s("正在解压")

                @Sendable func reportProgress(item: String, addedBytes: UInt64, force: Bool = false) {
                    guard let onProgress else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    var snapshotBytes: UInt64 = 0
                    var shouldEmit = false
                    state.lock.withLock {
                        state.completedBytes &+= addedBytes
                        snapshotBytes = state.completedBytes
                        if force || (now - state.lastProgressReportUptime) >= 0.045 {
                            state.lastProgressReportUptime = now
                            shouldEmit = true
                        }
                    }
                    guard shouldEmit else { return }
                    let elapsed = max(0.001, now - state.startUptime)
                    let fraction = totalBytes > 0 ? min(1.0, Double(snapshotBytes) / Double(totalBytes)) : -1
                    let speed = snapshotBytes > 0 ? Double(snapshotBytes) / elapsed : nil
                    let remaining = (speed != nil && speed! > 0 && totalBytes > snapshotBytes)
                        ? Double(totalBytes - snapshotBytes) / speed!
                        : nil
                    onProgress(ArchiveTaskProgress(
                        title: title,
                        fractionCompleted: fraction,
                        currentItem: item,
                        bytesPerSecond: speed,
                        estimatedRemainingSeconds: remaining
                    ))
                }

                reportProgress(item: sortedFiles[0].record.normalizedPath, addedBytes: 0, force: true)

                DispatchQueue.concurrentPerform(iterations: workerCount) { _ in
                    let scratch = WorkerScratch(bufferSize: Self.ioBufferSize)
                    var pendingProgressBytes: UInt64 = 0
                    var next = 0
                    var end = 0
                    while !effectiveHandle.isCancelled && !state.hasFailed {
                        if next == end {
                            let start = state.lock.withLock { () -> Int in
                                guard state.firstError == nil else { return sortedFiles.count }
                                defer { state.nextIndex += batchSize }
                                return state.nextIndex
                            }
                            guard start < sortedFiles.count else { break }
                            next = start
                            end = min(start + batchSize, sortedFiles.count)
                        }
                        let item = sortedFiles[next]
                        next += 1
                        let destURL = destinationDirectory.appendingPathComponent(item.record.normalizedPath, isDirectory: false)
                        do {
                            try self.extractSingleEntry(
                                fd: fd,
                                validated: item,
                                password: password,
                                destinationURL: destURL,
                                taskHandle: effectiveHandle,
                                scratch: scratch,
                                onCreatedFile: { url in
                                    createdFiles.record(url)
                                },
                                onBytesDecoded: { delta in
                                    pendingProgressBytes &+= delta
                                    if pendingProgressBytes >= Self.progressBatchThreshold {
                                        reportProgress(item: item.record.normalizedPath, addedBytes: pendingProgressBytes, force: false)
                                        pendingProgressBytes = 0
                                    }
                                }
                            )
                            if next == end && pendingProgressBytes > 0 {
                                reportProgress(item: item.record.normalizedPath, addedBytes: pendingProgressBytes, force: false)
                                pendingProgressBytes = 0
                            }
                        } catch {
                            state.markFailed()
                            state.lock.withLock {
                                if state.firstError == nil { state.firstError = error }
                            }
                            break
                        }
                    }
                }

                if let error = state.lock.withLock({ state.firstError }) {
                    throw error
                }
                try SmartExtractService.checkCancellation(effectiveHandle)

                // Apply directory timestamps bottom-up
                for (relDir, mtime) in dirEntries.sorted(by: { $0.key.count > $1.key.count }) {
                    if let mtime {
                        let dirURL = destinationDirectory.appendingPathComponent(relDir, isDirectory: true)
                        try? fileManager.setAttributes([.modificationDate: mtime], ofItemAtPath: dirURL.path)
                    }
                }

                reportProgress(item: "", addedBytes: 0, force: true)
                return true
            } catch let posix as POSIXError where posix.code == .EEXIST {
                rollbackAttemptOwned()
                return false
            } catch {
                rollbackAttemptOwned()
                throw error
            }
        }
    }

    // MARK: - Preflight & ZIP Central Directory Parsing

    private func canUseFastPath(codePage: CodePageOption, listedMetadata: ArchiveMetadata?) -> Bool {
        if let listedMetadata {
            if listedMetadata.isSplitVolume { return false }
            if DetectedArchiveType.fromSevenZipType(listedMetadata.archiveType) != .zip {
                return false
            }
        }
        return true
    }

    private func parseZipIndex(
        fd: Int32,
        archiveURL: URL,
        codePage: CodePageOption,
        listedMetadata: ArchiveMetadata?,
        taskHandle: ArchiveTaskHandle?
    ) -> ParsedZipIndex? {
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size >= 22 else { return nil }
        let identity = IndexIdentity(st, metadata: listedMetadata, codePage: codePage)
        if let cached = indexLock.withLock({ recentIndex }), cached.identity == identity { return cached.index }
        let fileSize = UInt64(st.st_size)

        // Read tail window (up to 70,000 bytes to cover max comment + modest trailing bytes)
        let tailLen = Int(min(fileSize, 70_000))
        let tailStart = fileSize - UInt64(tailLen)
        guard let tail = readExact(fd: fd, offset: tailStart, length: tailLen) else { return nil }

        var pos = tailLen - 22
        while pos >= 0 {
            if taskHandle?.isCancelled == true { return nil }
            if tail[pos] == 0x50 && tail[pos + 1] == 0x4B && tail[pos + 2] == 0x05 && tail[pos + 3] == 0x06 {
                let commentLen = Int(readUInt16LE(tail, pos + 20))
                let recordLen = 22 + commentLen
                if pos + recordLen <= tailLen,
                   let parsed = tryParseFromEOCD(
                       fd: fd,
                       tail: tail,
                       eocdPos: pos,
                       recordLen: recordLen,
                       eocdFileOffset: tailStart + UInt64(pos),
                       fileSize: fileSize,
                       archiveURL: archiveURL,
                       codePage: codePage,
                       listedMetadata: listedMetadata,
                       taskHandle: taskHandle
                   ) {
                    guard fstat(fd, &st) == 0, IndexIdentity(st, metadata: listedMetadata, codePage: codePage) == identity else { return nil }
                    if parsed.entries.count <= 200_000 {
                        indexLock.withLock { recentIndex = (identity, parsed) }
                    }
                    return parsed
                }
            }
            pos -= 1
        }
        return nil
    }

    private func tryParseFromEOCD(
        fd: Int32,
        tail: [UInt8],
        eocdPos: Int,
        recordLen: Int,
        eocdFileOffset: UInt64,
        fileSize: UInt64,
        archiveURL: URL,
        codePage: CodePageOption,
        listedMetadata: ArchiveMetadata?,
        taskHandle: ArchiveTaskHandle?
    ) -> ParsedZipIndex? {
        // Match the archive boundary reported by 7-Zip listing when available
        if let meta = listedMetadata, meta.physicalSize > 0 {
            guard let archiveEnd = checkedAdd(eocdFileOffset, UInt64(recordLen)) else { return nil }
            let matchesAbs = (archiveEnd == meta.physicalSize)
            let matchesRel = (archiveEnd >= meta.payloadOffset && (archiveEnd - meta.payloadOffset) == meta.physicalSize)
            guard matchesAbs || matchesRel else { return nil }
        }

        let diskNumber = readUInt16LE(tail, eocdPos + 4)
        let cdStartDisk = readUInt16LE(tail, eocdPos + 6)
        let diskEntries = UInt64(readUInt16LE(tail, eocdPos + 8))
        var totalEntries = UInt64(readUInt16LE(tail, eocdPos + 10))
        var cdSize = UInt64(readUInt32LE(tail, eocdPos + 12))
        var declaredCdOffset = UInt64(readUInt32LE(tail, eocdPos + 16))

        if (diskNumber != 0 && diskNumber != 0xFFFF) || (cdStartDisk != 0 && cdStartDisk != 0xFFFF) {
            return nil
        }

        var anchor = eocdFileOffset
        var zip64Base: UInt64?
        let hasZip64Locator = eocdPos >= 20 && readUInt32LE(tail, eocdPos - 20) == 0x07064B50

        if hasZip64Locator {
            let locPos = eocdPos - 20
            let z64Disk = readUInt32LE(tail, locPos + 4)
            let z64TotalDisks = readUInt32LE(tail, locPos + 16)
            let z64DeclaredOffset = readUInt64LE(tail, locPos + 8)
            guard z64Disk == 0 && z64TotalDisks <= 1 else { return nil }
            let locatorFileOffset = eocdFileOffset - 20

            var resolvedZ64Pos: UInt64?
            if locatorFileOffset >= 56 {
                let directPos = locatorFileOffset - 56
                if directPos >= z64DeclaredOffset,
                   let probe = readExact(fd: fd, offset: directPos, length: 56),
                   readUInt32LE(probe, 0) == 0x06064B50,
                   readUInt64LE(probe, 4) == 44 {
                    resolvedZ64Pos = directPos
                }
            }
            if resolvedZ64Pos == nil,
               let endOfZ64 = checkedAdd(z64DeclaredOffset, 56),
               endOfZ64 <= locatorFileOffset,
               let probe = readExact(fd: fd, offset: z64DeclaredOffset, length: 56),
               readUInt32LE(probe, 0) == 0x06064B50,
               readUInt64LE(probe, 4) == (locatorFileOffset - z64DeclaredOffset - 12) {
                resolvedZ64Pos = z64DeclaredOffset
            }
            if resolvedZ64Pos == nil,
               let detected = PolyglotDetector.detect(url: archiveURL), detected.payloadOffset > 0,
               let shifted = checkedAdd(z64DeclaredOffset, detected.payloadOffset),
               let endShifted = checkedAdd(shifted, 56),
               endShifted <= locatorFileOffset,
               let probe = readExact(fd: fd, offset: shifted, length: 56),
               readUInt32LE(probe, 0) == 0x06064B50,
               readUInt64LE(probe, 4) == (locatorFileOffset - shifted - 12) {
                resolvedZ64Pos = shifted
            }

            guard let z64Pos = resolvedZ64Pos,
                  z64Pos >= z64DeclaredOffset,
                  let z64 = readExact(fd: fd, offset: z64Pos, length: 56) else {
                return nil
            }
            let z64DiskNum = readUInt32LE(z64, 16)
            let z64CdDisk = readUInt32LE(z64, 20)
            let z64DiskEntries = readUInt64LE(z64, 24)
            let z64TotalEntries = readUInt64LE(z64, 32)
            let z64CdSize = readUInt64LE(z64, 40)
            let z64CdOffset = readUInt64LE(z64, 48)
            guard z64DiskNum == 0 && z64CdDisk == 0 && z64DiskEntries == z64TotalEntries else { return nil }
            if totalEntries != 0xFFFF && totalEntries != z64TotalEntries { return nil }
            if diskEntries != 0xFFFF && diskEntries != z64TotalEntries { return nil }
            if cdSize != 0xFFFFFFFF && cdSize != z64CdSize { return nil }
            if declaredCdOffset != 0xFFFFFFFF && declaredCdOffset != z64CdOffset { return nil }

            anchor = z64Pos
            zip64Base = z64Pos - z64DeclaredOffset
            totalEntries = z64TotalEntries
            cdSize = z64CdSize
            declaredCdOffset = z64CdOffset
        } else {
            let needsZip64 = diskNumber == 0xFFFF || cdStartDisk == 0xFFFF || totalEntries == 0xFFFF || diskEntries == 0xFFFF || cdSize == 0xFFFFFFFF || declaredCdOffset == 0xFFFFFFFF
            if needsZip64 || diskNumber != 0 || cdStartDisk != 0 || diskEntries != totalEntries {
                return nil
            }
        }

        guard totalEntries > 0, totalEntries <= 500_000, cdSize > 0, cdSize <= 256 * 1024 * 1024 else {
            return nil
        }
        guard cdSize <= anchor else { return nil }
        let actualCdOffset = anchor - cdSize
        guard actualCdOffset >= declaredCdOffset else { return nil }
        let baseOffset = actualCdOffset - declaredCdOffset
        if let zip64Base, zip64Base != baseOffset { return nil }
        guard let cdEnd = checkedAdd(actualCdOffset, cdSize), cdEnd <= anchor, cdEnd <= UInt64(Int64.max) else {
            return nil
        }

        guard let cdData = readExact(fd: fd, offset: actualCdOffset, length: Int(cdSize)) else { return nil }

        // Pre-scan non-UTF-8-flagged non-ASCII names so we resolve one consistent legacy code page for the archive.
        var plainDirectory = recordLen == 22 && baseOffset == 0 && diskNumber == 0 && cdStartDisk == 0
        var nonUTF8RawNames: [Data] = []
        var scanCursor = 0
        for _ in 0..<totalEntries {
            if taskHandle?.isCancelled == true { return nil }
            guard scanCursor + 46 <= cdData.count, readUInt32LE(cdData, scanCursor) == 0x02014B50 else { return nil }
            let gpFlag = readUInt16LE(cdData, scanCursor + 8)
            let nameLen = Int(readUInt16LE(cdData, scanCursor + 28))
            let extraLen = Int(readUInt16LE(cdData, scanCursor + 30))
            let commentLen = Int(readUInt16LE(cdData, scanCursor + 32))
            let end = scanCursor + 46 + nameLen + extraLen + commentLen
            guard nameLen > 0, end <= cdData.count else { return nil }
            if (gpFlag & 0x0800) == 0 {
                let slice = cdData[(scanCursor + 46)..<(scanCursor + 46 + nameLen)]
                if slice.contains(where: { $0 >= 0x80 }) {
                    // Entries carrying an Info-ZIP 0x7075 Unicode Path extra field do not need legacy encoding inference.
                    var hasUnicodeExtra = false
                    var exPos = scanCursor + 46 + nameLen
                    let exEnd = exPos + extraLen
                    while exPos + 4 <= exEnd {
                        let hid = readUInt16LE(cdData, exPos)
                        let hsz = Int(readUInt16LE(cdData, exPos + 2))
                        guard exPos + 4 + hsz <= exEnd else { break }
                        if hid == 0x7075 && hsz > 5 && cdData[exPos + 4] == 1 {
                            hasUnicodeExtra = true
                            break
                        }
                        exPos += 4 + hsz
                    }
                    if !hasUnicodeExtra {
                        nonUTF8RawNames.append(Data(slice))
                    }
                }
            }
            scanCursor = end
        }
        let legacyEncoding: String.Encoding? = nonUTF8RawNames.isEmpty
            ? nil
            : LegacyCodePageDecoder.resolveEncoding(for: nonUTF8RawNames, requested: codePage)

        var entries: [ZipEntryRecord] = []
        entries.reserveCapacity(Int(totalEntries))
        var cursor = 0

        for _ in 0..<totalEntries {
            if taskHandle?.isCancelled == true { return nil }
            guard cursor + 46 <= cdData.count else { return nil }
            guard readUInt32LE(cdData, cursor) == 0x02014B50 else { return nil }

            let versionMadeBy = readUInt16LE(cdData, cursor + 4)
            let creatorOS = UInt8(versionMadeBy >> 8)
            let gpFlag = readUInt16LE(cdData, cursor + 8)
            let method = readUInt16LE(cdData, cursor + 10)
            let modTime = readUInt16LE(cdData, cursor + 12)
            let modDate = readUInt16LE(cdData, cursor + 14)
            let crc = readUInt32LE(cdData, cursor + 16)
            var compSize = UInt64(readUInt32LE(cdData, cursor + 20))
            var uncompSize = UInt64(readUInt32LE(cdData, cursor + 24))
            let nameLen = Int(readUInt16LE(cdData, cursor + 28))
            let extraLen = Int(readUInt16LE(cdData, cursor + 30))
            let commentLen = Int(readUInt16LE(cdData, cursor + 32))
            let diskStart = readUInt16LE(cdData, cursor + 34)
            let externalAttr = readUInt32LE(cdData, cursor + 38)
            var localOffset = UInt64(readUInt32LE(cdData, cursor + 42))

            let recordEnd = cursor + 46 + nameLen + extraLen + commentLen
            guard nameLen > 0, recordEnd <= cdData.count else { return nil }

            // Only accept known safe flags: encrypted(0), deflate tuning(1,2), data descriptor(3), utf8(11)
            let allowedFlags: UInt16 = 0x0001 | 0x0006 | 0x0008 | 0x0800
            if (gpFlag & ~allowedFlags) != 0 || (diskStart != 0 && diskStart != 0xFFFF) {
                return nil
            }

            let nameSlice = cdData[(cursor + 46)..<(cursor + 46 + nameLen)]
            let legacyName = gpFlag & 0x0800 == 0 && nameSlice.contains(where: { $0 >= 0x80 })
            let isUTF8Flag = (gpFlag & 0x0800) != 0

            var unixPerms: UInt16?
            var isDirFromAttr = (externalAttr & 0x10) != 0 // DOS directory bit
            if creatorOS == 3 || creatorOS == 19 {
                let mode = UInt16((externalAttr >> 16) & 0xFFFF)
                let fileType = mode & 0xF000
                if fileType == 0xA000 { return nil } // Symlink -> let 7zz + SmartExtract reject/validate
                if fileType != 0 && fileType != 0x8000 && fileType != 0x4000 { return nil }
                if fileType == 0x4000 { isDirFromAttr = true }
                if (mode & 0o777) != 0 { unixPerms = mode & 0o777 }
            }

            let extraStart = cursor + 46 + nameLen
            let extraEnd = extraStart + extraLen
            var exCursor = extraStart
            var aesVersion: UInt16?
            var aesStrength: UInt8?
            var aesActualMethod: UInt16?
            var extendedMTime: Date?
            var seenInfoZipUnicodePath = false
            var unicodePathName: String?
            var ntfsTime: Date?
            var seenNTFS = false
            var seenUT = false
            if legacyName || commentLen != 0 || gpFlag & 1 != 0 || diskStart != 0 { plainDirectory = false }

            while exCursor < extraEnd {
                guard exCursor + 4 <= extraEnd else { return nil }
                let headerID = readUInt16LE(cdData, exCursor)
                let dataSize = Int(readUInt16LE(cdData, exCursor + 2))
                let fieldStart = exCursor + 4
                let fieldEnd = fieldStart + dataSize
                guard fieldEnd <= extraEnd else { return nil }

                if headerID == 0x000a && !seenNTFS && dataSize == 32 && readUInt16LE(cdData, fieldStart + 4) == 1 &&
                    readUInt16LE(cdData, fieldStart + 6) == 24 {
                    seenNTFS = true
                    let ticks = readUInt64LE(cdData, fieldStart + 8)
                    if ticks >= 1 && ticks <= 2_650_467_743_999_999_999 {
                        ntfsTime = Date(timeIntervalSince1970: Double(ticks) / 10_000_000 - 11_644_473_600)
                    } else {
                        plainDirectory = false
                    }
                } else if headerID != 0x5455 && !(headerID == 0x0001 && hasZip64Locator) {
                    plainDirectory = false
                }
                if headerID == 0x0001 {
                    var zPos = fieldStart
                    if uncompSize == 0xFFFFFFFF {
                        guard zPos + 8 <= fieldEnd else { return nil }
                        uncompSize = readUInt64LE(cdData, zPos)
                        zPos += 8
                    }
                    if compSize == 0xFFFFFFFF {
                        guard zPos + 8 <= fieldEnd else { return nil }
                        compSize = readUInt64LE(cdData, zPos)
                        zPos += 8
                    }
                    if localOffset == 0xFFFFFFFF {
                        guard zPos + 8 <= fieldEnd else { return nil }
                        localOffset = readUInt64LE(cdData, zPos)
                        zPos += 8
                    }
                    if diskStart == 0xFFFF {
                        guard zPos + 4 <= fieldEnd else { return nil }
                        guard readUInt32LE(cdData, zPos) == 0 else { return nil }
                    }
                } else if headerID == 0x9901 {
                    guard dataSize == 7,
                          cdData[fieldStart + 2] == 0x41,
                          cdData[fieldStart + 3] == 0x45 else { return nil }
                    aesVersion = readUInt16LE(cdData, fieldStart)
                    aesStrength = cdData[fieldStart + 4]
                    aesActualMethod = readUInt16LE(cdData, fieldStart + 5)
                } else if headerID == 0x5455 {
                    if seenUT || dataSize < 1 { plainDirectory = false }
                    seenUT = true
                    if dataSize >= 1 {
                        let flags = cdData[fieldStart]
                        if (flags & 0x01) != 0 {
                            if dataSize >= 5 {
                                let rawUnix = readUInt32LE(cdData, fieldStart + 1)
                                // 7-Zip treats 0x5455 as unsigned 32-bit; defer bit-31 timestamps to 7-Zip.
                                if rawUnix >= 0x8000_0000 { plainDirectory = false }
                                let unixTime = Int32(bitPattern: rawUnix)
                                extendedMTime = Date(timeIntervalSince1970: TimeInterval(unixTime))
                            } else {
                                plainDirectory = false
                            }
                        }
                    }
                } else if headerID == 0x7075 {
                    // Info-ZIP Unicode Path Extra Field: [version(1)][nameCRC32(4)][utf8Name(...)]
                    if seenInfoZipUnicodePath { return nil }
                    seenInfoZipUnicodePath = true
                    if !isUTF8Flag {
                        guard dataSize > 5, cdData[fieldStart] == 1 else { return nil }
                        let expectedNameCRC = readUInt32LE(cdData, fieldStart + 1)
                        let actualNameCRC: UInt32 = nameSlice.withUnsafeBufferPointer { ptr in
                            UInt32(crc32(0, ptr.baseAddress, uInt(ptr.count)) & 0xFFFFFFFF)
                        }
                        guard actualNameCRC == expectedNameCRC,
                              let decoded = String(bytes: cdData[(fieldStart + 5)..<fieldEnd], encoding: .utf8),
                              !decoded.isEmpty else {
                            return nil
                        }
                        unicodePathName = decoded
                    }
                }
                exCursor = fieldEnd
            }

            let rawName: String
            let storeLegacyNameBytes: Bool
            if !isUTF8Flag, let unicodePathName {
                guard codePage == .auto || codePage == .utf8 else { return nil }
                rawName = unicodePathName
                storeLegacyNameBytes = true
            } else if !legacyName {
                guard let decoded = String(bytes: nameSlice, encoding: .utf8) else { return nil }
                rawName = decoded
                storeLegacyNameBytes = false
            } else {
                guard let enc = legacyEncoding,
                      let decoded = LegacyCodePageDecoder.decode(Data(nameSlice), encoding: enc) else {
                    return nil
                }
                rawName = decoded
                storeLegacyNameBytes = true
            }

            cursor = recordEnd

            let isDirectory = rawName.hasSuffix("/") || rawName.hasSuffix("\\") || isDirFromAttr
            if isDirectory {
                guard uncompSize == 0 else { return nil }
            } else {
                let actualMethod: UInt16
                let overhead: UInt64
                if method == 99 {
                    guard (gpFlag & 0x0001) != 0,
                          let ver = aesVersion, (ver == 1 || ver == 2),
                          let str = aesStrength, (1...3).contains(str),
                          let actual = aesActualMethod, (actual == 0 || actual == 8) else {
                        return nil
                    }
                    actualMethod = actual
                    let saltLen: UInt64 = str == 1 ? 8 : (str == 2 ? 12 : 16)
                    overhead = saltLen + 2 + 10
                } else {
                    guard aesVersion == nil, method == 0 || method == 8 else { return nil }
                    actualMethod = method
                    overhead = (gpFlag & 0x0001) != 0 ? 12 : 0
                }
                // Enforce Store & Deflate size invariants during preflight (blocks oversized packed writes!)
                guard compSize >= overhead else { return nil }
                let payloadBytes = compSize - overhead
                if actualMethod == 0 {
                    guard payloadBytes == uncompSize else { return nil }
                } else {
                    guard payloadBytes >= 2 else { return nil }
                }
            }

            // Use strict UTF-8 byte-level path parser (shared with SmartExtractService)
            guard let components = SmartExtractService.safeUTF8PathComponents(of: rawName) else {
                return nil
            }
            if components.isEmpty { plainDirectory = false; continue }
            let joined = components.joined(separator: "/")
            let canonical = rawName.utf8.elementsEqual(joined.utf8)
            let normalized = canonical ? rawName : joined
            if !(canonical || (isDirectory && rawName == joined + "/")) || rawName.utf8.contains(where: { $0 < 32 }) ||
                localOffset >= actualCdOffset || compSize > actualCdOffset - localOffset {
                plainDirectory = false
            }
            entries.append(ZipEntryRecord(
                rawName: rawName,
                legacyNameBytes: storeLegacyNameBytes ? Array(nameSlice) : nil,
                listingAttributes: Self.listingAttributes(creatorOS, externalAttr, isDirectory),
                listingTime: ntfsTime,
                pathComponents: components,
                normalizedPath: normalized,
                isDirectory: isDirectory,
                compressionMethod: method,
                generalPurposeFlag: gpFlag,
                modTime: modTime,
                modDate: modDate,
                crc32: crc,
                compressedSize: compSize,
                uncompressedSize: uncompSize,
                localHeaderOffset: localOffset,
                unixPermissions: unixPerms,
                extendedMTime: extendedMTime,
                aesVersion: aesVersion,
                aesStrength: aesStrength,
                aesActualMethod: aesActualMethod
            ))
        }

        // Require exact consumption of Central Directory bytes
        guard cursor == cdData.count else { return nil }
        var positions: [String: Int] = [:]
        positions.reserveCapacity(entries.count)
        var containsFirstHeader = false
        var includedWithoutMacJunk = 0
        for (position, entry) in entries.enumerated() {
            positions[entry.rawName] = positions[entry.rawName] == nil ? position : -1
            containsFirstHeader = containsFirstHeader || entry.localHeaderOffset == 0
            if !SmartExtractService.isMacJunk(components: entry.pathComponents) { includedWithoutMacJunk += 1 }
        }
        return ParsedZipIndex(baseOffset: baseOffset, cdOffset: actualCdOffset, fileSize: fileSize,
                              entries: entries, entryPositions: positions,
                              startsAtFirstHeader: baseOffset == 0 && containsFirstHeader,
                              plainDirectory: plainDirectory && entries.count == totalEntries,
                              isZip64: hasZip64Locator,
                              includedWithoutMacJunk: includedWithoutMacJunk)
    }

    // Consecutive files often share a two-second ZIP timestamp. Cache only the
    // most recent conversion within a single listing or preflight.
    private final class DOSDateCache {
        private var stamp: UInt32?
        private var date: Date?

        func value(for entry: ZipEntryRecord) -> Date? {
            let key = UInt32(entry.modDate) << 16 | UInt32(entry.modTime)
            if stamp != key {
                date = FastZipExtractor.dosDateTime(date: entry.modDate, time: entry.modTime)
                stamp = key
            }
            return date
        }
    }

    private func preflightLocalHeader(
        fd: Int32, index: ParsedZipIndex, entry: ZipEntryRecord, dates: DOSDateCache = DOSDateCache()
    ) -> ValidatedEntry? {
        guard let lfhOffset = checkedAdd(index.baseOffset, entry.localHeaderOffset),
              let lfhEnd = checkedAdd(lfhOffset, 30),
              lfhEnd <= index.cdOffset,
              lfhEnd <= UInt64(Int64.max) else {
            return nil
        }
        guard let lfh = readExact(fd: fd, offset: lfhOffset, length: 30),
              readUInt32LE(lfh, 0) == 0x04034B50 else {
            return nil
        }
        let localFlags = readUInt16LE(lfh, 6)
        let localMethod = readUInt16LE(lfh, 8)
        guard localFlags == entry.generalPurposeFlag, localMethod == entry.compressionMethod else {
            return nil
        }

        let localNameLen = Int(readUInt16LE(lfh, 26))
        let localExtraLen = Int(readUInt16LE(lfh, 28))
        guard localNameLen > 0,
              let fieldsLen = checkedAdd(UInt64(localNameLen), UInt64(localExtraLen)),
              let dataOffset = checkedAdd(lfhEnd, fieldsLen),
              dataOffset <= index.cdOffset,
              let dataEnd = checkedAdd(dataOffset, entry.compressedSize),
              dataEnd <= index.cdOffset,
              dataEnd <= UInt64(Int64.max) else {
            return nil
        }

        guard let fields = readExact(fd: fd, offset: lfhEnd, length: Int(fieldsLen)) else { return nil }
        let localName = fields[0..<localNameLen]
        guard entry.legacyNameBytes.map({ localName.elementsEqual($0) }) ?? localName.elementsEqual(entry.rawName.utf8) else {
            return nil
        }

        // Parse local extra fields for consistency (ZIP64, WinZip AES, Extended Timestamp)
        let extraStart = localNameLen
        let extraEnd = localNameLen + localExtraLen
        var exCursor = extraStart
        var localAesVer: UInt16?
        var localAesStr: UInt8?
        var localAesActual: UInt16?
        var localZ64Uncomp: UInt64?
        var localZ64Comp: UInt64?
        var localMTime: Date?

        while exCursor < extraEnd {
            guard exCursor + 4 <= extraEnd else { return nil }
            let headerID = readUInt16LE(fields, exCursor)
            let dataSize = Int(readUInt16LE(fields, exCursor + 2))
            let fStart = exCursor + 4
            let fEnd = fStart + dataSize
            guard fEnd <= extraEnd else { return nil }
            if headerID == 0x9901 {
                guard dataSize == 7, fields[fStart + 2] == 0x41, fields[fStart + 3] == 0x45 else { return nil }
                localAesVer = readUInt16LE(fields, fStart)
                localAesStr = fields[fStart + 4]
                localAesActual = readUInt16LE(fields, fStart + 5)
            } else if headerID == 0x0001 && dataSize >= 16 {
                localZ64Uncomp = readUInt64LE(fields, fStart)
                localZ64Comp = readUInt64LE(fields, fStart + 8)
            } else if headerID == 0x5455 && dataSize >= 5, (fields[fStart] & 0x01) != 0 {
                let unixTime = Int32(bitPattern: readUInt32LE(fields, fStart + 1))
                localMTime = Date(timeIntervalSince1970: TimeInterval(unixTime))
            } else if headerID == 0x7075, (entry.generalPurposeFlag & 0x0800) == 0 {
                guard dataSize > 5, fields[fStart] == 1 else { return nil }
                let expectedCRC = readUInt32LE(fields, fStart + 1)
                let actualCRC: UInt32 = localName.withUnsafeBufferPointer { ptr in
                    UInt32(crc32(0, ptr.baseAddress, uInt(ptr.count)) & 0xFFFFFFFF)
                }
                guard actualCRC == expectedCRC,
                      fields[(fStart + 5)..<fEnd].elementsEqual(entry.rawName.utf8) else {
                    return nil
                }
            }
            exCursor = fEnd
        }

        guard localAesVer == entry.aesVersion,
              localAesStr == entry.aesStrength,
              localAesActual == entry.aesActualMethod else {
            return nil
        }

        if (entry.generalPurposeFlag & 0x0008) == 0 {
            let localCrc = readUInt32LE(lfh, 14)
            let localComp32 = UInt64(readUInt32LE(lfh, 18))
            let localUncomp32 = UInt64(readUInt32LE(lfh, 22))
            let localComp = localComp32 == 0xFFFFFFFF ? (localZ64Comp ?? localComp32) : localComp32
            let localUncomp = localUncomp32 == 0xFFFFFFFF ? (localZ64Uncomp ?? localUncomp32) : localUncomp32
            guard localCrc == entry.crc32,
                  localComp == entry.compressedSize,
                  localUncomp == entry.uncompressedSize else {
                return nil
            }
        }

        let effectiveMTime = entry.extendedMTime ?? localMTime ?? dates.value(for: entry)
        return ValidatedEntry(
            record: entry,
            dataOffset: dataOffset,
            localHeaderOffset: lfhOffset,
            dataEndOffset: dataEnd,
            effectiveMTime: effectiveMTime
        )
    }

    private func preflightExtractionPlan(
        fd: Int32,
        index: ParsedZipIndex,
        skipMacJunk: Bool,
        taskHandle: ArchiveTaskHandle?
    ) -> (files: [ValidatedEntry], dirs: [String: Date?], totalBytes: UInt64)? {
        var files: [ValidatedEntry] = []
        files.reserveCapacity(index.entries.count)
        var dirs: [String: Date?] = [:]
        var lowerFilePaths = Set<String>()
        var lowerDirPaths = Set<String>()
        var ranges: [(start: UInt64, end: UInt64)] = []
        ranges.reserveCapacity(index.entries.count)
        var totalBytes: UInt64 = 0

        let dates = DOSDateCache()
        for entry in index.entries {
            if taskHandle?.isCancelled == true { return nil }
            if skipMacJunk && SmartExtractService.isMacJunk(components: entry.pathComponents) { continue }
            guard let validated = preflightLocalHeader(fd: fd, index: index, entry: entry, dates: dates) else {
                return nil
            }
            ranges.append((validated.localHeaderOffset, validated.dataEndOffset))

            let lowerPath = entry.normalizedPath.lowercased()
            if entry.isDirectory {
                if lowerFilePaths.contains(lowerPath) { return nil }
                lowerDirPaths.insert(lowerPath)
                if entry.pathComponents.count > 1 {
                    var accum = ""
                    for (idx, comp) in entry.pathComponents.dropLast().enumerated() {
                        accum = idx == 0 ? comp : "\(accum)/\(comp)"
                        let lowerDir = accum.lowercased()
                        if lowerFilePaths.contains(lowerDir) { return nil }
                        lowerDirPaths.insert(lowerDir)
                    }
                }
                dirs[entry.normalizedPath] = validated.effectiveMTime
            } else {
                if !lowerFilePaths.insert(lowerPath).inserted { return nil }
                if lowerDirPaths.contains(lowerPath) { return nil }
                // Register all implicit parent dirs for collision checking
                if entry.pathComponents.count > 1 {
                    var accum = ""
                    for (idx, comp) in entry.pathComponents.dropLast().enumerated() {
                        accum = idx == 0 ? comp : "\(accum)/\(comp)"
                        let lowerDir = accum.lowercased()
                        if lowerFilePaths.contains(lowerDir) { return nil }
                        lowerDirPaths.insert(lowerDir)
                    }
                }
                let (nextTotal, ovf) = totalBytes.addingReportingOverflow(entry.uncompressedSize)
                totalBytes = ovf ? UInt64.max : nextTotal
                files.append(validated)
            }
        }

        // Reject overlapping entry byte ranges (prevents zip-bomb aliasing tricks)
        ranges.sort { $0.start < $1.start }
        var prevEnd = index.baseOffset
        for r in ranges {
            guard r.start >= prevEnd else { return nil }
            prevEnd = r.end
        }

        // Final cross-check: no file path may collide with any directory path
        for f in files {
            if lowerDirPaths.contains(f.record.normalizedPath.lowercased()) { return nil }
        }

        return (files, dirs, totalBytes)
    }

    // MARK: - Single Entry Extraction / Verification

    private func extractSingleEntry(
        fd: Int32,
        validated: ValidatedEntry,
        password: String?,
        destinationURL: URL?,
        taskHandle: ArchiveTaskHandle?,
        applyArchiveMetadata: Bool = true,
        scratch: WorkerScratch? = nil,
        onCreatedFile: ((URL) -> Void)? = nil,
        onBytesDecoded: ((UInt64) -> Void)?
    ) throws {
        try SmartExtractService.checkCancellation(taskHandle)
        let entry = validated.record
        let dataOffset = validated.dataOffset

        // Exclusive file creation with O_EXCL | O_NOFOLLOW (never overwrites or follows symlinks!)
        var outFD: Int32 = -1
        if let destinationURL {
            outFD = open(destinationURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
            guard outFD >= 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            onCreatedFile?(destinationURL)
        }
        var succeeded = false
        defer {
            if outFD >= 0 { close(outFD) }
            if !succeeded, let destinationURL {
                try? FileManager.default.removeItem(at: destinationURL)
            }
        }

        let effectiveScratch: WorkerScratch
        if let scratch {
            effectiveScratch = scratch
        } else {
            let hintSize = max(entry.compressedSize, entry.uncompressedSize)
            let bufSize = min(Self.ioBufferSize, max(16_384, Int(min(hintSize, UInt64(Self.ioBufferSize)))))
            effectiveScratch = WorkerScratch(bufferSize: bufSize)
        }

        if entry.isAES {
            effectiveScratch.usedEncrypted = true
            try extractAESEntry(
                fd: fd,
                dataOffset: dataOffset,
                entry: entry,
                password: password ?? "",
                outFD: outFD,
                taskHandle: taskHandle,
                scratch: effectiveScratch,
                onBytesDecoded: onBytesDecoded
            )
        } else if entry.isEncrypted {
            effectiveScratch.usedEncrypted = true
            try extractZipCryptoEntry(
                fd: fd,
                dataOffset: dataOffset,
                entry: entry,
                password: password ?? "",
                outFD: outFD,
                taskHandle: taskHandle,
                scratch: effectiveScratch,
                onBytesDecoded: onBytesDecoded
            )
        } else {
            try extractPlainEntry(
                fd: fd,
                dataOffset: dataOffset,
                entry: entry,
                outFD: outFD,
                taskHandle: taskHandle,
                scratch: effectiveScratch,
                onBytesDecoded: onBytesDecoded
            )
        }

        if applyArchiveMetadata && outFD >= 0 {
            applyMetadata(for: validated, to: outFD)
        }
        if outFD >= 0 {
            close(outFD)
            outFD = -1
        }
        succeeded = true
    }

    // MARK: - Plain (Unencrypted) Store / Deflate

    private func extractPlainEntry(
        fd: Int32,
        dataOffset: UInt64,
        entry: ZipEntryRecord,
        outFD: Int32,
        taskHandle: ArchiveTaskHandle?,
        scratch: WorkerScratch,
        onBytesDecoded: ((UInt64) -> Void)?
    ) throws {
        var crcVal: uLong = crc32(0, nil, 0)
        var writtenTotal: UInt64 = 0
        let chunkSize = scratch.inBuf.count

        if entry.compressionMethod == 0 {
            var remaining = entry.uncompressedSize
            var offset = dataOffset
            while remaining > 0 {
                try SmartExtractService.checkCancellation(taskHandle)
                let toRead = Int(min(remaining, UInt64(chunkSize)))
                guard readInto(fd: fd, offset: offset, buffer: &scratch.inBuf, count: toRead) else {
                    throw ArchiveEngineError.unsupportedOperation(L10n.s("ZIP 记录在文件结束处被截断。"))
                }
                crcVal = scratch.inBuf.withUnsafeBufferPointer { ptr in
                    crc32(crcVal, ptr.baseAddress, uInt(toRead))
                }
                if outFD >= 0 { try writeAll(fd: outFD, buffer: scratch.inBuf, count: toRead) }
                offset &+= UInt64(toRead)
                remaining -= UInt64(toRead)
                writtenTotal &+= UInt64(toRead)
                onBytesDecoded?(UInt64(toRead))
            }
        } else {
            let inflater = try scratch.reusableInflater(maxOutputBytes: entry.uncompressedSize, wrongPasswordOnError: false)
            var remaining = entry.compressedSize
            var offset = dataOffset
            while remaining > 0 {
                try SmartExtractService.checkCancellation(taskHandle)
                let toRead = Int(min(remaining, UInt64(chunkSize)))
                guard readInto(fd: fd, offset: offset, buffer: &scratch.inBuf, count: toRead) else {
                    throw ArchiveEngineError.unsupportedOperation(L10n.s("ZIP 记录在文件结束处被截断。"))
                }
                try inflater.feed(scratch.inBuf, count: toRead, taskHandle: taskHandle) { outPtr, outCount in
                    crcVal = crc32(crcVal, outPtr, uInt(outCount))
                    if outFD >= 0 { try writeAllPtr(fd: outFD, ptr: outPtr, count: outCount) }
                    writtenTotal &+= UInt64(outCount)
                    onBytesDecoded?(UInt64(outCount))
                }
                offset &+= UInt64(toRead)
                remaining -= UInt64(toRead)
            }
            guard inflater.reachedStreamEnd else {
                throw ArchiveEngineError.unsupportedOperation(L10n.s("解压数据流不完整。"))
            }
        }

        guard writtenTotal == entry.uncompressedSize, UInt32(crcVal & 0xFFFFFFFF) == entry.crc32 else {
            throw ArchiveEngineError.unsupportedOperation(L10n.f("「%@」CRC 校验失败。", entry.normalizedPath))
        }
    }

    // MARK: - ZipCrypto (PKWARE Traditional Encryption)

    private func extractZipCryptoEntry(
        fd: Int32,
        dataOffset: UInt64,
        entry: ZipEntryRecord,
        password: String,
        outFD: Int32,
        taskHandle: ArchiveTaskHandle?,
        verifyHeaderOnly: Bool = false,
        scratch: WorkerScratch? = nil,
        onBytesDecoded: ((UInt64) -> Void)?
    ) throws {
        guard entry.compressedSize >= 12 else { throw ArchiveEngineError.wrongPassword }
        var crypto = ZipCryptoState(password: password)

        let activeScratch = scratch ?? WorkerScratch(bufferSize: verifyHeaderOnly ? 4_096 : Self.ioBufferSize)
        activeScratch.usedEncrypted = true
        guard readInto(fd: fd, offset: dataOffset, buffer: &activeScratch.inBuf, count: 12) else {
            throw ArchiveEngineError.wrongPassword
        }
        crypto.decryptInPlace(&activeScratch.inBuf, count: 12)

        let expectedCheckByte: UInt8 = (entry.generalPurposeFlag & 0x0008) != 0
            ? UInt8((entry.modTime >> 8) & 0xFF)
            : UInt8((entry.crc32 >> 24) & 0xFF)
        guard activeScratch.inBuf[11] == expectedCheckByte else {
            throw ArchiveEngineError.wrongPassword
        }

        if verifyHeaderOnly {
            // Stored data has no structure to check. Extraction will verify its full CRC.
            if entry.compressionMethod == 8 {
                let count = Int(min(entry.compressedSize - 12, UInt64(min(4_096, activeScratch.inBuf.count))))
                guard count > 0, readInto(fd: fd, offset: dataOffset &+ 12, buffer: &activeScratch.inBuf, count: count) else {
                    throw ArchiveEngineError.wrongPassword
                }
                crypto.decryptInPlace(&activeScratch.inBuf, count: count)
                let inflater = try activeScratch.reusableInflater(maxOutputBytes: entry.uncompressedSize, wrongPasswordOnError: true)
                try inflater.feed(activeScratch.inBuf, count: count, taskHandle: taskHandle, stopAfterOutput: true) { _, _ in }
            }
            return
        }

        var crcVal: uLong = crc32(0, nil, 0)
        var writtenTotal: UInt64 = 0
        var remaining = entry.compressedSize - 12
        var offset = dataOffset &+ 12
        let chunkSize = activeScratch.inBuf.count

        if entry.compressionMethod == 0 {
            guard remaining == entry.uncompressedSize else { throw ArchiveEngineError.wrongPassword }
            while remaining > 0 {
                try SmartExtractService.checkCancellation(taskHandle)
                let toRead = Int(min(remaining, UInt64(chunkSize)))
                guard readInto(fd: fd, offset: offset, buffer: &activeScratch.inBuf, count: toRead) else {
                    throw ArchiveEngineError.wrongPassword
                }
                crypto.decryptInPlace(&activeScratch.inBuf, count: toRead)
                crcVal = activeScratch.inBuf.withUnsafeBufferPointer { crc32(crcVal, $0.baseAddress, uInt(toRead)) }
                if outFD >= 0 { try writeAll(fd: outFD, buffer: activeScratch.inBuf, count: toRead) }
                offset &+= UInt64(toRead)
                remaining -= UInt64(toRead)
                writtenTotal &+= UInt64(toRead)
                onBytesDecoded?(UInt64(toRead))
            }
        } else {
            let inflater = try activeScratch.reusableInflater(maxOutputBytes: entry.uncompressedSize, wrongPasswordOnError: true)
            while remaining > 0 {
                try SmartExtractService.checkCancellation(taskHandle)
                let toRead = Int(min(remaining, UInt64(chunkSize)))
                guard readInto(fd: fd, offset: offset, buffer: &activeScratch.inBuf, count: toRead) else {
                    throw ArchiveEngineError.wrongPassword
                }
                crypto.decryptInPlace(&activeScratch.inBuf, count: toRead)
                try inflater.feed(activeScratch.inBuf, count: toRead, taskHandle: taskHandle) { outPtr, outCount in
                    crcVal = crc32(crcVal, outPtr, uInt(outCount))
                    if outFD >= 0 { try writeAllPtr(fd: outFD, ptr: outPtr, count: outCount) }
                    writtenTotal &+= UInt64(outCount)
                    onBytesDecoded?(UInt64(outCount))
                }
                offset &+= UInt64(toRead)
                remaining -= UInt64(toRead)
            }
            guard inflater.reachedStreamEnd else {
                throw ArchiveEngineError.wrongPassword
            }
        }

        guard writtenTotal == entry.uncompressedSize, UInt32(crcVal & 0xFFFFFFFF) == entry.crc32 else {
            throw ArchiveEngineError.wrongPassword
        }
    }

    // MARK: - WinZip AES-128 / AES-192 / AES-256 (AE-1 & AE-2)

    private func extractAESEntry(
        fd: Int32,
        dataOffset: UInt64,
        entry: ZipEntryRecord,
        password: String,
        outFD: Int32,
        taskHandle: ArchiveTaskHandle?,
        verifyHeaderOnly: Bool = false,
        scratch: WorkerScratch? = nil,
        onBytesDecoded: ((UInt64) -> Void)?
    ) throws {
        guard let strength = entry.aesStrength,
              let aesVersion = entry.aesVersion,
              let actualMethod = entry.aesActualMethod else {
            throw ArchiveEngineError.wrongPassword
        }
        let saltLen: Int
        let keyLen: Int
        switch strength {
        case 1: saltLen = 8; keyLen = 16
        case 2: saltLen = 12; keyLen = 24
        case 3: saltLen = 16; keyLen = 32
        default: throw ArchiveEngineError.wrongPassword
        }
        let overhead = UInt64(saltLen + 2 + 10)
        guard entry.compressedSize >= overhead else { throw ArchiveEngineError.wrongPassword }
        let payloadLen = entry.compressedSize - overhead
        if actualMethod == 0 {
            guard payloadLen == entry.uncompressedSize else { throw ArchiveEngineError.wrongPassword }
        }

        guard let header = readExact(fd: fd, offset: dataOffset, length: saltLen + 2) else {
            throw ArchiveEngineError.wrongPassword
        }
        let salt = Array(header[0..<saltLen])
        let storedVerify0 = header[saltLen]
        let storedVerify1 = header[saltLen + 1]

        // PBKDF2-HMAC-SHA1 (1000 iterations) -> [encKey | macKey | pwVerify(2)]
        var pwBytes = Array(password.utf8)
        let derivedLen = keyLen * 2 + 2
        var derived = [UInt8](repeating: 0, count: derivedLen)
        defer {
            pwBytes.withUnsafeMutableBytes { ptr in
                if let base = ptr.baseAddress, ptr.count > 0 { _ = memset_s(base, ptr.count, 0, ptr.count) }
            }
            derived.withUnsafeMutableBytes { ptr in
                if let base = ptr.baseAddress, ptr.count > 0 { _ = memset_s(base, ptr.count, 0, ptr.count) }
            }
        }

        let pbkdfStatus: Int32 = pwBytes.withUnsafeBufferPointer { pwPtr in
            salt.withUnsafeBufferPointer { saltPtr in
                derived.withUnsafeMutableBufferPointer { outPtr in
                    let outBase = outPtr.baseAddress
                    let saltBase = saltPtr.baseAddress
                    let callPBKDF: (UnsafePointer<CChar>?) -> Int32 = { pwBase in
                        CCKeyDerivationPBKDF(
                            CCPBKDFAlgorithm(kCCPBKDF2),
                            pwBase,
                            pwBytes.count,
                            saltBase,
                            salt.count,
                            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                            1000,
                            outBase,
                            derivedLen
                        )
                    }
                    guard let base = pwPtr.baseAddress else { return callPBKDF(nil) }
                    return base.withMemoryRebound(to: CChar.self, capacity: pwBytes.count) { callPBKDF($0) }
                }
            }
        }
        guard pbkdfStatus == kCCSuccess else { throw ArchiveEngineError.wrongPassword }
        let verifyDiff = (derived[keyLen * 2] ^ storedVerify0) | (derived[keyLen * 2 + 1] ^ storedVerify1)
        guard verifyDiff == 0 else {
            throw ArchiveEngineError.wrongPassword
        }
        if verifyHeaderOnly { return }

        // Initialize AES-ECB cryptor for batched WinZip little-endian CTR keystream generation
        var cryptorRef: CCCryptorRef?
        let createStatus = derived.withUnsafeBufferPointer { keyPtr in
            CCCryptorCreateWithMode(
                CCOperation(kCCEncrypt),
                CCMode(kCCModeECB),
                CCAlgorithm(kCCAlgorithmAES),
                CCPadding(ccNoPadding),
                nil,
                keyPtr.baseAddress,
                keyLen,
                nil,
                0,
                0,
                0,
                &cryptorRef
            )
        }
        guard createStatus == kCCSuccess, let cryptor = cryptorRef else {
            throw ArchiveEngineError.unsupportedOperation("AES initialization failed.")
        }
        defer { CCCryptorRelease(cryptor) }

        var hmacCtx = CCHmacContext()
        defer {
            withUnsafeMutableBytes(of: &hmacCtx) { ptr in
                if let base = ptr.baseAddress, ptr.count > 0 { _ = memset_s(base, ptr.count, 0, ptr.count) }
            }
        }
        derived.withUnsafeBufferPointer { ptr in
            CCHmacInit(&hmacCtx, CCHmacAlgorithm(kCCHmacAlgSHA1), ptr.baseAddress!.advanced(by: keyLen), keyLen)
        }

        let activeScratch = scratch ?? WorkerScratch(bufferSize: Self.ioBufferSize)
        activeScratch.usedEncrypted = true
        let chunkSize = (activeScratch.inBuf.count / 16) * 16
        activeScratch.ensureAESBuffers(byteCount: chunkSize)

        // WinZip AES-CTR 128-bit little-endian counter starting at 1
        var counterLo: UInt64 = 1
        var counterHi: UInt64 = 0

        var remaining = payloadLen
        var offset = dataOffset &+ UInt64(saltLen + 2)

        var crcVal: uLong = crc32(0, nil, 0)
        var writtenTotal: UInt64 = 0
        let inflater: StreamingInflater? = actualMethod == 8
            ? try activeScratch.reusableInflater(maxOutputBytes: entry.uncompressedSize, wrongPasswordOnError: true)
            : nil

        while remaining > 0 {
            try SmartExtractService.checkCancellation(taskHandle)
            let toRead = Int(min(remaining, UInt64(chunkSize)))
            guard readInto(fd: fd, offset: offset, buffer: &activeScratch.inBuf, count: toRead) else {
                throw ArchiveEngineError.wrongPassword
            }

            // Update HMAC-SHA1 over raw ciphertext BEFORE decrypting
            activeScratch.inBuf.withUnsafeBufferPointer { ptr in
                CCHmacUpdate(&hmacCtx, ptr.baseAddress, toRead)
            }

            let blockCount = (toRead + 15) / 16
            let keystreamBytes = blockCount * 16
            activeScratch.counterBlocks.withUnsafeMutableBufferPointer { ctrPtr in
                pz_aes_ctr_fill_blocks(ctrPtr.baseAddress!, blockCount, &counterLo, &counterHi)
            }

            var moved: Int = 0
            let encStatus = activeScratch.counterBlocks.withUnsafeBufferPointer { inPtr in
                activeScratch.keystream.withUnsafeMutableBufferPointer { outPtr in
                    CCCryptorUpdate(cryptor, inPtr.baseAddress, keystreamBytes, outPtr.baseAddress, keystreamBytes, &moved)
                }
            }
            guard encStatus == kCCSuccess && moved == keystreamBytes else {
                throw ArchiveEngineError.unsupportedOperation("AES-CTR keystream failed.")
            }

            activeScratch.inBuf.withUnsafeMutableBufferPointer { dstPtr in
                activeScratch.keystream.withUnsafeBufferPointer { ksPtr in
                    pz_xor_inplace(dstPtr.baseAddress!, ksPtr.baseAddress!, toRead)
                }
            }

            if actualMethod == 0 {
                if aesVersion == 1 {
                    crcVal = activeScratch.inBuf.withUnsafeBufferPointer { crc32(crcVal, $0.baseAddress, uInt(toRead)) }
                }
                if outFD >= 0 { try writeAll(fd: outFD, buffer: activeScratch.inBuf, count: toRead) }
                writtenTotal &+= UInt64(toRead)
                onBytesDecoded?(UInt64(toRead))
            } else {
                try inflater!.feed(activeScratch.inBuf, count: toRead, taskHandle: taskHandle) { outPtr, outCount in
                    if aesVersion == 1 {
                        crcVal = crc32(crcVal, outPtr, uInt(outCount))
                    }
                    if outFD >= 0 { try writeAllPtr(fd: outFD, ptr: outPtr, count: outCount) }
                    writtenTotal &+= UInt64(outCount)
                    onBytesDecoded?(UInt64(outCount))
                }
            }

            offset &+= UInt64(toRead)
            remaining -= UInt64(toRead)
        }

        guard let storedTag = readExact(fd: fd, offset: offset, length: 10) else {
            throw ArchiveEngineError.wrongPassword
        }
        var computedMac = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        computedMac.withUnsafeMutableBufferPointer { ptr in
            CCHmacFinal(&hmacCtx, ptr.baseAddress)
        }
        var diff: UInt8 = 0
        for i in 0..<10 {
            diff |= computedMac[i] ^ storedTag[i]
        }
        guard diff == 0 else {
            throw ArchiveEngineError.wrongPassword
        }

        if let inflater, !inflater.reachedStreamEnd {
            throw ArchiveEngineError.wrongPassword
        }
        guard writtenTotal == entry.uncompressedSize else {
            throw ArchiveEngineError.wrongPassword
        }
        if aesVersion == 1 && UInt32(crcVal & 0xFFFFFFFF) != entry.crc32 {
            throw ArchiveEngineError.wrongPassword
        }
    }

    // MARK: - Helpers (Worker Scratch, Streaming Inflater, ZipCrypto, Positioned I/O, Metadata)

    private final class WorkerScratch {
        var inBuf: [UInt8]
        var counterBlocks: [UInt8] = []
        var keystream: [UInt8] = []
        var usedEncrypted = false
        private var inflater: StreamingInflater?

        init(bufferSize: Int = FastZipExtractor.ioBufferSize) {
            self.inBuf = [UInt8](repeating: 0, count: max(4_096, bufferSize))
        }

        deinit {
            if usedEncrypted {
                Self.wipe(&inBuf)
                inflater?.wipeBuffer()
            }
            Self.wipe(&keystream)
            inflater?.finish()
        }

        func reusableInflater(maxOutputBytes: UInt64, wrongPasswordOnError: Bool) throws -> StreamingInflater {
            if let inflater {
                try inflater.reset(maxOutputBytes: maxOutputBytes, wrongPasswordOnError: wrongPasswordOnError)
                return inflater
            }
            let created = try StreamingInflater(
                maxOutputBytes: maxOutputBytes,
                wrongPasswordOnError: wrongPasswordOnError,
                outputBufferSize: inBuf.count
            )
            self.inflater = created
            return created
        }

        func ensureAESBuffers(byteCount: Int) {
            if counterBlocks.count < byteCount {
                counterBlocks = [UInt8](repeating: 0, count: byteCount)
            }
            if keystream.count < byteCount {
                Self.wipe(&keystream)
                keystream = [UInt8](repeating: 0, count: byteCount)
            }
        }

        private static func wipe(_ buffer: inout [UInt8]) {
            buffer.withUnsafeMutableBytes { ptr in
                if let base = ptr.baseAddress, ptr.count > 0 {
                    _ = memset_s(base, ptr.count, 0, ptr.count)
                }
            }
        }
    }

    private final class StreamingInflater {
        private var stream = z_stream()
        private var outBuf: [UInt8]
        private var initialized = false
        private var maxOutputBytes: UInt64
        private var wrongPasswordOnError: Bool
        private var producedBytes: UInt64 = 0
        private(set) var reachedStreamEnd = false

        init(
            maxOutputBytes: UInt64,
            wrongPasswordOnError: Bool = false,
            outputBufferSize: Int = FastZipExtractor.ioBufferSize
        ) throws {
            self.maxOutputBytes = maxOutputBytes
            self.wrongPasswordOnError = wrongPasswordOnError
            self.outBuf = [UInt8](repeating: 0, count: max(4_096, outputBufferSize))
            let status = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
            guard status == Z_OK else {
                throw ArchiveEngineError.unsupportedOperation("zlib inflateInit2 failed (\(status)).")
            }
            initialized = true
        }

        deinit {
            finish()
        }

        func reset(maxOutputBytes: UInt64, wrongPasswordOnError: Bool) throws {
            self.maxOutputBytes = maxOutputBytes
            self.wrongPasswordOnError = wrongPasswordOnError
            self.producedBytes = 0
            self.reachedStreamEnd = false
            self.stream.next_in = nil
            self.stream.avail_in = 0
            if initialized {
                if inflateReset(&stream) == Z_OK {
                    return
                }
                inflateEnd(&stream)
                initialized = false
            }
            stream = z_stream()
            let status = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
            guard status == Z_OK else {
                throw ArchiveEngineError.unsupportedOperation("zlib inflateInit2 failed (\(status)).")
            }
            initialized = true
        }

        func wipeBuffer() {
            outBuf.withUnsafeMutableBytes { ptr in
                if let base = ptr.baseAddress, ptr.count > 0 {
                    _ = memset_s(base, ptr.count, 0, ptr.count)
                }
            }
        }

        func feed(
            _ input: [UInt8],
            count: Int,
            taskHandle: ArchiveTaskHandle?,
            stopAfterOutput: Bool = false,
            onOutput: (UnsafePointer<UInt8>, Int) throws -> Void
        ) throws {
            guard count > 0, !reachedStreamEnd else { return }
            try input.withUnsafeBufferPointer { inPtr in
                stream.next_in = UnsafeMutablePointer(mutating: inPtr.baseAddress)
                stream.avail_in = uInt(count)

                while !reachedStreamEnd {
                    try SmartExtractService.checkCancellation(taskHandle)
                    var availOutAfter: uInt = 0
                    let outCount: Int = try outBuf.withUnsafeMutableBufferPointer { outPtr in
                        stream.next_out = outPtr.baseAddress
                        stream.avail_out = uInt(outPtr.count)
                        let ret = inflate(&stream, Z_NO_FLUSH)
                        if ret == Z_STREAM_END {
                            reachedStreamEnd = true
                        } else if ret != Z_OK && ret != Z_BUF_ERROR {
                            if wrongPasswordOnError {
                                throw ArchiveEngineError.wrongPassword
                            }
                            throw ArchiveEngineError.unsupportedOperation("zlib inflate error (\(ret)).")
                        }
                        availOutAfter = stream.avail_out
                        return outPtr.count - Int(availOutAfter)
                    }
                    if outCount > 0 {
                        let (nextTotal, ovf) = producedBytes.addingReportingOverflow(UInt64(outCount))
                        if ovf || nextTotal > maxOutputBytes {
                            if wrongPasswordOnError {
                                throw ArchiveEngineError.wrongPassword
                            }
                            throw ArchiveEngineError.unsupportedOperation("Uncompressed stream exceeded declared ZIP size.")
                        }
                        producedBytes = nextTotal
                        try outBuf.withUnsafeBufferPointer { outPtr in
                            try onOutput(outPtr.baseAddress!, outCount)
                        }
                        if stopAfterOutput { break }
                    }
                    if stream.avail_in == 0 && availOutAfter > 0 {
                        break
                    }
                }
            }
        }

        func finish() {
            if initialized {
                inflateEnd(&stream)
                initialized = false
            }
        }
    }

    private struct ZipCryptoState {
        private var keys: (UInt32, UInt32, UInt32) = (0x12345678, 0x23456789, 0x34567890)

        init(password: String) {
            var pwBytes = Array(password.utf8)
            defer {
                pwBytes.withUnsafeMutableBytes { ptr in
                    if let base = ptr.baseAddress, ptr.count > 0 {
                        _ = memset_s(base, ptr.count, 0, ptr.count)
                    }
                }
            }
            pwBytes.withUnsafeBufferPointer { ptr in
                withUnsafeMutablePointer(to: &keys) { keyPtr in
                    keyPtr.withMemoryRebound(to: UInt32.self, capacity: 3) { k in
                        pz_zipcrypto_update_keys(ptr.baseAddress, ptr.count, k)
                    }
                }
            }
        }

        mutating func decryptInPlace(_ buffer: inout [UInt8], count: Int) {
            guard count > 0 else { return }
            buffer.withUnsafeMutableBufferPointer { ptr in
                withUnsafeMutablePointer(to: &keys) { keyPtr in
                    keyPtr.withMemoryRebound(to: UInt32.self, capacity: 3) { k in
                        pz_zipcrypto_decrypt_inplace(ptr.baseAddress, count, k)
                    }
                }
            }
        }
    }

    @inline(__always)
    private func checkedAdd(_ a: UInt64, _ b: UInt64) -> UInt64? {
        let (sum, ovf) = a.addingReportingOverflow(b)
        return ovf ? nil : sum
    }

    private func readExact(fd: Int32, offset: UInt64, length: Int) -> [UInt8]? {
        guard length >= 0, let end = checkedAdd(offset, UInt64(length)), end <= UInt64(Int64.max) else {
            return nil
        }
        var buf = [UInt8](repeating: 0, count: length)
        guard readInto(fd: fd, offset: offset, buffer: &buf, count: length) else { return nil }
        return buf
    }

    private func readInto(fd: Int32, offset: UInt64, buffer: inout [UInt8], count: Int) -> Bool {
        guard count > 0 else { return true }
        guard let end = checkedAdd(offset, UInt64(count)), end <= UInt64(Int64.max) else {
            return false
        }
        return buffer.withUnsafeMutableBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return false }
            var totalRead = 0
            while totalRead < count {
                let n = pread(fd, base.advanced(by: totalRead), count - totalRead, off_t(offset) + off_t(totalRead))
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                totalRead += n
            }
            return true
        }
    }

    private func writeAll(fd: Int32, buffer: [UInt8], count: Int) throws {
        try buffer.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            try writeAllPtr(fd: fd, ptr: base, count: count)
        }
    }

    private func writeAllPtr(fd: Int32, ptr: UnsafePointer<UInt8>, count: Int) throws {
        var written = 0
        while written < count {
            let n = Darwin.write(fd, ptr.advanced(by: written), count - written)
            if n < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            written += n
        }
    }

    private func applyMetadata(for validated: ValidatedEntry, to fd: Int32) {
        if let perms = validated.record.unixPermissions {
            let safePerms = (perms & 0o755) | 0o600
            _ = fchmod(fd, mode_t(safePerms))
        }
        if let mdate = validated.effectiveMTime {
            let interval = mdate.timeIntervalSince1970
            if interval.isFinite {
                let wholeSeconds = floor(interval)
                if wholeSeconds >= Double(Int.min) && wholeSeconds <= Double(Int.max) {
                    let nanos = min(999_999_999, max(0, Int((interval - wholeSeconds) * 1_000_000_000)))
                    var times = (
                        timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)),
                        timespec(tv_sec: Int(wholeSeconds), tv_nsec: nanos)
                    )
                    withUnsafePointer(to: &times) { ptr in
                        ptr.withMemoryRebound(to: timespec.self, capacity: 2) { tsPtr in
                            _ = futimens(fd, tsPtr)
                        }
                    }
                }
            }
        }
    }

    private static func dosDateTime(date: UInt16, time: UInt16) -> Date? {
        let year = Int((date >> 9) & 0x7F) + 1980
        let month = Int((date >> 5) & 0x0F)
        let day = Int(date & 0x1F)
        let hour = Int((time >> 11) & 0x1F)
        let minute = Int((time >> 5) & 0x3F)
        let second = Int((time & 0x1F) * 2)
        guard (1...12).contains(month), (1...31).contains(day),
              hour < 24, minute < 60, second < 60 else { return nil }
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        return comps.date
    }

    @inline(__always)
    private func readUInt16LE(_ data: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    @inline(__always)
    private func readUInt32LE(_ data: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    @inline(__always)
    private func readUInt64LE(_ data: [UInt8], _ offset: Int) -> UInt64 {
        UInt64(readUInt32LE(data, offset)) | (UInt64(readUInt32LE(data, offset + 4)) << 32)
    }
}
