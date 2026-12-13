import Foundation
import JavaScriptCore

/// Colour roles for highlighted code. The palette (GitHub light / dark) lives in the UI layer and
/// matches the Windows WebUI's `.hljs-*` rules, so both platforms colour a file the same way.
public enum CodeTokenRole: String, Sendable, CaseIterable {
    case keyword, title, attribute, string, builtIn, comment, tag, section, bullet, addition, deletion, emphasis, strong

    /// Maps a highlight.js class list (e.g. `hljs-title function_`) to a role; nil keeps the default colour.
    public static func role(forClassList classList: String) -> CodeTokenRole? {
        let classes = classList.split(separator: " ").map(String.init)
        guard let primary = classes.first(where: { $0.hasPrefix("hljs-") }).map({ String($0.dropFirst(5)) }) else {
            return nil
        }
        switch primary {
        case "keyword", "doctag", "template-tag", "template-variable", "type": return .keyword
        case "variable" where classes.contains("language_"): return .keyword
        case "title": return .title
        case "attr", "attribute", "literal", "meta", "number", "operator", "selector-attr", "selector-class",
             "selector-id", "variable", "property": return .attribute
        case "string", "regexp": return .string
        case "built_in", "symbol": return .builtIn
        case "comment", "code", "formula", "quote": return .comment
        case "name", "selector-tag", "selector-pseudo", "tag": return .tag
        case "section": return .section
        case "bullet": return .bullet
        case "addition": return .addition
        case "deletion": return .deletion
        case "emphasis": return .emphasis
        case "strong": return .strong
        default: return nil
        }
    }
}

/// One coloured run in the plain text (UTF-16 offsets, ready for NSAttributedString).
public struct CodeToken: Equatable, Sendable {
    public let range: NSRange
    public let role: CodeTokenRole
}

/// Format badge for a filmstrip tile (shared rules: `ParcelHighlight.badgeFor`).
public struct FileBadge: Sendable, Equatable {
    public let label: String
    /// Background colour (0xRRGGBB); nil for media files, which use a neutral dark glass.
    public let colorHex: UInt32?
    public var isMedia: Bool { colorHex == nil }
}

/// First lines of a text file laid out for a filmstrip tile (shared rules: `ParcelHighlight.thumbnailLayout`).
public struct TextThumbnailSnapshot: Sendable {
    public let text: String
    public let fontSize: Double
    public let lineHeight: Double
    /// Syntax colours for `text`, when its language is known.
    public let tokens: [CodeToken]
}

public struct CodeHighlightResult: Sendable {
    public let language: String
    /// The text as highlight.js saw it (HTML entities decoded); equals the input apart from `\r\n` → `\n`.
    public let text: String
    public let tokens: [CodeToken]
}

/// Runs the same highlight.js + `parcel-highlight.js` entry point as the Windows WebUI, inside
/// JavaScriptCore, and turns its `<span class="hljs-…">` output into token ranges.
public final class CodeHighlighter: @unchecked Sendable {
    /// Bundled with the app (Resources: highlight.min.js, parcel-highlight.js from shared/vendor/highlight).
    public static let shared: CodeHighlighter? = makeBundled()

    /// A second engine for filmstrip badges and snapshots, so a large preview being highlighted on
    /// `shared` never holds up the strip (badges are looked up on the main thread).
    public static let thumbnails: CodeHighlighter? = makeBundled()

    private static func makeBundled() -> CodeHighlighter? {
        guard let engineURL = Bundle.main.url(forResource: "highlight.min", withExtension: "js"),
              let entryURL = Bundle.main.url(forResource: "parcel-highlight", withExtension: "js"),
              let engine = try? String(contentsOf: engineURL, encoding: .utf8),
              let entry = try? String(contentsOf: entryURL, encoding: .utf8) else { return nil }
        return CodeHighlighter(engineSource: engine, entrySource: entry)
    }

    private let lock = NSLock()
    private let context: JSContext
    private let highlightFunction: JSValue
    private let languageFunction: JSValue
    private let badgeFunction: JSValue?
    private let layoutFunction: JSValue?
    private let metricsFunction: JSValue?
    private var badgeCache: [String: FileBadge?] = [:]

    public init?(engineSource: String, entrySource: String) {
        guard let context = JSContext() else { return nil }
        // Both scripts attach to the global object (window is undefined here).
        context.evaluateScript(engineSource + "\n;this.hljs = hljs;")
        context.evaluateScript(entrySource)
        guard context.exception == nil,
              let api = context.objectForKeyedSubscript("ParcelHighlight"), !api.isUndefined,
              let highlight = api.objectForKeyedSubscript("highlight"), !highlight.isUndefined,
              let language = api.objectForKeyedSubscript("languageFor"), !language.isUndefined else { return nil }
        self.context = context
        self.highlightFunction = highlight
        self.languageFunction = language
        func optional(_ name: String) -> JSValue? {
            guard let fn = api.objectForKeyedSubscript(name), !fn.isUndefined else { return nil }
            return fn
        }
        self.badgeFunction = optional("badgeFor")
        self.layoutFunction = optional("thumbnailLayout")
        self.metricsFunction = optional("thumbnailMetrics")
    }

