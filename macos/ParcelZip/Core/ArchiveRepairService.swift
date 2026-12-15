import Darwin
import Foundation

public final class ArchiveRepairService: @unchecked Sendable {
    public static let shared = ArchiveRepairService()

    public func stripDisguiseAndRepair(
        sourceURL: URL, destinationURL: URL, taskHandle: ArchiveTaskHandle? = nil,
        onProgress: (@Sendable (ArchiveTaskProgress) -> Void)? = nil
    ) async throws -> RepairReport {
        try await ArchiveProcess.perform(handle: taskHandle) { handle in
            guard !SmartExtractService.isSameFile(sourceURL, destinationURL) else {
                throw ArchiveEngineError.repairFailed(L10n.s("请选择不同于原压缩包的保存位置。"))
            }
            let fileManager = FileManager.default
            let destination = destinationURL.standardizedFileURL
            let destinationParent = destination.deletingLastPathComponent()
            try fileManager.createDirectory(at: destinationParent, withIntermediateDirectories: true)
            let workspace = destinationParent.appendingPathComponent(".ParcelZip-repair-\(UUID().uuidString)", isDirectory: true)
            try fileManager.createDirectory(at: workspace, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
            StagingDirectoryRegistry.register(workspace)
            defer {
                try? fileManager.removeItem(at: workspace)
                StagingDirectoryRegistry.unregister(workspace)
            }

            let detection = PolyglotDetector.detect(url: sourceURL, maxForwardScanBytes: 64 * 1024 * 1024)
            let isZIP = Self.isZIP(sourceURL, detection: detection)
            guard detection != nil || isZIP else {
                throw ArchiveEngineError.notAnArchive(sourceURL.lastPathComponent)
            }
            let source = try FileHandle(forReadingFrom: sourceURL)
            defer { try? source.close() }
            let size = try source.seekToEnd()
            let prefix = detection?.payloadOffset ?? 0
            let repaired = workspace.appendingPathComponent(isZIP ? "repaired.zip" : destination.lastPathComponent)
            var tail = detection?.trailingGarbageBytes ?? 0
            var adjustedOffsets = false
            var reconstructed = false

            do {
                let end = isZIP ? try ZIPDirectory.read(from: source, size: size, prefix: prefix).endOffset
                    : detection?.archiveEndOffset ?? size
                guard prefix < end, end <= size else {
                    throw ArchiveEngineError.repairFailed(L10n.s("压缩包数据范围无效。"))
                }
                tail = size - end
                try Self.copyPayload(from: source, start: prefix, count: end - prefix, to: repaired,
                                     handle: handle, onProgress: onProgress)
                if isZIP {
                    let output = try FileHandle(forUpdating: repaired)
                    defer { try? output.close() }
                    let directory = try ZIPDirectory.read(from: output, size: end - prefix, prefix: prefix, isStripped: true)
                    adjustedOffsets = try directory.normalize(in: output, prefix: prefix, handle: handle)
                }
                try Self.verify(repaired, isZIP: isZIP, handle: handle)
            } catch let error as ArchiveEngineError {
                try handle.checkCancellation()
                guard isZIP, case .repairFailed = error else { throw error }
                try? fileManager.removeItem(at: repaired)
                try Self.reconstructZIP(from: sourceURL, to: repaired, handle: handle, onProgress: onProgress)
                try Self.verify(repaired, isZIP: true, handle: handle)
                adjustedOffsets = false
                reconstructed = true
            }

            try handle.checkCancellation()
            try DownloadProvenance.propagate(from: sourceURL, to: [repaired], taskHandle: handle)
            guard rename(repaired.path, destination.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            onProgress?(ArchiveTaskProgress(title: L10n.s("正在修复压缩包"), fractionCompleted: 1))
            let summary: String
            if reconstructed {
                summary = L10n.s("已重建 ZIP 中央目录并验证修复结果。")
            } else if adjustedOffsets {
                summary = L10n.f("已剥离 %llu 字节前缀及 %llu 字节尾部数据。已校正 ZIP 中央目录偏移。", prefix, tail)
            } else {
                summary = L10n.f("已剥离 %llu 字节前缀及 %llu 字节尾部数据。", prefix, tail)
            }
            return RepairReport(
                mode: .stripDisguiseAndFixStructure, succeeded: true, outputURL: destinationURL,
                strippedPrefixBytes: prefix, strippedTrailingBytes: tail, adjustedOffsets: adjustedOffsets, summary: summary
            )
        }
    }

    public func salvageDamagedArchive(
        sourceURL: URL, destinationDirectory: URL, password: String? = nil, codePage: CodePageOption = .auto,
        taskHandle: ArchiveTaskHandle? = nil, onProgress: (@Sendable (ArchiveTaskProgress) -> Void)? = nil
    ) async throws -> RepairReport {
        try await ArchiveProcess.perform(handle: taskHandle) { handle in
            let fileManager = FileManager.default
            let targetDir = destinationDirectory.standardizedFileURL
            try fileManager.createDirectory(at: targetDir, withIntermediateDirectories: true)
            let staging = targetDir.appendingPathComponent(".ParcelZip-salvage-\(UUID().uuidString)", isDirectory: true)
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            StagingDirectoryRegistry.register(staging)
            defer {
                try? fileManager.removeItem(at: staging)
                StagingDirectoryRegistry.unregister(staging)
            }

            let progress = ArchiveProgressReporter(title: L10n.s("正在抢救文件"), callback: onProgress)
            let engine = SevenZipEngine.shared
            let result = try engine.extraction(from: sourceURL, destination: staging, password: password,
                                               codePage: codePage, logEntries: true, handle: handle, progress: progress)
            try result.checkPassword(password)
            try SmartExtractService.stripUnsafeStagedNodes(in: staging, taskHandle: handle)
            var damaged = Self.damagedEntries(in: result, archiveName: sourceURL.lastPathComponent)
            var intact = try Self.intactFiles(in: staging, result: result, damaged: damaged, handle: handle)

            if intact.isEmpty, !result.succeeded {
                let detection = PolyglotDetector.detect(url: sourceURL)
                if Self.isZIP(sourceURL, detection: detection) {
                    let source = try FileHandle(forReadingFrom: sourceURL)
                    defer { try? source.close() }
                    let size = try source.seekToEnd()
                    let directory = try? ZIPDirectory.read(from: source, size: size, prefix: detection?.payloadOffset ?? 0)
                    if directory == nil {
                        let temporary = try ArchiveProcess.makeTemporaryDirectory()
                        defer { try? FileManager.default.removeItem(at: temporary) }
                        let zip = temporary.appendingPathComponent("recovered.zip")
                        do {
                            try Self.reconstructZIP(from: sourceURL, to: zip, handle: handle, onProgress: onProgress)
                            for leftover in (try? fileManager.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)) ?? [] {
                                try? fileManager.removeItem(at: leftover)
                            }
                            let recovered = try engine.extraction(from: zip, destination: staging,
                                                                  password: password, codePage: codePage, logEntries: true,
                                                                  handle: handle, progress: progress)
                            try recovered.checkPassword(password)
                            try SmartExtractService.stripUnsafeStagedNodes(in: staging, taskHandle: handle)
                            let remainingDamage = Self.damagedEntries(in: recovered, archiveName: sourceURL.lastPathComponent)
                            intact = try Self.intactFiles(in: staging, result: recovered,
                                                         damaged: remainingDamage, handle: handle)
                            damaged.removeAll { intact.contains($0.path) }
                            for entry in remainingDamage where !damaged.contains(where: { $0.path == entry.path && $0.reason == entry.reason }) {
                                damaged.append(entry)
                            }
                        } catch ArchiveEngineError.repairFailed(let reason) {
                            damaged.append(DamagedEntryInfo(path: sourceURL.lastPathComponent, reason: reason))
                        }
                    }
                }
            }

            // Remove any damaged/corrupt files from staging before publishing intact items
            try Self.pruneDamagedStagedFiles(in: staging, intact: intact, damaged: damaged,
                                             allSucceeded: result.succeeded, handle: handle)

            // Move sanitized salvaged items from private staging into destinationDirectory without overwriting source archive
            let stagedItems = (try? fileManager.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)) ?? []
            try DownloadProvenance.propagate(from: sourceURL, to: stagedItems, taskHandle: handle)
            for item in stagedItems {
                try handle.checkCancellation()
                var target = targetDir.appendingPathComponent(item.lastPathComponent)
                var suffix = 2
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                let ext = isDir ? "" : item.pathExtension
                let stem = ext.isEmpty ? item.lastPathComponent : item.deletingPathExtension().lastPathComponent
                var info = stat()
                while lstat(target.path, &info) == 0 {
                    let candidate = ext.isEmpty ? "\(stem) (\(suffix))" : "\(stem) (\(suffix)).\(ext)"
                    target = targetDir.appendingPathComponent(candidate)
                    suffix += 1
                }
                try fileManager.moveItem(at: item, to: target)
            }

            if !result.succeeded, damaged.isEmpty, intact.isEmpty {
                damaged.append(DamagedEntryInfo(path: sourceURL.lastPathComponent, reason: result.failureMessage))
            }
            try handle.checkCancellation()
            progress.finish()
            let succeeded = result.succeeded || !intact.isEmpty
            let summary = succeeded
                ? L10n.f("已抢救 %d 个完好文件，记录 %d 项损坏。", intact.count, damaged.count)
                : L10n.f("未能抢救出完好文件，记录 %d 项损坏。", damaged.count)
            return RepairReport(mode: .salvageDamagedArchive, succeeded: succeeded, outputURL: destinationDirectory,
                                salvagedFileCount: intact.count, damagedEntries: damaged, summary: summary)
        }
    }

