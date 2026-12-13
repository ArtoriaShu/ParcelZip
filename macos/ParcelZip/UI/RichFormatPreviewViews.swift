import AppKit
import CoreText
import SwiftUI
import WebKit

// MARK: - CSV / TSV Tabular Preview

public struct ParsedTabularData: Sendable {
    public let headers: [String]
    public let rows: [[String]]
    public let columnCount: Int
    public let totalRowCount: Int
    public let truncated: Bool
    public let delimiterName: String

    public static func parse(_ text: String, isTSV: Bool, maxRows: Int = 300, maxCols: Int = 40) -> ParsedTabularData {
        let delimiter: UnicodeScalar = isTSV ? "\t" : ","
        var allRows: [[String]] = []
        var currentRow: [String] = []
        var currentField = String.UnicodeScalarView()
        var inQuotes = false
        let scalars = Array(text.unicodeScalars)
        var i = 0
        var totalRows = 0
        var truncated = false

        func finishField() {
            if currentRow.count < maxCols {
                currentRow.append(String(currentField))
            }
            currentField.removeAll(keepingCapacity: true)
        }

        func finishRow() {
            finishField()
            if currentRow.contains(where: { !$0.isEmpty }) || currentRow.count > 1 {
                totalRows += 1
                if allRows.count <= maxRows {
                    allRows.append(currentRow)
                } else {
                    truncated = true
                }
            }
            currentRow.removeAll(keepingCapacity: true)
        }

        while i < scalars.count {
            let sc = scalars[i]
            if inQuotes {
                if sc == "\"" {
                    if i + 1 < scalars.count && scalars[i + 1] == "\"" {
                        currentField.append("\"")
                        i += 2
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.append(sc)
                }
            } else {
                if sc == "\"" && currentField.isEmpty {
                    inQuotes = true
                } else if sc == delimiter {
                    finishField()
                } else if sc == "\r" {
                    if i + 1 < scalars.count && scalars[i + 1] == "\n" { i += 1 }
                    finishRow()
                } else if sc == "\n" {
                    finishRow()
                } else {
                    currentField.append(sc)
                }
            }
            i += 1
        }
        if !currentField.isEmpty || !currentRow.isEmpty {
            finishRow()
        }

        let headers = allRows.first ?? []
        let body = allRows.count > 1 ? Array(allRows.dropFirst()) : []
        let colCount = max(headers.count, body.map(\.count).max() ?? 0)
        return ParsedTabularData(
            headers: headers,
            rows: body,
            columnCount: colCount,
            totalRowCount: max(0, totalRows - 1),
            truncated: truncated,
            delimiterName: isTSV ? "TSV" : "CSV"
        )
    }
}

public struct TabularPreviewView: View {
    public let data: ParsedTabularData

    public init(data: ParsedTabularData) {
        self.data = data
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(data.delimiterName)
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                    .foregroundStyle(Color.accentColor)
                Text(L10n.f("%d 列 · %d 行", data.columnCount, data.totalRowCount))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                if data.truncated {
                    Text(L10n.s("（仅展示前 300 行）"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))

            Divider()

            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(Array(data.rows.enumerated()), id: \.offset) { rowIdx, row in
                            HStack(spacing: 0) {
                                Text("\(rowIdx + 1)")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 40, alignment: .trailing)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 5)
                                Divider()
                                ForEach(0..<data.columnCount, id: \.self) { colIdx in
                                    let val = colIdx < row.count ? row[colIdx] : ""
                                    Text(val)
                                        .font(.system(size: 11.5))
                                        .lineLimit(2)
                                        .textSelection(.enabled)
                                        .frame(width: 140, alignment: .leading)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                    Divider()
                                }
                            }
                            .background(rowIdx.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.025))
                            Divider()
                        }
                    } header: {
                        HStack(spacing: 0) {
                            Text("#")
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 40, alignment: .trailing)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 6)
                            Divider()
                            ForEach(0..<data.columnCount, id: \.self) { colIdx in
                                let header = colIdx < data.headers.count ? data.headers[colIdx] : ""
                                Text(header.isEmpty ? "—" : header)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .lineLimit(1)
                                    .frame(width: 140, alignment: .leading)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                Divider()
                            }
                        }
                        .background(Color(nsColor: .controlBackgroundColor))
                        .overlay(alignment: .bottom) { Divider() }
                    }
                }
            }
        }
    }
}

// MARK: - Sandboxed HTML Preview (No JS, No External Network, Ephemeral Store)

public struct SandboxedHTMLPreviewView: NSViewRepresentable {
    public let html: String

    public init(html: String) {
        self.html = html
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsLinkPreview = false
        webView.navigationDelegate = context.coordinator
        context.coordinator.lastHTML = html
        loadSafeHTML(into: webView, rawHTML: html)
        return webView
    }

