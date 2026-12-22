import Darwin
import Foundation

public final class ArchiveTaskHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    public init() {}

    public var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    public func attach(process: Process) {
        lock.withLock {
            self.process = process
            if cancelled, process.isRunning { process.terminate() }
        }
    }

    public func cancel() {
        lock.withLock {
            guard !cancelled else { return }
            cancelled = true
            if let process, process.isRunning { process.terminate() }
        }
    }

    fileprivate func detach(process: Process) {
        lock.withLock {
            if self.process === process { self.process = nil }
        }
    }

    func checkCancellation() throws {
        if isCancelled { throw ArchiveEngineError.cancelled }
    }
}

public final class SevenZipEngine: @unchecked Sendable {
    public static let shared = SevenZipEngine()
    private let listingLock = NSLock()
    private var recentZipListing: (
        url: URL, identity: FastZipExtractor.IndexIdentity, metadata: ArchiveMetadata, entries: [ArchiveEntry]
    )?
    private static let polyglotCacheLock = NSLock()
    private static nonisolated(unsafe) var polyglotCache: [String: (identity: FastZipExtractor.IndexIdentity, result: PolyglotDetectionResult?)] = [:]

    public var binaryURL: URL? {
        let bundle = Bundle.main
        let executableDirectory = bundle.executableURL?.deletingLastPathComponent()
        var candidates = [
            bundle.url(forResource: "7zz", withExtension: nil, subdirectory: "Bin"),
            bundle.resourceURL?.appendingPathComponent("Bin/7zz"),
            bundle.url(forResource: "7zz", withExtension: nil),
            executableDirectory?.appendingPathComponent("Resources/Bin/7zz"),
            URL(fileURLWithPath: "Resources/Bin/7zz"),
            URL(fileURLWithPath: "macos/Resources/Bin/7zz")
        ]
        #if DEBUG
        let sourceRoot7zz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/Bin/7zz")
        candidates.append(sourceRoot7zz)
        #endif
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Official 7-Zip Windows GUI self-extractor module (`7z.sfx`, x64) bundled next to `7zz`.
    public var sfxModuleURL: URL? {
        guard let binaryURL else { return nil }
        let candidate = binaryURL.deletingLastPathComponent().appendingPathComponent("7z.sfx")
        return FileManager.default.isReadableFile(atPath: candidate.path) ? candidate : nil
    }

    public func listArchive(
        at url: URL, password: String? = nil, codePage: CodePageOption = .auto,
        explicitType: DetectedArchiveType? = nil
    ) async throws -> (metadata: ArchiveMetadata, entries: [ArchiveEntry]) {
        try await listing(at: url, password: password, codePage: codePage, explicitType: explicitType)
    }

    func listing(
        at url: URL, password: String?, codePage: CodePageOption,
        explicitType: DetectedArchiveType? = nil, taskHandle: ArchiveTaskHandle? = nil
    ) async throws -> (metadata: ArchiveMetadata, entries: [ArchiveEntry]) {
        try await ArchiveProcess.perform(handle: taskHandle) { handle in
            try self.listArchive(at: url, password: password, codePage: codePage, explicitType: explicitType, handle: handle)
        }
    }

    private func listArchive(
        at url: URL, password: String?, codePage: CodePageOption,
        explicitType: DetectedArchiveType?, handle: ArchiveTaskHandle
    ) throws -> (metadata: ArchiveMetadata, entries: [ArchiveEntry]) {
        let identity = explicitType == nil && codePage == .auto && (password?.isEmpty ?? true)
            && FastZipExtractor.previewExtensions.contains(url.pathExtension.lowercased())
            ? FastZipExtractor.IndexIdentity.readArchive(at: url) : nil
        if let identity, let cached = listingLock.withLock({ recentZipListing }),
           cached.url == url, cached.identity == identity {
            return (cached.metadata, cached.entries)
        }
        let detection = Self.detectForRead(url, explicitType: explicitType)
        if let identity, let detection, detection.archiveType == .zip, detection.payloadOffset == 0,
           detection.trailingGarbageBytes == 0, identity.size >= 22, detection.archiveEndOffset == UInt64(identity.size) {
            let meta = ArchiveMetadata(url: url, archiveType: "zip", physicalSize: UInt64(identity.size),
                                       payloadOffset: 0, isZip64: detection.isZip64, polyglotDetection: detection)
            if let entries = try FastZipExtractor.shared.tryList(meta, handle: handle),
               identity == FastZipExtractor.IndexIdentity.readArchive(at: url) {
                if entries.count <= 200_000 {
                    listingLock.withLock { recentZipListing = (url, identity, meta, entries) }
                }
                return (meta, entries)
            }
            try handle.checkCancellation()
        }
        let switches = ["l", "-slt", "-spd"] + Self.codePageArguments(codePage)
        let result = try readArchive(password: password, explicitType: explicitType, detection: detection, handle: handle) {
            switches + $0 + ["--", url.standardizedFileURL.path]
        }
        try result.checkPassword(password)
        guard result.succeeded else {
            if result.cannotOpenAsArchive {
                throw ArchiveEngineError.notAnArchive(url.lastPathComponent)
            }
            throw result.failure
        }

        let listing = Self.parseListing(result.stdout, archiveURL: url, codePage: codePage)
        guard let type = listing.properties["Type"] else {
            throw ArchiveEngineError.notAnArchive(url.lastPathComponent)
        }
        var headerEncrypted = listing.properties["Encrypted"] == "+" || listing.properties["Headers Encrypted"] == "+"
        if !headerEncrypted, DetectedArchiveType.fromSevenZipType(type) == .sevenZip, password != nil {
            let probe = try run(switches + result.typeArguments + ["-p", "--", url.standardizedFileURL.path], handle: handle)
            headerEncrypted = probe.passwordFailure
        }
        let payloadOffset = UInt64(listing.properties["Offset"] ?? "") ?? detection?.payloadOffset ?? 0
        var physicalSize = UInt64(listing.properties["Physical Size"] ?? "")
        if physicalSize == nil, payloadOffset == 0, !listing.isSplitVolume,
           ["bzip2", "gzip"].contains(type.lowercased()),
           let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            physicalSize = UInt64(exactly: fileSize)
        }
        let metadata = ArchiveMetadata(
            url: url,
            archiveType: type,
            physicalSize: physicalSize ?? 0,
            payloadOffset: payloadOffset,
            isZip64: listing.properties["64-bit"] == "+" ||
                listing.properties["Characteristics"]?.localizedCaseInsensitiveContains("Zip64") == true ||
                detection?.isZip64 == true ||
                listing.hasZip64Entry,
            isSolid: listing.properties["Solid"] == "+",
            isHeaderEncrypted: headerEncrypted,
            isSplitVolume: listing.isSplitVolume,
            polyglotDetection: detection,
            comment: ArchiveCommentService.resolveComment(
                archiveURL: url, archiveType: type, listedComment: listing.properties["Comment"], codePage: codePage
            )
        )
        if let identity, !metadata.isSplitVolume, let file = try? FileHandle(forReadingFrom: url) {
            defer { try? file.close() }
            if (try? file.read(upToCount: 4)) == Data([0x50, 0x4b, 0x03, 0x04]),
               identity == FastZipExtractor.IndexIdentity.readArchive(at: url),
               metadata.archiveType.caseInsensitiveCompare("zip") == .orderedSame,
               metadata.payloadOffset == 0, listing.entries.count <= 200_000 {
                listingLock.withLock { recentZipListing = (url, identity, metadata, listing.entries) }
            }
        }
        return (metadata, listing.entries)
    }