    private static func pruneDamagedStagedFiles(
        in staging: URL, intact: Set<String>, damaged: [DamagedEntryInfo],
        allSucceeded: Bool, handle: ArchiveTaskHandle
    ) throws {
        let fileManager = FileManager.default
        if !allSucceeded && intact.isEmpty {
            let items = (try? fileManager.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)) ?? []
            for item in items { try? fileManager.removeItem(at: item) }
            return
        }
        let damagedPaths = Set(damaged.map { $0.path.precomposedStringWithCanonicalMapping })
        guard !damagedPaths.isEmpty else { return }

        let rootPath = staging.standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

        @discardableResult
        func walk(_ dir: URL) throws -> Bool {
            try handle.checkCancellation()
            let names = (try? fileManager.contentsOfDirectory(atPath: dir.path)) ?? []
            var removedInSubtree = false
            for name in names {
                let child = dir.appendingPathComponent(name)
                var st = stat()
                guard lstat(child.path, &st) == 0 else { continue }
                if (st.st_mode & S_IFMT) == S_IFDIR {
                    let childRemoved = try walk(child)
                    if childRemoved {
                        removedInSubtree = true
                        if (try? fileManager.contentsOfDirectory(atPath: child.path).isEmpty) == true {
                            try? fileManager.removeItem(at: child)
                        }
                    }
                } else {
                    let full = child.standardizedFileURL.path
                    let rel = full.hasPrefix(prefix) ? String(full.dropFirst(prefix.count)) : name
                    if damagedPaths.contains(rel.precomposedStringWithCanonicalMapping) {
                        try? fileManager.removeItem(at: child)
                        removedInSubtree = true
                    }
                }
            }
            return removedInSubtree
        }
        try walk(staging)
    }

    private static func isZIP(_ url: URL, detection: PolyglotDetectionResult?) -> Bool {
        if let detection { return detection.archiveType == .zip }
        return ["zip", "zipx", "cbz", "jar", "war", "ear", "apk", "ipa", "epub", "xpi"].contains(url.pathExtension.lowercased())
    }

    private static func copyPayload(
        from input: FileHandle, start: UInt64, count: UInt64, to destination: URL, handle: ArchiveTaskHandle,
        onProgress: (@Sendable (ArchiveTaskProgress) -> Void)?
    ) throws {
        try checkOutputSpace(requiredBytes: count, for: destination)
        try Data().write(to: destination, options: .withoutOverwriting)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        let progress = ArchiveProgressReporter(title: L10n.s("正在剥离伪装数据"), totalBytes: count, range: 0...0.99, callback: onProgress)
        try input.seek(toOffset: start)
        var copied: UInt64 = 0
        while copied < count {
            try handle.checkCancellation()
            let length = Int(min(8 * 1024 * 1024, count - copied))
            guard let data = try input.read(upToCount: length), !data.isEmpty else {
                throw ArchiveEngineError.repairFailed(L10n.s("复制时原压缩包提前结束。"))
            }
            try output.write(contentsOf: data)
            copied += UInt64(data.count)
            progress.emit(fraction: Double(copied) / Double(count))
        }
        try output.close()
    }

    private static func verify(_ url: URL, isZIP: Bool, handle: ArchiveTaskHandle) throws {
        let result = try SevenZipEngine.shared.run(["l", "-slt", "-spd", "-p", "--", url.standardizedFileURL.path], handle: handle)
        if !isZIP, result.passwordFailure { return }
        guard result.succeeded else { throw ArchiveEngineError.repairFailed(result.failureMessage) }
        if isZIP {
            let lines = result.stdout.split(separator: "\n")
            let beforeEntries = lines.prefix { $0 != "----------" }
            let hasPrefix = beforeEntries.contains { line in
                line.hasPrefix("Offset = ") && UInt64(line.dropFirst("Offset = ".count)) != 0
            }
            guard beforeEntries.contains("Type = zip"), !hasPrefix else {
                throw ArchiveEngineError.repairFailed(L10n.s("修复的 ZIP 仍包含前置数据或无法读取中央目录。"))
            }
        }
    }

    private static func reconstructZIP(
        from source: URL, to destination: URL, handle: ArchiveTaskHandle,
        onProgress: (@Sendable (ArchiveTaskProgress) -> Void)?
    ) throws {
        let inputAttributes = try FileManager.default.attributesOfItem(atPath: source.resolvingSymlinksInPath().path)
        if let size = inputAttributes[.size] as? NSNumber {
            try checkOutputSpace(requiredBytes: size.uint64Value, for: destination)
        }
        onProgress?(ArchiveTaskProgress(title: L10n.s("正在重建 ZIP 中央目录"), fractionCompleted: -1))
        let answer = destination.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try Data("y\nq\n".utf8).write(to: answer, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: answer) }
        let input = try FileHandle(forReadingFrom: answer)
        defer { try? input.close() }
        let result = try ArchiveProcess.run(URL(fileURLWithPath: "/usr/bin/zip"),
                                            arguments: ["-FF", source.standardizedFileURL.path, "--out", destination.standardizedFileURL.path],
                                            handle: handle, input: input)
        guard result.succeeded, FileManager.default.fileExists(atPath: destination.path) else {
            throw ArchiveEngineError.repairFailed(result.failureMessage)
        }
    }

    private static func checkOutputSpace(requiredBytes: UInt64, for destination: URL) throws {
        let space = NestedWorkspaceManager.shared.checkDiskSpace(requiredBytes: requiredBytes, at: destination.deletingLastPathComponent())
        guard space.isSufficient else {
            throw ArchiveEngineError.insufficientDiskSpace(required: space.requiredBytes, available: space.availableBytes)
        }
    }

    private static func damagedEntries(in result: ArchiveProcessResult, archiveName: String) -> [DamagedEntryInfo] {
        result.diagnostics.compactMap { line in
            let reason = line.hasPrefix("ERROR: ") ? String(line.dropFirst("ERROR: ".count)) : line
            if let separator = reason.range(of: " : ") {
                return DamagedEntryInfo(path: String(reason[separator.upperBound...]),
                                        reason: String(reason[..<separator.lowerBound]))
            }
            return DamagedEntryInfo(path: archiveName, reason: reason)
        }
    }

    private static func intactFiles(
        in directory: URL, result: ArchiveProcessResult, damaged: [DamagedEntryInfo], handle: ArchiveTaskHandle
    ) throws -> Set<String> {
        let emittedPaths = Set(result.stdout.split(separator: "\n").compactMap { line -> String? in
            guard line.hasPrefix("- "), !line.hasSuffix("/") else { return nil }
            return String(line.dropFirst(2)).precomposedStringWithCanonicalMapping
        })
        guard !emittedPaths.isEmpty,
              let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return []
        }
        let damagedPaths = Set(damaged.map { $0.path.precomposedStringWithCanonicalMapping })
        var paths: Set<String> = []
        for case let file as URL in enumerator {
            try handle.checkCancellation()
            let name = file.pathComponents.suffix(enumerator.level).joined(separator: "/").precomposedStringWithCanonicalMapping
            guard emittedPaths.contains(name), !damagedPaths.contains(name),
                  try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            paths.insert(name)
        }
        return paths
    }
}

