import SwiftUI

/// Lightweight native SwiftUI block-level Markdown renderer with zero WebKit overhead.
/// Supports headings, fenced code blocks, blockquotes, ordered/unordered/task lists,
/// tables, horizontal rules, and inline formatting via Foundation `AttributedString`.
public struct MarkdownPreviewView: View {
    public let blocks: [MarkdownBlock]

    public init(blocks: [MarkdownBlock]) {
        self.blocks = blocks
    }

    public init(markdown: String) {
        self.blocks = MarkdownBlockParser.parse(markdown)
    }

    public var body: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(blocks) { block in
                    blockView(block)
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .environment(\.openURL, OpenURLAction { url in
            if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                return .systemAction
            }
            return .discarded
        })
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block.kind {
        case .heading(let level, let text):
            VStack(alignment: .leading, spacing: 4) {
                inlineText(text, precomputed: block.inlineAttributed)
                    .font(headingFont(for: level))
                    .foregroundStyle(.primary)
                if level <= 2 {
                    Divider()
                        .opacity(level == 1 ? 0.8 : 0.45)
                }
            }
            .padding(.top, level == 1 ? 4 : 2)

        case .paragraph(let text):
            inlineText(text, precomputed: block.inlineAttributed)
                .font(.system(size: 12.5))
                .lineSpacing(3)
                .foregroundStyle(.primary)

        case .codeBlock(let language, let code):
            VStack(alignment: .leading, spacing: 0) {
                if let lang = language, !lang.isEmpty {
                    HStack {
                        Text(lang)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.05))
                }
                ScrollView(.horizontal, showsIndicators: true) {
                    Text(code)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
            }
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
            )

        case .blockquote(let text):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.accentColor.opacity(0.65))
                    .frame(width: 3)
                inlineText(text, precomputed: block.inlineAttributed)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .background(Color.accentColor.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

        case .listItem(let marker, let indent, let checked, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let checked {
                    MarkdownTaskBox(checked: checked)
                } else {
                    Text(marker)
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                inlineText(text, precomputed: block.inlineAttributed)
                    .font(.system(size: 12.5))
                    .lineSpacing(2.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, CGFloat(min(indent, 4)) * 14)

        case .table(let headers, let rows):
            ScrollView(.horizontal, showsIndicators: true) {
                Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                    GridRow {
                        ForEach(Array(headers.enumerated()), id: \.offset) { colIdx, cell in
                            let pre = (colIdx < block.tableHeaderAttributed.count) ? block.tableHeaderAttributed[colIdx] : nil
                            inlineText(cell, precomputed: pre)
                                .font(.system(size: 11.5, weight: .semibold))
                                .frame(minWidth: 72, maxWidth: 240, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                        }
                    }
                    .background(Color.primary.opacity(0.055))

                    Divider()
                        .gridCellUnsizedAxes(.horizontal)

                    ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { colIdx, cell in
                                let pre = (idx < block.tableRowsAttributed.count && colIdx < block.tableRowsAttributed[idx].count)
                                    ? block.tableRowsAttributed[idx][colIdx] : nil
                                inlineText(cell, precomputed: pre)
                                    .font(.system(size: 11.5))
                                    .frame(minWidth: 72, maxWidth: 240, alignment: .leading)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                            }
                        }
                        .background(idx.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.025))

                        if idx < rows.count - 1 {
                            Divider()
                                .opacity(0.45)
                                .gridCellUnsizedAxes(.horizontal)
                        }
                    }
                }
                .background(Color.primary.opacity(0.02), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                )
            }

        case .divider:
            Divider()
                .padding(.vertical, 4)
        }
    }

    private func headingFont(for level: Int) -> Font {
        switch level {
        case 1: return .system(size: 19, weight: .bold)
        case 2: return .system(size: 16, weight: .bold)
        case 3: return .system(size: 14.5, weight: .semibold)
        case 4: return .system(size: 13.5, weight: .semibold)
        default: return .system(size: 12.5, weight: .semibold)
        }
    }

    private func inlineText(_ source: String, precomputed: AttributedString?) -> Text {
        if let precomputed {
            return Text(precomputed)
        }
        if let attr = MarkdownBlockParser.parseInline(source) {
            return Text(attr)
        }
        return Text(source)
    }
}

