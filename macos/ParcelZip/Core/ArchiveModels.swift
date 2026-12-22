import Foundation

// MARK: - Archive Entry & Tree Models

public struct ArchiveEntry: Identifiable, Hashable, Sendable {
    public let id: String               // Unique row identity (equals normalizedPath unless duplicate exists)
    public let normalizedPath: String   // Normalized internal archive path (e.g. "mitsu008/amitsu.jpg")
    public let path: String             // Exact path reported by 7zz (used when passing target paths back to 7zz)
    public let name: String             // File or folder basename
    public let parentPath: String       // Parent directory path inside archive ("" for root)
    public let fileExtension: String    // Cached lowercased file extension (avoids repeated NSString bridging on 100k items)
    public let isDirectory: Bool
    public let uncompressedSize: UInt64? // nil when the archive listing omits the size (e.g. bzip2)
    public var size: UInt64 { uncompressedSize ?? 0 } // Known bytes for extraction estimates
    public let packedSize: UInt64?      // nil when the format has no per-entry value (e.g. a shared solid 7z block)
    public let modifiedDate: Date?
    public let isEncrypted: Bool
    public let crc: String?
    public let method: String?
    public let attributes: String?

    public init(
        id: String? = nil,
        path: String,
        displayPath: String? = nil,
        isDirectory: Bool,
        size: UInt64?,
        packedSize: UInt64?,
        modifiedDate: Date?,
        isEncrypted: Bool,
        crc: String? = nil,
        method: String? = nil,
        attributes: String? = nil
    ) {
        let effectiveDisplay = displayPath ?? path
        let trimmed = effectiveDisplay.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.normalizedPath = trimmed
        self.id = id ?? trimmed
        self.path = path
        self.isDirectory = isDirectory
        self.uncompressedSize = size
        self.packedSize = packedSize
        self.modifiedDate = modifiedDate
        self.isEncrypted = isEncrypted
        self.crc = crc
        self.method = method
        self.attributes = attributes

        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: true)
        let basename = parts.last.map(String.init) ?? trimmed
        self.name = basename
        if let dot = basename.lastIndex(of: "."), dot != basename.startIndex {
            let afterDot = basename.index(after: dot)
            self.fileExtension = afterDot < basename.endIndex ? basename[afterDot...].lowercased() : ""
        } else {
            self.fileExtension = ""
        }
        if parts.count > 1 {
            self.parentPath = parts.dropLast().joined(separator: "/")
        } else {
            self.parentPath = ""
        }
    }

    private static let cameraRAWExtensions: Set<String> = [
        "dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2",
        "raf", "orf", "rw2", "pef", "srw", "3fr", "fff", "iiq", "rwl",
        "x3f", "erf", "mrw", "dcr", "kdc", "gpr", "raw", "mos", "mef"
    ]
    private static let svgExtensions: Set<String> = ["svg", "svgz"]
    private static let animatedImageExtensions: Set<String> = ["gif", "webp", "apng", "png"]
    private static let rasterImageExtensions: Set<String> = [
        "jpg", "jpeg", "jfif", "jpe", "pjpeg", "pjp",
        "png", "gif", "webp", "apng", "heic", "heif",
        "bmp", "dib", "tiff", "tif", "avif", "ico", "cur", "icns",
        "jp2", "j2k", "jpf", "jxl", "tga", "exr", "hdr", "dds",
        "psd", "psb", "wdp", "hdp", "jxr",
        "ppm", "pgm", "pbm", "pnm", "xbm", "pcx", "sgi", "pct", "pict", "qoi"
    ]
    private static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "3gp", "3g2", "webm", "mkv", "avi",
        "mpg", "mpeg", "m2v", "flv", "f4v", "wmv", "asf",
        "ts", "mts", "m2ts", "ogv", "vob", "rm", "rmvb"
    ]
    private static let audioExtensions: Set<String> = [
        "mp3", "m4a", "wav", "aac", "flac", "aiff", "aif", "aifc",
        "caf", "alac", "ogg", "oga", "opus", "wma", "weba", "mka",
        "amr", "ape", "wv", "mpc", "ac3", "dts", "mid", "midi"
    ]
    private static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mdx"]
    private static let subtitleExtensions: Set<String> = [
        "lrc", "srt", "ass", "ssa", "vtt", "sub", "sbv",
        "smi", "sami", "ttml", "dfxp", "trc", "yrc"
    ]
    private static let htmlExtensions: Set<String> = ["html", "htm", "xhtml"]
    private static let tabularExtensions: Set<String> = ["csv", "tsv"]
    private static let fontExtensions: Set<String> = ["ttf", "otf", "woff", "woff2", "ttc"]
    private static let officeExtensions: Set<String> = [
        "docx", "docm", "dotx", "dotm", "xlsx", "xlsm", "xltx", "xltm", "pptx", "pptm", "ppsx", "ppsm", "potx", "potm",
        "odt", "ods", "odp", "doc", "xls", "ppt", "pages", "numbers", "key"
    ]
    private static let knownTextExtensions: Set<String> = [
        "txt", "text", "json", "jsonc", "json5", "jsonl", "ndjson",
        "xml", "xsd", "xsl", "xslt", "dtd", "rss", "atom", "kml", "gpx",
        "yaml", "yml", "toml", "ini", "cfg", "conf", "cnf", "env", "properties",
        "cs", "csx", "xaml", "csproj", "sln", "props", "targets", "ps1", "psm1", "bat", "cmd", "reg", "inf",
        "swift", "c", "h", "cpp", "cxx", "cc", "hpp", "hxx", "hh", "m", "mm",
        "py", "pyi", "js", "mjs", "cjs", "ts", "mts", "cts", "tsx", "jsx",
        "css", "scss", "sass", "less", "sh", "zsh", "bash", "fish", "rb", "go", "rs",
        "java", "kt", "kts", "scala", "groovy", "gradle", "lua", "php", "pl", "pm", "r", "dart",
        "vue", "svelte", "astro", "zig", "nim", "ex", "exs", "erl", "hs", "ml", "clj", "jl",
        "fs", "fsx", "vb", "vbs", "asm", "s", "sql", "graphql", "gql", "proto", "prisma", "sol",
        "tf", "hcl", "nix", "cmake", "mk", "mak", "glsl", "hlsl", "wgsl", "metal", "vert", "frag",
        "log", "out", "err", "trace", "plist", "strings", "xcconfig", "pbxproj", "entitlements",
        "nfo", "diz", "asc", "ans", "me", "1st", "cue", "m3u", "m3u8", "pls", "xspf", "opml",
        "vcf", "ics", "vcard", "sfv", "md5", "sha1", "sha256", "sha512",
        "tex", "latex", "bib", "rst", "adoc", "asciidoc", "org", "diff", "patch",
        "iss", "nsi", "nsh", "spec", "desktop", "service", "manifest",
        "gitignore", "gitattributes", "gitmodules", "editorconfig", "dockerignore", "npmrc",
        "geojson", "topojson", "webmanifest", "ipynb", "lock", "tcl", "eml"
    ]
    private static let extensionlessTextNames: Set<String> = [
        "readme", "license", "licence", "copying", "notice", "makefile", "gnumakefile",
        "dockerfile", "containerfile", "vagrantfile", "procfile", "rakefile", "justfile",
        "changelog", "changes", "history", "news", "todo", "authors", "contributors",
        "contributing", "podfile", "gemfile", "brewfile", "fastfile", "cartfile", "hosts"
    ]

    /// Native camera RAW formats decoded via macOS ImageIO (embedded preview + full RAW decode).
    public var isCameraRAWFile: Bool { Self.cameraRAWExtensions.contains(fileExtension) }

    /// Vector SVG images.
    public var isSVGFile: Bool { Self.svgExtensions.contains(fileExtension) }

    /// Raster image formats that may contain multiple animation frames (GIF, WebP, APNG).
    public var isAnimatedImageCandidate: Bool { Self.animatedImageExtensions.contains(fileExtension) }

    public var isImageFile: Bool {
        Self.rasterImageExtensions.contains(fileExtension) || isCameraRAWFile || isSVGFile
    }

    public var isVideoFile: Bool { Self.videoExtensions.contains(fileExtension) }

    public var isAudioFile: Bool { Self.audioExtensions.contains(fileExtension) }

    public var isMarkdownFile: Bool { Self.markdownExtensions.contains(fileExtension) }

    public var isSubtitleFile: Bool { Self.subtitleExtensions.contains(fileExtension) }

    public var isHTMLFile: Bool { Self.htmlExtensions.contains(fileExtension) }

    public var isTabularFile: Bool { Self.tabularExtensions.contains(fileExtension) }

    public var isRTFFile: Bool { fileExtension == "rtf" }

    public var isFontFile: Bool { Self.fontExtensions.contains(fileExtension) }

    public var isOfficeDocumentFile: Bool { Self.officeExtensions.contains(fileExtension) }

    public var isTextLikeFile: Bool {
        if isMarkdownFile || isSubtitleFile || isHTMLFile || isTabularFile { return true }
        if Self.knownTextExtensions.contains(fileExtension) { return true }
        if fileExtension.isEmpty {
            let lowered = name.lowercased()
            // Dotfiles (.env, .gitignore) carry their type in the name itself.
            if lowered.hasPrefix(".") { return Self.knownTextExtensions.contains(String(lowered.dropFirst())) }
            return Self.extensionlessTextNames.contains(lowered)
        }
        return false
    }

    /// Unknown names that may still hold readable text, decided by content. 3D models are often plain text
    /// but Quick Look renders them.
    public var allowsTextSniffing: Bool {
        !isDirectory && !isImageFile && !isVideoFile && !isAudioFile && !isPDFFile && !isFontFile && !isRTFFile &&
            !isOfficeDocumentFile && !isKnownArchiveFile &&
            !["obj", "stl", "ply", "dae", "usda", "usd", "webarchive", "webloc"].contains(fileExtension)
    }

    public var isPDFFile: Bool {
        fileExtension == "pdf"
    }

    /// Standard archive files (not disguised media) that should offer nested drill-in instead of Quick Look.
    public var isKnownArchiveFile: Bool {
        !isDirectory && (SharedConstants.knownArchiveExtensions.contains(fileExtension) ||
                         SharedConstants.isSplitArchiveFilename(name))
    }

    public var isPotentiallyNestedArchive: Bool {
        guard !isDirectory else { return false }
        if SharedConstants.knownArchiveExtensions.contains(fileExtension) ||
           SharedConstants.isSplitArchiveFilename(name) {
            return true
        }
        let disguiseExts: Set<String> = [
            "mp4", "mkv", "mov", "avi", "webm", "m4v",
            "jpg", "jpeg", "png", "gif", "webp", "bmp", "heic",
            "bin", "dat", "bak", "tmp", ""
        ]
        if disguiseExts.contains(fileExtension) {
            return true
        }
        if fileExtension.hasPrefix("zip") || fileExtension.hasPrefix("7z") ||
           fileExtension.hasPrefix("rar") || fileExtension.hasPrefix("tar") ||
           fileExtension.unicodeScalars.contains(where: { !$0.isASCII }) {
            return true
        }
        return false
    }

    public var compressionRatio: Double? {
        guard !isDirectory, let size = uncompressedSize, size > 0, let packedSize else { return nil }
        return Double(packedSize) / Double(size)
    }

    public var formattedSize: String {
        guard !isDirectory, let uncompressedSize else { return "—" }
        return formatByteCount(uncompressedSize)
    }

    public var typeGroup: ArchiveEntryTypeGroup {
        if isDirectory { return .dir }
        if isImageFile || isSVGFile { return .image }
        if isVideoFile || isAudioFile || isSubtitleFile { return .media }
        if isPDFFile || isFontFile || isOfficeDocumentFile || isMarkdownFile || isTabularFile || isHTMLFile || isTextLikeFile || isRTFFile {
            return .doc
        }
        if isKnownArchiveFile { return .archive }
        return .other
    }
}