    public func updateNSView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastHTML != html {
            context.coordinator.lastHTML = html
            loadSafeHTML(into: webView, rawHTML: html)
        }
    }

    public static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.stopLoading()
        webView.navigationDelegate = nil
        coordinator.lastHTML = ""
    }

    private func loadSafeHTML(into webView: WKWebView, rawHTML: String) {
        // Strip meta refresh & script tags, then prepend strict CSP outside comments
        var sanitized = rawHTML
        if let metaRefreshRe = try? NSRegularExpression(
            pattern: #"<meta\b[^>]*http-equiv\s*=\s*["']?refresh["']?[^>]*>"#,
            options: [.caseInsensitive]
        ) {
            sanitized = metaRefreshRe.stringByReplacingMatches(
                in: sanitized, range: NSRange(sanitized.startIndex..., in: sanitized), withTemplate: ""
            )
        }
        if let scriptRe = try? NSRegularExpression(
            pattern: #"<script\b[^>]*>[\s\S]*?</script>"#,
            options: [.caseInsensitive]
        ) {
            sanitized = scriptRe.stringByReplacingMatches(
                in: sanitized, range: NSRange(sanitized.startIndex..., in: sanitized), withTemplate: ""
            )
        }
        // Strip <link> tags to prevent zero-click DNS prefetch / preconnect / external stylesheet leaks
        if let linkRe = try? NSRegularExpression(
            pattern: #"<link\b[^>]*>"#,
            options: [.caseInsensitive]
        ) {
            sanitized = linkRe.stringByReplacingMatches(
                in: sanitized, range: NSRange(sanitized.startIndex..., in: sanitized), withTemplate: ""
            )
        }
        let csp = "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; base-uri 'none'; form-action 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:;\">"
        let colorScheme = "<meta name=\"color-scheme\" content=\"light dark\">"
        let baseCSS = ":root{color-scheme:light dark;}body{font-family:-apple-system,sans-serif;padding:16px;line-height:1.6;}@media(prefers-color-scheme:dark){body{background:#1e1e1e;color:#e5e5e7;}a{color:#58a6ff;}pre,code{background:#2c2c2e;}}"
        let wrapped = "<!DOCTYPE html><html><head><meta charset=\"utf-8\">\(colorScheme)\(csp)<style>\(baseCSS)</style></head><body>\(sanitized)</body></html>"
        webView.loadHTMLString(wrapped, baseURL: nil)
    }

    public final class Coordinator: NSObject, WKNavigationDelegate {
        var lastHTML: String = ""

        public func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            let isInitialLoad = navigationAction.navigationType == .other
                && navigationAction.targetFrame?.isMainFrame == true
                && navigationAction.request.url?.absoluteString == "about:blank"
            decisionHandler(isInitialLoad ? .allow : .cancel)
        }
    }
}

// MARK: - Native RTF Rich Text Preview

public struct RTFPreviewView: NSViewRepresentable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public final class Coordinator: NSObject, NSTextViewDelegate {
        var lastURL: URL?
        var loadTask: Task<Void, Never>?

        public func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url: URL?
            if let u = link as? URL {
                url = u
            } else if let s = link as? String {
                url = URL(string: s)
            } else {
                url = nil
            }
            if let scheme = url?.scheme?.lowercased(), (scheme == "http" || scheme == "https"), let url {
                NSWorkspace.shared.open(url)
            }
            // Always return true to suppress default NSWorkspace launch for unsafe schemes (file://, smb://, etc.)
            return true
        }
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor

        if let textView = scroll.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.isRichText = true
            textView.delegate = context.coordinator
            textView.isVerticallyResizable = true
            textView.isHorizontallyResizable = false
            textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            textView.textContainer?.widthTracksTextView = true
            textView.textContainerInset = NSSize(width: 14, height: 14)
            textView.drawsBackground = true
            textView.backgroundColor = .textBackgroundColor
            loadRTF(from: url, into: textView, coordinator: context.coordinator)
        }
        return scroll
    }

    public func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard context.coordinator.lastURL != url else { return }
        if let textView = scroll.documentView as? NSTextView {
            loadRTF(from: url, into: textView, coordinator: context.coordinator)
        }
    }

    public static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.loadTask?.cancel()
        coordinator.loadTask = nil
        coordinator.lastURL = nil
        if let textView = scroll.documentView as? NSTextView {
            textView.delegate = nil
        }
    }

    private func loadRTF(from fileURL: URL, into textView: NSTextView, coordinator: Coordinator) {
        coordinator.loadTask?.cancel()
        coordinator.lastURL = fileURL
        coordinator.loadTask = Task {
            let rawData = await Task.detached(priority: .userInitiated) {
                try? Data(contentsOf: fileURL, options: .mappedIfSafe)
            }.value
            guard !Task.isCancelled, coordinator.lastURL == fileURL else { return }
            if let data = rawData,
               let attr = try? NSAttributedString(
                   data: data,
                   options: [.documentType: NSAttributedString.DocumentType.rtf],
                   documentAttributes: nil
               ) {
                // RTF files commonly specify explicit black foreground colors for paper; render on light paper.
                textView.backgroundColor = .white
                textView.enclosingScrollView?.backgroundColor = .white
                textView.enclosingScrollView?.appearance = NSAppearance(named: .aqua)
                textView.textStorage?.setAttributedString(attr)
            } else if let data = rawData, let plain = String(data: data, encoding: .utf8) {
                textView.backgroundColor = .textBackgroundColor
                textView.enclosingScrollView?.backgroundColor = .textBackgroundColor
                textView.enclosingScrollView?.appearance = nil
                let clean = NSAttributedString(
                    string: plain,
                    attributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.labelColor]
                )
                textView.textStorage?.setAttributedString(clean)
            } else {
                textView.backgroundColor = .textBackgroundColor
                textView.enclosingScrollView?.backgroundColor = .textBackgroundColor
                textView.enclosingScrollView?.appearance = nil
                textView.textStorage?.setAttributedString(NSAttributedString(string: ""))
            }
            textView.scroll(.zero)
        }
    }
}