    /// Format badge for a file name; nil when the file gets none (extension-less, not text).
    public func badge(forFileName fileName: String, isText: Bool) -> FileBadge? {
        let name = (fileName as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension.lowercased()
        let key = (ext.isEmpty ? "name:" + name.lowercased() : ext) + (isText ? "\u{1}t" : "")
        lock.lock(); defer { lock.unlock() }
        if let cached = badgeCache[key] { return cached }
        var badge: FileBadge?
        if let value = badgeFunction?.call(withArguments: [name, isText]), value.isObject,
           let label = value.objectForKeyedSubscript("label")?.toString() {
            // "#RRGGBB", or null for media files (neutral badge).
            let hex = value.objectForKeyedSubscript("color").flatMap { $0.isString ? UInt32($0.toString().dropFirst(), radix: 16) : nil }
            badge = FileBadge(label: label, colorHex: hex)
        }
        if badgeCache.count >= 512 {
            badgeCache.removeAll(keepingCapacity: true)
        }
        badgeCache[key] = badge
        return badge
    }

    /// Layout and colours for a text tile of `side` points (same numbers as the Windows WebUI).
    public func thumbnailSnapshot(text: String, fileName: String, side: Double) -> TextThumbnailSnapshot? {
        lock.lock()
        let metrics = metricsFunction?.call(withArguments: [side])
        let width = metrics?.objectForKeyedSubscript("width")?.toDouble() ?? side - 8
        let height = metrics?.objectForKeyedSubscript("height")?.toDouble() ?? side - 19
        let layout = layoutFunction?.call(withArguments: [text, width, height])
        let lines = layout?.objectForKeyedSubscript("lines")?.toArray() as? [String]
        let fontSize = layout?.objectForKeyedSubscript("fontSize")?.toDouble() ?? 0
        let lineHeight = layout?.objectForKeyedSubscript("lineHeight")?.toDouble() ?? 1.3
        lock.unlock()
        guard let lines, fontSize > 0 else { return nil }
        let joined = lines.joined(separator: "\n")
        let result = joined.isEmpty ? nil : highlight(joined, fileName: fileName)
        let tokens = (result?.text == joined) ? result?.tokens ?? [] : []
        return TextThumbnailSnapshot(text: joined, fontSize: fontSize, lineHeight: lineHeight, tokens: tokens)
    }

    /// The language highlight.js would use for this file name, or nil for plain text.
    public func language(forFileName fileName: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        let value = languageFunction.call(withArguments: [fileName])
        guard let value, !value.isNull, !value.isUndefined else { return nil }
        return value.toString()
    }

    /// Nil when the file stays plain text (unknown language, or larger than the shared limit).
    public func highlight(_ code: String, fileName: String) -> CodeHighlightResult? {
        let normalized = code.replacingOccurrences(of: "\r\n", with: "\n")
        lock.lock()
        let value = highlightFunction.call(withArguments: [normalized, fileName])
        let language = value?.objectForKeyedSubscript("language")?.toString()
        let html = value?.objectForKeyedSubscript("html")?.toString()
        lock.unlock()
        guard let value, !value.isNull, !value.isUndefined, let language, let html else { return nil }
        return Self.parse(html: html, language: language)
    }

    /// Decodes highlight.js output: escaped text plus nested `<span class="…">` (innermost role wins).
    static func parse(html: String, language: String) -> CodeHighlightResult {
        var text = ""
        var tokens: [CodeToken] = []
        var stack: [CodeTokenRole?] = []
        var runStart = 0
        var runRole: CodeTokenRole?
        var utf16Length = 0

        func flush() {
            if let role = runRole, utf16Length > runStart {
                tokens.append(CodeToken(range: NSRange(location: runStart, length: utf16Length - runStart), role: role))
            }
            runStart = utf16Length
            runRole = stack.last(where: { $0 != nil }) ?? nil
        }

        var index = html.startIndex
        while index < html.endIndex {
            let ch = html[index]
            if ch == "<" {
                guard let close = html[index...].firstIndex(of: ">") else { break }
                let tag = html[html.index(after: index)..<close]
                flush()
                if tag.hasPrefix("/") {
                    if !stack.isEmpty { stack.removeLast() }
                } else if tag.hasPrefix("span") {
                    var classList = ""
                    if let classRange = tag.range(of: "class=\"") {
                        let rest = tag[classRange.upperBound...]
                        classList = String(rest.prefix(while: { $0 != "\"" }))
                    }
                    stack.append(CodeTokenRole.role(forClassList: classList))
                }
                runRole = stack.last(where: { $0 != nil }) ?? nil
                index = html.index(after: close)
                continue
            }
            if ch == "&", let semi = html[index...].prefix(10).firstIndex(of: ";") {
                let entity = String(html[index...semi])
                let decoded: String? = switch entity {
                case "&amp;": "&"
                case "&lt;": "<"
                case "&gt;": ">"
                case "&quot;": "\""
                case "&#x27;", "&#39;": "'"
                default: nil
                }
                if let decoded {
                    text += decoded
                    utf16Length += decoded.utf16.count
                    index = html.index(after: semi)
                    continue
                }
            }
            text.append(ch)
            utf16Length += ch.utf16.count
            index = html.index(after: index)
        }
        flush()
        return CodeHighlightResult(language: language, text: text, tokens: tokens)
    }
}