public enum ArchiveEntryTypeGroup: String, CaseIterable, Identifiable, Sendable {
    case dir
    case image
    case media
    case doc
    case archive
    case other

    public var id: String { rawValue }

    public var sortOrder: Int {
        switch self {
        case .dir: return 0
        case .image: return 1
        case .media: return 2
        case .doc: return 3
        case .archive: return 4
        case .other: return 5
        }
    }

    public var localizedTitle: String {
        switch self {
        case .dir: return L10n.s("文件夹")
        case .image: return L10n.s("图片")
        case .media: return L10n.s("媒体")
        case .doc: return L10n.s("文档")
        case .archive: return L10n.s("压缩包")
        case .other: return L10n.s("其他")
        }
    }

    public var symbolName: String {
        switch self {
        case .dir: return "folder.fill"
        case .image: return "photo"
        case .media: return "play.rectangle"
        case .doc: return "doc.text"
        case .archive: return "archivebox"
        case .other: return "doc"
        }
    }
}

public enum ArchiveListRowItem: Identifiable, Sendable {
    case groupHeader(group: ArchiveEntryTypeGroup, count: Int, collapsed: Bool)
    case entry(ArchiveEntry)

    public var id: String {
        switch self {
        case .groupHeader(let group, _, _): return "__group__:\(group.rawValue)"
        case .entry(let entry): return entry.id
        }
    }
}

