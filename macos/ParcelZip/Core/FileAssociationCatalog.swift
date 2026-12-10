import Foundation
import UniformTypeIdentifiers

/// One content type ParcelZip can be the default app for. On macOS the default handler is
/// stored per UTType, so a row can cover several extensions (e.g. `.zipx .zst .cab …`).
public struct ArchiveFormatEntry: Identifiable, Hashable, Sendable {
    public let id: String            // UTType identifier
    public let label: String         // short display label, e.g. "ZIP" or "ZIPX / TBZ / …"
    public let extensions: [String]  // lower-case, without dot, engine-supported only
    public let typeDescription: String
    public let isCommon: Bool
}

/// Effective default-app state, read back from Launch Services.
public enum AssociationState: String, Sendable {
    case associated
    case otherApp = "other_app"
    case notRegistered = "not_registered"
    case noDefault = "no_default"
    case unknown

    /// Being the default wins; a missing own registration comes before "another app",
    /// because the user cannot pick ParcelZip until Launch Services knows it can open the type.
    public static func resolve(defaultBundleID: String?, queryFailed: Bool, ourBundleID: String, isCandidate: Bool) -> AssociationState {
        if !queryFailed, let id = defaultBundleID, id == ourBundleID { return .associated }
        if !isCandidate { return .notRegistered }
        if queryFailed { return .unknown }
        return defaultBundleID == nil ? .noDefault : .otherApp
    }
}

/// True when a default-app request ended because the user chose to keep the current app in the
/// system's confirmation prompt. macOS reports that as a generic Cocoa error (256, "The file couldn't
/// be opened") whose underlying error is `userCanceledErr` (-128), not as `NSUserCancelledError`.
public func isDefaultAppRequestCancellation(domain: String, code: Int, underlyingDomain: String?, underlyingCode: Int?) -> Bool {
    let cocoa = "NSCocoaErrorDomain", osStatus = "NSOSStatusErrorDomain", userCanceled = -128, cocoaUserCancelled = 3072
    if domain == cocoa && code == cocoaUserCancelled { return true }
    if domain == osStatus && code == userCanceled { return true }
    return underlyingDomain == osStatus && underlyingCode == userCanceled
}

/// Per-type outcome of an association request.
public enum AssociationOutcome: String, Sendable {
    case registered
    case defaultConfirmed = "default_confirmed"
    case needsUserAction = "needs_user_action"
    case unchanged
    case cancelled
    case unsupported
    case failed
}

/// The formats the association UI manages, generated from the app's own `CFBundleDocumentTypes`
/// (what Launch Services can route to ParcelZip) and filtered to extensions the engine opens
/// (`SharedConstants.knownArchiveExtensions`). No second hard-coded list.
public enum ArchiveFormatCatalog {
    /// Abstract parents: making ParcelZip their default would also capture unrelated formats.
    static let excludedTypes: Set<String> = ["public.archive", "public.data", "public.item", "public.content"]

    /// Types macOS mounts on double-click; excluded from "select all".
    public static let diskImageTypes: Set<String> = ["com.apple.disk-image", "com.apple.disk-image-udif", "public.iso-image"]

    /// Suggested for new users; intersected with what is actually declared and supported.
    public static let commonTypeIdentifiers: [String] = [
        "public.zip-archive", "org.7-zip.7-zip-archive", "com.rarlab.rar-archive",
        "public.tar-archive", "org.gnu.gnu-zip-archive"
    ]