private struct ZIPDirectory {
    private static let localHeader: UInt32 = 0x04034b50
    private static let centralHeader: UInt32 = 0x02014b50
    private static let directoryEnd: UInt32 = 0x06054b50
    private static let zip64End: UInt32 = 0x06064b50
    private static let zip64Locator: UInt32 = 0x07064b50
    private static let missing32 = UInt64(UInt32.max)

    let endOffset: UInt64
    let eocdOffset: UInt64
    let directoryOffset: UInt64
    let directorySize: UInt64
    let entryCount: UInt64
    let storedOffset32: UInt64
    let zip64Offset: UInt64?
    let storedDirectoryOffset64: UInt64?
    let storedLocatorOffset: UInt64?

    static func read(from file: FileHandle, size: UInt64, prefix: UInt64, isStripped: Bool = false) throws -> ZIPDirectory {
        guard size >= 22 else { throw invalid(L10n.s("找不到 ZIP 中央目录结束记录。")) }
        let tailSize = Int(min(size, 1024 * 1024))
        let tailStart = size - UInt64(tailSize)
        let tail = try bytes(from: file, at: tailStart, count: tailSize)
        for index in stride(from: tail.count - 22, through: 0, by: -1) where tail[index] == 0x50 {
            guard UInt32(readLE(tail, index, 4)) == directoryEnd else { continue }
            let commentSize = Int(readLE(tail, index + 20, 2))
            guard index + 22 + commentSize <= tail.count else { continue }
            if let directory = try readRecord(from: file, tail: tail, tailStart: tailStart,
                                              index: index, commentSize: commentSize,
                                              prefix: prefix, isStripped: isStripped) {
                return directory
            }
        }
        throw invalid(L10n.s("ZIP 中央目录缺失或已损坏。"))
    }