public final class ArchiveDirectoryNode: Identifiable, Hashable, @unchecked Sendable {
    public let id: String               // "" for root, or "a/b"
    public let name: String
    public let fullPath: String
    public var children: [ArchiveDirectoryNode] = []
    public var directFileCount: Int = 0
    public var totalFileCount: Int = 0
    public var totalSize: UInt64 = 0
    public private(set) var hasUnknownSize = false

    public init(fullPath: String, name: String) {
        self.id = fullPath
        self.fullPath = fullPath
        self.name = name
    }

    public static func == (lhs: ArchiveDirectoryNode, rhs: ArchiveDirectoryNode) -> Bool {
        lhs.id == rhs.id
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    /// Builds a hierarchical directory tree from a flat list of `ArchiveEntry`.
    public static func buildTree(from entries: [ArchiveEntry], rootName: String) -> ArchiveDirectoryNode {
        let root = ArchiveDirectoryNode(fullPath: "", name: rootName)
        var nodeMap: [String: ArchiveDirectoryNode] = ["": root]

        func ensureDirectory(_ path: String) -> ArchiveDirectoryNode {
            if let existing = nodeMap[path] { return existing }
            let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            var currentPath = ""
            var parent = root
            for part in parts {
                currentPath = currentPath.isEmpty ? part : "\(currentPath)/\(part)"
                if let existing = nodeMap[currentPath] {
                    parent = existing
                } else {
                    let node = ArchiveDirectoryNode(fullPath: currentPath, name: part)
                    nodeMap[currentPath] = node
                    parent.children.append(node)
                    parent = node
                }
            }
            return parent
        }

        for entry in entries {
            if entry.isDirectory {
                if !entry.normalizedPath.isEmpty {
                    _ = ensureDirectory(entry.normalizedPath)
                }
            } else {
                let parent = entry.parentPath.isEmpty ? root : ensureDirectory(entry.parentPath)
                parent.directFileCount += 1
                if entry.uncompressedSize == nil { parent.hasUnknownSize = true }
                let (sum, ov) = parent.totalSize.addingReportingOverflow(entry.size)
                parent.totalSize = ov ? UInt64.max : sum
            }
        }

        func sortAndAggregate(_ node: ArchiveDirectoryNode) -> (Int, UInt64) {
            node.children.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            var files = node.directFileCount
            var size = node.totalSize
            for child in node.children {
                let (cf, cs) = sortAndAggregate(child)
                if child.hasUnknownSize { node.hasUnknownSize = true }
                files += cf
                let (sum, ov) = size.addingReportingOverflow(cs)
                size = ov ? UInt64.max : sum
            }
            node.totalFileCount = files
            node.totalSize = size
            return (files, size)
        }

        _ = sortAndAggregate(root)
        return root
    }
}

// MARK: - Archive Metadata & Formats

public struct ArchiveMetadata: Equatable, Sendable {
    public let url: URL
    public let archiveType: String
    public let physicalSize: UInt64
    public let payloadOffset: UInt64
    public let isZip64: Bool
    public let isSolid: Bool
    public let isHeaderEncrypted: Bool
    public let isSplitVolume: Bool
    public let polyglotDetection: PolyglotDetectionResult?
    /// Archive-level comment (ZIP / RAR), normalised to `\n` line endings; nil when absent.
    public let comment: String?

