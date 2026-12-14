import Darwin
import Foundation

public final class SmartExtractService: @unchecked Sendable {
    public static let shared = SmartExtractService()

    public func extract(
        archiveURL: URL,
        mode: ExtractMode,
        destinationOverrideParent: URL? = nil,
        password: String? = nil,
        codePage: CodePageOption = .auto,
        skipMacJunk: Bool = true,
        conflictPolicy: ExtractConflictPolicy = .keepBoth,
        taskHandle: ArchiveTaskHandle? = nil,
        onProgress: (@Sendable (ArchiveTaskProgress) -> Void)? = nil
    ) async throws -> URL {
        let listing = try await SevenZipEngine.shared.listing(
            at: archiveURL, password: password, codePage: codePage, taskHandle: taskHandle
        )
        let result = try await extractPayload(
            archiveURL: archiveURL, entries: listing.entries, mode: mode, destinationOverrideParent: destinationOverrideParent,
            password: password, codePage: codePage, skipMacJunk: skipMacJunk, conflictPolicy: conflictPolicy,
            taskHandle: taskHandle, onProgress: onProgress, listedMetadata: listing.metadata
        )
        return result.outputURL
    }

    func extractPayload(
        archiveURL: URL, entries: [ArchiveEntry], mode: ExtractMode, destinationOverrideParent: URL?,
        password: String?, codePage: CodePageOption, skipMacJunk: Bool, conflictPolicy: ExtractConflictPolicy,
        taskHandle: ArchiveTaskHandle?, onProgress: (@Sendable (ArchiveTaskProgress) -> Void)?,
        preparedFile: (url: URL, entry: ArchiveEntry)? = nil,
        namingArchiveURL: URL? = nil,
        listedMetadata: ArchiveMetadata? = nil
    ) async throws -> (outputURL: URL, extractedFileCount: Int) {
        try Self.checkCancellation(taskHandle)
        try Self.validateEntryPaths(entries)
        let included = Self.includedEntries(entries, skipMacJunk: skipMacJunk)
        let effectiveArchiveURL = namingArchiveURL ?? archiveURL
        let parent = destinationOverrideParent ?? effectiveArchiveURL.deletingLastPathComponent()
        let plan = extractionPlan(for: effectiveArchiveURL, entries: included, mode: mode, parent: parent)

        let expectedBytes = included.reduce(UInt64(0)) { total, entry in
            guard !entry.isDirectory else { return total }
            let (size, overflow) = total.addingReportingOverflow(entry.size)
            return overflow ? UInt64.max : size
        }
        let fileManager = FileManager.default
        let targetParent = plan.parent.standardizedFileURL
        try fileManager.createDirectory(at: targetParent, withIntermediateDirectories: true)
        if expectedBytes > 0 {
            let space = NestedWorkspaceManager.shared.checkDiskSpace(requiredBytes: expectedBytes, at: targetParent)
            guard space.isSufficient else {
                throw ArchiveEngineError.insufficientDiskSpace(required: space.requiredBytes, available: space.availableBytes)
            }
        }

        if preparedFile == nil,
           included.contains(where: { !$0.isDirectory && $0.isEncrypted }),
           (password == nil || password?.isEmpty == true) {
            throw ArchiveEngineError.passwordRequired
        }

        let staging = targetParent.appendingPathComponent(".ParcelZip-stage-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var removeStaging = true
        defer { if removeStaging { try? fileManager.removeItem(at: staging) } }

        let payload = staging.appendingPathComponent("payload", isDirectory: true)
        try fileManager.createDirectory(at: payload, withIntermediateDirectories: false)
        if let preparedFile {
            let destination = payload.appendingPathComponent(Self.components(of: preparedFile.entry).joined(separator: "/"))
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.moveItem(at: preparedFile.url, to: destination)
        } else {
            let usedFastPath = try await FastZipExtractor.shared.tryExtractAll(
                archiveURL: archiveURL,
                destinationDirectory: payload,
                password: password,
                codePage: codePage,
                skipMacJunk: skipMacJunk,
                expectedBytes: expectedBytes,
                listedMetadata: listedMetadata,
                expectedIncludedCount: included.count,
                taskHandle: taskHandle,
                onProgress: onProgress
            )
            if !usedFastPath {
                try await SevenZipEngine.shared.extractEntries(
                    from: archiveURL, entries: nil, destination: payload, password: password, codePage: codePage,
                    skipMacJunk: skipMacJunk, totalExpectedBytes: expectedBytes, taskHandle: taskHandle,
                    propagateProvenance: false, onProgress: onProgress
                )
                try Self.validateStagedDirectory(payload, taskHandle: taskHandle)
                if skipMacJunk {
                    try Self.stripMacJunk(in: payload, taskHandle: taskHandle)
                }
                try Self.redecodeStagedPathsIfNeeded(in: payload, entries: included, taskHandle: taskHandle)
            }
        }
        try Self.checkCancellation(taskHandle)

        let items: [PublicationItem]
        if let folder = plan.folder {
            items = [PublicationItem(source: payload, name: folder, isDirectory: true)]
        } else {
            items = try fileManager.contentsOfDirectory(at: payload, includingPropertiesForKeys: [.isDirectoryKey])
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
                .map { url in
                    let isDirectory = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
                    return PublicationItem(source: url, name: url.lastPathComponent, isDirectory: isDirectory)
                }
        }
        let counts = try Self.validateStagedItems(items, taskHandle: taskHandle)
        try Self.checkCancellation(taskHandle)
        let published = try Self.publish(items, in: targetParent, policy: conflictPolicy, sourceArchiveURL: effectiveArchiveURL, removeStaging: &removeStaging)
        let outputURL = plan.revealSingleItem && published.count == 1 ? published[0].destination : targetParent
        let extractedFileCount = published.reduce(0) { $0 + ($1.skipped ? 0 : counts[$1.source, default: 0]) }
        return (outputURL, extractedFileCount)
    }

    /// Safely extracts selected archive entries through a private staging folder with path,
    /// symlink/hardlink, disk-space, and conflict-policy enforcement.
    public func extractSelectedEntries(
        archiveURL: URL,
        entries: [ArchiveEntry],
        destinationDirectory: URL,
        password: String? = nil,
        codePage: CodePageOption = .auto,
        explicitType: DetectedArchiveType? = nil,
        skipMacJunk: Bool = true,
        conflictPolicy: ExtractConflictPolicy = .keepBoth,
        taskHandle: ArchiveTaskHandle? = nil,
        onProgress: (@Sendable (ArchiveTaskProgress) -> Void)? = nil
    ) async throws -> URL {
        try Self.checkCancellation(taskHandle)
        try Self.validateEntryPaths(entries)
        let expectedBytes = entries.reduce(UInt64(0)) { total, entry in
            guard !entry.isDirectory else { return total }
            let (size, overflow) = total.addingReportingOverflow(entry.size)
            return overflow ? UInt64.max : size
        }
        let fileManager = FileManager.default
        let targetParent = destinationDirectory.standardizedFileURL
        try fileManager.createDirectory(at: targetParent, withIntermediateDirectories: true)
        if expectedBytes > 0 {
            let space = NestedWorkspaceManager.shared.checkDiskSpace(requiredBytes: expectedBytes, at: targetParent)
            guard space.isSufficient else {
                throw ArchiveEngineError.insufficientDiskSpace(required: space.requiredBytes, available: space.availableBytes)
            }
        }

        let staging = targetParent.appendingPathComponent(".ParcelZip-stage-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var removeStaging = true
        defer { if removeStaging { try? fileManager.removeItem(at: staging) } }

        let payload = staging.appendingPathComponent("payload", isDirectory: true)
        try fileManager.createDirectory(at: payload, withIntermediateDirectories: false)
        try await SevenZipEngine.shared.extractEntries(
            from: archiveURL, entries: entries.map(\.path), destination: payload, password: password,
            codePage: codePage, explicitType: explicitType, skipMacJunk: skipMacJunk,
            totalExpectedBytes: expectedBytes, taskHandle: taskHandle, propagateProvenance: false, onProgress: onProgress
        )
        try Self.checkCancellation(taskHandle)
        try Self.validateStagedDirectory(payload, taskHandle: taskHandle)
        if skipMacJunk {
            try Self.stripMacJunk(in: payload, taskHandle: taskHandle)
        }
        try Self.redecodeStagedPathsIfNeeded(in: payload, entries: entries, taskHandle: taskHandle)

        let items = try fileManager.contentsOfDirectory(at: payload, includingPropertiesForKeys: [.isDirectoryKey])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { url in
                let isDirectory = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
                return PublicationItem(source: url, name: url.lastPathComponent, isDirectory: isDirectory)
            }
        _ = try Self.validateStagedItems(items, taskHandle: taskHandle)
        try Self.checkCancellation(taskHandle)
        _ = try Self.publish(items, in: targetParent, policy: conflictPolicy, sourceArchiveURL: archiveURL, removeStaging: &removeStaging)
        return targetParent
    }

    /// Compares two URLs by filesystem `(st_dev, st_ino)` so case-insensitive APFS and hardlinks are detected reliably.
    public static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        var sa = stat()
        var sb = stat()
        if stat(a.path, &sa) == 0 && stat(b.path, &sb) == 0 {
            return sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino
        }
        return a.resolvingSymlinksInPath().standardizedFileURL == b.resolvingSymlinksInPath().standardizedFileURL
    }

    /// Validates all extracted items inside a staged directory against symlink escapes, external hardlinks, and special nodes.
    public static func validateStagedDirectory(_ directory: URL, taskHandle: ArchiveTaskHandle? = nil) throws {
        let items = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { url in
                let isDirectory = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
                return PublicationItem(source: url, name: url.lastPathComponent, isDirectory: isDirectory)
            }
        _ = try validateStagedItems(items, taskHandle: taskHandle)
    }

    static func stagedDirectory(at archivePath: String, in root: URL, taskHandle: ArchiveTaskHandle) throws -> URL {
        guard let components = safeUTF8PathComponents(of: archivePath), !components.isEmpty else {
            throw unsafePath(archivePath)
        }
        var candidate = root
        for component in components {
            try checkCancellation(taskHandle)
            candidate.appendPathComponent(component, isDirectory: true)
            var info = stat()
            if lstat(candidate.path, &info) == 0 {
                guard (info.st_mode & S_IFMT) == S_IFDIR else { throw unsafePath(archivePath) }
            } else {
                guard errno == ENOENT else { throw posixError(errno) }
                try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: false)
            }
        }
        // The selected directory itself moves as one unit, so links may span its children.
        let item = PublicationItem(source: candidate, name: candidate.lastPathComponent, isDirectory: true)
        _ = try validateStagedItems([item], taskHandle: taskHandle)
        return candidate
    }