// MARK: - Native Font Specimen Preview (.ttf / .otf / .ttc / .woff)

private struct LoadedFontSpecimens: @unchecked Sendable {
    let familyName: String
    let styleName: String
    let postScriptName: String
    let specimenFonts: [Int: NSFont]
    let charsetFont: NSFont
}

public struct FontPreviewView: View {
    public let url: URL
    public let fileName: String

    @State private var familyName: String = ""
    @State private var styleName: String = ""
    @State private var postScriptName: String = ""
    @State private var specimenFonts: [Int: NSFont] = [:]
    @State private var charsetFont: NSFont?
    @State private var isLoadingFont: Bool = true
    @State private var customSampleText: String = L10n.s("The quick brown fox jumps over the lazy dog. 0123456789\n敏捷的棕色狐狸跳过懒狗 · 素纸墨线包裹")

    public init(url: URL, fileName: String) {
        self.url = url
        self.fileName = fileName
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(familyName.isEmpty ? fileName : familyName)
                        .font(.system(size: 16, weight: .bold))
                    HStack(spacing: 8) {
                        if !styleName.isEmpty {
                            Text(styleName)
                                .font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        }
                        if !postScriptName.isEmpty {
                            Text(postScriptName)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                TextField(L10n.s("输入自定义预览文字…"), text: $customSampleText, axis: .vertical)
                    .lineLimit(1...3)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))

                if isLoadingFont {
                    ProgressView().controlSize(.small)
                } else if !specimenFonts.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach([14, 20, 28, 40], id: \.self) { pt in
                            if let nsFont = specimenFonts[pt] {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(pt) pt")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                    Text(customSampleText)
                                        .font(Font(nsFont))
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(10)
                                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                        }

                        if let csFont = charsetFont {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L10n.s("字符集"))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Text("ABCDEFGHIJKLMNOPQRSTUVWXYZ\nabcdefghijklmnopqrstuvwxyz\n0123456789 !@#$%^&*()_+-=[]{}|;:'\",.<>?/")
                                    .font(Font(csFont))
                                    .textSelection(.enabled)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                } else {
                    Text(L10n.s("此字体格式需使用默认应用或系统快速查看预览。"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                }
            }
            .padding(14)
        }
        .task(id: url) {
            isLoadingFont = true
            specimenFonts = [:]
            charsetFont = nil
            familyName = ""
            styleName = ""
            postScriptName = ""
            let targetURL = url
            let loaded: LoadedFontSpecimens? = await Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return nil }
                guard let arr = CTFontManagerCreateFontDescriptorsFromURL(targetURL as CFURL) as? [CTFontDescriptor],
                      let first = arr.first else {
                    return nil
                }
                let fam = (CTFontDescriptorCopyAttribute(first, kCTFontFamilyNameAttribute) as? String) ?? ""
                let style = (CTFontDescriptorCopyAttribute(first, kCTFontStyleNameAttribute) as? String) ?? ""
                let ps = (CTFontDescriptorCopyAttribute(first, kCTFontNameAttribute) as? String) ?? ""
                var map: [Int: NSFont] = [:]
                for pt in [14, 20, 28, 40] {
                    map[pt] = CTFontCreateWithFontDescriptor(first, CGFloat(pt), nil) as NSFont
                }
                let cs = CTFontCreateWithFontDescriptor(first, 17, nil) as NSFont
                return LoadedFontSpecimens(familyName: fam, styleName: style, postScriptName: ps, specimenFonts: map, charsetFont: cs)
            }.value
            guard !Task.isCancelled else { return }
            isLoadingFont = false
            if let loaded {
                familyName = loaded.familyName
                styleName = loaded.styleName
                postScriptName = loaded.postScriptName
                specimenFonts = loaded.specimenFonts
                charsetFont = loaded.charsetFont
            }
        }
    }
}