    public func extractEntries(
        from url: URL, entries: [String]?, destination: URL, password: String? = nil,
        codePage: CodePageOption = .auto, explicitType: DetectedArchiveType? = nil,
        skipMacJunk: Bool = true, keepDirectoryStructure: Bool = true, totalExpectedBytes: UInt64 = 0,
        taskHandle: ArchiveTaskHandle? = nil, propagateProvenance: Bool = true,
        onProgress: (@Sendable (ArchiveTaskProgress) -> Void)? = nil
    ) async throws {
        try await ArchiveProcess.perform(handle: taskHandle) { handle in
            // nil selects the full archive. An explicit empty selection has no work.
            guard entries?.isEmpty != true else { return }
            let list = try entries.map(Self.makeListFile)
            defer { if let list { try? FileManager.default.removeItem(at: list) } }
            let existingTopLevel = propagateProvenance
                ? Set((try? FileManager.default.contentsOfDirectory(atPath: destination.path)) ?? [])
                : []
            let progress = ArchiveProgressReporter(title: L10n.s("正在解压"), totalBytes: totalExpectedBytes, callback: onProgress)
            let result = try self.extraction(
                from: url, destination: destination, password: password, codePage: codePage,
                explicitType: explicitType, command: keepDirectoryStructure ? "x" : "e",
                skipMacJunk: skipMacJunk, list: list, handle: handle, progress: progress
            )
            try result.checkSuccess(password: password)
            if propagateProvenance {
                let current = (try? FileManager.default.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)) ?? []
                let newlyExtracted = existingTopLevel.isEmpty
                    ? current
                    : current.filter { !existingTopLevel.contains($0.lastPathComponent) }
                if !newlyExtracted.isEmpty {
                    try DownloadProvenance.propagate(from: url, to: newlyExtracted, taskHandle: handle)
                }
            }
            progress.finish()
        }
    }

    func extraction(
        from url: URL, destination: URL, password: String?, codePage: CodePageOption,
        explicitType: DetectedArchiveType? = nil, command: String = "x", skipMacJunk: Bool = false,
        list: URL? = nil, logEntries: Bool = false, handle: ArchiveTaskHandle, progress: ArchiveProgressReporter
    ) throws -> ArchiveProcessResult {
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let detection = Self.detectForRead(url, explicitType: explicitType)
        let path = url.standardizedFileURL.path
        let hasWildcard = path.contains("*") || path.contains("?")
        var switches = [command, "-y", "-mmt=on", "-bsp1", "-o\(destination.standardizedFileURL.path)"] + Self.codePageArguments(codePage)
        if skipMacJunk && list == nil && !hasWildcard { switches += Self.macJunkExclusions }
        if logEntries { switches.append("-bb1") }
        if list != nil {
            switches += ["-spd", "-ssc", "-scsUTF-8"]
        } else if hasWildcard || !skipMacJunk {
            switches.append("-spd")
        }
        return try readArchive(password: password, explicitType: explicitType, detection: detection,
                               handle: handle, progress: progress) { flags in
            let arguments = switches + flags
            if let list { return arguments + [path, "@\(list.standardizedFileURL.path)"] }
            return arguments + ["--", path]
        }
    }

    /// Instant single-entry password verification via `7zz t` on just one target entry path
    /// so wrong passwords fail in milliseconds instead of scanning the entire archive.
    public func verifyEntryPassword(
        at url: URL, entryPath: String, password: String?, codePage: CodePageOption = .auto,
        explicitType: DetectedArchiveType? = nil, taskHandle: ArchiveTaskHandle? = nil
    ) async throws {
        guard let password, !password.isEmpty else {
            throw ArchiveEngineError.passwordRequired
        }
        try await ArchiveProcess.perform(handle: taskHandle) { handle in
            let detection = Self.detectForRead(url, explicitType: explicitType)
            // Process normalizes macOS argv. A UTF-8 list preserves the archive's exact entry name.
            let list = try Self.makeListFile([entryPath])
            defer { try? FileManager.default.removeItem(at: list) }
            let switches = ["t", "-y", "-mmt=on", "-bsp0", "-spd", "-ssc", "-scsUTF-8"] + Self.codePageArguments(codePage)
            let result = try self.readArchive(password: password, explicitType: explicitType,
                                              detection: detection, handle: handle) {
                switches + $0 + [url.standardizedFileURL.path, "@\(list.path)"]
            }
            try result.checkPassword(password)
            try result.checkSuccess(password: password)
            let lines = result.combinedOutput.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if lines.contains("No files to process") {
                throw ArchiveEngineError.unsupportedOperation(L10n.f("压缩包中找不到文件「%@」。", entryPath))
            }
        }
    }

    public func extractSingleFileToTemp(
        from url: URL, entryPath: String, destinationFile: URL, password: String? = nil,
        codePage: CodePageOption = .auto, explicitType: DetectedArchiveType? = nil,
        maxBytes: UInt64? = nil, taskHandle: ArchiveTaskHandle? = nil
    ) async throws -> URL {
        try await ArchiveProcess.perform(handle: taskHandle) { handle in
            guard !SmartExtractService.isSameFile(url, destinationFile) else {
                throw ArchiveEngineError.unsupportedOperation(L10n.s("请选择不同于原压缩包的临时文件位置。"))
            }
            if let maxBytes, try FastZipExtractor.shared.tryExtractPreview(
                archiveURL: url, entryPath: entryPath, destination: destinationFile, password: password,
                codePage: codePage, explicitType: explicitType, maxBytes: maxBytes, taskHandle: handle
            ) {
                try DownloadProvenance.propagate(from: url, to: [destinationFile])
                return destinationFile
            }
            try handle.checkCancellation()
            try Data().write(to: destinationFile, options: .atomic)
            var extracted = false
            defer { if !extracted { try? FileManager.default.removeItem(at: destinationFile) } }

            let output = try FileHandle(forWritingTo: destinationFile)
            defer { try? output.close() }
            let detection = Self.detectForRead(url, explicitType: explicitType)
            let list = try Self.makeListFile([entryPath])
            defer { try? FileManager.default.removeItem(at: list) }
            let switches = ["x", "-so", "-y", "-bso2", "-bsp0", "-spd", "-ssc", "-scsUTF-8"] + Self.codePageArguments(codePage)
            let result = try self.readArchive(password: password, explicitType: explicitType,
                                              detection: detection, handle: handle, output: output,
                                              maxOutputBytes: maxBytes) {
                switches + $0 + [url.standardizedFileURL.path, "@\(list.path)"]
            }
            try result.checkSuccess(password: password)
            if result.stderr.split(separator: "\n").contains("No files to process") {
                throw ArchiveEngineError.unsupportedOperation(L10n.f("压缩包中找不到文件「%@」。", entryPath))
            }
            try output.close()
            try DownloadProvenance.propagate(from: url, to: [destinationFile])
            extracted = true
            return destinationFile
        }
    }

    public func testIntegrity(
        at url: URL, password: String? = nil, explicitType: DetectedArchiveType? = nil,
        totalExpectedBytes: UInt64 = 0, taskHandle: ArchiveTaskHandle? = nil,
        onProgress: (@Sendable (ArchiveTaskProgress) -> Void)? = nil
    ) async throws -> IntegrityTestReport {
        try await ArchiveProcess.perform(handle: taskHandle) { handle in
            let start = ProcessInfo.processInfo.systemUptime
            let progress = ArchiveProgressReporter(title: L10n.s("正在验证压缩包"), totalBytes: totalExpectedBytes, callback: onProgress)
            let detection = Self.detectForRead(url, explicitType: explicitType)
            let result = try self.readArchive(password: password, explicitType: explicitType, detection: detection,
                                              handle: handle, progress: progress) {
                ["t", "-y", "-mmt=on", "-bsp1", "-bb1", "-spd"] + $0 + ["--", url.standardizedFileURL.path]
            }
            try result.checkPassword(password)
            let lines = result.stdout.split(separator: "\n")
            let declaredSize = Self.summaryNumber("Size:", in: lines)
            let files = Self.summaryNumber("Files:", in: lines).flatMap(Int.init(exactly:))
                ?? lines.count { $0.hasPrefix("T ") && !$0.hasSuffix("/") }
            if result.succeeded { progress.finish() }
            return IntegrityTestReport(
                archiveURL: url, passed: result.succeeded, testedFilesCount: files,
                totalUncompressedBytes: declaredSize ?? totalExpectedBytes,
                durationSeconds: ProcessInfo.processInfo.systemUptime - start,
                errors: result.succeeded || !result.diagnostics.isEmpty ? result.diagnostics : [result.failureMessage],
                rawSummary: result.combinedOutput
            )
        }
    }

    public func createArchive(
        sources: [URL], options: CompressionOptions, taskHandle: ArchiveTaskHandle? = nil,
        onProgress: (@Sendable (ArchiveTaskProgress) -> Void)? = nil
    ) async throws -> URL {
        try await ArchiveProcess.perform(handle: taskHandle) { handle in
            guard !sources.isEmpty else {
                throw ArchiveEngineError.unsupportedOperation(L10n.s("请选择要压缩的文件。"))
            }
            let fileManager = FileManager.default
            var requestedOutput = options.outputURL.standardizedFileURL
            if options.selfExtracting, options.format.supportsSelfExtracting,
               requestedOutput.pathExtension.lowercased() != "exe" {
                requestedOutput = requestedOutput.deletingPathExtension().appendingPathExtension("exe")
            }
            let outputParent = requestedOutput.deletingLastPathComponent()
            try fileManager.createDirectory(at: outputParent, withIntermediateDirectories: true)
            let temporary = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                appropriateFor: outputParent, create: true)
            defer { try? fileManager.removeItem(at: temporary) }
            let output = temporary.appendingPathComponent(requestedOutput.lastPathComponent)
            let progress = ArchiveProgressReporter(title: L10n.s("正在压缩"), callback: onProgress)
            if options.format == .tarGz || options.format == .tarBz2 || options.format == .tarXz {
                let temporary = try ArchiveProcess.makeTemporaryDirectory()
                defer { try? FileManager.default.removeItem(at: temporary) }
                let tar = temporary.appendingPathComponent(output.deletingPathExtension().lastPathComponent)
                let first = ArchiveProgressReporter(title: progress.title, range: 0...0.5, callback: onProgress)
                try self.addSources(sources, to: tar, switches: ["-ttar", "-mx=0"] +
                                    (options.excludeMacJunk ? Self.macJunkExclusions : []),
                                    password: nil, handle: handle, progress: first)
                first.finish()

                let type = options.format == .tarGz ? "gzip" : (options.format == .tarBz2 ? "bzip2" : "xz")
                let outerLevel = max(1, options.level.rawValue)
                let second = ArchiveProgressReporter(title: progress.title, range: 0.5...1, callback: onProgress)
                try self.addSources([tar], to: output, switches: ["-t\(type)", "-mx=\(outerLevel)"],
                                    password: nil, handle: handle, progress: second)
                let published = try Self.publishCreatedArchive(output, to: requestedOutput,
                                                               fileExtension: options.outputFileExtension,
                                                               isSplit: false, handle: handle)
                second.finish()
                return published
            }

            let password = options.password.flatMap { $0.isEmpty ? nil : $0 }
            if options.format == .zip, let password, !password.allSatisfy(\.isASCII) {
                throw ArchiveEngineError.unsupportedOperation(
                    L10n.s("ZIP 格式仅支持 ASCII 字符密码（英文、数字和常用符号）；如需使用中文或表情密码，请改用 7z 格式。")
                )
            }
            var switches = ["-t\(options.format.rawValue)", "-mx=\(options.level.rawValue)"]
            if password != nil {
                if options.format == .zip, options.useAES256 { switches.append("-mem=AES256") }
                if options.format == .sevenZip, options.encryptFileNames { switches.append("-mhe=on") }
            }
            let selfExtracting = options.selfExtracting && options.format.supportsSelfExtracting
            let comment = options.format.supportsComment
                ? options.comment.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } : nil
            let split = options.splitVolumeSizeMB.flatMap { $0 > 0 && options.format.supportsSplitVolumes ? $0 : nil }
            if split != nil, selfExtracting {
                throw ArchiveEngineError.unsupportedOperation(L10n.s("自解压包不支持分卷压缩。"))
            }
            if split != nil, comment != nil {
                throw ArchiveEngineError.unsupportedOperation(L10n.s("分卷压缩包暂不支持写入注释。"))
            }
            if let split { switches.append("-v\(split)m") }
            if options.excludeMacJunk { switches += Self.macJunkExclusions }
            if let comment { _ = try ArchiveCommentService.encodeZipComment(comment) }
            let sfxModule: URL?
            if selfExtracting {
                guard let module = self.sfxModuleURL else {
                    throw ArchiveEngineError.binaryNotFound("Resources/Bin/7z.sfx")
                }
                sfxModule = module
            } else {
                sfxModule = nil
            }
            // Self-extractors are assembled from a staged .7z so the published name always ends in .exe.
            let archiveOutput = sfxModule == nil ? output : temporary.appendingPathComponent("payload.7z")
            try self.addSources(sources, to: archiveOutput, switches: switches, password: password, handle: handle, progress: progress)
            if let sfxModule {
                try Self.assembleSelfExtractor(module: sfxModule, payload: archiveOutput, output: output, handle: handle)
            }
            if let comment {
                try ArchiveCommentService.writeZipComment(comment, to: output)
            }
            let published = try Self.publishCreatedArchive(output, to: requestedOutput,
                                                           fileExtension: options.outputFileExtension,
                                                           isSplit: split != nil, handle: handle)
            progress.finish()
            return published
        }
    }

    /// Writes `module + payload` (the documented `copy /b 7z.sfx + archive.7z archive.exe` layout).
    private static func assembleSelfExtractor(module: URL, payload: URL, output: URL, handle: ArchiveTaskHandle) throws {
        guard FileManager.default.createFile(atPath: output.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: output.path])
        }
        let writer = try FileHandle(forWritingTo: output)
        defer { try? writer.close() }
        for source in [module, payload] {
            let reader = try FileHandle(forReadingFrom: source)
            defer { try? reader.close() }
            while true {
                try handle.checkCancellation()
                guard let chunk = try reader.read(upToCount: 4 << 20), !chunk.isEmpty else { break }
                try writer.write(contentsOf: chunk)
            }
        }
        try writer.synchronize()
    }

    private static func publishCreatedArchive(_ staged: URL, to requested: URL, fileExtension: String,
                                              isSplit: Bool, handle: ArchiveTaskHandle) throws -> URL {
        let fileManager = FileManager.default
        let stagedParent = staged.deletingLastPathComponent()
        let volumeSuffixes: [String]
        if isSplit {
            let prefix = staged.lastPathComponent + "."
            let volumes = try fileManager.contentsOfDirectory(atPath: stagedParent.path)
                .filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count - 1)) }
            guard volumes.contains(".001") else { throw CocoaError(.fileReadNoSuchFile) }
            // Publish the primary volume last, after all of its siblings are available.
            volumeSuffixes = volumes.filter { $0 != ".001" }.sorted() + [".001"]
        } else {
            volumeSuffixes = [""]
        }
        let parent = requested.deletingLastPathComponent()
        let name = requested.lastPathComponent
        let formatExtension = ".\(fileExtension)"
        let ext = name.lowercased().hasSuffix(formatExtension) ? String(name.suffix(formatExtension.count)) :
            (requested.pathExtension.isEmpty ? "" : ".\(requested.pathExtension)")
        let stem = String(name.dropLast(ext.count))
        let reservedSuffixes = isSplit ? [""] + volumeSuffixes : ["", ".001"]
        var suffix = 1
        while true {
            try handle.checkCancellation()
            let candidate = suffix == 1 ? name : "\(stem) (\(suffix))\(ext)"
            var info = stat()
            let collision = reservedSuffixes.contains { volume in
                lstat(parent.appendingPathComponent(candidate + volume).path, &info) == 0
            }
            if collision {
                suffix += 1
                continue
            }
            var published: [(source: URL, target: URL)] = []
            do {
                for volume in volumeSuffixes {
                    try handle.checkCancellation()
                    let source = stagedParent.appendingPathComponent(staged.lastPathComponent + volume)
                    let target = parent.appendingPathComponent(candidate + volume)
                    try publishNewFile(source, to: target)
                    published.append((source, target))
                }
                return parent.appendingPathComponent(candidate + (isSplit ? ".001" : ""))
            } catch let posix as POSIXError where posix.code == .EEXIST {
                for pair in published.reversed() {
                    if rename(pair.target.path, pair.source.path) != 0 {
                        try? fileManager.removeItem(at: pair.target)
                    }
                }
                suffix += 1
                continue
            } catch {
                for pair in published.reversed() { try? fileManager.removeItem(at: pair.target) }
                throw error
            }
        }
    }

    private static func publishNewFile(_ source: URL, to target: URL) throws {
        if renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 { return }
        let error = errno
        guard error == ENOTSUP || error == EINVAL else {
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
        // Reserve the name before renaming on volumes without RENAME_EXCL support.
        let fd = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        close(fd)
        if rename(source.path, target.path) != 0 {
            let renameError = errno
            _ = unlink(target.path)
            throw POSIXError(POSIXErrorCode(rawValue: renameError) ?? .EIO)
        }
    }

    public func addFiles(
        to archiveURL: URL, files: [URL], targetSubdirectory: String = "", password: String? = nil,
        taskHandle: ArchiveTaskHandle? = nil, onProgress: (@Sendable (ArchiveTaskProgress) -> Void)? = nil
    ) async throws {
        guard !files.isEmpty else { return }
        try await ArchiveProcess.perform(handle: taskHandle) { handle in
            let progress = ArchiveProgressReporter(title: L10n.s("正在添加文件"), callback: onProgress)
            if targetSubdirectory.isEmpty {
                try self.addSources(files, to: archiveURL, switches: [], password: password, handle: handle, progress: progress)
            } else {
                guard let components = SmartExtractService.safeUTF8PathComponents(of: targetSubdirectory),
                      !components.isEmpty else {
                    throw ArchiveEngineError.unsupportedOperation(L10n.f("无效的压缩包目录「%@」。", targetSubdirectory))
                }
                let staging = try ArchiveProcess.makeTemporaryDirectory()
                defer { try? FileManager.default.removeItem(at: staging) }
                let folder = components.joined(separator: "/")
                let target = staging.appendingPathComponent(folder, isDirectory: true)
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                var stagedPaths: [String] = []
                var usedNames: Set<String> = []
                for file in files {
                    try handle.checkCancellation()
                    let rawName = file.lastPathComponent
                    var name = rawName
                    if usedNames.contains(name.lowercased()) {
                        let ext = file.pathExtension
                        let stem = ext.isEmpty ? rawName : (rawName as NSString).deletingPathExtension
                        var idx = 2
                        repeat {
                            name = ext.isEmpty ? "\(stem) (\(idx))" : "\(stem) (\(idx)).\(ext)"
                            idx += 1
                        } while usedNames.contains(name.lowercased())
                    }
                    usedNames.insert(name.lowercased())
                    try FileManager.default.createSymbolicLink(at: target.appendingPathComponent(name), withDestinationURL: file)
                    stagedPaths.append("\(folder)/\(name)")
                }
                let transport = PasswordTransport.forWrite(password)
                let arguments = ["a", "-y", "-bsp1", "-spd"] + transport.flags
                let result = try self.run(arguments + ["--", archiveURL.standardizedFileURL.path] + stagedPaths, handle: handle,
                                          currentDirectory: staging, progress: progress, stdinPassword: transport.stdin)
                try result.checkSuccess(password: password)
            }
            progress.finish()
        }
    }

    public func deleteEntries(
        from archiveURL: URL, entryPaths: [String], password: String? = nil,
        taskHandle: ArchiveTaskHandle? = nil, onProgress: (@Sendable (ArchiveTaskProgress) -> Void)? = nil
    ) async throws {
        try await ArchiveProcess.perform(handle: taskHandle) { handle in
            guard !entryPaths.isEmpty else { return }
            let list = try Self.makeListFile(entryPaths)
            defer { try? FileManager.default.removeItem(at: list) }
            let transport = PasswordTransport.forWrite(password)
            let progress = onProgress.map { ArchiveProgressReporter(title: L10n.f("正在删除 %d 个项目", entryPaths.count), callback: $0) }
            let switches = ["d", "-y", "-bsp1", "-spd", "-ssc", "-scsUTF-8"] + transport.flags
            let result = try self.run(switches + [archiveURL.standardizedFileURL.path, "@\(list.standardizedFileURL.path)"],
                                      handle: handle, progress: progress, stdinPassword: transport.stdin)
            try result.checkSuccess(password: password)
            progress?.finish()
        }
    }

    public func renameEntry(
        in archiveURL: URL, oldPath: String, newPath: String, password: String? = nil,
        taskHandle: ArchiveTaskHandle? = nil, onProgress: (@Sendable (ArchiveTaskProgress) -> Void)? = nil
    ) async throws {
        try await ArchiveProcess.perform(handle: taskHandle) { handle in
            let transport = PasswordTransport.forWrite(password)
            let progress = onProgress.map { ArchiveProgressReporter(title: L10n.f("正在重命名为 %@", (newPath as NSString).lastPathComponent), callback: $0) }
            let switches = ["rn", "-y", "-bsp1", "-spd", "-ssc"] + transport.flags
            let result = try self.run(switches + ["--", archiveURL.standardizedFileURL.path, oldPath, newPath], handle: handle,
                                      progress: progress, stdinPassword: transport.stdin)
            try result.checkSuccess(password: password)
            progress?.finish()
        }
    }

    // MARK: - Command construction

    private static let macJunkExclusions = [
        "-xr!__MACOSX", "-xr!.DS_Store", "-xr!*/__MACOSX", "-xr!*/.DS_Store",
        "-xr!._*", "-xr!*/._*"
    ]

    private static func codePageArguments(_ codePage: CodePageOption) -> [String] {
        codePage.sevenZipFlag.map { [$0] } ?? []
    }


    private static func makeListFile(_ paths: [String]) throws -> URL {
        guard paths.allSatisfy({ !$0.isEmpty && !$0.contains("\r") && !$0.contains("\n") }) else {
            throw ArchiveEngineError.unsupportedOperation(L10n.s("文件列表不能包含空路径或换行符。"))
        }
        // 7zz strips surrounding whitespace and then removes one pair of double quotes.
        let content = paths.map { "\"\($0)\"\n" }.joined()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try Data(content.utf8).write(to: url, options: .withoutOverwriting)
        return url
    }

    private func addSources(
        _ sources: [URL], to output: URL, switches: [String], password: String?,
        handle: ArchiveTaskHandle, progress: ArchiveProgressReporter
    ) throws {
        let parent = sources.first?.deletingLastPathComponent().standardizedFileURL
        let sharedParent = sources.allSatisfy { $0.deletingLastPathComponent().standardizedFileURL == parent } ? parent : nil
        let paths = sources.map { sharedParent == nil ? $0.standardizedFileURL.path : $0.lastPathComponent }
        let transport = PasswordTransport.forWrite(password)
        let outputPath = output.standardizedFileURL.path
        let hasWildcardExclusions = switches.contains { $0.hasPrefix("-xr!") && ($0.contains("*") || $0.contains("?")) }
        let anyWildcardPath = outputPath.contains("*") || outputPath.contains("?") ||
            paths.contains { $0.contains("*") || $0.contains("?") }
        // 7-Zip's -spd disables wildcards in -xr! switches as well; keep -spd whenever any literal
        // source/output path contains '*'/'?' or when no wildcard exclusions are requested.
        let useSpd = anyWildcardPath || !hasWildcardExclusions
        var arguments = ["a", "-y", "-bsp1"]
        if useSpd { arguments.append("-spd") }
        arguments += switches + transport.flags
        let result = try run(arguments + ["--", outputPath] + paths, handle: handle,
                             currentDirectory: sharedParent, progress: progress, stdinPassword: transport.stdin)
        try result.checkSuccess(password: password)
    }

    private static func detectForRead(_ url: URL, explicitType: DetectedArchiveType?) -> PolyglotDetectionResult? {
        guard explicitType == nil || explicitType == .zip else { return nil }
        let path = url.standardizedFileURL.path
        let identity = FastZipExtractor.IndexIdentity.readArchive(at: url)
        let detection: PolyglotDetectionResult?
        if let identity, let cached = polyglotCacheLock.withLock({ polyglotCache[path] }), cached.identity == identity {
            detection = cached.result
        } else {
            let computed = PolyglotDetector.detect(url: url)
            if let identity, FastZipExtractor.IndexIdentity.readArchive(at: url) == identity {
                polyglotCacheLock.withLock {
                    if polyglotCache.count >= 64 { polyglotCache.removeAll(keepingCapacity: true) }
                    polyglotCache[path] = (identity, computed)
                }
            }
            detection = computed
        }
        return explicitType == nil || detection?.archiveType == explicitType ? detection : nil
    }

    private func readArchive(
        password: String?, explicitType: DetectedArchiveType?, detection: PolyglotDetectionResult?,
        handle: ArchiveTaskHandle, progress: ArchiveProgressReporter? = nil, output: FileHandle? = nil,
        maxOutputBytes: UInt64? = nil,
        arguments: ([String]) -> [String]
    ) throws -> ArchiveProcessResult {
        let detectedType = detection?.archiveType
        let forceDetectedType = detection.map { $0.payloadOffset > 0 || $0.isDisguised } ?? false
        let type = explicitType ?? (forceDetectedType ? detectedType : nil)
        let transport = PasswordTransport.forRead(password)

        func run(with type: DetectedArchiveType?) throws -> ArchiveProcessResult {
            var flags = type.map { ["-t\($0.sevenZipTypeFlag)"] } ?? []
            if type == .zip, let detection, detection.archiveType == .zip,
               detection.payloadOffset >= 8 * 1024 * 1024 {
                // Extend 7-Zip's 8 MiB search only as far as the ZIP header we located.
                flags = ["-tzip:s\(detection.payloadOffset + 1)b"]
            }
            var result = try self.run(arguments(flags + transport.flags), handle: handle, output: output,
                                      maxOutputBytes: maxOutputBytes, progress: progress, stdinPassword: transport.stdin)
            result.typeArguments = flags
            return result
        }

        let result = try run(with: type)
        guard !result.succeeded, !result.passwordFailure else { return result }
        let fallbackType: DetectedArchiveType
        switch type {
        case nil:
            guard let detectedType else { return result }
            fallbackType = detectedType
        case .rar?:
            guard result.cannotOpenAsArchive else { return result }
            fallbackType = .rar5
        default:
            return result
        }
        if let output {
            try output.truncate(atOffset: 0)
            try output.seek(toOffset: 0)
        }
        let fallback = try run(with: fallbackType)
        return fallback.cannotOpenAsArchive && type == .rar ? result : fallback
    }

    func run(
        _ arguments: [String], handle: ArchiveTaskHandle, currentDirectory: URL? = nil,
        output: FileHandle? = nil, maxOutputBytes: UInt64? = nil, progress: ArchiveProgressReporter? = nil,
        stdinPassword: String? = nil
    ) throws -> ArchiveProcessResult {
        guard let binaryURL else { throw ArchiveEngineError.binaryNotFound("Resources/Bin/7zz") }
        var arguments = arguments
        arguments.insert("-sccUTF-8", at: 1)
        guard let stdinPassword else {
            return try ArchiveProcess.run(binaryURL, arguments: arguments, handle: handle,
                                          currentDirectory: currentDirectory, output: output,
                                          maxOutputBytes: maxOutputBytes, progress: progress)
        }
        // Secrets travel over stdin (7-Zip's interactive prompt), never the command line that `ps` and other local
        // processes can read. Writing on a background thread supports arbitrarily long single-line passwords without
        // deadlocking the pipe buffer.
        let input = Pipe()
        let payload = Data(stdinPassword.utf8)
        let writerHandle = input.fileHandleForWriting
        let readerHandle = input.fileHandleForReading
        defer { try? readerHandle.close() }
        return try ArchiveProcess.run(
            binaryURL, arguments: arguments, handle: handle,
            currentDirectory: currentDirectory, input: readerHandle,
            afterLaunch: {
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { try? writerHandle.close() }
                    let fd = writerHandle.fileDescriptor
                    // SO_NOSIGPIPE only applies to sockets; a pipe needs F_SETNOSIGPIPE so that 7-Zip exiting
                    // early (wrong password, corrupt archive) yields EPIPE here instead of killing the app.
                    _ = fcntl(fd, F_SETNOSIGPIPE, 1)
                    payload.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress else { return }
                        var offset = 0
                        while offset < raw.count {
                            let written = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                            if written > 0 {
                                offset += written
                            } else if written < 0 && errno == EINTR {
                                continue
                            } else {
                                break   // EPIPE: 7-Zip stopped reading; the exit code reports the failure.
                            }
                        }
                    }
                }
            },
            output: output, maxOutputBytes: maxOutputBytes, progress: progress
        )
        .withoutPasswordPrompts()
    }

    // MARK: - Technical listing

    private static let singleStreamArchiveTypes: Set<String> = [
        "bzip2", "xz", "gzip", "lzma", "zstd", "lz4", "brotli", "compress"
    ]

    private static func synthesizedSingleStreamEntryName(for archiveURL: URL) -> String {
        let filename = archiveURL.lastPathComponent
        let lower = filename.lowercased()
        let tarAliases = [".tar.bz2", ".tar.xz", ".tar.gz", ".tar.lzma", ".tar.zst", ".tar.lz4", ".tar.br"]
        for suffix in tarAliases where lower.hasSuffix(suffix) {
            let trimmed = String(filename.dropLast(suffix.count - 4)) // keep ".tar"
            if !trimmed.isEmpty { return trimmed }
        }
        let compoundTar = [".tbz2", ".tbz", ".txz", ".tgz", ".tlz", ".tzst", ".taz"]
        for suffix in compoundTar where lower.hasSuffix(suffix) {
            let stem = String(filename.dropLast(suffix.count))
            if !stem.isEmpty { return stem + ".tar" }
        }
        let singleExts = [".bz2", ".xz", ".gz", ".lzma", ".zst", ".lz4", ".br", ".z"]
        for suffix in singleExts where lower.hasSuffix(suffix) {
            let stem = String(filename.dropLast(suffix.count))
            if !stem.isEmpty { return stem }
        }
        return filename
    }

    private struct RawEntryRecord {
        var path: String = ""
        var size: String?
        var packedSize: String?
        var block: String?
        var folder: String?
        var attributes: String?
        var mode: String?
        var modified: String?
        var encrypted: String?
        var crc: String?
        var method: String?
        var characteristics: String?
        var hasAnyField: Bool = false

        mutating func set(_ key: Substring, _ value: String) {
            hasAnyField = true
            switch key {
            case "Path": path = value
            case "Size": size = value
            case "Packed Size": packedSize = value
            case "Block": block = value
            case "Folder": folder = value
            case "Attributes": attributes = value
            case "Mode": mode = value
            case "Modified": modified = value
            case "Encrypted": encrypted = value
            case "CRC": crc = value
            case "Method": method = value
            case "Characteristics": characteristics = value
            default: break
            }
        }
    }

    private static func parseListing(
        _ output: String, archiveURL: URL, codePage: CodePageOption
    ) -> (properties: [String: String], entries: [ArchiveEntry], isSplitVolume: Bool, hasZip64Entry: Bool) {
        enum Section { case preamble, metadata, entries }
        var section = Section.preamble
        var properties: [String: String] = [:]
        var isSplitVolume = false
        var hasZip64Entry = false
        var current = RawEntryRecord()
        var rawRecords: [(record: RawEntryRecord, path: String, isUTF8Declared: Bool)] = []
        // Walk stdout without materializing one Substring per property. A lookahead
        // cursor can scan a multiline comment without consuming a malformed block.
        var lines = ListingLines(remaining: output[...])
        let slashes = CharacterSet(charactersIn: "/")
        let dateParser = DateFormatter()
        dateParser.locale = Locale(identifier: "en_US_POSIX")
        dateParser.calendar = Calendar(identifier: .gregorian)
        dateParser.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var previousDateText: String?
        var previousDate: Date?

        func recordMetadataSplitState() {
            if properties["Type"]?.caseInsensitiveCompare("Split") == .orderedSame {
                isSplitVolume = true
            } else if let volumesText = properties["Volumes"], let count = Int(volumesText), count > 1 {
                isSplitVolume = true
            }
        }

        func finishRawEntry() {
            defer { current = RawEntryRecord() }
            guard current.hasAnyField else { return }
            let path: String
            if !current.path.isEmpty {
                path = current.path
            } else if rawRecords.isEmpty,
                      let archiveType = properties["Type"]?.lowercased(),
                      singleStreamArchiveTypes.contains(archiveType) {
                path = synthesizedSingleStreamEntryName(for: archiveURL)
            } else {
                return
            }
            let characteristics = current.characteristics ?? ""
            if characteristics.localizedCaseInsensitiveContains("Zip64") {
                hasZip64Entry = true
            }
            let isUTF8Declared = characteristics.localizedCaseInsensitiveContains("UTF")
            rawRecords.append((record: current, path: path, isUTF8Declared: isUTF8Declared))
        }

        while let line = lines.next() {
            // Multi-line values (archive / entry comments) are printed as a `{ … }` block and may contain
            // separator-looking lines such as `--`, so they must be consumed before section handling.
            if line.hasSuffix(" = "), let block = lines.readBlock(key: line.dropLast(3)) {
                if section == .metadata {
                    properties[block.key] = block.value
                } else if section == .entries {
                    current.set(Substring(block.key), block.value)
                }
                continue
            }
            if section != .entries {
                switch line {
                case "--":
                    recordMetadataSplitState()
                    section = .metadata
                    properties.removeAll(keepingCapacity: true)
                case "----------":
                    recordMetadataSplitState()
                    section = .entries
                default:
                    if section == .metadata, let delimiter = line.range(of: " = ") {
                        properties[String(line[..<delimiter.lowerBound])] = String(line[delimiter.upperBound...])
                    }
                }
            } else if line.isEmpty {
                finishRawEntry()
            } else if let delimiter = line.range(of: " = ") {
                current.set(line[..<delimiter.lowerBound], String(line[delimiter.upperBound...]))
            }
        }
        recordMetadataSplitState()
        finishRawEntry()

        // Re-decode legacy non-UTF-8 filenames on macOS (7zz ignores -mcp=<id> on POSIX).
        let archiveTypeLower = properties["Type"]?.lowercased() ?? ""
        let isLegacyCodePageArchive = ["zip", "tar", "lzh", "arj", "cab", "cpio"].contains(archiveTypeLower)
        let hasEscapedBytes = rawRecords.contains { LegacyCodePageDecoder.hasSevenZipEscapedBytes($0.path) }
        let shouldRedecode = hasEscapedBytes || (isLegacyCodePageArchive && codePage != .auto && codePage != .utf8)
        let resolvedEncoding: String.Encoding?
        if shouldRedecode {
            let candidateBytes = rawRecords
                .filter { !$0.isUTF8Declared }
                .map { LegacyCodePageDecoder.rawBytes(fromSevenZipPath: $0.path) }
            resolvedEncoding = LegacyCodePageDecoder.resolveEncoding(for: candidateBytes, requested: codePage)
        } else {
            resolvedEncoding = nil
        }

        let displayPaths: [String] = rawRecords.map { item in
            if let encoding = resolvedEncoding, !item.isUTF8Declared {
                let raw = LegacyCodePageDecoder.rawBytes(fromSevenZipPath: item.path)
                if raw.contains(where: { $0 >= 0x80 }),
                   let decoded = LegacyCodePageDecoder.decode(raw, encoding: encoding) {
                    return decoded
                }
            }
            return item.path
        }

        // Reserve real paths so a generated suffix cannot shadow an entry named e.g. "image#2".
        let naturalIDs = Set(displayPaths.map { $0.trimmingCharacters(in: slashes) })
        var entries: [ArchiveEntry] = []
        entries.reserveCapacity(rawRecords.count)
        var seenCounts: [String: Int] = [:]
        seenCounts.reserveCapacity(rawRecords.count)
        // 7-Zip reports a shared (solid) block's whole packed size on its first file and leaves the others blank,
        // so no file in such a block has a size of its own. A block holding a single file reports a real one.
        let sharedBlocks = Set(rawRecords.compactMap { item -> String? in
            guard let block = item.record.block, !block.isEmpty,
                  UInt64(item.record.packedSize ?? "") == nil,
                  UInt64(item.record.size ?? "") ?? 0 > 0 else { return nil }
            return block
        })

        for (index, item) in rawRecords.enumerated() {
            let f = item.record
            let path = item.path
            let displayPath = displayPaths[index]
            let attributes = f.attributes ?? f.mode
            let isDirectory = f.folder.map { $0 == "+" } ?? (
                attributes?.split(separator: " ").first?.first == "D" || attributes?.hasPrefix("d") == true ||
                    path.hasSuffix("/")
            )
            let modifiedText = f.modified
            if modifiedText != previousDateText {
                previousDateText = modifiedText
                previousDate = modifiedText.flatMap { value -> Date? in
                    guard let date = dateParser.date(from: String(value.prefix(19))) else { return nil }
                    let suffix = value.dropFirst(19)
                    guard suffix.first == ".", let fraction = Double("0" + suffix) else { return date }
                    return date.addingTimeInterval(fraction)
                }
            }
            let normalized = displayPath.trimmingCharacters(in: slashes)
            var count = seenCounts[normalized, default: 0] + 1
            var uniqueID = normalized
            if count > 1 {
                uniqueID = "\(normalized)#\(count)"
                while naturalIDs.contains(uniqueID) {
                    count += 1
                    uniqueID = "\(normalized)#\(count)"
                }
            }
            seenCounts[normalized] = count
            let entrySize = UInt64(f.size ?? "")
            let listedPacked = UInt64(f.packedSize ?? "")
            if entrySize ?? 0 > UInt64(UInt32.max) || listedPacked ?? 0 > UInt64(UInt32.max) {
                hasZip64Entry = true
            }
            entries.append(ArchiveEntry(
                id: uniqueID, path: path, displayPath: displayPath, isDirectory: isDirectory,
                size: entrySize, packedSize: f.block.map(sharedBlocks.contains) == true ? nil : listedPacked,
                modifiedDate: previousDate,
                isEncrypted: f.encrypted == "+", crc: f.crc.flatMap { $0.isEmpty ? nil : $0 },
                method: f.method.flatMap { $0.isEmpty ? nil : $0 }, attributes: attributes
            ))
        }

        return (properties, entries, isSplitVolume, hasZip64Entry)
    }

    private struct ListingLines {
        var remaining: Substring

        mutating func next() -> Substring? {
            guard !remaining.isEmpty else { return nil }
            guard let newline = remaining.utf8.firstIndex(of: 10) else {
                defer { remaining = "" }
                return remaining
            }
            let line = remaining[..<newline]
            remaining = remaining[remaining.utf8.index(after: newline)...]
            return line
        }

        mutating func readBlock(key: Substring) -> (key: String, value: String)? {
            guard remaining.hasPrefix("{\n") else { return nil }
            var cursor = self
            _ = cursor.next()
            var body: [Substring] = []
            while let line = cursor.next() {
                if line == "}" {
                    var lookahead = cursor
                    if SevenZipEngine.isBlockTerminator(lookahead.next()) {
                        self = cursor
                        return (String(key), body.joined(separator: "\n"))
                    }
                }
                body.append(line)
            }
            return nil
        }
    }

    private static func isBlockTerminator(_ next: Substring?) -> Bool {
        guard let next else { return true }
        if next.isEmpty || next == "--" || next == "----------" { return true }
        guard let delimiter = next.range(of: " = ") else { return false }
        let key = next[..<delimiter.lowerBound]
        return !key.isEmpty && key.count <= 48 && key.first?.isUppercase == true &&
            key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == " " || $0 == "-") }
    }

    private static func summaryNumber(_ prefix: String, in lines: [Substring]) -> UInt64? {
        guard let line = lines.last(where: { $0.hasPrefix(prefix) }) else { return nil }
        return UInt64(line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces))
    }
}

