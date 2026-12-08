import CryptoKit
import Foundation

public final class PreviewCacheManager: @unchecked Sendable {
    public static let shared = PreviewCacheManager()

    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("ParcelZipPreviewCache", isDirectory: true)
    private let sizeLimit: UInt64 = 512 * 1024 * 1024
    private let lock = NSLock()
    // Keep a password-derived cache key from becoming a reusable offline password check.
    private let passwordKey = SymmetricKey(size: .bits256)
    private var generation = UUID()
    private final class PendingEntry: @unchecked Sendable {
        let task: Task<URL, Error>
        var waiters: Int = 0
        init(task: Task<URL, Error>) { self.task = task }
    }

    private var pending: [String: PendingEntry] = [:]

    private func cacheDescriptor(
        for archiveURL: URL, entry: ArchiveEntry, password: String?, codePage: CodePageOption,
        explicitType: DetectedArchiveType?
    ) throws -> (key: String, filename: String, destination: URL) {
        let attributes = try FileManager.default.attributesOfItem(atPath: archiveURL.resolvingSymlinksInPath().path)
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate.bitPattern
        let bytes = (attributes[.size] as? NSNumber)?.uint64Value
        let credential = password.map {
            Self.hex(HMAC<SHA256>.authenticationCode(for: Data($0.utf8), using: passwordKey))
        }
        let components: [String?] = [
            archiveURL.standardizedFileURL.path, modified.map(String.init), bytes.map(String.init),
            entry.path, codePage.rawValue, explicitType?.rawValue, credential
        ]
        let key = Self.hex(SHA256.hash(data: try JSONEncoder().encode(components)))
        let ext = (entry.name as NSString).pathExtension
        let filename = ext.isEmpty || ext.utf8.count > 190 ? key : "\(key).\(ext)"
        let destination = directory.appendingPathComponent(filename)
        return (key, filename, destination)
    }

    /// Synchronous zero-latency lookup for files that are already extracted in the preview cache.
    public func existingCachedFileURL(
        for archiveURL: URL, entry: ArchiveEntry, password: String?, codePage: CodePageOption,
        explicitType: DetectedArchiveType?
    ) -> URL? {
        guard !entry.isDirectory, entry.size <= sizeLimit else { return nil }
        guard let descriptor = try? cacheDescriptor(
            for: archiveURL,
            entry: entry,
            password: password,
            codePage: codePage,
            explicitType: explicitType
        ) else { return nil }
        return lock.withLock {
            guard let size = try? Self.fileSize(at: descriptor.destination), size <= sizeLimit else {
                return nil
            }
            Self.touch(descriptor.destination)
            return descriptor.destination
        }
    }

    public func cachedFileURL(
        for archiveURL: URL, entry: ArchiveEntry, password: String?, codePage: CodePageOption,
        explicitType: DetectedArchiveType?
    ) async throws -> URL {
        guard !entry.isDirectory else {
            throw ArchiveEngineError.unsupportedOperation(L10n.s("无法预览压缩包中的目录。"))
        }
        if entry.size > sizeLimit {
            try lock.withLock { try evictOldFiles() }
            throw Self.previewTooLarge
        }
        let (key, filename, destination) = try cacheDescriptor(
            for: archiveURL,
            entry: entry,
            password: password,
            codePage: codePage,
            explicitType: explicitType
        )

        let pendingEntry: PendingEntry? = try lock.withLock {
            if let size = try Self.fileSize(at: destination) {
                if size <= sizeLimit {
                    Self.touch(destination)
                    try evictOldFiles(keeping: destination)
                    return nil
                }
                try? FileManager.default.removeItem(at: destination)
            }
            if let active = pending[key] {
                active.waiters += 1
                return active
            }

            let generation = self.generation
            let task = Task.detached { [self] in
                defer {
                    lock.withLock {
                        if self.generation == generation { pending[key] = nil }
                    }
                }
                let staging = try ArchiveProcess.makeTemporaryDirectory()
                defer { try? FileManager.default.removeItem(at: staging) }
                let temporaryFile = staging.appendingPathComponent(filename)
                _ = try await SevenZipEngine.shared.extractSingleFileToTemp(
                    from: archiveURL, entryPath: entry.path, destinationFile: temporaryFile, password: password,
                    codePage: codePage, explicitType: explicitType, maxBytes: sizeLimit
                )
                guard let size = try Self.fileSize(at: temporaryFile), size <= sizeLimit else {
                    throw Self.previewTooLarge
                }
                try lock.withLock {
                    guard self.generation == generation else { throw ArchiveEngineError.cancelled }
                    try evictOldFiles(reserving: size)
                    try publish(temporaryFile, to: destination)
                }
                return destination
            }
            let entryBox = PendingEntry(task: task)
            entryBox.waiters = 1
            pending[key] = entryBox
            return entryBox
        }
        if let pendingEntry {
            return try await withTaskCancellationHandler {
                defer {
                    lock.withLock {
                        pendingEntry.waiters = max(0, pendingEntry.waiters - 1)
                    }
                }
                return try await pendingEntry.task.value
            } onCancel: {
                lock.withLock {
                    pendingEntry.waiters = max(0, pendingEntry.waiters - 1)
                    if pendingEntry.waiters == 0 {
                        pendingEntry.task.cancel()
                    }
                }
            }
        }
        return destination
    }

    public func clearCache() {
        lock.withLock {
            generation = UUID()
            for entry in pending.values { entry.task.cancel() }
            pending.removeAll()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func publish(_ temporaryFile: URL, to destination: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        do {
            try fileManager.moveItem(at: temporaryFile, to: destination)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            // A second instance can publish the same complete preview first.
        }
        Self.touch(destination)
    }

    private static func touch(_ file: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
    }

    private func evictOldFiles(keeping current: URL? = nil, reserving incomingBytes: UInt64 = 0) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: directory.path) else { return }
        guard try fileManager.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let contents = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
        let files = try contents.compactMap { url -> (url: URL, size: UInt64, date: Date)? in
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, let size = values.fileSize.flatMap(UInt64.init(exactly:)) else { return nil }
            return (url, size, values.contentModificationDate ?? .distantPast)
        }
        var total = files.reduce(UInt64(0)) { $0 + $1.size }
        let budget = sizeLimit - incomingBytes
        guard total > budget else { return }
        let oldestFirst = files.sorted {
            if ($0.size > sizeLimit) != ($1.size > sizeLimit) { return $0.size > sizeLimit }
            return $0.date < $1.date
        }
        for file in oldestFirst where file.url.lastPathComponent != current?.lastPathComponent {
            do {
                try fileManager.removeItem(at: file.url)
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                // Another instance evicted this file concurrently.
            }
            total -= file.size
            if total <= budget { break }
        }
    }

    private static func fileSize(at url: URL) throws -> UInt64? {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw CocoaError(.fileReadInvalidFileName) }
        return (attributes[.size] as? NSNumber)?.uint64Value
    }

    private static var previewTooLarge: ArchiveEngineError {
        .unsupportedOperation(L10n.s("此文件超过 512 MB 的预览大小上限。"))
    }

    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}