    private static func readRecord(
        from file: FileHandle, tail: [UInt8], tailStart: UInt64, index: Int, commentSize: Int, prefix: UInt64, isStripped: Bool
    ) throws -> ZIPDirectory? {
        let eocd = tailStart + UInt64(index)
        let minimumOffset = isStripped ? 0 : prefix
        guard eocd >= minimumOffset else { return nil }
        let disk = readLE(tail, index + 4, 2)
        let directoryDisk = readLE(tail, index + 6, 2)
        let end = eocd + UInt64(22 + commentSize)
        let offset32 = readLE(tail, index + 16, 4)
        var centralSize = readLE(tail, index + 12, 4)
        var entries = readLE(tail, index + 10, 2)
        var anchor = eocd
        var zip64: UInt64?
        var fullOffset: UInt64?
        var locatorOffset: UInt64?

        if index >= 20, UInt32(readLE(tail, index - 20, 4)) == zip64Locator {
            let locator = eocd - 20
            guard disk == 0 || disk == UInt64(UInt16.max),
                  directoryDisk == 0 || directoryDisk == UInt64(UInt16.max),
                  readLE(tail, index - 16, 4) == 0, readLE(tail, index - 4, 4) <= 1 else { return nil }
            let stored = readLE(tail, index - 12, 8)
            guard let record = try findZIP64Record(from: file, tail: tail, tailStart: tailStart,
                                                   locator: locator, stored: stored, prefix: prefix) else { return nil }
            zip64 = record.offset
            fullOffset = readLE(record.bytes, 48, 8)
            locatorOffset = stored
            centralSize = readLE(record.bytes, 40, 8)
            entries = readLE(record.bytes, 32, 8)
            anchor = record.offset
        } else if disk != 0 || directoryDisk != 0 || entries == UInt64(UInt16.max) ||
                    centralSize == missing32 || offset32 == missing32 {
            return nil
        }

        guard anchor >= minimumOffset, centralSize <= anchor - minimumOffset, entries <= centralSize / 46 else { return nil }
        let directory = anchor - centralSize
        if entries > 0, try signature(in: file, at: directory) != centralHeader { return nil }
        if entries == 0 {
            let recorded = fullOffset ?? offset32
            let matches = recorded == directory ||
                (recorded >= prefix && recorded - prefix == directory) ||
                (directory >= prefix && directory - prefix == recorded)
            guard centralSize == 0, matches else { return nil }
        }
        return ZIPDirectory(endOffset: end, eocdOffset: eocd, directoryOffset: directory,
                            directorySize: centralSize, entryCount: entries, storedOffset32: offset32,
                            zip64Offset: zip64, storedDirectoryOffset64: fullOffset, storedLocatorOffset: locatorOffset)
    }