// MARK: - Subprocess and progress shared by extraction and repair

/// Decides how a password reaches 7-Zip. Passwords are written to 7-Zip's interactive prompt over stdin so they never
/// appear on the command line, where any local process (`ps`, Activity Monitor, endpoint auditing) can read them.
/// Read commands omit `-p` to make 7-Zip prompt; write commands pass an empty `-p`, which makes 7-Zip prompt for the
/// new password. Without a password, read commands keep an empty `-p` so 7-Zip fails fast instead of waiting for
/// input. Passwords that cannot be sent as a single line fall back to the command line.
struct PasswordTransport: Equatable {
    let flags: [String]
    let stdin: String?

    private static let promptRepeats = 4     // update commands may prompt more than once (open + write)

    static func forRead(_ password: String?) -> PasswordTransport {
        guard let password, !password.isEmpty else { return PasswordTransport(flags: ["-p"], stdin: nil) }
        return make(password, flags: [])
    }

    static func forWrite(_ password: String?) -> PasswordTransport {
        guard let password, !password.isEmpty else { return PasswordTransport(flags: [], stdin: nil) }
        return make(password, flags: ["-p"])
    }

    /// Upper bound for a password, in UTF-8 bytes. 7-Zip itself cannot use more than a few thousand characters, and
    /// a bound keeps the stdin payload (written `promptRepeats` times) and any argv fallback small.
    static let maxPasswordBytes = 8 * 1024

