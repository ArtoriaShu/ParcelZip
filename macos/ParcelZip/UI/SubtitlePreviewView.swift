import SwiftUI

public struct SubtitleMetaTag: Identifiable, Sendable {
    public let id: Int
    public let label: String
    public let value: String
}

public struct SubtitleCueItem: Identifiable, Sendable {
    public let id: Int
    public let timestamp: String?
    public let actor: String?
    public let text: String
    public let sortOrderSeconds: Double?
}

public struct ParsedSubtitleDocument: Sendable {
    public let formatLabel: String
    public let metadata: [SubtitleMetaTag]
    public let cues: [SubtitleCueItem]
}

public enum SubtitleParser {
    private static let lrcMetaRegex = try! NSRegularExpression(pattern: #"^\[([a-zA-Z]+)\s*:(.*)\]$"#)
    private static let lrcTimeRegex = try! NSRegularExpression(pattern: #"\[(\d{1,3}:\d{2}(?:[.:]\d{1,3})?)\]"#)
    private static let lrcInlineTimeRegex = try! NSRegularExpression(pattern: #"<\d{1,3}:\d{2}(?:[.:]\d{1,3})?>"#)
    private static let htmlTagRegex = try! NSRegularExpression(pattern: #"<[^>]+>"#)
    private static let assOverrideRegex = try! NSRegularExpression(pattern: #"\{[^}]*\}"#)
    private static let assDrawingRegex = try! NSRegularExpression(pattern: #"\\p[1-9]\b"#)
    private static let vttSettingRegex = try! NSRegularExpression(pattern: #"\s+(?:vertical|line|position|size|align|region):.*$"#)

    public static func parse(_ rawText: String, fileExtension: String) -> ParsedSubtitleDocument {
        let ext = fileExtension.lowercased()
        // Strip leading UTF-8 BOM if present
        let stripped = rawText.hasPrefix("\u{FEFF}") ? String(rawText.dropFirst()) : rawText
        let normalized = stripped
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        switch ext {
        case "lrc", "trc", "yrc":
            return parseLRC(normalized, formatLabel: ext.uppercased())
        case "srt", "vtt", "sbv":
            return parseSRTOrVTT(normalized, formatLabel: ext.uppercased())
        case "ass", "ssa":
            return parseASS(normalized, formatLabel: ext.uppercased())
        default:
            return parseGeneric(normalized, formatLabel: ext.uppercased())
        }
    }

    private static func parseLRC(_ text: String, formatLabel: String) -> ParsedSubtitleDocument {
        let metaLabels: [String: String] = [
            "ti": L10n.s("标题"),
            "ar": L10n.s("艺术家"),
            "al": L10n.s("专辑"),
            "au": L10n.s("作词"),
            "by": L10n.s("制作"),
            "re": L10n.s("工具"),
            "ve": L10n.s("版本"),
            "length": L10n.s("时长"),
            "offset": L10n.s("偏移")
        ]

        var metadata: [SubtitleMetaTag] = []
        var cues: [SubtitleCueItem] = []
        var nextMetaID = 0
        var nextCueID = 0
        var hasOutOfOrderTimedCue = false
        var lastTimedSeconds: Double = -1

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)

            let timeMatches = lrcTimeRegex.matches(in: line, range: fullRange)
            if !timeMatches.isEmpty {
                let lyricWithoutTimestamps = lrcTimeRegex.stringByReplacingMatches(in: line, range: fullRange, withTemplate: "")
                let nsLyric = lyricWithoutTimestamps as NSString
                let lyricClean = lrcInlineTimeRegex.stringByReplacingMatches(
                    in: lyricWithoutTimestamps,
                    range: NSRange(location: 0, length: nsLyric.length),
                    withTemplate: ""
                ).trimmingCharacters(in: .whitespaces)

                for match in timeMatches {
                    let ts = nsLine.substring(with: match.range(at: 1))
                    let secs = parseTimestampSeconds(ts)
                    if let s = secs {
                        if s < lastTimedSeconds { hasOutOfOrderTimedCue = true }
                        lastTimedSeconds = s
                    }
                    cues.append(SubtitleCueItem(
                        id: nextCueID,
                        timestamp: ts,
                        actor: nil,
                        text: lyricClean.isEmpty ? "♪" : lyricClean,
                        sortOrderSeconds: secs
                    ))
                    nextCueID += 1
                }
            } else if let metaMatch = lrcMetaRegex.firstMatch(in: line, range: fullRange) {
                let key = nsLine.substring(with: metaMatch.range(at: 1)).lowercased()
                let value = nsLine.substring(with: metaMatch.range(at: 2)).trimmingCharacters(in: .whitespaces)
                // Always consume valid [key:...] metadata tags even when empty (e.g. [ar:]) so they don't pollute lyrics
                if !value.isEmpty {
                    let label = metaLabels[key] ?? key.uppercased()
                    metadata.append(SubtitleMetaTag(id: nextMetaID, label: label, value: value))
                    nextMetaID += 1
                }
            } else {
                cues.append(SubtitleCueItem(id: nextCueID, timestamp: nil, actor: nil, text: line, sortOrderSeconds: nil))
                nextCueID += 1
            }
        }

        // Chronologically sort multi-timestamp chorus lines when out-of-order timestamps exist
        if hasOutOfOrderTimedCue && cues.allSatisfy({ $0.sortOrderSeconds != nil }) {
            cues.sort { lhs, rhs in
                let ls = lhs.sortOrderSeconds ?? 0
                let rs = rhs.sortOrderSeconds ?? 0
                if ls != rs { return ls < rs }
                return lhs.id < rhs.id
            }
        }

        return ParsedSubtitleDocument(formatLabel: formatLabel, metadata: metadata, cues: cues)
    }

    private static func parseSRTOrVTT(_ text: String, formatLabel: String) -> ParsedSubtitleDocument {
        // Split into blocks separated by blank lines (including lines containing only spaces/tabs)
        var blocks: [[String]] = []
        var currentBlock: [String] = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if !currentBlock.isEmpty {
                    blocks.append(currentBlock)
                    currentBlock = []
                }
            } else {
                currentBlock.append(trimmed)
            }
        }
        if !currentBlock.isEmpty {
            blocks.append(currentBlock)
        }

        var cues: [SubtitleCueItem] = []
        var nextID = 0

        for block in blocks {
            guard let first = block.first else { continue }
            // Skip WebVTT headers, NOTE, STYLE, REGION blocks
            if first.hasPrefix("WEBVTT") || first.hasPrefix("NOTE") || first == "STYLE" || first == "REGION" || first.hasPrefix("STYLE ") || first.hasPrefix("REGION ") {
                continue
            }

            // Locate the timing line (either line 0 or line 1 if preceded by numeric/named cue ID)
            var timeLineIndex: Int?
            var isSBV = false
            if first.contains("-->") {
                timeLineIndex = 0
            } else if isSBVTimingLine(first) {
                timeLineIndex = 0
                isSBV = true
            } else if block.count >= 2 && block[1].contains("-->") {
                timeLineIndex = 1
            } else if block.count >= 2 && isSBVTimingLine(block[1]) {
                timeLineIndex = 1
                isSBV = true
            }

            if let tIdx = timeLineIndex {
                let rawTiming = block[tIdx]
                let formattedTiming: String
                if isSBV {
                    let parts = rawTiming.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                    formattedTiming = parts.count == 2 ? "\(parts[0]) → \(parts[1])" : rawTiming
                } else {
                    let nsTiming = rawTiming as NSString
                    let cleanedTiming = vttSettingRegex.stringByReplacingMatches(
                        in: rawTiming,
                        range: NSRange(location: 0, length: nsTiming.length),
                        withTemplate: ""
                    )
                    formattedTiming = cleanedTiming.replacingOccurrences(of: "-->", with: "→")
                }

                let rawBody = block.dropFirst(tIdx + 1).joined(separator: "\n")
                let nsBody = rawBody as NSString
                let cleanBody = htmlTagRegex.stringByReplacingMatches(
                    in: rawBody,
                    range: NSRange(location: 0, length: nsBody.length),
                    withTemplate: ""
                ).trimmingCharacters(in: .whitespacesAndNewlines)

                if !cleanBody.isEmpty {
                    cues.append(SubtitleCueItem(id: nextID, timestamp: formattedTiming, actor: nil, text: cleanBody, sortOrderSeconds: nil))
                    nextID += 1
                }
            } else {
                cues.append(SubtitleCueItem(id: nextID, timestamp: nil, actor: nil, text: block.joined(separator: "\n"), sortOrderSeconds: nil))
                nextID += 1
            }
        }
        return ParsedSubtitleDocument(formatLabel: formatLabel, metadata: [], cues: cues)
    }

    private static func isSBVTimingLine(_ line: String) -> Bool {
        let parts = line.split(separator: ",")
        guard parts.count == 2 else { return false }
        let a = parts[0].trimmingCharacters(in: .whitespaces)
        let b = parts[1].trimmingCharacters(in: .whitespaces)
        return a.contains(":") && b.contains(":") && a.first?.isNumber == true && b.first?.isNumber == true
    }

    private static func parseASS(_ text: String, formatLabel: String) -> ParsedSubtitleDocument {
        var metadata: [SubtitleMetaTag] = []
        var cues: [SubtitleCueItem] = []
        var nextMetaID = 0
        var nextCueID = 0
        var section = ""

        // Dynamic [Events] Format indices (defaults match standard ASS v4+)
        var startIdx = 1
        var endIdx = 2
        var nameIdx = 4
        var textIdx = 9
        var eventFieldCount = 10

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                section = line.lowercased()
                continue
            }

            if section == "[script info]" {
                if let colon = line.firstIndex(of: ":") {
                    let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                    let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    if ["Title", "Original Script", "PlayResX", "PlayResY"].contains(key) && !val.isEmpty {
                        metadata.append(SubtitleMetaTag(id: nextMetaID, label: key, value: val))
                        nextMetaID += 1
                    }
                }
            } else if section == "[events]" {
                let lower = line.lowercased()
                if lower.hasPrefix("format:") {
                    let payload = String(line.dropFirst("format:".count))
                    let cols = payload.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                    if !cols.isEmpty {
                        eventFieldCount = cols.count
                        startIdx = cols.firstIndex(of: "start") ?? 1
                        endIdx = cols.firstIndex(of: "end") ?? 2
                        nameIdx = cols.firstIndex(of: "name") ?? cols.firstIndex(of: "actor") ?? 4
                        textIdx = cols.firstIndex(of: "text") ?? (cols.count - 1)
                    }
                } else if lower.hasPrefix("dialogue:") {
                    let payload = String(line.dropFirst("dialogue:".count)).trimmingCharacters(in: .whitespaces)
                    let maxSplits = max(1, eventFieldCount - 1)
                    let parts = payload.split(separator: ",", maxSplits: maxSplits, omittingEmptySubsequences: false)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                    guard parts.count > max(startIdx, endIdx, textIdx) else { continue }

                    let rawDialogue = parts[textIdx]
                    let nsRaw = rawDialogue as NSString
                    // Skip ASS vector drawing commands ({\p1}m 0 0 l 100 0...)
                    if assDrawingRegex.firstMatch(in: rawDialogue, range: NSRange(location: 0, length: nsRaw.length)) != nil {
                        continue
                    }

                    let start = parts[startIdx]
                    let end = parts[endIdx]
                    let actorRaw = nameIdx < parts.count ? parts[nameIdx] : ""
                    let actor = actorRaw.isEmpty ? nil : actorRaw
                    let cleaned = assOverrideRegex.stringByReplacingMatches(
                        in: rawDialogue,
                        range: NSRange(location: 0, length: nsRaw.length),
                        withTemplate: ""
                    )
                    .replacingOccurrences(of: "\\N", with: "\n")
                    .replacingOccurrences(of: "\\n", with: "\n")
                    .replacingOccurrences(of: "\\h", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                    if !cleaned.isEmpty {
                        cues.append(SubtitleCueItem(
                            id: nextCueID,
                            timestamp: "\(start) → \(end)",
                            actor: actor,
                            text: cleaned,
                            sortOrderSeconds: nil
                        ))
                        nextCueID += 1
                    }
                }
            }
        }
        return ParsedSubtitleDocument(formatLabel: formatLabel, metadata: metadata, cues: cues)
    }

    private static func parseGeneric(_ text: String, formatLabel: String) -> ParsedSubtitleDocument {
        var cues: [SubtitleCueItem] = []
        var nextID = 0
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            cues.append(SubtitleCueItem(id: nextID, timestamp: nil, actor: nil, text: line, sortOrderSeconds: nil))
            nextID += 1
        }
        return ParsedSubtitleDocument(formatLabel: formatLabel, metadata: [], cues: cues)
    }

    private static func parseTimestampSeconds(_ ts: String) -> Double? {
        let norm = ts.replacingOccurrences(of: ":", with: ".")
        let parts = norm.split(separator: ".")
        guard parts.count >= 2, let m = Double(parts[0]), let s = Double(parts[1]) else { return nil }
        let frac: Double
        if parts.count >= 3, let f = Double(parts[2]) {
            let divisor = parts[2].count == 3 ? 1000.0 : (parts[2].count == 1 ? 10.0 : 100.0)
            frac = f / divisor
        } else {
            frac = 0
        }
        return m * 60.0 + s + frac
    }
}

public struct SubtitlePreviewView: View {
    public let document: ParsedSubtitleDocument

