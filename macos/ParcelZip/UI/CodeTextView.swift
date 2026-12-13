@preconcurrency import AppKit
import SwiftUI

/// Read-only code / text preview with line numbers and syntax colours, matching the Windows
/// WebUI's code table: wrapped lines, a number at the first visual line of each source line,
/// and the same highlight.js tokens and GitHub light / dark palette.
struct CodeTextView: NSViewRepresentable {
    let text: String
    let fileName: String

    final class Coordinator {
        var renderedKey: String?
        var generation = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Take exactly the space SwiftUI offers. Without this the scroll view reports its document's
    /// height, overflows the preview pane and shows through the translucent filmstrip below.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 320, height: proposal.height ?? 240)
    }

    func makeNSView(context: Context) -> NSScrollView {
        // TextKit 1 on purpose: the line-number ruler walks NSLayoutManager line fragments.
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)

        let textView = NSTextView(frame: .zero, textContainer: container)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 6, height: 8)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.allowsUndo = false

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        // (clipping comes from sizeThatFits below: the scroll view never exceeds the pane)
        scroll.documentView = textView

        let ruler = LineNumberRulerView(textView: textView, scrollView: scroll)
        // NSRulerView paints its own edge line past its bounds; since macOS 14 views no longer clip
        // by default, so that line showed through the translucent filmstrip under the preview.
        ruler.clipsToBounds = true
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView else { return }
        let key = "\(fileName)\u{1}\(text.count)\u{1}\(text.hashValue)"
        guard context.coordinator.renderedKey != key else { return }
        context.coordinator.renderedKey = key
        context.coordinator.generation += 1
        let generation = context.coordinator.generation
        let coordinator = context.coordinator

        // Plain text right away, colours once highlight.js (JavaScriptCore) is done off the main thread.
        let plain = text.replacingOccurrences(of: "\r\n", with: "\n")
        textView.textStorage?.setAttributedString(NSAttributedString(string: plain, attributes: CodePalette.baseAttributes))
        (scroll.verticalRulerView as? LineNumberRulerView)?.invalidateLineStarts()
        textView.scroll(.zero)

        let source = text
        let name = fileName
        let work = Task.detached(priority: .userInitiated) {
            CodeHighlighter.shared?.highlight(source, fileName: name)
        }
        Task { @MainActor [weak textView] in
            guard let result = await work.value, coordinator.generation == generation,
                  let storage = textView?.textStorage,
                  storage.length == (result.text as NSString).length else { return }
            storage.beginEditing()
            for token in result.tokens where NSMaxRange(token.range) <= storage.length {
                storage.addAttributes(CodePalette.attributes(for: token.role), range: token.range)
            }
            storage.endEditing()
        }
    }
}

