import CryptoKit
import Foundation
import Security

public enum FinderCommandAction: String, Codable, Sendable {
    case open = "open"
    case smartExtract = "smart_extract"
    case extractHere = "extract_here"
    case extractToFolder = "extract_to_folder"
    case extractToCustom = "extract_to_custom"
    case testIntegrity = "test_integrity"
    case repairArchive = "repair_archive"
    case compressZip = "compress_zip"
    case compress7z = "compress_7z"
    case compressStoreZip = "compress_store_zip"
    case addToArchive = "add_to_archive"
}

public enum FinderCommandAuthenticator {
    private static let maxClockSkewSeconds: TimeInterval = 60

    /// Called by the main app on launch to ensure a per-install 256-bit IPC secret exists (0o600).
    @discardableResult
    public static func ensureSecretExists() -> Data? {
        guard (try? SharedConstants.prepareSharedConfigDirectory()) != nil else { return nil }
        if let existing = readSecret(), existing.count == 32 {
            return existing
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return nil
        }
        let secret = Data(bytes)
        let file = SharedConstants.ipcSecretFileURL
        let hex = secret.map { String(format: "%02x", $0) }.joined()
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if fd >= 0 {
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                try handle.write(contentsOf: Data(hex.utf8))
                try handle.close()
                return secret
            } catch {
                try? handle.close()
                _ = unlink(file.path)
                return nil
            }
        }
        guard errno == EEXIST else { return nil }
        if let valid = readSecret(), valid.count == 32 {
            return valid
        }
        // Self-heal a corrupted or 0-byte secret file atomically via temp file + rename.
        let temp = file.deletingLastPathComponent().appendingPathComponent(".ipc_secret.\(UUID().uuidString)")
        let tmpFd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard tmpFd >= 0 else { return nil }
        let tmpHandle = FileHandle(fileDescriptor: tmpFd, closeOnDealloc: true)
        do {
            try tmpHandle.write(contentsOf: Data(hex.utf8))
            try tmpHandle.close()
            guard rename(temp.path, file.path) == 0 else {
                _ = unlink(temp.path)
                return readSecret()
            }
            return secret
        } catch {
            try? tmpHandle.close()
            _ = unlink(temp.path)
            return nil
        }
    }

    private static func readSecret() -> Data? {
        guard let raw = try? String(contentsOf: SharedConstants.ipcSecretFileURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              raw.count == 64 else {
            return nil
        }
        var data = Data()
        data.reserveCapacity(32)
        var idx = raw.startIndex
        while idx < raw.endIndex {
            let next = raw.index(idx, offsetBy: 2)
            guard let byte = UInt8(raw[idx..<next], radix: 16) else { return nil }
            data.append(byte)
            idx = next
        }
        return data
    }

    private static func canonicalData(for payload: FinderCommandPayload) -> Data {
        let message = "\(payload.action.rawValue)\0\(String(format: "%.3f", payload.timestamp))\0\(payload.paths.joined(separator: "\0"))"
        return Data(message.utf8)
    }

    public static func sign(_ payload: FinderCommandPayload) -> FinderCommandPayload {
        guard let secret = readSecret() else { return payload }
        let mac = HMAC<SHA256>.authenticationCode(for: canonicalData(for: payload), using: SymmetricKey(data: secret))
        let tag = mac.map { String(format: "%02x", $0) }.joined()
        return FinderCommandPayload(action: payload.action, paths: payload.paths, timestamp: payload.timestamp, signature: tag)
    }

    public static func verify(_ payload: FinderCommandPayload) -> Bool {
        guard let sig = payload.signature, sig.count == 64,
              abs(Date().timeIntervalSince1970 - payload.timestamp) <= maxClockSkewSeconds,
              let secret = readSecret() else {
            return false
        }
        var expected = Data()
        expected.reserveCapacity(32)
        var idx = sig.startIndex
        while idx < sig.endIndex {
            let next = sig.index(idx, offsetBy: 2)
            guard let byte = UInt8(sig[idx..<next], radix: 16) else { return false }
            expected.append(byte)
            idx = next
        }
        return HMAC<SHA256>.isValidAuthenticationCode(expected, authenticating: canonicalData(for: payload), using: SymmetricKey(data: secret))
    }
}

public struct FinderCommandPayload: Codable, Equatable, Sendable {
    public let action: FinderCommandAction
    public let paths: [String]
    public let timestamp: TimeInterval
    public let signature: String?

    public init(action: FinderCommandAction, paths: [String], timestamp: TimeInterval = Date().timeIntervalSince1970, signature: String? = nil) {
        self.action = action
        self.paths = paths
        self.timestamp = timestamp
        self.signature = signature
    }

    public var urls: [URL] {
        paths.map { URL(fileURLWithPath: $0) }
    }

    /// Encodes payload into a `parcelzip://command?payload=<base64url>` URL for launching/waking the main app.
    public func toURL() -> URL? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        let b64 = data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        var comps = URLComponents()
        comps.scheme = SharedConstants.urlScheme
        comps.host = "command"
        comps.queryItems = [
            URLQueryItem(name: "action", value: action.rawValue),
            URLQueryItem(name: "payload", value: b64)
        ]
        return comps.url
    }

    /// Decodes a `parcelzip://command?payload=...` URL back into a command payload.
    public static func fromURL(_ url: URL) -> FinderCommandPayload? {
        guard url.scheme?.lowercased() == SharedConstants.urlScheme,
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let b64Raw = comps.queryItems?.first(where: { $0.name == "payload" })?.value else {
            return nil
        }
        var b64 = b64Raw
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = b64.count % 4
        if remainder > 0 {
            b64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: b64) else { return nil }
        return try? JSONDecoder().decode(FinderCommandPayload.self, from: data)
    }

    /// Encodes payload as JSON string for DistributedNotificationCenter fallback.
    public func toJSONString() -> String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func fromJSONString(_ json: String) -> FinderCommandPayload? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(FinderCommandPayload.self, from: data)
    }
}
