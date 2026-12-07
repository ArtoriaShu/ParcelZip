import Foundation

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

public struct FinderCommandPayload: Codable, Equatable, Sendable {
    public let action: FinderCommandAction
    public let paths: [String]
    public let timestamp: TimeInterval

    public init(action: FinderCommandAction, paths: [String], timestamp: TimeInterval = Date().timeIntervalSince1970) {
        self.action = action
        self.paths = paths
        self.timestamp = timestamp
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
