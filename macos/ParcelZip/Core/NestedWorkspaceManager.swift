import Foundation

public final class NestedWorkspaceManager: @unchecked Sendable {
    public static let shared = NestedWorkspaceManager()

    public let rootDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("ParcelZipNestedCache", isDirectory: true)
    private let lock = NSLock()
    private var activeDirectories: Set<URL> = []

    public func checkDiskSpace(requiredBytes: UInt64, at directory: URL? = nil) -> DiskSpaceInfo {
        let fileManager = FileManager.default
        var target = (directory ?? rootDirectory).standardizedFileURL
        while !fileManager.fileExists(atPath: target.path) {
            let parent = target.deletingLastPathComponent()
            if parent == target { break }
            target = parent
        }
        let values = try? target.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeURLKey
        ])
        let available = values?.volumeAvailableCapacityForImportantUsage.flatMap(UInt64.init(exactly:))
            ?? values?.volumeAvailableCapacity.flatMap(UInt64.init(exactly:))
            ?? 0
        return DiskSpaceInfo(
            requiredBytes: requiredBytes, availableBytes: available, targetVolumePath: values?.volume?.path ?? target.path
        )
    }

    public func allocateScratchDirectory(requiredBytes: UInt64 = 0) throws -> URL {
        try lock.withLock {
            if requiredBytes > 0 {
                let space = checkDiskSpace(requiredBytes: requiredBytes)
                guard space.isSufficient else {
                    throw ArchiveEngineError.insufficientDiskSpace(required: space.requiredBytes, available: space.availableBytes)
                }
            }
            let fileManager = FileManager.default
            try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
            guard Self.isDirectory(rootDirectory) else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            let directory = rootDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
            activeDirectories.insert(directory)
            return directory
        }
    }

    public func releaseScratchDirectory(_ url: URL) {
        let directory = url.standardizedFileURL
        guard directory.deletingLastPathComponent().path == rootDirectory.standardizedFileURL.path else { return }
        lock.withLock {
            let registeredURL = rootDirectory.appendingPathComponent(directory.lastPathComponent, isDirectory: true)
            if Self.isDirectory(rootDirectory) {
                try? FileManager.default.removeItem(at: registeredURL)
            }
            activeDirectories.remove(registeredURL)
        }
    }

    public func releaseAllScratchDirectories() {
        lock.withLock {
            try? FileManager.default.removeItem(at: rootDirectory)
            activeDirectories.removeAll()
        }
    }

    /// Removes only inactive/abandoned scratch directories while preserving currently open nested archives.
    public func clearInactiveScratchDirectories() {
        sweepAbandonedWorkspacesOnLaunch()
    }

    public func sweepAbandonedWorkspacesOnLaunch() {
        lock.withLock {
            let fileManager = FileManager.default
            guard Self.isDirectory(rootDirectory),
                  let contents = try? fileManager.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil)
            else { return }
            for directory in contents where Self.isDirectory(directory) {
                let registeredURL = rootDirectory.appendingPathComponent(directory.lastPathComponent, isDirectory: true)
                if !activeDirectories.contains(registeredURL) {
                    try? fileManager.removeItem(at: directory)
                }
            }
        }
    }

    public func recursiveExtract(
        from archiveURL: URL, destinationParent: URL, initialPassword: String? = nil,
        codePage: CodePageOption = .auto, skipMacJunk: Bool = true, conflictPolicy: ExtractConflictPolicy = .keepBoth,
        maxDepth: Int = 8, taskHandle: ArchiveTaskHandle? = nil,
        passwordProvider: @escaping @Sendable (_ archiveName: String, _ isRetry: Bool) async -> String?,
        onProgress: (@Sendable (ArchiveTaskProgress) -> Void)? = nil
    ) async throws -> RecursiveExtractReport {
        let engine = SevenZipEngine.shared
        let smartExtract = SmartExtractService.shared
        var currentURL = archiveURL
        var layers = [archiveURL.lastPathComponent]
        var sessionPassword = initialPassword
        var cleanupDirs: [URL] = []
        defer { cleanupDirs.reversed().forEach(releaseScratchDirectory) }

        func withPassword<Value>(
            for name: String, perform: (String?) async throws -> Value
        ) async throws -> Value {
            while true {
                try SmartExtractService.checkCancellation(taskHandle)
                let retry: Bool
                do {
                    return try await perform(sessionPassword)
                } catch ArchiveEngineError.passwordRequired {
                    retry = false
                } catch ArchiveEngineError.wrongPassword {
                    retry = true
                }
                guard let supplied = await passwordProvider(name, retry) else {
                    throw ArchiveEngineError.cancelled
                }
                sessionPassword = supplied
            }
        }

        var entries = try await withPassword(for: layers[0]) {
            try await engine.listing(at: archiveURL, password: $0, codePage: codePage, taskHandle: taskHandle).entries
        }
        var preparedFile: (url: URL, entry: ArchiveEntry)?
        while layers.count - 1 < maxDepth {
            try SmartExtractService.checkCancellation(taskHandle)
            let included = SmartExtractService.includedEntries(entries, skipMacJunk: skipMacJunk)
            let files = included.filter { !$0.isDirectory }
            guard files.count == 1, let entry = files.first, entry.isPotentiallyNestedArchive else { break }
            try SmartExtractService.validateEntryPaths(entries)
            let scratch = try allocateScratchDirectory(requiredBytes: entry.size)
            cleanupDirs.append(scratch)

            let title = L10n.f("正在穿透第 %d 层：%@", layers.count, entry.name)
            if let onProgress {
                onProgress(ArchiveTaskProgress(title: title, fractionCompleted: 0, currentItem: entry.name))
            }
            let extractedName = entry.name
            try await withPassword(for: layers.last ?? currentURL.lastPathComponent) { password in
                try await engine.extractEntries(
                    from: currentURL, entries: [entry.path], destination: scratch, password: password, codePage: codePage,
                    skipMacJunk: skipMacJunk, keepDirectoryStructure: false, totalExpectedBytes: entry.size,
                    taskHandle: taskHandle, onProgress: { progress in
                        onProgress?(ArchiveTaskProgress(
                            title: title, fractionCompleted: progress.fractionCompleted, currentItem: extractedName,
                            bytesPerSecond: progress.bytesPerSecond, estimatedRemainingSeconds: progress.estimatedRemainingSeconds
                        ))
                    }
                )
            }
            try SmartExtractService.checkCancellation(taskHandle)
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
            let contents = try FileManager.default.contentsOfDirectory(at: scratch, includingPropertiesForKeys: Array(keys))
            guard contents.count == 1, let extracted = contents.first else { break }
            let values = try extracted.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true else { break }

            do {
                entries = try await withPassword(for: entry.name) {
                    try await engine.listing(at: extracted, password: $0, codePage: codePage, taskHandle: taskHandle).entries
                }
            } catch ArchiveEngineError.notAnArchive {
                let path = SmartExtractService.components(of: entry)
                if extracted.lastPathComponent == entry.name, included.allSatisfy({ item in
                    guard item.isDirectory else { return true }
                    let directory = SmartExtractService.components(of: item)
                    return directory.count < path.count && path.starts(with: directory)
                }) {
                    preparedFile = (extracted, entry)
                }
                break
            }
            currentURL = extracted
            layers.append(entry.name)
        }

        let output = try await withPassword(for: layers.last ?? currentURL.lastPathComponent) { password in
            try await smartExtract.extractPayload(
                archiveURL: currentURL, entries: entries, mode: .smart, destinationOverrideParent: destinationParent,
                password: password, codePage: codePage, skipMacJunk: skipMacJunk, conflictPolicy: conflictPolicy,
                taskHandle: taskHandle, onProgress: onProgress, preparedFile: preparedFile
            )
        }
        return RecursiveExtractReport(
            layersTraversed: layers, outputURL: output.outputURL, extractedFileCount: output.extractedFileCount
        )
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory
    }
}