// MARK: - Block Parser

public struct MarkdownBlock: Identifiable, Sendable {
    public enum Kind: Sendable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case codeBlock(language: String?, code: String)
        case blockquote(String)
        case listItem(marker: String, indent: Int, checked: Bool?, text: String)
        case table(headers: [String], rows: [[String]])
        case divider
    }

    public let id: Int
    public let kind: Kind
    public let inlineAttributed: AttributedString?
    public let tableHeaderAttributed: [AttributedString?]
    public let tableRowsAttributed: [[AttributedString?]]

    public init(
        id: Int,
        kind: Kind,
        inlineAttributed: AttributedString? = nil,
        tableHeaderAttributed: [AttributedString?] = [],
        tableRowsAttributed: [[AttributedString?]] = []
    ) {
        self.id = id
        self.kind = kind
        self.inlineAttributed = inlineAttributed
        self.tableHeaderAttributed = tableHeaderAttributed
        self.tableRowsAttributed = tableRowsAttributed
    }
}

public enum MarkdownBlockParser {
    public nonisolated static func parseInline(_ source: String) -> AttributedString? {
        guard !source.isEmpty else { return nil }
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        return try? AttributedString(markdown: source, options: options)
    }

    public nonisolated static func parse(_ source: String) -> [MarkdownBlock] {
        let normalized = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var result: [MarkdownBlock] = []
        var nextID = 0
        var i = 0

        func append(_ kind: MarkdownBlock.Kind) {
            let inlineAttr: AttributedString?
            var headerAttrs: [AttributedString?] = []
            var rowAttrs: [[AttributedString?]] = []
            switch kind {
            case .heading(_, let text), .paragraph(let text), .blockquote(let text), .listItem(_, _, _, let text):
                inlineAttr = parseInline(text)
            case .table(let headers, let rows):
                inlineAttr = nil
                headerAttrs = headers.map { parseInline($0) }
                rowAttrs = rows.map { $0.map { parseInline($0) } }
            case .codeBlock, .divider:
                inlineAttr = nil
            }
            result.append(MarkdownBlock(
                id: nextID,
                kind: kind,
                inlineAttributed: inlineAttr,
                tableHeaderAttributed: headerAttrs,
                tableRowsAttributed: rowAttrs
            ))
            nextID += 1
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                i += 1
                continue
            }

            // Fenced code block (``` or ~~~)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let fence = trimmed.hasPrefix("```") ? "```" : "~~~"
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                append(.codeBlock(language: lang.isEmpty ? nil : lang, code: codeLines.joined(separator: "\n")))
                continue
            }

            // Horizontal rule
            if isHorizontalRule(trimmed) {
                append(.divider)
                i += 1
                continue
            }

            // ATX Heading (# .. ######)
            if let (level, text) = parseHeading(trimmed) {
                append(.heading(level: level, text: text))
                i += 1
                continue
            }