    static func stagedFile(at archivePath: String, in root: URL, taskHandle: ArchiveTaskHandle) throws -> URL {
        guard let components = safeUTF8PathComponents(of: archivePath), !components.isEmpty else {
            throw unsafePath(archivePath)
        }
        var candidate = root
        for component in components.dropLast() {
            try checkCancellation(taskHandle)
            candidate.appendPathComponent(component, isDirectory: true)
            var info = stat()
            guard lstat(candidate.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
                throw unsafePath(archivePath)
            }
        }
        try checkCancellation(taskHandle)
        candidate.appendPathComponent(components.last!, isDirectory: false)
        var info = stat()
        guard lstat(candidate.path, &info) == 0 else { throw posixError(errno) }
        guard (info.st_mode & S_IFMT) != S_IFDIR else { throw unsafePath(archivePath) }
        let item = PublicationItem(source: candidate, name: candidate.lastPathComponent, isDirectory: false)
        _ = try validateStagedItems([item], taskHandle: taskHandle)
        return candidate
    }

    static func copyAndReplace(_ source: URL, at destination: URL, taskHandle: ArchiveTaskHandle) throws {
        try checkCancellation(taskHandle)
        let fileManager = FileManager.default
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".ParcelZipPublish-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
        defer { try? fileManager.removeItem(at: staging) }
        let copy = staging.appendingPathComponent("payload")
        try fileManager.copyItem(at: source, to: copy)
        // A cross-volume copy may replace the download timestamp and agent with a generic quarantine.
        // Restore the staged item's original provenance before exposing the destination.
        try DownloadProvenance.propagate(from: source, to: [copy], taskHandle: taskHandle)
        try checkCancellation(taskHandle)
        if rename(copy.path, destination.path) == 0 { return }
        let error = errno
        if error == EISDIR || error == ENOTDIR || error == ENOTEMPTY || error == EEXIST {
            if renamex_np(copy.path, destination.path, UInt32(RENAME_SWAP)) == 0 { return }
            let swapErr = errno
            if swapErr == ENOTSUP || swapErr == EINVAL {
                let backup = staging.appendingPathComponent("backup")
                if rename(destination.path, backup.path) == 0 {
                    if rename(copy.path, destination.path) == 0 { return }
                    let publishErr = errno
                    _ = rename(backup.path, destination.path)
                    throw posixError(publishErr)
                }
                throw posixError(errno)
            }
            throw posixError(swapErr)
        }
        throw posixError(error)
    }