    private static func findZIP64Record(
        from file: FileHandle, tail: [UInt8], tailStart: UInt64, locator: UInt64, stored: UInt64, prefix: UInt64
    ) throws -> (offset: UInt64, bytes: [UInt8])? {
        guard locator >= 56 else { return nil }
        var candidates = [locator - 56, stored]
        let (shifted, overflow) = stored.addingReportingOverflow(prefix)
        if !overflow { candidates.append(shifted) }
        if stored >= prefix { candidates.append(stored - prefix) }
        for offset in candidates where offset <= locator - 56 {
            let record = try bytes(from: file, at: offset, count: 56)
            if UInt32(readLE(record, 0, 4)) == zip64End, readLE(record, 4, 8) == locator - offset - 12,
               readLE(record, 16, 8) == 0 {
                return (offset, record)
            }
        }
        guard locator >= tailStart + 56 else { return nil }
        let lastIndex = Int(locator - tailStart - 56)
        for index in stride(from: lastIndex, through: 0, by: -1) where tail[index] == 0x50 {
            let offset = tailStart + UInt64(index)
            if UInt32(readLE(tail, index, 4)) == zip64End, readLE(tail, index + 4, 8) == locator - offset - 12,
               readLE(tail, index + 16, 8) == 0 {
                return (offset, Array(tail[index..<(index + 56)]))
            }
        }
        return nil
    }