    public init(document: ParsedSubtitleDocument) {
        self.document = document
    }

    /// Lyrics read as a list of lines; subtitles as numbered cue cards (same as the Windows preview).
    private var isLyrics: Bool {
        ["LRC", "KRC", "TRC", "YRC"].contains(document.formatLabel)
    }

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: isLyrics ? 2 : 8) {
                if !document.metadata.isEmpty {
                    SubtitleFlowLayout(spacing: 6) {
                        ForEach(document.metadata.prefix(12)) { tag in
                            HStack(spacing: 4) {
                                Text(tag.label)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Text(tag.value)
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                    }
                    .padding(.bottom, 10)
                    Divider()
                        .padding(.bottom, isLyrics ? 6 : 4)
                }

                ForEach(Array(document.cues.enumerated()), id: \.element.id) { index, cue in
                    if isLyrics {
                        lyricLine(cue)
                    } else {
                        cueCard(cue, number: index + 1)
                    }
                }
            }
            .padding(14)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    /// A lyric line: timestamp in the accent colour, then the words; the row highlights under the pointer.
    private func lyricLine(_ cue: SubtitleCueItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            if let ts = cue.timestamp {
                Text(ts)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
                    .fixedSize()
            }
            Text(cue.text.isEmpty ? "♪" : cue.text)
                .font(.system(size: 13))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .pzHoverHighlight(cornerRadius: 7)
    }

    /// A subtitle cue: number, time range (and speaker), then the dialogue, in a bordered card.
    private func cueCard(_ cue: SubtitleCueItem, number: Int) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(minWidth: 34, alignment: .trailing)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                if cue.timestamp != nil || cue.actor != nil {
                    HStack(spacing: 8) {
                        if let ts = cue.timestamp {
                            Text(ts)
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(Color.accentColor)
                                .lineLimit(1)
                                .fixedSize()
                        }
                        if let actor = cue.actor {
                            Text(actor)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                    }
                }
                Text(cue.text)
                    .font(.system(size: 13))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 10)
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        )
    }
}

/// Proper wrapping flow layout (macOS 14+ SwiftUI Layout protocol) so metadata pills never crush or clip.
private struct SubtitleFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 400
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: min(size.width, maxWidth), height: size.height)
            )
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
    }
}