    public var isEditable: Bool {
        let lower = archiveType.lowercased()
        let supported = (lower == "zip" || lower == "7z" || lower == "tar")
        // Do not directly mutate polyglot or split-volume files in-place
        return supported && payloadOffset == 0 && !isSplitVolume
    }

    /// Only plain (non-polyglot, single-volume) ZIP archives can have their comment rewritten in place.
    public var supportsCommentEditing: Bool {
        isEditable && archiveType.caseInsensitiveCompare("zip") == .orderedSame
    }

    public init(
        url: URL,
        archiveType: String,
        physicalSize: UInt64,
        payloadOffset: UInt64,
        isZip64: Bool = false,
        isSolid: Bool = false,
        isHeaderEncrypted: Bool = false,
        isSplitVolume: Bool = false,
        polyglotDetection: PolyglotDetectionResult? = nil,
        comment: String? = nil
    ) {
        self.url = url
        self.archiveType = archiveType
        self.physicalSize = physicalSize
        self.payloadOffset = payloadOffset
        self.isZip64 = isZip64
        self.isSolid = isSolid
        self.isHeaderEncrypted = isHeaderEncrypted
        self.isSplitVolume = isSplitVolume
        self.polyglotDetection = polyglotDetection
        self.comment = comment
    }
}

public enum CodePageOption: String, CaseIterable, Identifiable, Sendable {
    case auto = "auto"
    case utf8 = "65001"
    case gbk = "936"
    case shiftJIS = "932"
    case big5 = "950"
    case eucKR = "949"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return L10n.s("自动检测")
        case .utf8: return "UTF-8"
        case .gbk: return L10n.s("简体中文 (GBK)")
        case .shiftJIS: return L10n.s("日文 (Shift-JIS)")
        case .big5: return L10n.s("繁体中文 (Big5)")
        case .eucKR: return L10n.s("韩文 (EUC-KR)")
        }
    }

    public var shortLabel: String {
        switch self {
        case .auto: return L10n.s("编码: 自动")
        case .utf8: return "UTF-8"
        case .gbk: return "GBK"
        case .shiftJIS: return "Shift-JIS"
        case .big5: return "Big5"
        case .eucKR: return "EUC-KR"
        }
    }

    /// Returns the `-mcp=<id>` argument for 7zz, or nil for `.auto`.
    public var sevenZipFlag: String? {
        switch self {
        case .auto: return nil
        default: return "-mcp=\(rawValue)"
        }
    }

    /// Native macOS Foundation encoding corresponding to this code page (nil for `.auto`).
    var stringEncoding: String.Encoding? {
        switch self {
        case .auto:
            return nil
        case .utf8:
            return .utf8
        case .gbk:
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        case .shiftJIS:
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)))
        case .big5:
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.big5_HKSCS_1999.rawValue)))
        case .eucKR:
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.dosKorean.rawValue)))
        }
    }
}

