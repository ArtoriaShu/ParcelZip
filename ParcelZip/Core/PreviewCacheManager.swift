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
    private var pending: [String: Task<URL, Error>] = [:]

    public func cachedFileURL(
        for archiveURL: URL, entry: ArchiveEntry, password: String?, codePage: CodePageOption,
        explicitType: DetectedArchiveType?
    ) async throws -> URL {
        guard !entry.isDirectory else {
            throw ArchiveEngineError.unsupportedOperation("无法预览压缩包中的目录。")
        }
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

        let request: Task<URL, Error>? = lock.withLock {
            if FileManager.default.fileExists(atPath: destination.path) {
                Self.touch(destination)
                return nil
            }
            if let active = pending[key] { return active }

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
                    codePage: codePage, explicitType: explicitType
                )
                try lock.withLock {
                    guard self.generation == generation else { throw ArchiveEngineError.cancelled }
                    try publish(temporaryFile, to: destination)
                    evictOldFiles(keeping: destination)
                }
                return destination
            }
            pending[key] = task
            return task
        }
        if let request { return try await request.value }
        return destination
    }

    public func clearCache() {
        lock.withLock {
            generation = UUID()
            for task in pending.values { task.cancel() }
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

    private func evictOldFiles(keeping current: URL) {
        let fileManager = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let contents = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else {
            return
        }
        let files = contents.compactMap { url -> (url: URL, size: UInt64, date: Date)? in
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
            return (url, UInt64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)
        }
        var total = files.reduce(UInt64(0)) { $0 + $1.size }
        guard total > sizeLimit else { return }
        for file in files.sorted(by: { $0.date < $1.date }) where file.url.lastPathComponent != current.lastPathComponent {
            if (try? fileManager.removeItem(at: file.url)) != nil { total -= file.size }
            if total <= sizeLimit { break }
        }
    }

    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}