/// GitHub light / dark colours, the same values as the Windows `.hljs-*` rules in styles.css.
@MainActor
enum CodePalette {
    static let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)

    static var baseAttributes: [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        return [.font: font, .foregroundColor: dynamic(light: 0x24292F, dark: 0xE6EDF3), .paragraphStyle: paragraph]
    }

    static func attributes(for role: CodeTokenRole) -> [NSAttributedString.Key: Any] {
        switch role {
        case .keyword: return [.foregroundColor: dynamic(light: 0xCF222E, dark: 0xFF7B72)]
        case .title: return [.foregroundColor: dynamic(light: 0x8250DF, dark: 0xD2A8FF)]
        case .attribute: return [.foregroundColor: dynamic(light: 0x0550AE, dark: 0x79C0FF)]
        case .string: return [.foregroundColor: dynamic(light: 0x0A3069, dark: 0xA5D6FF)]
        case .builtIn, .bullet: return [.foregroundColor: dynamic(light: 0x953800, dark: 0xFFA657)]
        case .comment:
            return [.foregroundColor: dynamic(light: 0x6E7781, dark: 0x8B949E),
                    .font: NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)]
        case .tag: return [.foregroundColor: dynamic(light: 0x116329, dark: 0x7EE787)]
        case .section:
            return [.foregroundColor: dynamic(light: 0x0550AE, dark: 0x79C0FF),
                    .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold)]
        case .addition:
            return [.foregroundColor: dynamic(light: 0x116329, dark: 0xAFF5B4), .backgroundColor: dynamic(light: 0xDAFBE1, dark: 0x033A16)]
        case .deletion:
            return [.foregroundColor: dynamic(light: 0x82071E, dark: 0xFFDCD7), .backgroundColor: dynamic(light: 0xFFEBE9, dark: 0x67060C)]
        case .emphasis: return [.font: NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)]
        case .strong: return [.font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold)]
        }
    }

    static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            color(hex: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light)
        }
    }

    nonisolated static func color(hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// Line numbers in the scroll view's vertical ruler, one per source line (wrapped continuations
/// stay unnumbered), like the Windows code table.
final class LineNumberRulerView: NSRulerView {
    private weak var textView: NSTextView?
    private var lineStarts: [Int] = [0]
    private var lineStartsValid = false

    init(textView: NSTextView, scrollView: NSScrollView? = nil) {
        let hostScroll = scrollView ?? textView.enclosingScrollView
        self.textView = textView
        super.init(scrollView: hostScroll, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 40
        textView.postsFrameChangedNotifications = true
        hostScroll?.contentView.postsBoundsChangedNotifications = true
        if let clipView = hostScroll?.contentView {
            NotificationCenter.default.addObserver(self, selector: #selector(needsRedraw),
                                                   name: NSView.boundsDidChangeNotification, object: clipView)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(needsRedraw),
                                               name: NSView.frameDidChangeNotification, object: textView)
        NotificationCenter.default.addObserver(self, selector: #selector(textChanged),
                                               name: NSText.didChangeNotification, object: textView)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { NotificationCenter.default.removeObserver(self) }

    func invalidateLineStarts() {
        lineStartsValid = false
        rebuildLineStarts()
        needsDisplay = true
    }

    @objc private func needsRedraw(_ note: Notification) {
        needsDisplay = true
    }

    @objc private func textChanged(_ note: Notification) { invalidateLineStarts() }

    private func rebuildLineStarts() {
        guard !lineStartsValid, let string = textView?.string as NSString? else { return }
        // One entry per source line: 0 plus the offset after every "\n" (a trailing newline gives
        // a final empty line, numbered like the Windows table does).
        var starts = [0]
        var search = NSRange(location: 0, length: string.length)
        while true {
            let found = string.range(of: "\n", options: .literal, range: search)
            if found.location == NSNotFound { break }
            let next = NSMaxRange(found)
            starts.append(next)
            search = NSRange(location: next, length: string.length - next)
        }
        lineStarts = starts
        lineStartsValid = true
        let digits = max(2, String(starts.count).count)
        let width = CGFloat(digits) * 7.5 + 16
        if abs(ruleThickness - width) > 0.5 { ruleThickness = width }
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView, let layout = textView.layoutManager, let container = textView.textContainer else { return }
        rebuildLineStarts()
        // Same gutter as the Windows code table (--code-gutter-bg / --border-subtle), drawn only
        // inside the visible part of the ruler.
        CodePalette.dynamic(light: 0xF5F5F7, dark: 0x202023).setFill()
        bounds.fill()
        CodePalette.dynamic(light: 0xEFEFF4, dark: 0x2C2C2E).setFill()
        NSRect(x: bounds.maxX - 1, y: bounds.minY, width: 1, height: bounds.height).fill()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        let visible = textView.visibleRect
        let glyphRange = layout.glyphRange(forBoundingRect: visible, in: container)
        let charRange = layout.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        let inset = textView.textContainerInset.height
        let relative = convert(NSPoint.zero, from: textView)

        // First source line that intersects the visible range.
        var low = 0, high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= charRange.location { low = mid } else { high = mid - 1 }
        }
        var line = low
        let nsLength = (textView.string as NSString).length
        guard nsLength > 0 else { return }
        while line < lineStarts.count, lineStarts[line] <= NSMaxRange(charRange) {
            let start = lineStarts[line]
            let glyph = start < nsLength
                ? layout.glyphIndexForCharacter(at: start)
                : max(0, layout.numberOfGlyphs - 1)
            var fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            if start >= nsLength { fragment = layout.extraLineFragmentRect }
            guard fragment.height > 0 else {
                line += 1
                continue
            }
            let y = fragment.minY + inset + relative.y
            let label = "\(line + 1)" as NSString
            let size = label.size(withAttributes: attributes)
            label.draw(at: NSPoint(x: ruleThickness - size.width - 8, y: y + (fragment.height - size.height) / 2 - 1),
                       withAttributes: attributes)
            line += 1
        }
    }
}
