import Foundation

public enum SharedConstants {
    public static let appBundleID = "com.parcelzip.app"
    public static let finderSyncBundleID = "com.parcelzip.app.FinderSync"
    public static let urlScheme = "parcelzip"
    public static let distributedNotificationName = Notification.Name("com.parcelzip.app.finderCommand")

    /// Shared preference file written by the main app and readable by FinderSync extension.
    public static var sharedConfigDirectoryURL: URL {
        let home = realUserHomeDirectoryURL()
        return home
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("ParcelZip", isDirectory: true)
    }

    public static var sharedPrefsFileURL: URL {
        sharedConfigDirectoryURL.appendingPathComponent("finder_prefs.json", isDirectory: false)
    }

    public static var ipcSecretFileURL: URL {
        sharedConfigDirectoryURL.appendingPathComponent("ipc_secret", isDirectory: false)
    }

    static func prepareSharedConfigDirectory() throws {
        let directory = sharedConfigDirectoryURL
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard info.st_uid == getuid() else { throw POSIXError(.EACCES) }
        if info.st_mode & 0o777 != 0o700, fchmod(fd, 0o700) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// Returns the real user's home directory even when called inside a sandboxed extension.
    public static func realUserHomeDirectoryURL() -> URL {
        var pw = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var bufSize = sysconf(_SC_GETPW_R_SIZE_MAX)
        if bufSize <= 0 { bufSize = 4096 }
        var buffer = [CChar](repeating: 0, count: bufSize)
        if getpwuid_r(getuid(), &pw, &buffer, buffer.count, &result) == 0,
           let valid = result, let homeDir = valid.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: homeDir), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    /// Standard archive file extensions recognized directly without polyglot scanning (aligned with Bandizip & 7-Zip).
    public static let knownArchiveExtensions: Set<String> = [
        // Core & compound archives
        "zip", "zipx", "7z", "rar",
        "tar", "tgz", "tbz", "tbz2", "txz", "tlz", "taz", "tzst",
        "gz", "gzip", "bz", "bz2", "bzip2", "xz", "lz", "lzma", "lzma86", "zst", "lz4", "br", "z",
        // Comic book & app/package containers
        "cbz", "cb7", "cbr", "cbt",
        "jar", "war", "ear", "apk", "aab", "ipa", "epub", "xpi", "crx",
        "appx", "msix", "vsix", "nupkg", "whl", "ova", "xip",
        // Legacy, OS, installer & disk image formats
        "iso", "img", "udf", "dmg", "cab", "arj", "lzh", "lha", "pma",
        "cpio", "ar", "rpm", "deb", "udeb", "xar", "pkg",
        "wim", "swm", "esd", "ppkg", "msi", "msp", "msm", "chm", "nsis",
        "vhd", "vhdx", "vmdk", "vdi", "qcow", "qcow2",
        "squashfs", "cramfs", "hfs", "hfsx", "apfs", "ntfs", "fat", "ext", "ext2", "ext3", "ext4"
    ]

    /// ZIP-based document/design formats that start with PK\x03\x04 at offset 0 and must NOT be treated as disguised archives.
    public static let nonArchiveZipContainerExtensions: Set<String> = [
        "docx", "docm", "dotx", "dotm",
        "xlsx", "xlsm", "xltx", "xltm", "xlsb",
        "pptx", "pptm", "potx", "potm", "ppsx", "ppsm",
        "odt", "ods", "odp", "odg", "odf", "ott", "ots", "otp",
        "vsdx", "vsdm", "pages", "numbers", "key",
        "3mf", "kra", "ora", "sketch", "xd", "xmind", "mmap", "mm"
    ]

    public static func isNonArchiveZipContainerURL(_ url: URL) -> Bool {
        nonArchiveZipContainerExtensions.contains(url.pathExtension.lowercased())
    }

    /// Multi-volume archive suffixes like .001, .z01, .r00, .part1.rar
    public static func isSplitArchiveFilename(_ filename: String) -> Bool {
        let lower = filename.lowercased()
        if lower.range(of: #"\.part\d+\.rar$"#, options: .regularExpression) != nil {
            return true
        }
        if lower.range(of: #"\.(7z|zip|rar|tar|gz|bz2|xz|zst)\.\d{3}$"#, options: .regularExpression) != nil {
            return true
        }
        if lower.range(of: #"\.z\d{2}$"#, options: .regularExpression) != nil {
            return true
        }
        if lower.range(of: #"\.r\d{2}$"#, options: .regularExpression) != nil {
            return true
        }
        if lower.hasSuffix(".001") {
            return true
        }
        return false
    }

    public static func isKnownArchiveURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if knownArchiveExtensions.contains(ext) {
            return true
        }
        return isSplitArchiveFilename(url.lastPathComponent)
    }