    func normalize(in file: FileHandle, prefix: UInt64, handle: ArchiveTaskHandle) throws -> Bool {
        var changed = false
        let recordedDirectory = storedDirectoryOffset64 ?? storedOffset32
        let preferShifted = recordedDirectory != directoryOffset && prefix > 0
        let directoryEnd = directoryOffset + directorySize
        var position = directoryOffset
        for _ in 0..<entryCount {
            try handle.checkCancellation()
            guard directoryEnd - position >= 46 else { throw Self.invalid(L10n.s("ZIP 中央目录记录不完整。")) }
            let header = try Self.bytes(from: file, at: position, count: 46)
            guard UInt32(Self.readLE(header, 0, 4)) == Self.centralHeader else {
                throw Self.invalid(L10n.s("ZIP 中央目录记录无效。"))
            }
            let nameSize = Int(Self.readLE(header, 28, 2))
            let extraSize = Int(Self.readLE(header, 30, 2))
            let commentSize = Self.readLE(header, 32, 2)
            let recordSize = UInt64(46 + nameSize + extraSize) + commentSize
            guard recordSize <= directoryEnd - position else { throw Self.invalid(L10n.s("ZIP 中央目录记录越界。")) }
            let fields = try Self.bytes(from: file, at: position + 46, count: nameSize + extraSize)
            let stored = Self.readLE(header, 42, 4)
            let offsetLocation: UInt64
            let offsetWidth: Int
            let relativeOrAbsolute: UInt64
            if stored == Self.missing32 {
                let index = try Self.zip64LocalOffsetIndex(header: header, fields: fields, nameSize: nameSize)
                relativeOrAbsolute = Self.readLE(fields, index, 8)
                offsetLocation = position + 46 + UInt64(index)
                offsetWidth = 8
            } else {
                relativeOrAbsolute = stored
                offsetLocation = position + 42
                offsetWidth = 4
            }

            var candidates = [relativeOrAbsolute]
            if prefix > 0, relativeOrAbsolute >= prefix {
                let shifted = relativeOrAbsolute - prefix
                if preferShifted { candidates.insert(shifted, at: 0) } else { candidates.append(shifted) }
            }
            var relative: UInt64?
            for offset in candidates where directoryOffset >= offset && directoryOffset - offset >= UInt64(30 + nameSize) {
                let local = try Self.bytes(from: file, at: offset, count: 30)
                guard UInt32(Self.readLE(local, 0, 4)) == Self.localHeader,
                      Self.readLE(local, 26, 2) == UInt64(nameSize) else { continue }
                let name = try Self.bytes(from: file, at: offset + 30, count: nameSize)
                if fields.prefix(nameSize).elementsEqual(name) { relative = offset; break }
            }
            guard let relative else { throw Self.invalid(L10n.s("ZIP 文件条目的本地头偏移无效。")) }
            if relative != relativeOrAbsolute {
                try Self.writeLE(relative, width: offsetWidth, to: file, at: offsetLocation)
                changed = true
            }
            position += recordSize
        }

        if storedOffset32 != Self.missing32, storedOffset32 != directoryOffset {
            guard directoryOffset < Self.missing32 else { throw Self.invalid(L10n.s("ZIP 中央目录偏移超出 32 位范围。")) }
            try Self.writeLE(directoryOffset, width: 4, to: file, at: eocdOffset + 16)
            changed = true
        }
        if let zip64Offset, let storedDirectoryOffset64, let storedLocatorOffset {
            if storedDirectoryOffset64 != directoryOffset {
                try Self.writeLE(directoryOffset, width: 8, to: file, at: zip64Offset + 48)
                changed = true
            }
            if storedLocatorOffset != zip64Offset {
                try Self.writeLE(zip64Offset, width: 8, to: file, at: eocdOffset - 12)
                changed = true
            }
        }
        return changed
    }