    private static func make(_ password: String, flags: [String]) -> PasswordTransport {
        var password = password
        if password.utf8.count > maxPasswordBytes {
            // Trim on a character boundary; such a password cannot match any real archive anyway.
            var bytes = 0
            password = String(password.prefix { character in
                bytes += character.utf8.count
                return bytes <= maxPasswordBytes
            })
        }
        let singleLine = !password.contains("\n") && !password.contains("\r")
        guard singleLine else {
            return PasswordTransport(flags: ["-p\(password)"], stdin: nil)
        }
        let stdin = String(repeating: password + "\n", count: promptRepeats)
        return PasswordTransport(flags: flags, stdin: stdin)
    }
}

struct ArchiveProcessResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
    var typeArguments: [String] = []

    /// Removes 7-Zip's interactive password prompts so they are not mistaken for password failures. Only lines that
    /// carried a prompt are touched: blank lines are record separators in `l -slt` output.
    func withoutPasswordPrompts() -> ArchiveProcessResult {
        func strip(_ text: String) -> String {
            guard text.range(of: " password", options: .caseInsensitive) != nil else { return text }
            var kept: [Substring] = []
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                let trimmed = line.drop { $0 == " " || $0 == "\t" }
                let lower = trimmed.lowercased()
                guard lower.hasPrefix("enter password") || lower.hasPrefix("verify password"),
                      let colon = trimmed.firstIndex(of: ":") else {
                    kept.append(line)
                    continue
                }
                let rest = trimmed[trimmed.index(after: colon)...].drop { $0 == " " || $0 == "\t" }
                if !rest.isEmpty { kept.append(rest) }
            }
            return kept.joined(separator: "\n")
        }
        var result = ArchiveProcessResult(exitCode: exitCode, stdout: strip(stdout), stderr: strip(stderr))
        result.typeArguments = typeArguments
        return result
    }

    var succeeded: Bool { exitCode == 0 }
    var combinedOutput: String { [stdout, stderr].filter { !$0.isEmpty }.joined(separator: "\n") }
    var failure: ArchiveEngineError { .commandFailed(exitCode: exitCode, stderr: failureMessage) }

    var failureMessage: String {
        let lines = diagnostics
        if !lines.isEmpty { return lines.joined(separator: "\n") }
        return stderr.isEmpty ? stdout : stderr
    }

    var diagnostics: [String] {
        var seen: Set<String> = []
        return combinedOutput.split(separator: "\n").compactMap { line in
            let value = String(line.drop(while: \.isWhitespace))
            let lower = value.lowercased()
            let markers = ["error:", "open error:", "warning:", "cannot open", "can not open", "unexpected end",
                           "headers error", "crc failed", "data error", "enter password", "wrong password",
                           "break signaled", "is not archive"]
            guard markers.contains(where: { lower.hasPrefix($0) }), seen.insert(value).inserted else { return nil }
            return value
        }
    }

    var passwordFailure: Bool {
        guard !succeeded else { return false }
        return diagnostics.contains { line in
            let lower = line.lowercased()
            let message = lower.hasPrefix("error: ") ? String(lower.dropFirst("error: ".count)) : lower
            let encryptedArchive = ["cannot open encrypted archive", "can not open encrypted archive"]
            if message.hasPrefix("enter password") || message.hasPrefix("wrong password") ||
                message.hasPrefix("data error in encrypted file") || message.hasPrefix("crc failed in encrypted file") ||
                encryptedArchive.contains(where: message.hasPrefix) {
                return true
            }
            // Archive-level errors put the archive path before the reason, unlike per-entry errors.
            guard !message.hasPrefix("crc failed"), !message.hasPrefix("data error"),
                  let separator = message.range(of: " : ", options: .backwards) else { return false }
            return encryptedArchive.contains(where: message[separator.upperBound...].hasPrefix)
        }
    }

    var cannotOpenAsArchive: Bool {
        diagnostics.contains { line in
            let message = line.lowercased()
            if message == "is not archive" { return true }
            return (message.contains("cannot open") || message.contains("can not open")) &&
                (message.contains("as archive") || message.contains("as ["))
        }
    }

    func checkPassword(_ password: String?) throws {
        if passwordFailure { throw (password?.isEmpty ?? true) ? ArchiveEngineError.passwordRequired : ArchiveEngineError.wrongPassword }
    }

    func checkSuccess(password: String?) throws {
        try checkPassword(password)
        if !succeeded { throw failure }
    }
}

