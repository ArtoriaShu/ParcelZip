import Darwin
import Foundation

/// Propagates the `com.apple.quarantine` extended attribute from a downloaded archive to everything extracted from it,
/// as Archive Utility does. Without it Gatekeeper never inspects apps, scripts or installers that arrive inside an
/// archive. Symbolic links are never followed; failures (e.g. on file systems without xattr support) are ignored.
enum DownloadProvenance {
    static let quarantineAttribute = "com.apple.quarantine"

    /// Returns the quarantine attribute value of `url`, or nil when the file is not quarantined.
    /// Checks the link itself first (without following), then falls back to the resolved target
    /// so opening or extracting a downloaded archive through a symlink keeps Gatekeeper provenance.
    static func quarantineValue(of url: URL) -> Data? {
        if let direct = readQuarantineRaw(of: url) {
            return direct
        }
        let resolved = url.resolvingSymlinksInPath()
        if resolved.path != url.path {
            return readQuarantineRaw(of: resolved)
        }
        return nil
    }

    private static func readQuarantineRaw(of url: URL) -> Data? {
        url.withUnsafeFileSystemRepresentation { path -> Data? in
            guard let path else { return nil }
            let size = getxattr(path, quarantineAttribute, nil, 0, 0, XATTR_NOFOLLOW)
            guard size > 0 else { return nil }
            var buffer = [UInt8](repeating: 0, count: size)
            let read = getxattr(path, quarantineAttribute, &buffer, size, 0, XATTR_NOFOLLOW)
            return read > 0 ? Data(buffer.prefix(read)) : nil
        }
    }

    /// Copies the archive's quarantine attribute onto `root` and, for directories, every item beneath it.
    static func propagate(from archiveURL: URL?, to roots: [URL], taskHandle: ArchiveTaskHandle? = nil) throws {
        guard let archiveURL, let value = quarantineValue(of: archiveURL) else { return }
        let fileManager = FileManager.default
        var targets: [String] = []
        targets.reserveCapacity(roots.count)
        for root in roots {
            try taskHandle?.checkCancellation()
            let rootPath = root.path
            var info = stat()
            guard lstat(rootPath, &info) == 0 else { continue }
            targets.append(rootPath)
            guard (info.st_mode & S_IFMT) == S_IFDIR else { continue }
            var stack = [rootPath]
            while let directory = stack.popLast() {
                try taskHandle?.checkCancellation()
                guard let names = try? fileManager.contentsOfDirectory(atPath: directory) else { continue }
                for name in names {
                    let childPath = directory.hasSuffix("/") ? directory + name : directory + "/" + name
                    var childInfo = stat()
                    guard lstat(childPath, &childInfo) == 0 else { continue }
                    targets.append(childPath)
                    if (childInfo.st_mode & S_IFMT) == S_IFDIR {
                        stack.append(childPath)
                    }
                }
            }
        }
        guard !targets.isEmpty else { return }
        if targets.count < 64 {
            for path in targets {
                try taskHandle?.checkCancellation()
                apply(value, toPath: path)
            }
            return
        }
        let workerCount = min(max(1, ProcessInfo.processInfo.activeProcessorCount), 8, targets.count)
        let chunkSize = (targets.count + workerCount - 1) / workerCount
        let allTargets = targets
        DispatchQueue.concurrentPerform(iterations: workerCount) { worker in
            let start = worker * chunkSize
            let end = min(start + chunkSize, allTargets.count)
            guard start < end else { return }
            for index in start..<end {
                if index & 63 == 0, taskHandle?.isCancelled == true { return }
                apply(value, toPath: allTargets[index])
            }
        }
        try taskHandle?.checkCancellation()
    }

    private static func apply(_ value: Data, toPath path: String) {
        path.withCString { cPath in
            _ = value.withUnsafeBytes { bytes in
                setxattr(cPath, quarantineAttribute, bytes.baseAddress, bytes.count, 0, XATTR_NOFOLLOW)
            }
        }
    }
}