    private static func zip64LocalOffsetIndex(header: [UInt8], fields: [UInt8], nameSize: Int) throws -> Int {
        var start = nameSize
        while fields.count - start >= 4 {
            let id = readLE(fields, start, 2)
            let size = Int(readLE(fields, start + 2, 2))
            let dataStart = start + 4
            guard size <= fields.count - dataStart else { break }
            if id == 1 {
                var offset = dataStart
                if readLE(header, 24, 4) == missing32 { offset += 8 }
                if readLE(header, 20, 4) == missing32 { offset += 8 }
                if offset + 8 <= dataStart + size { return offset }
                break
            }
            start = dataStart + size
        }
        throw invalid(L10n.s("ZIP64 条目缺少本地头偏移。"))
    }

    private static func signature(in file: FileHandle, at offset: UInt64) throws -> UInt32 {
        try UInt32(readLE(bytes(from: file, at: offset, count: 4), 0, 4))
    }

    private static func bytes(from file: FileHandle, at offset: UInt64, count: Int) throws -> [UInt8] {
        if count == 0 { return [] }
        try file.seek(toOffset: offset)
        guard let data = try file.read(upToCount: count), data.count == count else {
            throw invalid(L10n.s("ZIP 记录在文件结束处被截断。"))
        }
        return Array(data)
    }

    private static func readLE(_ bytes: [UInt8], _ offset: Int, _ width: Int) -> UInt64 {
        var result: UInt64 = 0
        for index in 0..<width {
            result |= UInt64(bytes[offset + index]) << (8 * index)
        }
        return result
    }

    private static func writeLE(_ value: UInt64, width: Int, to file: FileHandle, at offset: UInt64) throws {
        let data = Data((0..<width).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) })
        try file.seek(toOffset: offset)
        try file.write(contentsOf: data)
    }

    private static func invalid(_ message: String) -> ArchiveEngineError {
        .repairFailed(message)
    }
}