enum ArchiveProcess {
    static func perform<Value: Sendable>(
        handle: ArchiveTaskHandle? = nil, _ work: @escaping @Sendable (ArchiveTaskHandle) throws -> Value
    ) async throws -> Value {
        let handle = handle ?? ArchiveTaskHandle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result {
                        try handle.checkCancellation()
                        return try work(handle)
                    })
                }
            }
        } onCancel: {
            handle.cancel()
        }
    }

    static func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return directory
    }

    static func run(
        _ executable: URL, arguments: [String], handle: ArchiveTaskHandle,
        currentDirectory: URL? = nil, input: FileHandle = .nullDevice, afterLaunch: (() -> Void)? = nil,
        output: FileHandle? = nil, maxOutputBytes: UInt64? = nil, progress: ArchiveProgressReporter? = nil
    ) throws -> ArchiveProcessResult {
        try handle.checkCancellation()
        let process = Process()
        let useStdoutPipe = (output == nil) || (maxOutputBytes != nil)
        let stdout: Pipe? = useStdoutPipe ? Pipe() : nil
        let stderr = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory
        process.standardInput = input
        process.standardOutput = stdout ?? (output as Any)
        process.standardError = stderr
        try process.run()
        afterLaunch?()
        handle.attach(process: process)
        try? stdout?.fileHandleForWriting.close()
        try? stderr.fileHandleForWriting.close()

        let errorReader = PipeReader(isProgressStream: false)
        let group = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            errorReader.drain(from: stderr.fileHandleForReading)
        }
        defer {
            if process.isRunning { process.terminate() }
            try? stdout?.fileHandleForReading.close()
            process.waitUntilExit()
            group.wait()
            try? stderr.fileHandleForReading.close()
            handle.detach(process: process)
        }
        let outputReader = PipeReader(isProgressStream: progress != nil)
        var exceededLimit = false
        if let stdout {
            if let destination = output, let limit = maxOutputBytes {
                let reader = stdout.fileHandleForReading
                var written: UInt64 = 0
                while let chunk = try reader.read(upToCount: 65_536), !chunk.isEmpty {
                    let (next, overflow) = written.addingReportingOverflow(UInt64(chunk.count))
                    if overflow || next > limit {
                        exceededLimit = true
                        if process.isRunning { process.terminate() }
                        try? reader.close()
                        break
                    }
                    try destination.write(contentsOf: chunk)
                    written = next
                }
            } else {
                try outputReader.read(from: stdout.fileHandleForReading, progress: progress)
            }
        }
        process.waitUntilExit()
        group.wait()
        if exceededLimit {
            throw ArchiveEngineError.unsupportedOperation(L10n.s("此文件超过 512 MB 的预览大小上限。"))
        }
        try handle.checkCancellation()
        if let error = errorReader.readError { throw error }
        return ArchiveProcessResult(exitCode: process.terminationStatus, stdout: outputReader.output, stderr: errorReader.output)
    }

    private final class PipeReader: @unchecked Sendable {
        private let isProgressStream: Bool
        private var captured = Data()
        private(set) var readError: Error?

        init(isProgressStream: Bool) {
            self.isProgressStream = isProgressStream
        }

        var output: String {
            let text = String(decoding: captured, as: UTF8.self)
            return captured.contains(0x0D) ? text.replacingOccurrences(of: "\r\n", with: "\n") : text
        }

        func drain(from file: FileHandle) {
            defer { try? file.close() }
            do { try read(from: file) } catch { readError = error }
        }

        // Each reader is confined to a single worker until that worker finishes.
        // Use POSIX `read(2)` instead of `FileHandle.read(upToCount:)` because Foundation loops
        // until the full requested count or EOF, which starves `-bsp1` progress updates on pipes.
        func read(from file: FileHandle, progress: ArchiveProgressReporter? = nil) throws {
            let fd = file.fileDescriptor
            var buffer = [UInt8](repeating: 0, count: isProgressStream ? 4_096 : 65_536)
            var pending = Data()
            var lastProvisionalLine: String?
            while true {
                let n = buffer.withUnsafeMutableBytes { raw -> ssize_t in
                    guard let base = raw.baseAddress else { return 0 }
                    return Darwin.read(fd, base, raw.count)
                }
                if n < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                if n == 0 { break }
                if !isProgressStream {
                    captured.append(buffer, count: n)
                    continue
                }
                var start = 0
                for index in 0..<n {
                    let byte = buffer[index]
                    guard byte == 8 || byte == 10 || byte == 13 else { continue }
                    if index > start {
                        pending.append(contentsOf: buffer[start..<index])
                    }
                    start = index + 1
                    if !pending.isEmpty {
                        let line = String(decoding: pending, as: UTF8.self)
                        let alreadyEmitted = (lastProvisionalLine == line)
                        let consumed = alreadyEmitted || (progress?.consume(line) == true)
                        if !consumed && !line.trimmingCharacters(in: .whitespaces).isEmpty {
                            captured.append(pending)
                            captured.append(10)
                        }
                        pending.removeAll(keepingCapacity: true)
                        lastProvisionalLine = nil
                    }
                }
                if start < n {
                    pending.append(contentsOf: buffer[start..<n])
                    // 7-Zip writes progress updates like `\b...\b 42% - file` without a trailing delimiter.
                    // Emit a provisional update without clearing `pending`, so split reads never leak fragments.
                    if let progress, !pending.isEmpty, pending.contains(0x25) {
                        let line = String(decoding: pending, as: UTF8.self)
                        if line != lastProvisionalLine, progress.consume(line) {
                            lastProvisionalLine = line
                        }
                    }
                }
            }
            if !pending.isEmpty {
                if isProgressStream {
                    let line = String(decoding: pending, as: UTF8.self)
                    let consumed = (lastProvisionalLine == line) || (progress?.consume(line) == true)
                    if !consumed && !line.trimmingCharacters(in: .whitespaces).isEmpty {
                        captured.append(pending)
                    }
                } else {
                    captured.append(pending)
                }
            }
        }
    }
}

