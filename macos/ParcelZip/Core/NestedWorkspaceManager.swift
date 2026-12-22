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
        let available = Self.availableBytes(
            important: values?.volumeAvailableCapacityForImportantUsage,
            regular: values?.volumeAvailableCapacity
        )
        return DiskSpaceInfo(
            requiredBytes: requiredBytes, availableBytes: available, targetVolumePath: values?.volume?.path ?? target.path
        )
    }

    static func availableBytes(important: Int64?, regular: Int?) -> UInt64 {
        // APFS disk images can report zero for important usage even when writable space is available.
        if let important, important > 0 { return UInt64(important) }
        return regular.flatMap(UInt64.init(exactly:)) ?? 0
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
        let directory = url.resolvingSymlinksInPath().standardizedFileURL
        let root = rootDirectory.resolvingSymlinksInPath().standardizedFileURL
        guard directory.deletingLastPathComponent().path == root.path else { return }
        let registeredURL = rootDirectory.appendingPathComponent(directory.lastPathComponent, isDirectory: true)
        let shouldRemove = lock.withLock { () -> Bool in
            activeDirectories.remove(registeredURL)
            return Self.isDirectory(rootDirectory)
        }
        guard shouldRemove else { return }
        if Thread.isMainThread {
            DispatchQueue.global(qos: .utility).async {
                try? FileManager.default.removeItem(at: registeredURL)
            }
        } else {
            try? FileManager.default.removeItem(at: registeredURL)
        }
    }

    public func releaseAllScratchDirectories() {
        let toRemove = lock.withLock { () -> [URL] in
            let dirs = Array(activeDirectories)
            activeDirectories.removeAll()
            return dirs
        }
        for dir in toRemove {
            try? FileManager.default.removeItem(at: dir)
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

    private static func nestedSplitVolumeGroup(from files: [ArchiveEntry]) -> (entries: [ArchiveEntry], primaryEntry: ArchiveEntry)? {
        guard files.count >= 2 else { return nil }
        guard files.contains(where: { SharedConstants.isSplitArchiveFilename($0.name) }) else { return nil }
        // Require all files in the layer to share the same parent directory inside the archive
        let parentDirs = Set(files.map { $0.parentPath })
        guard parentDirs.count == 1 else { return nil }
        let virtualBase = URL(fileURLWithPath: "/virtual-split", isDirectory: true)
        let urlsByName = Dictionary(files.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let syntheticURLs = files.map { virtualBase.appendingPathComponent($0.name) }
        let primaries = SharedConstants.primaryVolumes(in: syntheticURLs)
        guard primaries.count == 1, let primaryEntry = urlsByName[primaries[0].lastPathComponent] else {
            return nil
        }
        return (files, primaryEntry)
    }

    // The optional callback receives newly verified passwords by the UTF-8 entry path of each layer,
    // relative to the starting archive. The empty path identifies the starting archive.
    public func recursiveExtract(
        from archiveURL: URL, destinationParent: URL, mode: ExtractMode = .smart, initialPassword: String? = nil,
        codePage: CodePageOption = .auto, skipMacJunk: Bool = true, conflictPolicy: ExtractConflictPolicy = .keepBoth,
        maxDepth: Int = 8, preloadedListing: (metadata: ArchiveMetadata, entries: [ArchiveEntry])? = nil,
        taskHandle: ArchiveTaskHandle? = nil,
        passwordProvider: @escaping ArchivePasswordProvider,
        onPasswordsVerified: (@MainActor @Sendable ([[Data]: String]) -> Void)? = nil,
        onProgress: (@Sendable (ArchiveTaskProgress) -> Void)? = nil
    ) async throws -> RecursiveExtractReport {
        let engine = SevenZipEngine.shared
        let smartExtract = SmartExtractService.shared
        var currentURL = archiveURL
        var layers = [archiveURL.lastPathComponent]
        var layerPath: [Data] = []
        var suppliedPasswords: [[Data]: String] = [:]
        var sessionPassword = initialPassword
        var cleanupDirs: [URL] = []
        defer { cleanupDirs.reversed().forEach(releaseScratchDirectory) }

        func withPassword<Value: Sendable>(
            for name: String, at path: [Data], perform: @escaping @MainActor @Sendable (String?) async throws -> Value
        ) async throws -> Value {
            try SmartExtractService.checkCancellation(taskHandle)
            do {
                return try await perform(sessionPassword)
            } catch ArchiveEngineError.passwordRequired, ArchiveEngineError.wrongPassword {
                // A password from another layer may have been tried automatically.
            }
            try SmartExtractService.checkCancellation(taskHandle)
            let (result, password) = try await runVerifiedPasswordAttempt(perform) {
                await passwordProvider(name, false, $0)
            }
            sessionPassword = password
            if onPasswordsVerified != nil { suppliedPasswords[path] = password }
            return result
        }

        func withNonBlockingPassword<Value: Sendable>(
            for name: String, at path: [Data],
            perform: @escaping @MainActor @Sendable (String?) async throws -> Value
        ) async throws -> Value {
            var currentPassword = sessionPassword
            var isRetry = false
            while true {
                try SmartExtractService.checkCancellation(taskHandle)
                do {
                    let result = try await perform(currentPassword)
                    if let currentPassword, !currentPassword.isEmpty {
                        sessionPassword = currentPassword
                        if onPasswordsVerified != nil { suppliedPasswords[path] = currentPassword }
                    }
                    return result
                } catch ArchiveEngineError.passwordRequired {
                    isRetry = false
                } catch ArchiveEngineError.wrongPassword {
                    isRetry = (currentPassword != nil && !currentPassword!.isEmpty)
                }
                try SmartExtractService.checkCancellation(taskHandle)
                // Only require a non-empty password inside the prompt; run extraction outside
                // so the progress overlay stays visible instead of trapping multi-GB work behind the sheet.
                guard let entered = await passwordProvider(name, isRetry, { candidate in
                    guard !candidate.isEmpty else { throw ArchiveEngineError.passwordRequired }
                }) else {
                    throw ArchiveEngineError.cancelled
                }
                currentPassword = entered
            }
        }

        func ensureLayerPasswordVerified(for url: URL, layerName: String, layerEntries: [ArchiveEntry], layerMetadata: ArchiveMetadata) async throws {
            let included = SmartExtractService.includedEntries(layerEntries, skipMacJunk: skipMacJunk)
            let encryptedFiles = included.filter { !$0.isDirectory && $0.isEncrypted }
            guard let smallest = encryptedFiles.min(by: { ($0.size, $0.packedSize ?? 0) < ($1.size, $1.packedSize ?? 0) }) else { return }

            try await withPassword(for: layerName, at: layerPath) { password in
                let fastResult = try await FastZipExtractor.shared.tryVerifyPassword(
                    archiveURL: url,
                    password: password,
                    codePage: codePage,
                    skipMacJunk: skipMacJunk,
                    listedMetadata: layerMetadata,
                    taskHandle: taskHandle
                )
                switch fastResult {
                case .verified, .notEncrypted:
                    return
                case .passwordRequired:
                    throw ArchiveEngineError.passwordRequired
                case .wrongPassword:
                    throw ArchiveEngineError.wrongPassword
                case .fallbackToSevenZip:
                    guard let password, !password.isEmpty else {
                        throw ArchiveEngineError.passwordRequired
                    }
                    // Probe small entries (including solid archives whose per-file packedSize is nil)
                    // without decoding multi-hundred-MB entries twice inside the prompt.
                    guard smallest.size <= 32 * 1024 * 1024 else { return }
                    try await engine.verifyEntryPassword(
                        at: url, entryPath: smallest.path, password: password,
                        codePage: codePage, taskHandle: taskHandle
                    )
                }
            }
        }

        let initialListing: (metadata: ArchiveMetadata, entries: [ArchiveEntry])
        if let preloadedListing {
            initialListing = preloadedListing
        } else {
            initialListing = try await withPassword(for: layers[0], at: layerPath) {
                try await engine.listing(at: archiveURL, password: $0, codePage: codePage, taskHandle: taskHandle)
            }
        }
        var currentMetadata: ArchiveMetadata = initialListing.metadata
        var entries = initialListing.entries
        try await ensureLayerPasswordVerified(for: currentURL, layerName: layers[0], layerEntries: entries, layerMetadata: currentMetadata)
        var preparedFile: (url: URL, entry: ArchiveEntry)?
        while layers.count - 1 < maxDepth {
            try SmartExtractService.checkCancellation(taskHandle)
            let included = SmartExtractService.includedEntries(entries, skipMacJunk: skipMacJunk)
            let files = included.filter { !$0.isDirectory }

            if let splitGroup = Self.nestedSplitVolumeGroup(from: files) {
                try SmartExtractService.validateEntryPaths(entries)
                let totalSize = splitGroup.entries.reduce(UInt64(0)) { acc, item in
                    let (sum, ovf) = acc.addingReportingOverflow(item.size)
                    return ovf ? UInt64.max : sum
                }
                let scratch = try allocateScratchDirectory(requiredBytes: totalSize)
                cleanupDirs.append(scratch)

                let primaryName = splitGroup.primaryEntry.name
                let title = L10n.f("正在解压第 %d 层：%@", layers.count, primaryName)
                if let onProgress {
                    onProgress(ArchiveTaskProgress(title: title, fractionCompleted: 0, currentItem: primaryName))
                }
                try await withNonBlockingPassword(for: layers.last ?? currentURL.lastPathComponent, at: layerPath) { [currentURL] password in
                    for leftover in (try? FileManager.default.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil)) ?? [] {
                        try? FileManager.default.removeItem(at: leftover)
                    }
                    try await engine.extractEntries(
                        from: currentURL, entries: splitGroup.entries.map(\.path), destination: scratch,
                        password: password, codePage: codePage, skipMacJunk: skipMacJunk,
                        keepDirectoryStructure: false, totalExpectedBytes: totalSize,
                        taskHandle: taskHandle, propagateProvenance: false, onProgress: { progress in
                            onProgress?(ArchiveTaskProgress(
                                title: title, fractionCompleted: progress.fractionCompleted, currentItem: primaryName,
                                bytesPerSecond: progress.bytesPerSecond, estimatedRemainingSeconds: progress.estimatedRemainingSeconds
                            ))
                        }
                    )
                }
                try SmartExtractService.checkCancellation(taskHandle)
                let contents = try FileManager.default.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil)
                let expectedNames = Set(splitGroup.entries.map(\.name))
                guard contents.count == expectedNames.count else { break }
                var allValidRegular = true
                for fileURL in contents {
                    var st = stat()
                    guard lstat(fileURL.path, &st) == 0,
                          (st.st_mode & S_IFMT) == S_IFREG,
                          expectedNames.contains(fileURL.lastPathComponent) else {
                        allValidRegular = false
                        break
                    }
                }
                guard allValidRegular, let primaryURL = SharedConstants.primaryVolumes(in: contents).first else { break }
                let childPath = layerPath + [Data(splitGroup.primaryEntry.path.utf8)]
                do {
                    let nextListing = try await withPassword(for: primaryName, at: childPath) {
                        try await engine.listing(at: primaryURL, password: $0, codePage: codePage, taskHandle: taskHandle)
                    }
                    currentMetadata = nextListing.metadata
                    entries = nextListing.entries
                } catch ArchiveEngineError.notAnArchive {
                    break
                }
                currentURL = primaryURL
                layers.append(primaryName)
                layerPath = childPath
                // Previous layer's scratch directory is no longer needed once the child layer is extracted.
                while cleanupDirs.count > 1 {
                    let old = cleanupDirs.removeFirst()
                    releaseScratchDirectory(old)
                }
                try await ensureLayerPasswordVerified(for: currentURL, layerName: primaryName, layerEntries: entries, layerMetadata: currentMetadata)
                continue
            }

            guard files.count == 1, let entry = files.first, entry.isPotentiallyNestedArchive else { break }
            try SmartExtractService.validateEntryPaths(entries)
            let scratch = try allocateScratchDirectory(requiredBytes: entry.size)
            cleanupDirs.append(scratch)

            let title = L10n.f("正在解压第 %d 层：%@", layers.count, entry.name)
            if let onProgress {
                onProgress(ArchiveTaskProgress(title: title, fractionCompleted: 0, currentItem: entry.name))
            }
            let extractedName = entry.name
            let layerMetadataSnapshot = currentMetadata
            try await withNonBlockingPassword(for: layers.last ?? currentURL.lastPathComponent, at: layerPath) { [currentURL] password in
                for leftover in (try? FileManager.default.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil)) ?? [] {
                    try? FileManager.default.removeItem(at: leftover)
                }
                let progressBridge: @Sendable (ArchiveTaskProgress) -> Void = { progress in
                    onProgress?(ArchiveTaskProgress(
                        title: title, fractionCompleted: progress.fractionCompleted, currentItem: extractedName,
                        bytesPerSecond: progress.bytesPerSecond, estimatedRemainingSeconds: progress.estimatedRemainingSeconds
                    ))
                }
                let destinationFile = scratch.appendingPathComponent(extractedName, isDirectory: false)
                let usedFast = try await FastZipExtractor.shared.tryExtractSingleFile(
                    archiveURL: currentURL, entryPath: entry.path, normalizedEntryPath: entry.normalizedPath,
                    destinationFile: destinationFile, password: password, codePage: codePage,
                    listedMetadata: layerMetadataSnapshot, propagateProvenance: false,
                    taskHandle: taskHandle, onProgress: progressBridge
                )
                if !usedFast {
                    try await engine.extractEntries(
                        from: currentURL, entries: [entry.path], destination: scratch, password: password, codePage: codePage,
                        skipMacJunk: skipMacJunk, keepDirectoryStructure: false, totalExpectedBytes: entry.size,
                        taskHandle: taskHandle, propagateProvenance: false, onProgress: progressBridge
                    )
                }
            }
            try SmartExtractService.checkCancellation(taskHandle)
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
            let contents = try FileManager.default.contentsOfDirectory(at: scratch, includingPropertiesForKeys: Array(keys))
            guard contents.count == 1, let extracted = contents.first else { break }
            var st = stat()
            guard lstat(extracted.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { break }

            let childPath = layerPath + [Data(entry.path.utf8)]
            do {
                let nextListing = try await withPassword(for: entry.name, at: childPath) {
                    try await engine.listing(at: extracted, password: $0, codePage: codePage, taskHandle: taskHandle)
                }
                currentMetadata = nextListing.metadata
                entries = nextListing.entries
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
            layerPath = childPath
            while cleanupDirs.count > 1 {
                let old = cleanupDirs.removeFirst()
                releaseScratchDirectory(old)
            }
            try await ensureLayerPasswordVerified(for: currentURL, layerName: entry.name, layerEntries: entries, layerMetadata: currentMetadata)
        }

        let output = try await withNonBlockingPassword(
            for: layers.last ?? currentURL.lastPathComponent, at: layerPath
        ) { [currentURL, entries, preparedFile, currentMetadata] password in
            try await smartExtract.extractPayload(
                archiveURL: currentURL, entries: entries, mode: mode, destinationOverrideParent: destinationParent,
                password: password, codePage: codePage, skipMacJunk: skipMacJunk, conflictPolicy: conflictPolicy,
                taskHandle: taskHandle, onProgress: onProgress, preparedFile: preparedFile, namingArchiveURL: archiveURL,
                listedMetadata: currentMetadata
            )
        }
        if !suppliedPasswords.isEmpty { await onPasswordsVerified?(suppliedPasswords) }
        return RecursiveExtractReport(
            layersTraversed: layers, outputURL: output.outputURL, extractedFileCount: output.extractedFileCount
        )
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory
    }
}


public typealias ArchivePasswordVerifier = @MainActor @Sendable (String) async throws -> Void
public typealias ArchivePasswordProvider = @Sendable (String, Bool, @escaping ArchivePasswordVerifier) async -> String?

@MainActor
func runVerifiedPasswordAttempt<Value: Sendable>(
    _ operation: @escaping @MainActor @Sendable (String) async throws -> Value,
    prompt: (@escaping ArchivePasswordVerifier) async -> String?
) async throws -> (Value, String) {
    var attempt: Result<Value, any Error>?
    guard let password = await prompt({ password in
        do {
            attempt = .success(try await operation(password))
        } catch ArchiveEngineError.passwordRequired {
            throw ArchiveEngineError.passwordRequired
        } catch ArchiveEngineError.wrongPassword {
            throw ArchiveEngineError.wrongPassword
        } catch {
            attempt = .failure(error)
        }
    }), let attempt else {
        throw ArchiveEngineError.cancelled
    }
    return (try attempt.get(), password)
}
