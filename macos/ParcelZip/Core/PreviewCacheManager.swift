import CryptoKit
import Foundation

public final class PreviewCacheManager: @unchecked Sendable {
    public static let shared = PreviewCacheManager()

    private let directory: URL
    private let sizeLimit: UInt64 = 512 * 1024 * 1024
    private let lock = NSLock()
    // Keep a password-derived cache key from becoming a reusable offline password check.
    private let passwordKey = SymmetricKey(size: .bits256)
    private var cacheUsage: (directoryModified: Date, bytes: UInt64)?
    private var lastUsageReconciliation: TimeInterval = 0
    private final class PendingEntry: @unchecked Sendable {
        let id: UUID
        let task: Task<URL, Error>
        var waiters: Set<UUID>

        init(id: UUID, task: Task<URL, Error>, waiter: UUID) {
            self.id = id
            self.task = task
            self.waiters = [waiter]
        }
    }

    private var pending: [String: PendingEntry] = [:]

    /// Plaintext previews of password-protected entries live in a per-process folder that is removed when the app
    /// quits (and swept on the next launch after a crash), so decrypted content never outlives the session.
    static let encryptedSessionPrefix = "encrypted-session-"
    private let encryptedDirectory: URL

    init(directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("ParcelZipPreviewCache", isDirectory: true)) {
        self.directory = directory
        self.encryptedDirectory = directory.appendingPathComponent(
            "\(Self.encryptedSessionPrefix)\(getpid())-\(UUID().uuidString)", isDirectory: true)
    }

    /// The folder holding this session's decrypted previews (exposed for tests).
    var encryptedSessionDirectory: URL { encryptedDirectory }

    /// Synchronously deletes this session's decrypted previews. Called from `applicationWillTerminate`.
    public func removeEncryptedSessionPreviews() {
        lock.withLock {
            for (_, entry) in pending { entry.task.cancel() }
            try? FileManager.default.removeItem(at: encryptedDirectory)
        }
    }