    /// Preserve selection order, emitting one primary volume path per split archive set.
    public static func primaryVolumes(in urls: [URL]) -> [URL] {
        let selected = Set(urls)
        var seen: Set<URL> = []
        return urls.compactMap { url in
            let candidates = primaryVolumeCandidates(for: url)
            let primary = candidates.first(where: selected.contains)
                ?? candidates.first { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
                ?? url
            return seen.insert(primary).inserted ? primary : nil
        }
    }

    private static func primaryVolumeCandidates(for url: URL) -> [URL] {
        let ext = url.pathExtension
        let lower = ext.lowercased()
        let base = url.deletingPathExtension()
        func decimal(_ digits: Substring) -> Bool {
            !digits.isEmpty && digits.utf8.allSatisfy { (48...57).contains($0) }
        }
        if ext.count == 3, decimal(ext[...]) {
            return [base.appendingPathExtension("001")]
        }
        if ext.count == 3, decimal(ext.dropFirst()), lower.first == "z" || lower.first == "r" {
            let primary = lower.first == "z" ? "zip" : "rar"
            let variants = ext == lower ? [primary, primary.uppercased()] : [primary.uppercased(), primary]
            return variants.map { base.appendingPathExtension($0) }
        }
        let part = base.pathExtension
        if lower == "rar", part.lowercased().hasPrefix("part"), decimal(part.dropFirst(4)) {
            let digits = part.dropFirst(4)
            if digits.drop(while: { $0 == "0" }) == "1" { return [url] }
            let stem = base.deletingPathExtension()
            return (1...digits.count).reversed().map { width in
                let first = part.prefix(4) + String(repeating: "0", count: width - 1) + "1"
                return stem.appendingPathExtension(String(first)).appendingPathExtension(ext)
            }
        }
        return [url]
    }
}

public enum AppLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case system = "system"
    case en = "en"
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case ja = "ja"
    case ko = "ko"
    case de = "de"
    case fr = "fr"
    case es = "es"

    public var id: String { rawValue }

    public var lprojCode: String? {
        self == .system ? nil : rawValue
    }

    public var displayName: String {
        switch self {
        case .system: return L10n.s("跟随系统")
        case .en: return "English"
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .ja: return "日本語"
        case .ko: return "한국어"
        case .de: return "Deutsch"
        case .fr: return "Français"
        case .es: return "Español"
        }
    }
}

public enum FinderMenuStyle: String, Codable, CaseIterable, Sendable {
    /// Default: clean single submenu "ParcelZip ▸"
    case submenu = "submenu"
    /// Flat frequent actions + "More ParcelZip ▸" submenu
    case flat = "flat"

    public var displayName: String {
        switch self {
        case .submenu: return L10n.s("收进一个子菜单（推荐）")
        case .flat: return L10n.s("在顶层显示常用操作")
        }
    }
}

public struct SharedFinderPreferences: Codable, Equatable, Sendable {
    public static let currentPrefsVersion = 2

    public var menuStyle: FinderMenuStyle
    public var detectDisguisedArchivesInMenu: Bool
    public var appLanguage: AppLanguage
    private var prefsVersion: Int

    public init(
        menuStyle: FinderMenuStyle = .submenu,
        detectDisguisedArchivesInMenu: Bool = false,
        appLanguage: AppLanguage = .system,
        prefsVersion: Int = SharedFinderPreferences.currentPrefsVersion
    ) {
        self.menuStyle = menuStyle
        self.detectDisguisedArchivesInMenu = detectDisguisedArchivesInMenu
        self.appLanguage = appLanguage
        self.prefsVersion = prefsVersion
    }

    private enum CodingKeys: String, CodingKey {
        case menuStyle
        case detectDisguisedArchivesInMenu
        case appLanguage
        case prefsVersion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.menuStyle = try c.decodeIfPresent(FinderMenuStyle.self, forKey: .menuStyle) ?? .submenu
        let version = try c.decodeIfPresent(Int.self, forKey: .prefsVersion) ?? 1
        self.prefsVersion = Self.currentPrefsVersion
        if version < 2 {
            // Migrate legacy default-on menu probing to opt-in to avoid macOS TCC folder prompts on normal files.
            self.detectDisguisedArchivesInMenu = false
        } else {
            self.detectDisguisedArchivesInMenu = try c.decodeIfPresent(Bool.self, forKey: .detectDisguisedArchivesInMenu) ?? false
        }
        self.appLanguage = try c.decodeIfPresent(AppLanguage.self, forKey: .appLanguage) ?? .system
    }

    public static func load() -> SharedFinderPreferences {
        if let data = try? Data(contentsOf: SharedConstants.sharedPrefsFileURL),
           let decoded = try? JSONDecoder().decode(SharedFinderPreferences.self, from: data) {
            return decoded
        }
        if let defaults = UserDefaults(suiteName: SharedConstants.appBundleID),
           let raw = defaults.string(forKey: "finderMenuStyle"),
           let style = FinderMenuStyle(rawValue: raw) {
            let version = defaults.integer(forKey: "finderPrefsVersion")
            let detect = version >= 2 ? (defaults.object(forKey: "detectDisguisedArchivesInMenu") as? Bool ?? false) : false
            let lang = defaults.string(forKey: "appLanguage").flatMap(AppLanguage.init(rawValue:)) ?? .system
            return SharedFinderPreferences(menuStyle: style, detectDisguisedArchivesInMenu: detect, appLanguage: lang)
        }
        return SharedFinderPreferences()
    }

    public func save() {
        var normalized = self
        normalized.prefsVersion = Self.currentPrefsVersion
        if (try? SharedConstants.prepareSharedConfigDirectory()) != nil,
           let data = try? JSONEncoder().encode(normalized) {
            try? data.write(to: SharedConstants.sharedPrefsFileURL, options: .atomic)
        }
        if let defaults = UserDefaults(suiteName: SharedConstants.appBundleID) {
            defaults.set(menuStyle.rawValue, forKey: "finderMenuStyle")
            defaults.set(detectDisguisedArchivesInMenu, forKey: "detectDisguisedArchivesInMenu")
            defaults.set(appLanguage.rawValue, forKey: "appLanguage")
            defaults.set(Self.currentPrefsVersion, forKey: "finderPrefsVersion")
        }
    }
}