struct ArchiveProgressReporter: Sendable {
    private final class ThrottleBox: @unchecked Sendable {
        let lock = NSLock()
        var lastEmitUptime: TimeInterval = 0
    }

    let title: String
    let totalBytes: UInt64
    let range: ClosedRange<Double>
    let callback: (@Sendable (ArchiveTaskProgress) -> Void)?
    private let start = ProcessInfo.processInfo.systemUptime
    private let throttle = ThrottleBox()

    init(title: String, totalBytes: UInt64 = 0, range: ClosedRange<Double> = 0...1,
         callback: (@Sendable (ArchiveTaskProgress) -> Void)?) {
        self.title = title
        self.totalBytes = totalBytes
        self.range = range
        self.callback = callback
    }

    func consume(_ line: String) -> Bool {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        guard let percent = trimmed.firstIndex(of: "%"),
              let number = Int(trimmed[..<percent]), (0...100).contains(number) else { return false }
        var item = trimmed[trimmed.index(after: percent)...].drop(while: \.isWhitespace)
        if item.first?.isNumber == true {
            item = item.drop(while: \.isNumber).drop(while: \.isWhitespace)
        }
        if item.count >= 2, ["-", "+", "T", "U", "="].contains(item.first), item.dropFirst().first == " " {
            item = item.dropFirst(2)
        }
        emit(fraction: Double(number) / 100, currentItem: String(item))
        return true
    }

    func emit(fraction: Double, currentItem: String = "", force: Bool = false) {
        guard let callback else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let shouldEmit: Bool = throttle.lock.withLock {
            if force || fraction <= 0 || fraction >= 1 || (now - throttle.lastEmitUptime) >= 0.045 {
                throttle.lastEmitUptime = now
                return true
            }
            return false
        }
        guard shouldEmit else { return }
        let elapsed = now - start
        let speed = totalBytes > 0 && fraction > 0 && elapsed > 0 ? Double(totalBytes) * fraction / elapsed : nil
        let remaining = speed.map { Double(totalBytes) * (1 - fraction) / $0 }
        callback(ArchiveTaskProgress(
            title: title, fractionCompleted: range.lowerBound + fraction * (range.upperBound - range.lowerBound),
            currentItem: currentItem, bytesPerSecond: speed, estimatedRemainingSeconds: remaining
        ))
    }

    func finish() {
        emit(fraction: 1, force: true)
    }
}
