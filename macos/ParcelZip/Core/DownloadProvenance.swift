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
        for root in roots {
            apply(value, to: root)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue,
                  !isSymbolicLink(root),
                  let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
                continue
            }
            for case let item as URL in enumerator {
                try taskHandle?.checkCancellation()
                apply(value, to: item)
            }
        }
    }

    private static func apply(_ value: Data, to url: URL) {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            _ = value.withUnsafeBytes { bytes in
                setxattr(path, quarantineAttribute, bytes.baseAddress, bytes.count, 0, XATTR_NOFOLLOW)
            }
        }
    }

    private static func isSymbolicLink(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
    }
}