/// Decodes legacy non-UTF-8 archive filenames (GBK/GB18030, Shift-JIS, Big5, EUC-KR) on macOS,
/// where 7zz does not implement Windows `-mcp=<id>` codepage tables.
enum LegacyCodePageDecoder {
    /// Returns true if a string contains 7zz's Unix PUA raw-byte escapes (U+EF80..U+EFFF).
    static func hasSevenZipEscapedBytes(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value >= 0xEF80 && $0.value <= 0xEFFF }
    }

    /// Reconstructs the original raw byte sequence from a 7zz POSIX output path.
    /// 7zz maps non-UTF-8 raw bytes `b` (0x80..0xFF) to Unicode PUA `U+EF00 | b`,
    /// while valid UTF-8 byte runs pass through as their UTF-8 code points.
    static func rawBytes(fromSevenZipPath path: String) -> Data {
        var bytes = Data()
        bytes.reserveCapacity(path.utf8.count)
        for scalar in path.unicodeScalars {
            if scalar.value >= 0xEF80 && scalar.value <= 0xEFFF {
                bytes.append(UInt8(scalar.value & 0xFF))
            } else {
                bytes.append(contentsOf: scalar.utf8)
            }
        }
        return bytes
    }

    /// Resolves the best encoding for a set of raw (non-UTF-8-flagged) archive entry names.
    static func resolveEncoding(for rawNames: [Data], requested: CodePageOption) -> String.Encoding? {
        if let explicit = requested.stringEncoding {
            return explicit
        }
        let nonASCII = rawNames.filter { $0.contains(where: { $0 >= 0x80 }) }
        guard !nonASCII.isEmpty else { return nil }

        // If every non-ASCII name is already valid UTF-8, keep UTF-8 (e.g. Linux Info-ZIP without bit 11).
        if nonASCII.allSatisfy({ isValidUTF8($0) }) {
            return .utf8
        }

        let preferredLang = (Locale.preferredLanguages.first ?? "").lowercased()
        let candidates: [CodePageOption] = [.gbk, .shiftJIS, .big5, .eucKR]
        var bestEncoding: String.Encoding?
        var bestScore = Int.min

        for option in candidates {
            guard let encoding = option.stringEncoding else { continue }
            var score = 0
            var allDecoded = true
            for data in nonASCII {
                guard let decoded = String(data: data, encoding: encoding) else {
                    allDecoded = false
                    break
                }
                score += scoreDecodedFilename(decoded, option: option, preferredLanguage: preferredLang)
            }
            if allDecoded {
                // Locale-aware tie-breaker for overlapping legacy double-byte ranges (GBK vs Big5 vs EUC-KR)
                if preferredLang.hasPrefix("ko") && option == .eucKR {
                    score += 4
                } else if preferredLang.hasPrefix("ja") && option == .shiftJIS {
                    score += 4
                } else if (preferredLang.hasPrefix("zh-hant") || preferredLang.hasPrefix("zh-tw") || preferredLang.hasPrefix("zh-hk")) && option == .big5 {
                    score += 4
                } else if option == .gbk {
                    score += 2
                }
                if score > bestScore {
                    bestScore = score
                    bestEncoding = encoding
                }
            }
        }
        return bestEncoding ?? CodePageOption.gbk.stringEncoding
    }

    static func decode(_ data: Data, encoding: String.Encoding) -> String? {
        guard let decoded = String(data: data, encoding: encoding) else { return nil }
        return decoded
    }

    private static func isValidUTF8(_ data: Data) -> Bool {
        guard let s = String(data: data, encoding: .utf8) else { return false }
        return !s.unicodeScalars.contains { $0.value == 0xFFFD || ($0.value >= 0xEF80 && $0.value <= 0xEFFF) }
    }

    private static func scoreDecodedFilename(_ text: String, option: CodePageOption, preferredLanguage: String) -> Int {
        let isKoreanLocale = preferredLanguage.hasPrefix("ko")
        var score = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v == 0xFFFD || v < 0x20 || (v >= 0x7F && v <= 0x9F) {
                score -= 50
            } else if v < 0x80 {
                continue
            } else if (0x3040...0x30FF).contains(v) {
                // Hiragana / Katakana strongly indicates Japanese Shift-JIS
                score += (option == .shiftJIS) ? 7 : 1
            } else if (0xAC00...0xD7AF).contains(v) || (0x3130...0x318F).contains(v) {
                // CP949 maps almost the entire GBK byte space onto Hangul syllables, so only outscore CJK on Korean locales
                score += (option == .eucKR) ? (isKoreanLocale ? 6 : 2) : 0
            } else if (0x4E00...0x9FFF).contains(v) {
                // Common CJK Unified Ideographs
                score += 4
            } else if (0x3000...0x303F).contains(v) || (0xFF01...0xFF60).contains(v) {
                // Fullwidth CJK punctuation
                score += 2
            } else if (0xFF61...0xFF9F).contains(v) {
                // Halfwidth Katakana is often GBK/Big5 bytes misdecoded as Shift-JIS
                score -= 4
            } else if (0x2500...0x257F).contains(v) || (0x00A0...0x02FF).contains(v) {
                // Box-drawing / Latin diacritics mixed into CJK bytes usually indicates wrong CJK codepage
                score -= 3
            } else {
                score -= 2
            }
        }
        return score
    }
}