            // Markdown table (header row + separator row)
            if i + 1 < lines.count,
               line.contains("|"),
               isTableSeparator(lines[i + 1]) {
                let headers = splitTableRow(line)
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let rowLine = lines[i]
                    let rowTrimmed = rowLine.trimmingCharacters(in: .whitespaces)
                    if rowTrimmed.isEmpty || !rowLine.contains("|") { break }
                    var cells = splitTableRow(rowLine)
                    if cells.count < headers.count {
                        cells.append(contentsOf: Array(repeating: "", count: headers.count - cells.count))
                    } else if cells.count > headers.count {
                        cells = Array(cells.prefix(headers.count))
                    }
                    rows.append(cells)
                    i += 1
                }
                append(.table(headers: headers, rows: rows))
                continue
            }

            // Blockquote
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < lines.count {
                    let qTrim = lines[i].trimmingCharacters(in: .whitespaces)
                    guard qTrim.hasPrefix(">") else { break }
                    var body = String(qTrim.dropFirst())
                    if body.hasPrefix(" ") { body.removeFirst() }
                    quoteLines.append(body)
                    i += 1
                }
                append(.blockquote(quoteLines.joined(separator: "\n")))
                continue
            }

            // List item (unordered, task list, ordered)
            if let item = parseListItem(line) {
                append(.listItem(marker: item.marker, indent: item.indent, checked: item.checked, text: item.text))
                i += 1
                continue
            }

            // Paragraph (accumulate consecutive non-block lines)
            var paraLines: [String] = [line]
            i += 1
            while i < lines.count {
                let next = lines[i]
                let nextTrim = next.trimmingCharacters(in: .whitespaces)
                if nextTrim.isEmpty
                    || nextTrim.hasPrefix("```")
                    || nextTrim.hasPrefix("~~~")
                    || nextTrim.hasPrefix(">")
                    || isHorizontalRule(nextTrim)
                    || parseHeading(nextTrim) != nil
                    || parseListItem(next) != nil
                    || (i + 1 < lines.count && next.contains("|") && isTableSeparator(lines[i + 1])) {
                    break
                }
                paraLines.append(next)
                i += 1
            }
            append(.paragraph(paraLines.joined(separator: "\n")))
        }

        return result
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let stripped = trimmed.replacingOccurrences(of: " ", with: "")
        guard stripped.count >= 3 else { return false }
        let chars = Set(stripped)
        return chars.count == 1 && (chars.contains("-") || chars.contains("*") || chars.contains("_"))
    }

    private static func parseHeading(_ trimmed: String) -> (Int, String)? {
        var hashes = 0
        for ch in trimmed {
            if ch == "#" { hashes += 1 } else { break }
        }
        guard (1...6).contains(hashes) else { return nil }
        let rest = trimmed.dropFirst(hashes)
        guard rest.first == " " || rest.first == "\t" else { return nil }
        let text = rest.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : (hashes, text)
    }

    private static func parseListItem(_ line: String) -> (marker: String, indent: Int, checked: Bool?, text: String)? {
        let leadingSpaces = line.prefix(while: { $0 == " " || $0 == "\t" })
        let indent = leadingSpaces.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } / 2
        let rest = String(line.dropFirst(leadingSpaces.count))

        // Unordered list: -, *, +
        if let first = rest.first, (first == "-" || first == "*" || first == "+"), rest.dropFirst().first == " " {
            let content = String(rest.dropFirst(2))
            if content.hasPrefix("[ ] ") {
                return ("•", indent, false, String(content.dropFirst(4)))
            } else if content.hasPrefix("[x] ") || content.hasPrefix("[X] ") {
                return ("•", indent, true, String(content.dropFirst(4)))
            }
            return ("•", indent, nil, content)
        }

        // Ordered list: 1. item
        let digits = rest.prefix(while: { $0.isNumber })
        if !digits.isEmpty, digits.count <= 4 {
            let afterDigits = rest.dropFirst(digits.count)
            if afterDigits.hasPrefix(". ") {
                return ("\(digits).", indent, nil, String(afterDigits.dropFirst(2)))
            }
        }
        return nil
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-") && trimmed.contains("|") else { return false }
        let cells = splitTableRow(trimmed)
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { cell in
            let s = cell.trimmingCharacters(in: .whitespaces)
            guard !s.isEmpty else { return false }
            let allowed = CharacterSet(charactersIn: "-:")
            return s.unicodeScalars.allSatisfy { allowed.contains($0) } && s.contains("-")
        }
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

/// Task-list box, as on Windows: a green filled square with a thin inner ring when done, an empty
/// outline otherwise (GitHub-style greens, #15803D light / #4ADE80 dark).
private struct MarkdownTaskBox: View {
    let checked: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var green: Color {
        colorScheme == .dark
            ? Color(red: 0x4A / 255, green: 0xDE / 255, blue: 0x80 / 255)
            : Color(red: 0x15 / 255, green: 0x80 / 255, blue: 0x3D / 255)
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
            .strokeBorder(checked ? green : Color.secondary.opacity(0.55), lineWidth: 1.5)
            .background(
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(checked ? green : .clear)
                    .padding(3.5)
            )
            .frame(width: 12, height: 12)
            // Sit on the text baseline like the old SF Symbol did.
            .alignmentGuide(.firstTextBaseline) { d in d[.bottom] - 1.5 }
    }
}