    private struct FileIdentity: Hashable {
        let device: dev_t
        let inode: ino_t

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
        }
    }

    /// Removes any escaping symlinks, special device nodes, or external hardlinks from a salvage staging tree.
    public static func stripUnsafeStagedNodes(in rootDirectory: URL, taskHandle: ArchiveTaskHandle? = nil) throws {
        let fileManager = FileManager.default
        var hardLinks: [FileIdentity: (expected: UInt16, urls: [URL])] = [:]
        var symbolicLinks: [(url: URL, scope: URL, scopeIsDirectory: Bool)] = []
        for scope in try fileManager.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil) {
            var directories: [URL] = []
            var scopeIsDirectory = false
            func inspect(_ url: URL) throws {
                try checkCancellation(taskHandle)
                var info = stat()
                guard lstat(url.path, &info) == 0 else { throw posixError(errno) }
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    if url == scope { scopeIsDirectory = true }
                    directories.append(url)
                case S_IFREG:
                    if info.st_nlink > 1 {
                        hardLinks[FileIdentity(info), default: (info.st_nlink, [])].urls.append(url)
                    }
                case S_IFLNK:
                    symbolicLinks.append((url, scope, scopeIsDirectory))
                default:
                    try fileManager.removeItem(at: url)
                }
            }
            try inspect(scope)
            while let directory = directories.popLast() {
                for url in try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                    try inspect(url)
                }
            }
        }
        for group in hardLinks.values where group.urls.count < Int(group.expected) {
            for url in group.urls {
                try checkCancellation(taskHandle)
                try fileManager.removeItem(at: url)
            }
        }
        for link in symbolicLinks {
            try checkCancellation(taskHandle)
            do {
                try validateSymbolicLink(link.url, scope: link.scope, isDirectory: link.scopeIsDirectory)
            } catch {
                try fileManager.removeItem(at: link.url)
            }
        }
    }

    public func previewDestinationName(
        for archiveURL: URL,
        entries: [ArchiveEntry],
        mode: ExtractMode,
        destinationParent: URL,
        skipMacJunk: Bool = true
    ) -> String {
        let included = Self.includedEntries(entries, skipMacJunk: skipMacJunk)
        let plan = extractionPlan(for: archiveURL, entries: included, mode: mode, parent: destinationParent)
        if let folder = plan.folder { return L10n.f("新建文件夹「%@」", folder) }
        if let folder = plan.rootDirectory { return L10n.f("当前目录（%@/）", folder) }
        if plan.parent.standardizedFileURL != destinationParent.standardizedFileURL {
            return L10n.f("「%@」", plan.parent.lastPathComponent)
        }
        return L10n.s("当前目录")
    }

    public func cleanArchiveStem(for url: URL) -> String {
        let name = url.lastPathComponent
        if let range = name.range(of: #"\.(tar\.(gz|bz2|xz|zst|lz4|lzma|br)|part\d+\.rar|(7z|zip|rar|tar|gz|bz2|xz|zst)\.\d{3})$"#,
                                  options: [.regularExpression, .caseInsensitive]),
           range.lowerBound > name.startIndex {
            return String(name[..<range.lowerBound])
        }
        // URL can truncate a percent-encoded extension mid-character (e.g. inner.zi删除p).
        let stem = (name as NSString).deletingPathExtension
        return stem.isEmpty || stem == "." || stem == ".." ? "Archive" : stem
    }

    /// Splits an archive path strictly on UTF-8 '/' (0x2F) and '\\' (0x5C) bytes rather than Swift
    /// grapheme clusters so a slash combined with a Unicode mark can never hide a traversal component.
    static func safeUTF8PathComponents(of rawPath: String) -> [String]? {
        let bytes = Array(rawPath.utf8)
        guard !bytes.contains(0) else { return nil }
        if let first = bytes.first, first == 0x2F || first == 0x5C { return nil }

        var result: [String] = []
        var segmentStart = 0
        for idx in 0...bytes.count {
            let atEnd = idx == bytes.count
            let isSep = !atEnd && (bytes[idx] == 0x2F || bytes[idx] == 0x5C)
            if atEnd || isSep {
                let slice = bytes[segmentStart..<idx]
                segmentStart = idx + 1
                if slice.isEmpty { continue }
                guard let part = String(bytes: slice, encoding: .utf8) else { return nil }
                if part == ".." { return nil }
                if part == "." { continue }
                if result.isEmpty, slice.count == 2, slice[slice.startIndex + 1] == 0x3A {
                    let letter = slice[slice.startIndex] | 0x20
                    if (0x61...0x7A).contains(letter) { return nil }
                }
                result.append(part)
            }
        }
        return result
    }

    static func components(of entry: ArchiveEntry) -> [Substring] {
        let target = entry.normalizedPath
        if let utf8Parts = safeUTF8PathComponents(of: target) {
            return utf8Parts.map { Substring($0) }
        }
        return target.split(separator: "/").filter { $0 != "." }
    }

    static func isMacJunk(components: [String]) -> Bool {
        components.contains { $0 == "__MACOSX" || $0 == ".DS_Store" || $0.hasPrefix("._") }
    }

    static func isMacJunk(components: [Substring]) -> Bool {
        components.contains { $0 == "__MACOSX" || $0 == ".DS_Store" || $0.hasPrefix("._") }
    }

    static func includedEntries(_ entries: [ArchiveEntry], skipMacJunk: Bool) -> [ArchiveEntry] {
        guard skipMacJunk else { return entries }
        return entries.filter { entry in
            !isMacJunk(components: components(of: entry))
        }
    }

    static func validateEntryPaths(_ entries: [ArchiveEntry]) throws {
        for entry in entries {
            // Canonically equivalent Swift strings may still have different path bytes.
            let raw = safeUTF8PathComponents(of: entry.path)
            let display = entry.path.utf8.elementsEqual(entry.normalizedPath.utf8)
                ? raw : safeUTF8PathComponents(of: entry.normalizedPath)
            guard let rawParts = raw, let displayParts = display,
                  entry.isDirectory || (!rawParts.isEmpty && !displayParts.isEmpty) else {
                throw unsafePath(entry.normalizedPath.isEmpty ? entry.path : entry.normalizedPath)
            }
        }
    }

    /// Removes macOS metadata junk (`__MACOSX`, `.DS_Store`, `._*`) from a validated staging directory.
    /// Needed because `-spd` disables wildcard matching in 7-Zip's `-xr!._*` switches.
    static func stripMacJunk(in root: URL, taskHandle: ArchiveTaskHandle? = nil) throws {
        let fileManager = FileManager.default
        func walk(_ dir: URL) throws {
            try checkCancellation(taskHandle)
            let names = (try? fileManager.contentsOfDirectory(atPath: dir.path)) ?? []
            for name in names {
                let child = dir.appendingPathComponent(name)
                if name == "__MACOSX" || name == ".DS_Store" || name.hasPrefix("._") {
                    try? fileManager.removeItem(at: child)
                    continue
                }
                var st = stat()
                if lstat(child.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR {
                    try walk(child)
                }
            }
        }
        try walk(root)
    }

    /// Ensures every directory component from `root` down through `components` exists as a real directory (never following symlinks).
    private static func ensureRealDirectory(root: URL, components: [String], originalPath: String) throws -> URL {
        let fileManager = FileManager.default
        var cursor = root
        for part in components {
            cursor.appendPathComponent(part, isDirectory: true)
            var st = stat()
            if lstat(cursor.path, &st) == 0 {
                guard (st.st_mode & S_IFMT) == S_IFDIR else { throw unsafePath(originalPath) }
            } else {
                guard errno == ENOENT else { throw posixError(errno) }
                try fileManager.createDirectory(at: cursor, withIntermediateDirectories: false)
            }
        }
        return cursor
    }

    /// Renames staged paths extracted by 7zz when legacy codepage re-decoding produced a different UTF-8 display path.
    /// Caller must validate `payload` first; every target path is checked with `lstat` so symlinks are never traversed or swapped over directories.
    static func redecodeStagedPathsIfNeeded(
        in payload: URL, entries: [ArchiveEntry], taskHandle: ArchiveTaskHandle?
    ) throws {
        let slashes = CharacterSet(charactersIn: "/")
        var pathMap: [String: String] = [:]
        var dirMap: [String: String] = [:]
        for entry in entries {
            let raw = entry.path.trimmingCharacters(in: slashes)
            let decoded = entry.normalizedPath
            guard !raw.isEmpty, !decoded.isEmpty, raw != decoded else { continue }
            let rawNFC = raw.precomposedStringWithCanonicalMapping
            if entry.isDirectory {
                dirMap[rawNFC] = decoded
            } else {
                pathMap[rawNFC] = decoded
            }
        }
        guard !pathMap.isEmpty || !dirMap.isEmpty else { return }

        let fileManager = FileManager.default
        let stagingParent = payload.deletingLastPathComponent()
        let remapped = stagingParent.appendingPathComponent("redecoded-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: remapped, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fileManager.removeItem(at: remapped) }

        let basePath = payload.standardizedFileURL.path
        let prefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
        var stagedFiles: [(url: URL, rel: String, isSymlink: Bool)] = []
        var stagedDirs: [String] = []

        func walk(_ dir: URL) throws {
            try checkCancellation(taskHandle)
            let names = try fileManager.contentsOfDirectory(atPath: dir.path).sorted()
            for name in names {
                let child = dir.appendingPathComponent(name)
                var st = stat()
                guard lstat(child.path, &st) == 0 else { continue }
                let full = child.standardizedFileURL.path
                let rel = full.hasPrefix(prefix) ? String(full.dropFirst(prefix.count)) : name
                let mode = st.st_mode & S_IFMT
                if mode == S_IFDIR {
                    stagedDirs.append(rel)
                    try walk(child)
                } else {
                    stagedFiles.append((child, rel, mode == S_IFLNK))
                }
            }
        }
        try walk(payload)

        for relDir in stagedDirs {
            let targetRel = dirMap[relDir.precomposedStringWithCanonicalMapping] ?? relDir
            guard let parts = safeUTF8PathComponents(of: targetRel), !parts.isEmpty else { continue }
            _ = try ensureRealDirectory(root: remapped, components: parts, originalPath: targetRel)
        }
        for item in stagedFiles {
            try checkCancellation(taskHandle)
            let targetRel = pathMap[item.rel.precomposedStringWithCanonicalMapping] ?? item.rel
            guard let parts = safeUTF8PathComponents(of: targetRel), !parts.isEmpty else {
                throw unsafePath(targetRel)
            }
            let parentDir = try ensureRealDirectory(root: remapped, components: Array(parts.dropLast()), originalPath: targetRel)
            let dest = parentDir.appendingPathComponent(parts.last!)
            var existing = stat()
            if lstat(dest.path, &existing) == 0 {
                let existingMode = existing.st_mode & S_IFMT
                // Never delete an existing directory (prevents symlink/file colliding with a directory)
                // and never overwrite through a symlink.
                if existingMode == S_IFDIR || item.isSymlink {
                    throw unsafePath(targetRel)
                }
                try fileManager.removeItem(at: dest)
            }
            try fileManager.moveItem(at: item.url, to: dest)
        }

        // Replace payload contents with remapped tree
        for old in try fileManager.contentsOfDirectory(at: payload, includingPropertiesForKeys: nil) {
            try fileManager.removeItem(at: old)
        }
        for moved in try fileManager.contentsOfDirectory(at: remapped, includingPropertiesForKeys: nil) {
            try fileManager.moveItem(at: moved, to: payload.appendingPathComponent(moved.lastPathComponent))
        }
    }

    private struct ExtractionPlan {
        let parent: URL
        var folder: String?
        var rootDirectory: String?
        var revealSingleItem = false
    }

    private func extractionPlan(
        for archiveURL: URL, entries: [ArchiveEntry], mode: ExtractMode, parent: URL
    ) -> ExtractionPlan {
        switch mode {
        case .smart:
            var roots: [Substring: Bool] = [:]
            for entry in entries {
                let components = Self.components(of: entry)
                guard let root = components.first else { continue }
                roots[root] = entry.isDirectory || components.count > 1 || roots[root] == true
                if roots.count > 1 { break }
            }
            if roots.count == 1, let (name, isDirectory) = roots.first, name != ".." {
                return ExtractionPlan(parent: parent, rootDirectory: isDirectory ? String(name) : nil, revealSingleItem: true)
            }
            return ExtractionPlan(parent: parent, folder: cleanArchiveStem(for: archiveURL), revealSingleItem: true)
        case .here:
            return ExtractionPlan(parent: parent)
        case .toNamedFolder:
            return ExtractionPlan(parent: parent, folder: cleanArchiveStem(for: archiveURL), revealSingleItem: true)
        case .toCustom(let directory):
            return ExtractionPlan(parent: directory)
        }
    }

    private struct PublicationItem {
        let source: URL
        let name: String
        let isDirectory: Bool
    }

    private struct Publication {
        let source: URL
        let destination: URL
        var exchanged = false
        var skipped = false
        var backup: URL?
    }

    private static func validateStagedItems(
        _ items: [PublicationItem], taskHandle: ArchiveTaskHandle?
    ) throws -> [URL: Int] {
        let fileManager = FileManager.default
        var counts: [URL: Int] = [:]
        var hardLinks: [FileIdentity: (expected: UInt16, found: Int)] = [:]
        for item in items {
            let scope = item.source
            var directories: [URL] = []
            var fileCount = 0
            func inspect(_ url: URL) throws {
                try checkCancellation(taskHandle)
                var info = stat()
                guard lstat(url.path, &info) == 0 else { throw posixError(errno) }
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    directories.append(url)
                case S_IFREG:
                    fileCount += 1
                    if info.st_nlink > 1 {
                        hardLinks[FileIdentity(info), default: (info.st_nlink, 0)].found += 1
                    }
                case S_IFLNK:
                    try validateSymbolicLink(url, scope: scope, isDirectory: item.isDirectory)
                default:
                    throw unsafePath(url.lastPathComponent)
                }
            }

            try inspect(scope)
            while let directory = directories.popLast() {
                for url in try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                    try inspect(url)
                }
            }
            counts[item.source] = fileCount
        }
        guard hardLinks.values.allSatisfy({ $0.expected == $0.found }) else {
            throw unsafePath(L10n.s("硬链接"))
        }
        return counts
    }

    private static func validateSymbolicLink(_ url: URL, scope: URL, isDirectory: Bool) throws {
        let target = try FileManager.default.destinationOfSymbolicLink(atPath: url.path)
        guard isDirectory, !target.hasPrefix("/"), url.path != scope.path else { throw unsafePath(url.lastPathComponent) }

        // A separately published root may be renamed or skipped. Its links must keep working within that root.
        var depth = url.pathComponents.count - scope.pathComponents.count - 1
        for component in target.split(separator: "/") where component != "." {
            depth += component == ".." ? -1 : 1
            guard depth >= 0 else { throw unsafePath(url.lastPathComponent) }
        }

        let parent = url.deletingLastPathComponent().path
        guard let resolvedScope = realpath(scope.path, nil) else { throw unsafePath(url.lastPathComponent) }
        defer { free(resolvedScope) }
        guard let resolvedTarget = realpath("\(parent)/\(target)", nil) else { throw unsafePath(url.lastPathComponent) }
        defer { free(resolvedTarget) }
        let scopePath = String(cString: resolvedScope)
        let targetPath = String(cString: resolvedTarget)
        guard targetPath == scopePath || targetPath.hasPrefix(scopePath + "/") else {
            throw unsafePath(url.lastPathComponent)
        }
    }

    private static func publish(
        _ items: [PublicationItem], in parent: URL, policy: ExtractConflictPolicy,
        sourceArchiveURL: URL? = nil, removeStaging: inout Bool
    ) throws -> [Publication] {
        // Extracted items inherit the downloaded archive's quarantine flag so Gatekeeper still inspects them.
        try DownloadProvenance.propagate(from: sourceArchiveURL, to: items.map(\.source))
        var published: [Publication] = []
        do {
            for item in items {
                published.append(try publish(item, in: parent, policy: policy, sourceArchiveURL: sourceArchiveURL,
                                             removeStaging: &removeStaging))
            }
        } catch {
            for item in published.reversed() where !item.skipped {
                let flags = item.exchanged ? UInt32(RENAME_SWAP) : UInt32(RENAME_EXCL)
                let rollbackRC = renameatx_np(AT_FDCWD, item.destination.path, AT_FDCWD, item.source.path, flags)
                let movedBack = rollbackRC == 0 ||
                    ((errno == ENOTSUP || errno == EINVAL) && !item.exchanged &&
                     rename(item.destination.path, item.source.path) == 0)
                if !movedBack {
                    removeStaging = false
                } else if let backup = item.backup, rename(backup.path, item.destination.path) != 0 {
                    removeStaging = false
                }
            }
            if !removeStaging {
                throw ArchiveEngineError.unsupportedOperation(L10n.f("发布失败，已保留暂存目录以便恢复。\n%@", error.localizedDescription))
            }
            throw error
        }
        return published
    }

    private static func publish(
        _ item: PublicationItem, in parent: URL, policy: ExtractConflictPolicy, sourceArchiveURL: URL?,
        removeStaging: inout Bool
    ) throws -> Publication {
        let extensionPart = item.isDirectory ? "" : (item.name as NSString).pathExtension
        let stem = extensionPart.isEmpty ? item.name : (item.name as NSString).deletingPathExtension
        var name = item.name
        var index = 2
        while true {
            let destination = parent.appendingPathComponent(name, isDirectory: item.isDirectory)
            let sourcePath = item.source.path
            let destinationPath = destination.path

            // Never overwrite the source archive itself even when policy == .overwrite.
            let isSourceArchive = sourceArchiveURL.map { isSameFile($0, destination) } ?? false
            let effectivePolicy: ExtractConflictPolicy = (isSourceArchive && policy == .overwrite) ? .keepBoth : policy

            if renameatx_np(AT_FDCWD, sourcePath, AT_FDCWD, destinationPath, UInt32(RENAME_EXCL)) == 0 {
                return Publication(source: item.source, destination: destination)
            }
            let conflict = errno
            if conflict == ENOTSUP || conflict == EINVAL {
                // Portable fallback for ExFAT / FAT32 / SMB / NFS volumes that do not support renameatx_np flags.
                var existing = stat()
                let exists = lstat(destinationPath, &existing) == 0
                if !exists {
                    if rename(sourcePath, destinationPath) == 0 {
                        return Publication(source: item.source, destination: destination)
                    }
                    throw posixError(errno)
                }
                switch effectivePolicy {
                case .keepBoth:
                    name = "\(stem) (\(index))" + (extensionPart.isEmpty ? "" : ".\(extensionPart)")
                    index += 1
                    continue
                case .skip:
                    return Publication(source: item.source, destination: destination, skipped: true)
                case .overwrite:
                    return try publishWithBackup(item, at: destination, removeStaging: &removeStaging)
                }
            }
            guard conflict == EEXIST || conflict == ENOTEMPTY else { throw posixError(conflict) }
            switch effectivePolicy {
            case .keepBoth:
                name = "\(stem) (\(index))" + (extensionPart.isEmpty ? "" : ".\(extensionPart)")
                index += 1
            case .skip:
                return Publication(source: item.source, destination: destination, skipped: true)
            case .overwrite:
                if renameatx_np(AT_FDCWD, sourcePath, AT_FDCWD, destinationPath, UInt32(RENAME_SWAP)) == 0 {
                    return Publication(source: item.source, destination: destination, exchanged: true)
                }
                let swapError = errno
                if swapError == ENOTSUP || swapError == EINVAL {
                    return try publishWithBackup(item, at: destination, removeStaging: &removeStaging)
                }
                guard swapError == ENOENT else { throw posixError(swapError) }
            }
        }
    }

    private static func publishWithBackup(_ item: PublicationItem, at destination: URL,
                                          removeStaging: inout Bool) throws -> Publication {
        let backup = item.source.deletingLastPathComponent()
            .appendingPathComponent(".ParcelZipBackup-\(UUID().uuidString)")
        let movedAside = rename(destination.path, backup.path) == 0
        if !movedAside && errno != ENOENT { throw posixError(errno) }
        if rename(item.source.path, destination.path) == 0 {
            return Publication(source: item.source, destination: destination, backup: movedAside ? backup : nil)
        }
        let error = errno
        if movedAside && rename(backup.path, destination.path) != 0 { removeStaging = false }
        throw posixError(error)
    }

    static func checkCancellation(_ handle: ArchiveTaskHandle?) throws {
        if Task.isCancelled { throw ArchiveEngineError.cancelled }
        try handle?.checkCancellation()
    }

    private static func unsafePath(_ path: String) -> ArchiveEngineError {
        .unsupportedOperation(L10n.f("压缩包包含不安全的路径或链接「%@」。", path))
    }

    private static func posixError(_ code: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}