// MARK: - Compression & Extraction Options

public enum OutputArchiveFormat: String, CaseIterable, Identifiable, Sendable {
    case zip = "zip"
    case sevenZip = "7z"
    case tar = "tar"
    case tarGz = "tar.gz"
    case tarBz2 = "tar.bz2"
    case tarXz = "tar.xz"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .zip: return "ZIP (.zip)"
        case .sevenZip: return "7-Zip (.7z)"
        case .tar: return "TAR (.tar)"
        case .tarGz: return "TAR.GZ (.tar.gz)"
        case .tarBz2: return "TAR.BZ2 (.tar.bz2)"
        case .tarXz: return "TAR.XZ (.tar.xz)"
        }
    }

    public var fileExtension: String { rawValue }

    public var supportsEncryption: Bool {
        self == .zip || self == .sevenZip
    }

    public var supportsSplitVolumes: Bool {
        self == .zip || self == .sevenZip || self == .tar
    }

    /// Only 7z archives can be wrapped in the 7-Zip GUI self-extractor module.
    public var supportsSelfExtracting: Bool { self == .sevenZip }

    /// Archive-level comments can only be written for ZIP output.
    public var supportsComment: Bool { self == .zip }
}

public enum CompressionLevel: Int, CaseIterable, Identifiable, Sendable {
    case store = 0
    case fastest = 1
    case fast = 3
    case normal = 5
    case maximum = 7
    case ultra = 9

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .store: return L10n.s("仅存储（不压缩，适合图片和视频）")
        case .fastest: return L10n.s("最快速度")
        case .fast: return L10n.s("快速")
        case .normal: return L10n.s("标准")
        case .maximum: return L10n.s("高压缩率")
        case .ultra: return L10n.s("最高压缩率")
        }
    }
}

public struct CompressionOptions: Sendable {
    public var outputURL: URL
    public var format: OutputArchiveFormat
    public var level: CompressionLevel
    public var password: String?
    public var encryptFileNames: Bool       // 7z only (-mhe=on)
    public var useAES256: Bool              // zip: -mem=AES256
    public var splitVolumeSizeMB: Int?      // nil = no split, e.g. 100 -> -v100m
    public var excludeMacJunk: Bool         // skip .DS_Store & __MACOSX
    public var selfExtracting: Bool         // 7z only: prepend the Windows GUI 7z.sfx module -> .exe
    public var comment: String?             // zip only: archive comment written after creation

    public init(
        outputURL: URL,
        format: OutputArchiveFormat = .zip,
        level: CompressionLevel = .normal,
        password: String? = nil,
        encryptFileNames: Bool = false,
        useAES256: Bool = true,
        splitVolumeSizeMB: Int? = nil,
        excludeMacJunk: Bool = true,
        selfExtracting: Bool = false,
        comment: String? = nil
    ) {
        self.outputURL = outputURL
        self.format = format
        self.level = level
        self.password = password
        self.encryptFileNames = encryptFileNames
        self.useAES256 = useAES256
        self.splitVolumeSizeMB = splitVolumeSizeMB
        self.excludeMacJunk = excludeMacJunk
        self.selfExtracting = selfExtracting
        self.comment = comment
    }

    /// File extension of the produced archive (`exe` for self-extracting 7z archives).
    public var outputFileExtension: String {
        format == .sevenZip && selfExtracting ? "exe" : format.fileExtension
    }
}