    /// Removes decrypted-preview folders left behind by earlier sessions whose process is gone (crash, force quit).
    public func sweepStaleEncryptedSessions() {
        let ownName = encryptedDirectory.lastPathComponent
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where name.hasPrefix(Self.encryptedSessionPrefix) && name != ownName {
            let rest = name.dropFirst(Self.encryptedSessionPrefix.count)
            if let pidText = rest.split(separator: "-").first, let pid = pid_t(pidText), pid != getpid(),
               kill(pid, 0) == 0 || errno == EPERM {
                continue // Another running instance still owns this session.
            }
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name, isDirectory: true))
        }
    }

    private func cacheDescriptor(
        for archiveURL: URL, entry: ArchiveEntry, password: String?, codePage: CodePageOption,
        explicitType: DetectedArchiveType?
    ) throws -> (key: String, filename: String, destination: URL) {
        guard let archive = FastZipExtractor.IndexIdentity.readArchive(at: archiveURL) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let credential = password.map {
            Self.hex(HMAC<SHA256>.authenticationCode(for: Data($0.utf8), using: passwordKey))
        }
        let components: [String?] = [
            archiveURL.standardizedFileURL.path, String(archive.device), String(archive.inode), String(archive.size),
            String(archive.modifiedSeconds), String(archive.modifiedNanos), String(archive.changedSeconds), String(archive.changedNanos),
            entry.path, codePage.rawValue, explicitType?.rawValue, credential
        ]
        let key = Self.hex(SHA256.hash(data: try JSONEncoder().encode(components)))
        let ext = (entry.name as NSString).pathExtension
        let filename = ext.isEmpty || ext.utf8.count > 190 ? key : "\(key).\(ext)"
        let destination = (credential == nil ? directory : encryptedDirectory).appendingPathComponent(filename)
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
        guard entry.size <= sizeLimit else { throw Self.previewTooLarge }
        try Task.checkCancellation()
        let (key, filename, destination) = try cacheDescriptor(
            for: archiveURL,
            entry: entry,
            password: password,
            codePage: codePage,
            explicitType: explicitType
        )

        let waiter = UUID()
        let pendingEntry: PendingEntry? = try lock.withLock {
            if let size = try Self.fileSize(at: destination) {
                if size <= sizeLimit {
                    Self.touch(destination)
                    return nil
                }
                try? FileManager.default.removeItem(at: destination)
            }
            if let active = pending[key] {
                active.waiters.insert(waiter)
                return active
            }

            let id = UUID()
            let task = Task.detached { [self] in
                defer {
                    lock.withLock {
                        if pending[key]?.id == id { pending[key] = nil }
                    }
                }
                let staging = try ArchiveProcess.makeTemporaryDirectory()
                defer { try? FileManager.default.removeItem(at: staging) }
                let temporaryFile = staging.appendingPathComponent(filename)
                _ = try await SevenZipEngine.shared.extractSingleFileToTemp(
                    from: archiveURL, entryPath: entry.path, destinationFile: temporaryFile, password: password,
                    codePage: codePage, explicitType: explicitType, maxBytes: min(entry.uncompressedSize ?? sizeLimit, sizeLimit)
                )
                guard let size = try Self.fileSize(at: temporaryFile), size <= sizeLimit else {
                    throw Self.previewTooLarge
                }
                try lock.withLock {
                    guard pending[key]?.id == id else { throw ArchiveEngineError.cancelled }
                    let previousBytes = try makeRoom(for: size)
                    let published = try publish(temporaryFile, to: destination)
                    if destination.deletingLastPathComponent() == encryptedDirectory {
                        // Session previews are not part of the shared cache budget's bookkeeping.
                    } else if published, let stamp = try? directoryStamp() {
                        cacheUsage = (stamp, previousBytes + size)
                    } else {
                        cacheUsage = nil
                    }
                }
                return destination
            }
            let entryBox = PendingEntry(id: id, task: task, waiter: waiter)
            pending[key] = entryBox
            return entryBox
        }
        if let pendingEntry {
            return try await withTaskCancellationHandler {
                let result = try await pendingEntry.task.value
                try Task.checkCancellation()
                return result
            } onCancel: {
                lock.withLock {
                    pendingEntry.waiters.remove(waiter)
                    if pendingEntry.waiters.isEmpty, pending[key]?.id == pendingEntry.id {
                        pending[key] = nil
                        pendingEntry.task.cancel()
                    }
                }
            }
        }
        return destination
    }

    public func clearCache() {
        let retiredDirectory: URL? = lock.withLock {
            cacheUsage = nil
            lastUsageReconciliation = 0
            for entry in pending.values { entry.task.cancel() }
            pending.removeAll()
            let retired = directory.deletingLastPathComponent()
                .appendingPathComponent(".ParcelZipPreviewCache-\(UUID().uuidString)", isDirectory: true)
            guard rename(directory.path, retired.path) == 0 else { return nil }
            return retired
        }
        if let retiredDirectory {
            DispatchQueue.global(qos: .utility).async {
                try? FileManager.default.removeItem(at: retiredDirectory)
            }
        }
    }

    private func publish(_ temporaryFile: URL, to destination: URL) throws -> Bool {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        do {
            try fileManager.moveItem(at: temporaryFile, to: destination)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            // A second instance can publish the same complete preview first.
            guard let size = try Self.fileSize(at: destination) else { throw error }
            guard size <= sizeLimit else { throw Self.previewTooLarge }
            Self.touch(destination)
            return false
        }
        Self.touch(destination)
        return true
    }

    private static func touch(_ file: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
    }

    private func directoryStamp() throws -> Date? {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: directory.path) else { return nil }
        let attributes = try fileManager.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        return attributes[.modificationDate] as? Date
    }

    private func makeRoom(for incomingBytes: UInt64) throws -> UInt64 {
        let fileManager = FileManager.default
        let now = ProcessInfo.processInfo.systemUptime
        guard let stamp = try directoryStamp() else {
            lastUsageReconciliation = now
            return 0
        }
        let budget = sizeLimit - incomingBytes
        if let cacheUsage, cacheUsage.directoryModified == stamp, cacheUsage.bytes <= budget,
           now - lastUsageReconciliation < 30 { return cacheUsage.bytes }

        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let contents = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
        let files = try contents.compactMap { url -> (url: URL, size: UInt64, date: Date)? in
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, let size = values.fileSize.flatMap(UInt64.init(exactly:)) else { return nil }
            return (url, size, values.contentModificationDate ?? .distantPast)
        }
        var total = files.reduce(UInt64(0)) { $0 + $1.size }
        lastUsageReconciliation = now
        guard total > budget else { return total }
        let oldestFirst = files.sorted {
            if ($0.size > sizeLimit) != ($1.size > sizeLimit) { return $0.size > sizeLimit }
            return $0.date < $1.date
        }
        for file in oldestFirst {
            do {
                try fileManager.removeItem(at: file.url)
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                // Another instance evicted this file concurrently.
            }
            total -= file.size
            if total <= budget { break }
        }
        return total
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
