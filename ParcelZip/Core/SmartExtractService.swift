import Foundation

public final class SmartExtractService: @unchecked Sendable {
    public static let shared = SmartExtractService()

    public func extract(
        archiveURL: URL, mode: ExtractMode, password: String? = nil, codePage: CodePageOption = .auto,
        skipMacJunk: Bool = true, taskHandle: ArchiveTaskHandle? = nil,
        onProgress: (@Sendable (ArchiveTaskProgress) -> Void)? = nil
    ) async throws -> URL {
        let engine = SevenZipEngine.shared
        let parent = archiveURL.deletingLastPathComponent()
        let destination: URL?
        var extractedRoot: URL?
        var expectedBytes: UInt64 = 0

        switch mode {
        case .smart:
            let listing = try await engine.listing(at: archiveURL, password: password, codePage: codePage, taskHandle: taskHandle)
            var roots: [Substring: Bool] = [:]
            for entry in listing.entries {
                let components = entry.path.split(separator: "/").filter { $0 != "." }
                if skipMacJunk && components.contains(where: { $0 == "__MACOSX" || $0 == ".DS_Store" }) {
                    continue
                }
                guard let root = components.first else { continue }
                let (size, overflow) = expectedBytes.addingReportingOverflow(entry.size)
                expectedBytes = overflow ? UInt64.max : size
                let isDirectory = entry.isDirectory || components.count > 1 || roots[root] == true
                roots[root] = isDirectory
            }
            if roots.count == 1, let (name, isDirectory) = roots.first, name != ".." {
                destination = parent
                if isDirectory { extractedRoot = parent.appendingPathComponent(String(name), isDirectory: true) }
            } else {
                destination = nil
            }
        case .here:
            destination = parent
        case .toNamedFolder:
            destination = nil
        case .toCustom(let directory):
            destination = directory
        }

        let workingDirectory: URL
        var staging: URL?
        defer { if let staging { try? FileManager.default.removeItem(at: staging) } }
        if let destination {
            workingDirectory = destination
        } else {
            try taskHandle?.checkCancellation()
            if Task.isCancelled { throw ArchiveEngineError.cancelled }
            workingDirectory = parent.appendingPathComponent(".ParcelZip-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: false)
            staging = workingDirectory
        }

        try await engine.extractEntries(
            from: archiveURL, entries: nil, destination: workingDirectory, password: password, codePage: codePage,
            skipMacJunk: skipMacJunk, totalExpectedBytes: expectedBytes, taskHandle: taskHandle, onProgress: onProgress
        )
        if let destination { return extractedRoot ?? destination }
        try taskHandle?.checkCancellation()
        if Task.isCancelled { throw ArchiveEngineError.cancelled }
        let folder = try moveToUniqueDirectory(workingDirectory, in: parent, stem: cleanArchiveStem(for: archiveURL))
        staging = nil
        return folder
    }

    public func cleanArchiveStem(for url: URL) -> String {
        let name = url.lastPathComponent
        if let range = name.range(of: #"\.(tar\.(gz|bz2|xz)|part\d+\.rar|(7z|zip|rar)\.\d{3})$"#,
                                  options: [.regularExpression, .caseInsensitive]),
           range.lowerBound > name.startIndex {
            return String(name[..<range.lowerBound])
        }
        let stem = url.deletingPathExtension().lastPathComponent
        return stem.isEmpty || stem == "." || stem == ".." ? "Archive" : stem
    }

    private func moveToUniqueDirectory(_ staging: URL, in parent: URL, stem: String) throws -> URL {
        let fileManager = FileManager.default
        var index = 1
        while true {
            let name = index == 1 ? stem : "\(stem) (\(index))"
            let directory = parent.appendingPathComponent(name, isDirectory: true)
            do {
                try fileManager.moveItem(at: staging, to: directory)
                return directory
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                index += 1
            }
        }
    }
}