public enum ExtractConflictPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    case keepBoth = "keep_both"
    case skip = "skip"
    case overwrite = "overwrite"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .keepBoth: return L10n.s("保留两者（自动重命名）")
        case .skip: return L10n.s("跳过已存在文件")
        case .overwrite: return L10n.s("替换已存在文件")
        }
    }
}

public enum ExtractMode: Sendable {
    case smart              // Single root folder -> extract here; multiple top-level items -> create folder
    case here               // Extract directly into destination folder
    case toNamedFolder      // Always create subfolder named after archive stem
    case toCustom(URL)      // Extract into explicit user-chosen folder
}

public struct DiskSpaceInfo: Sendable {
    public let requiredBytes: UInt64
    public let availableBytes: UInt64
    public let targetVolumePath: String

    static let safetyBuffer: UInt64 = 100 * 1024 * 1024

    public var isSufficient: Bool {
        let (needed, ov) = requiredBytes.addingReportingOverflow(Self.safetyBuffer)
        return !ov && availableBytes >= needed
    }

    public init(requiredBytes: UInt64, availableBytes: UInt64, targetVolumePath: String) {
        self.requiredBytes = requiredBytes
        self.availableBytes = availableBytes
        self.targetVolumePath = targetVolumePath
    }
}

public struct RecursiveExtractReport: Sendable {
    public let layersTraversed: [String]
    public let outputURL: URL
    public let extractedFileCount: Int

    public init(layersTraversed: [String], outputURL: URL, extractedFileCount: Int) {
        self.layersTraversed = layersTraversed
        self.outputURL = outputURL
        self.extractedFileCount = extractedFileCount
    }
}

public struct BatchItemResult: Identifiable, Sendable {
    public let id = UUID()
    public let archiveURL: URL
    public let succeeded: Bool
    public let skipped: Bool
    public let outputURL: URL?
    public let summary: String
    public let errorMessage: String?

    public init(
        archiveURL: URL,
        succeeded: Bool,
        skipped: Bool = false,
        outputURL: URL? = nil,
        summary: String,
        errorMessage: String? = nil
    ) {
        self.archiveURL = archiveURL
        self.succeeded = succeeded
        self.skipped = skipped
        self.outputURL = outputURL
        self.summary = summary
        self.errorMessage = errorMessage
    }
}

// MARK: - Progress, Integrity Test & Repair Models

public struct ArchiveTaskProgress: Sendable {
    public let title: String
    public let fractionCompleted: Double    // 0.0 ... 1.0 (negative means indeterminate)
    public let currentItem: String
    public let bytesPerSecond: Double?
    public let estimatedRemainingSeconds: TimeInterval?

    public init(
        title: String,
        fractionCompleted: Double,
        currentItem: String = "",
        bytesPerSecond: Double? = nil,
        estimatedRemainingSeconds: TimeInterval? = nil
    ) {
        self.title = title
        self.fractionCompleted = fractionCompleted
        self.currentItem = currentItem
        self.bytesPerSecond = bytesPerSecond
        self.estimatedRemainingSeconds = estimatedRemainingSeconds
    }
}

public struct IntegrityTestReport: Identifiable, Sendable {
    public let id = UUID()
    public let archiveURL: URL
    public let passed: Bool
    public let testedFilesCount: Int
    public let totalUncompressedBytes: UInt64
    public let durationSeconds: TimeInterval
    public let errors: [String]
    public let rawSummary: String

    public init(
        archiveURL: URL,
        passed: Bool,
        testedFilesCount: Int,
        totalUncompressedBytes: UInt64,
        durationSeconds: TimeInterval,
        errors: [String],
        rawSummary: String
    ) {
        self.archiveURL = archiveURL
        self.passed = passed
        self.testedFilesCount = testedFilesCount
        self.totalUncompressedBytes = totalUncompressedBytes
        self.durationSeconds = durationSeconds
        self.errors = errors
        self.rawSummary = rawSummary
    }
}

public enum RepairMode: String, CaseIterable, Identifiable, Sendable {
    case stripDisguiseAndFixStructure
    case salvageDamagedArchive

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .stripDisguiseAndFixStructure:
            return L10n.s("修复压缩包结构")
        case .salvageDamagedArchive:
            return L10n.s("残缺或损坏包抢救提取")
        }
    }

    public var subtitle: String {
        switch self {
        case .stripDisguiseAndFixStructure:
            return L10n.s("移除压缩包前附加的视频或图片数据及尾部多余字节，校正 ZIP 中央目录，另存为标准压缩包")
        case .salvageDamagedArchive:
            return L10n.s("针对下载不完整或局部 CRC 损坏的压缩包，跳过坏块尽量抢救所有完好文件并生成损坏报告")
        }
    }
}