// MARK: - Hex Inspector Preview (Unknown Binary Fallback)

public struct HexPreviewModel: Sendable {
    public let dumpText: String
    public let signatureLabel: String
    public let inspectedBytes: Int
    public let totalBytes: UInt64?

    public static func inspect(at url: URL, totalBytes: UInt64?, maxBytes: Int = 8192) -> HexPreviewModel? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: maxBytes)) ?? Data()
        let sig = detectSignature(data)
        var lines: [String] = []
        let bytes = [UInt8](data)
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + 16, bytes.count)
            var hex = ""
            var ascii = ""
            for i in 0..<16 {
                if i == 8 { hex += " " }
                if offset + i < end {
                    let b = bytes[offset + i]
                    hex += String(format: "%02X ", b)
                    ascii.append((b >= 0x20 && b <= 0x7E) ? Character(UnicodeScalar(b)) : ".")
                } else {
                    hex += "   "
                }
            }
            lines.append(String(format: "%08X  %@ |%@|", offset, hex, ascii))
            offset += 16
        }
        return HexPreviewModel(
            dumpText: lines.joined(separator: "\n"),
            signatureLabel: sig,
            inspectedBytes: bytes.count,
            totalBytes: totalBytes ?? (try? handle.seekToEnd())
        )
    }

    private static func detectSignature(_ data: Data) -> String {
        let b = [UInt8](data.prefix(16))
        guard b.count >= 4 else { return "Binary" }
        if b[0] == 0x4D && b[1] == 0x5A { return "Windows PE / Executable (MZ)" }
        if b[0] == 0x7F && b[1] == 0x45 && b[2] == 0x4C && b[3] == 0x46 { return "ELF Executable / Shared Object" }
        if (b[0] == 0xCF && b[1] == 0xFA && b[2] == 0xED && b[3] == 0xFE) ||
           (b[0] == 0xFE && b[1] == 0xED && b[2] == 0xFA && b[3] == 0xCF) ||
           (b[0] == 0xCA && b[1] == 0xFE && b[2] == 0xBA && b[3] == 0xBE) { return "Mach-O / Java Class Binary" }
        if b[0] == 0x00 && b[1] == 0x61 && b[2] == 0x73 && b[3] == 0x6D { return "WebAssembly Module (WASM)" }
        if b.count >= 15, String(bytes: b.prefix(15), encoding: .ascii) == "SQLite format 3" { return "SQLite 3 Database" }
        if b[0] == 0x25 && b[1] == 0x50 && b[2] == 0x44 && b[3] == 0x46 { return "PDF Document" }
        if b[0] == 0xD0 && b[1] == 0xCF && b[2] == 0x11 && b[3] == 0xE0 { return "Microsoft Compound Document (OLE2)" }
        if b[0] == 0x50 && b[1] == 0x4B && b[2] == 0x03 && b[3] == 0x04 { return "ZIP Container" }
        if b[0] == 0x37 && b[1] == 0x7A && b[2] == 0xBC && b[3] == 0xAF { return "7-Zip Archive" }
        if b[0] == 0x52 && b[1] == 0x61 && b[2] == 0x72 && b[3] == 0x21 { return "RAR Archive" }
        if b[0] == 0x38 && b[1] == 0x42 && b[2] == 0x50 && b[3] == 0x53 { return "Adobe Photoshop Document (PSD)" }
        if b[0] == 0x62 && b[1] == 0x70 && b[2] == 0x6C && b[3] == 0x69 { return "Apple Binary Property List" }
        return "Binary Data"
    }
}

public struct HexPreviewView: View {
    public let model: HexPreviewModel

    public init(model: HexPreviewModel) {
        self.model = model
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("HEX")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                    .foregroundStyle(Color.accentColor)
                Text(model.signatureLabel)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(L10n.f("前 %@ / %@", formatByteCount(UInt64(model.inspectedBytes)), model.totalBytes.map(formatByteCount) ?? "—"))
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))

            Divider()

            ScrollView([.vertical, .horizontal]) {
                Text(model.dumpText.isEmpty ? L10n.s("（空文件）") : model.dumpText)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        }
    }
}