    public static func formats(infoDictionary info: [String: Any],
                               supportedExtensions: Set<String> = SharedConstants.knownArchiveExtensions) -> [ArchiveFormatEntry] {
        let declared = declaredTypeTags(info)
        let documentTypes = info["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
        var seen: Set<String> = []
        var result: [ArchiveFormatEntry] = []
        for documentType in documentTypes {
            let contentTypes = documentType["LSItemContentTypes"] as? [String] ?? []
            for identifier in contentTypes where !excludedTypes.contains(identifier) && seen.insert(identifier).inserted {
                let system = UTType(identifier)
                var extensions = declared[identifier]?.extensions ?? system?.tags[.filenameExtension] ?? []
                extensions = orderedUnique(extensions.map { $0.lowercased() }).filter { supportedExtensions.contains($0) }
                guard !extensions.isEmpty else { continue }
                let description = describe(identifier: identifier, extensions: extensions)
                result.append(ArchiveFormatEntry(
                    id: identifier,
                    label: label(for: extensions),
                    extensions: extensions,
                    typeDescription: description,
                    isCommon: commonTypeIdentifiers.contains(identifier)))
            }
        }
        return result
    }

    /// Same wording as the Windows catalog (`ArchiveFormatCatalog.Describe`), in the app language
    /// rather than the system's UTType description, so both platforms read alike.
    static func describe(identifier: String, extensions: [String]) -> String {
        if identifier == "com.parcelzip.extended-archive" { return L10n.s("其他压缩格式") }
        switch extensions.first ?? "" {
        case "zip", "zipx": return L10n.f("%@ 压缩包", "ZIP")
        case "7z": return L10n.f("%@ 压缩包", "7-Zip")
        case "rar": return L10n.f("%@ 压缩包", "RAR")
        case "tar": return L10n.s("TAR 归档")
        case "gz", "gzip": return L10n.f("%@ 压缩文件", "Gzip")
        case "bz2", "bz": return L10n.f("%@ 压缩文件", "Bzip2")
        case "xz": return L10n.f("%@ 压缩文件", "XZ")
        case "zst": return L10n.f("%@ 压缩文件", "Zstandard")
        case "tgz": return L10n.f("%@ 压缩的 TAR 归档", "Gzip")
        case "tbz", "tbz2": return L10n.f("%@ 压缩的 TAR 归档", "Bzip2")
        case "txz": return L10n.f("%@ 压缩的 TAR 归档", "XZ")
        case "tzst": return L10n.f("%@ 压缩的 TAR 归档", "Zstandard")
        case "cbz": return L10n.f("漫画压缩包（%@）", "ZIP")
        case "cbr": return L10n.f("漫画压缩包（%@）", "RAR")
        case "cb7": return L10n.f("漫画压缩包（%@）", "7-Zip")
        case "cbt": return L10n.f("漫画压缩包（%@）", "TAR")
        case "iso": return L10n.s("光盘映像")
        case "dmg", "img": return L10n.s("磁盘映像")
        case "wim": return L10n.s("Windows 映像")
        case let ext: return L10n.f("%@ 压缩包", ext.uppercased())
        }
    }

    static func label(for extensions: [String]) -> String {
        let head = extensions.prefix(3).map { $0.uppercased() }.joined(separator: " / ")
        return extensions.count > 3 ? head + " / …" : head
    }

    private static func orderedUnique(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        return values.filter { seen.insert($0).inserted }
    }

    private static func declaredTypeTags(_ info: [String: Any]) -> [String: (extensions: [String], description: String?)] {
        var map: [String: (extensions: [String], description: String?)] = [:]
        for key in ["UTImportedTypeDeclarations", "UTExportedTypeDeclarations"] {
            for declaration in info[key] as? [[String: Any]] ?? [] {
                guard let identifier = declaration["UTTypeIdentifier"] as? String else { continue }
                let tags = declaration["UTTypeTagSpecification"] as? [String: Any]
                let ext: [String]
                if let list = tags?["public.filename-extension"] as? [String] { ext = list }
                else if let single = tags?["public.filename-extension"] as? String { ext = [single] }
                else { ext = [] }
                map[identifier] = (ext, declaration["UTTypeDescription"] as? String)
            }
        }
        return map
    }
}

// MARK: - First-run onboarding state

public enum OnboardingStatus: String, Sendable {
    case notStarted = "not_started"
    case inProgress = "in_progress"
    case completed
    case skipped
}

public enum OnboardingStep: String, CaseIterable, Sendable {
    case welcome, associations, integration, preferences, done
}

public enum OnboardingPolicy {
    /// Bump only when existing users must see new onboarding content; completed users are never re-prompted.
    public static let currentVersion = 1

    /// A missing or unreadable status is migrated: anyone with an earlier ParcelZip footprint is an
    /// existing user (skipped); only a profile with no trace at all starts the onboarding.
    public static func migrate(stored: String?, hasLegacyFootprint: Bool) -> OnboardingStatus {
        if let stored, let status = OnboardingStatus(rawValue: stored) { return status }
        return hasLegacyFootprint ? .skipped : .notStarted
    }

    /// Auto-show only on a normal launch (no file / Finder request to serve first) and only while unfinished.
    public static func shouldAutoShow(_ status: OnboardingStatus, launchedWithRequest: Bool) -> Bool {
        !launchedWithRequest && (status == .notStarted || status == .inProgress)
    }
}