public struct DamagedEntryInfo: Identifiable, Sendable {
    public let id = UUID()
    public let path: String
    public let reason: String

    public init(path: String, reason: String) {
        self.path = path
        self.reason = reason
    }
}

public struct RepairReport: Sendable {
    public let mode: RepairMode
    public let succeeded: Bool
    public let outputURL: URL
    public let strippedPrefixBytes: UInt64
    public let strippedTrailingBytes: UInt64
    public let adjustedOffsets: Bool
    public let salvagedFileCount: Int
    public let damagedEntries: [DamagedEntryInfo]
    public let summary: String

    public init(
        mode: RepairMode,
        succeeded: Bool,
        outputURL: URL,
        strippedPrefixBytes: UInt64 = 0,
        strippedTrailingBytes: UInt64 = 0,
        adjustedOffsets: Bool = false,
        salvagedFileCount: Int = 0,
        damagedEntries: [DamagedEntryInfo] = [],
        summary: String
    ) {
        self.mode = mode
        self.succeeded = succeeded
        self.outputURL = outputURL
        self.strippedPrefixBytes = strippedPrefixBytes
        self.strippedTrailingBytes = strippedTrailingBytes
        self.adjustedOffsets = adjustedOffsets
        self.salvagedFileCount = salvagedFileCount
        self.damagedEntries = damagedEntries
        self.summary = summary
    }
}

// MARK: - Engine Errors

public enum ArchiveEngineError: LocalizedError, Sendable {
    case binaryNotFound(String)
    case passwordRequired
    case wrongPassword
    case cancelled
    case notAnArchive(String)
    case unsupportedOperation(String)
    case commandFailed(exitCode: Int32, stderr: String)
    case repairFailed(String)
    case insufficientDiskSpace(required: UInt64, available: UInt64)

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound(let detail):
            return L10n.f("找不到内置 7zz 引擎：%@", detail)
        case .passwordRequired:
            return L10n.s("此压缩包已加密，请输入密码。")
        case .wrongPassword:
            return L10n.s("密码错误，请重新输入。")
        case .cancelled:
            return L10n.s("操作已取消。")
        case .notAnArchive(let name):
            return L10n.f("无法将「%@」识别为有效的压缩包或伪装压缩包。", name)
        case .unsupportedOperation(let reason):
            return reason
        case .commandFailed(let code, let stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? L10n.f("压缩引擎返回错误（退出码 %d）。", code) : trimmed
        case .repairFailed(let reason):
            return L10n.f("修复失败：%@", reason)
        case .insufficientDiskSpace(let required, let available):
            let req = formatByteCount(required)
            let avail = formatByteCount(available)
            return L10n.f("磁盘空间不足。需要约 %@，另需预留 %@，当前可用 %@。", req, formatByteCount(DiskSpaceInfo.safetyBuffer), avail)
        }
    }
}

// MARK: - Nested Archive Stack Frame

public struct NestedArchiveFrame: Identifiable, Sendable {
    public let id: UUID
    public let displayName: String
    public let archiveURL: URL
    public let sourceEntryPath: String? // nil for root archive
    public var password: String?
    public var savedDirectoryPath: String
    public var savedSelectedIDs: Set<String>
    public let ownedScratchDirectory: URL?
    public let isDisguised: Bool
    public let isZip64: Bool
    public let formatLabel: String

    public init(
        id: UUID = UUID(),
        displayName: String,
        archiveURL: URL,
        sourceEntryPath: String? = nil,
        password: String? = nil,
        savedDirectoryPath: String = "",
        savedSelectedIDs: Set<String> = [],
        ownedScratchDirectory: URL? = nil,
        isDisguised: Bool = false,
        isZip64: Bool = false,
        formatLabel: String = ""
    ) {
        self.id = id
        self.displayName = displayName
        self.archiveURL = archiveURL
        self.sourceEntryPath = sourceEntryPath
        self.password = password
        self.savedDirectoryPath = savedDirectoryPath
        self.savedSelectedIDs = savedSelectedIDs
        self.ownedScratchDirectory = ownedScratchDirectory
        self.isDisguised = isDisguised
        self.isZip64 = isZip64
        self.formatLabel = formatLabel
    }
}

/// Safe ByteCount formatting that never traps on UInt64 > Int64.max.
public func formatByteCount(_ bytes: UInt64) -> String {
    guard bytes >= 1024 else { return "\(bytes) B" }
    let units = ["B", "KB", "MB", "GB", "TB", "PB"]
    var value = Double(bytes)
    var unit = 0
    while value >= 1024 && unit < units.count - 1 {
        value /= 1024
        unit += 1
    }
    return String(format: "%.*f %@", locale: Locale.current, value >= 100 ? 0 : value >= 10 ? 1 : 2, value, units[unit])
}
