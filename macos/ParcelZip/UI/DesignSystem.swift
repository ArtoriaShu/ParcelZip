import AppKit
import SwiftUI

// MARK: - Motion

/// One motion vocabulary for the whole app. Direct manipulation (hover, press,
/// selection) uses `snappy`; layout and surface changes use `smooth`; things
/// that should feel physical (badges popping in, drop targets) use `bouncy`.
/// Every curve collapses to a near-instant fade when the user turns on
/// System Settings › Accessibility › Display › Reduce motion.
@MainActor
enum PZMotion {
    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static var hover: Animation {
        reduceMotion ? .linear(duration: 0.01) : .easeOut(duration: 0.12)
    }

    static var snappy: Animation {
        reduceMotion ? .easeOut(duration: 0.1) : .snappy(duration: 0.26, extraBounce: 0.02)
    }

    static var smooth: Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .smooth(duration: 0.34)
    }

    static var bouncy: Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .bouncy(duration: 0.42, extraBounce: 0.04)
    }

    /// Surfaces that float in from the bottom edge (toasts, task progress).
    static var floatingTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.96, anchor: .bottom)),
            removal: .opacity.combined(with: .scale(scale: 0.98, anchor: .bottom))
        )
    }

    /// Banners that slide down from under a bar.
    static var bannerTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .move(edge: .top).combined(with: .opacity)
    }
}

// MARK: - Unified Linear Mist-White / Dark-Obsidian Palette

enum PZPalette {
    static func dynamic(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            let r = CGFloat((hex >> 16) & 0xFF) / 255
            let g = CGFloat((hex >> 8) & 0xFF) / 255
            let b = CGFloat(hex & 0xFF) / 255
            return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
        }
    }

    static let nsChrome = dynamic(light: 0xF9F9FA, dark: 0x111215)
    static let nsPanel = dynamic(light: 0xFFFFFF, dark: 0x16171B)
    static let nsSub = dynamic(light: 0xFAFAFB, dark: 0x1A1B1F)
    static let nsPop = dynamic(light: 0xFFFFFF, dark: 0x1E1F23)
    static let nsGroup = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.022, darkAlpha: 0.026)
    static let nsT1 = dynamic(light: 0x17181B, dark: 0xF3F4F6)
    static let nsT2 = dynamic(light: 0x555961, dark: 0xA6AAB3)
    static let nsT3 = dynamic(light: 0x848993, dark: 0x7D828D)
    static let nsSide = dynamic(light: 0x52565E, dark: 0x9599A3)
    static let nsLine = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.068, darkAlpha: 0.068)
    static let nsLine2 = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.11, darkAlpha: 0.11)
    static let nsHover = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.032, darkAlpha: 0.04)
    static let nsSelection = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.055, darkAlpha: 0.072)
    static let nsSelectionFocus = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.078, darkAlpha: 0.098)
    static let nsGhost = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.03, darkAlpha: 0.05)
    static let nsGhostRing = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.09, darkAlpha: 0.085)
    static let nsBrand = dynamic(light: 0xEE6424, dark: 0xFF7A3D)
    static let nsBrandText = dynamic(light: 0xC9521A, dark: 0xFF9A66)
    static let nsFolder = dynamic(light: 0x5E8FDB, dark: 0x7EA6E6)
    static let nsInkA = dynamic(light: 0x2A2B2F, dark: 0xFFFFFF)
    static let nsInkB = dynamic(light: 0x16171A, dark: 0xE4E5E8)
    static let nsInkText = dynamic(light: 0xFFFFFF, dark: 0x0E0F11)
    static let nsStage = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.025, darkAlpha: 0.025)

    static let chrome = Color(nsColor: nsChrome)
    static let panel = Color(nsColor: nsPanel)
    static let sub = Color(nsColor: nsSub)
    static let pop = Color(nsColor: nsPop)
    static let group = Color(nsColor: nsGroup)
    static let t1 = Color(nsColor: nsT1)
    static let t2 = Color(nsColor: nsT2)
    static let t3 = Color(nsColor: nsT3)
    static let side = Color(nsColor: nsSide)
    static let line = Color(nsColor: nsLine)
    static let line2 = Color(nsColor: nsLine2)
    static let hover = Color(nsColor: nsHover)
    static let selection = Color(nsColor: nsSelection)
    static let selectionFocus = Color(nsColor: nsSelectionFocus)
    static let ghost = Color(nsColor: nsGhost)
    static let ghostRing = Color(nsColor: nsGhostRing)
    static let brand = Color(nsColor: nsBrand)
    static let brandText = Color(nsColor: nsBrandText)
    static let folder = Color(nsColor: nsFolder)
    static let inkA = Color(nsColor: nsInkA)
    static let inkB = Color(nsColor: nsInkB)
    static let inkText = Color(nsColor: nsInkText)
    static let stage = Color(nsColor: nsStage)
}

// MARK: - Bare Brand Cube Mark (matches logo-icon-light.svg / logo-icon-dark.svg)

struct PZBrandLogoView: View {
    var size: CGFloat = 18
    @Environment(\.colorScheme) private var colorScheme

    private var bodyColor: Color {
        colorScheme == .dark
            ? Color(red: 0.957, green: 0.957, blue: 0.961)
            : Color(red: 0.118, green: 0.125, blue: 0.133)
    }

    private var accentColor: Color {
        Color(red: 0.957, green: 0.443, blue: 0.239)
    }

    var body: some View {
        Canvas { context, canvasSize in
            let sx = canvasSize.width / 392.0
            let sy = canvasSize.height / 440.0
            let scale = min(sx, sy)
            let ox = (canvasSize.width - 392.0 * scale) / 2.0 - 60.0 * scale
            let oy = (canvasSize.height - 440.0 * scale) / 2.0 - 32.0 * scale
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: ox + x * scale, y: oy + y * scale)
            }

            // Top face
            var top = Path()
            top.move(to: pt(256.0, 44.0))
            top.addLine(to: pt(426.1, 142.21))
            top.addLine(to: pt(256.0, 240.41))
            top.addLine(to: pt(85.9, 142.21))
            top.closeSubpath()
            context.fill(top, with: .color(bodyColor))

            // Left hollow frame (even-odd)
            var left = Path()
            left.move(to: pt(72.4, 165.59))
            left.addLine(to: pt(72.4, 362.0))
            left.addLine(to: pt(242.5, 460.21))
            left.addLine(to: pt(242.5, 263.79))
            left.closeSubpath()
            left.move(to: pt(95.4, 205.43))
            left.addLine(to: pt(95.4, 348.72))
            left.addLine(to: pt(219.5, 420.37))
            left.addLine(to: pt(219.5, 277.07))
            left.closeSubpath()
            context.fill(left, with: .color(bodyColor), style: FillStyle(eoFill: true))

            // Orange inner ribbon
            var ribbon = Path()
            ribbon.move(to: pt(330.74, 228.44))
            ribbon.addLine(to: pt(368.16, 250.05))
            ribbon.addLine(to: pt(368.16, 338.43))
            ribbon.addLine(to: pt(269.5, 395.39))
            ribbon.addLine(to: pt(269.5, 281.11))
            ribbon.addLine(to: pt(254.5, 272.45))
            ribbon.closeSubpath()
            context.fill(ribbon, with: .color(accentColor))

            // Right face
            var right = Path()
            right.move(to: pt(439.6, 165.59))
            right.addLine(to: pt(439.6, 362.0))
            right.addLine(to: pt(269.5, 460.21))
            right.addLine(to: pt(269.5, 395.39))
            right.addLine(to: pt(368.16, 338.43))
            right.addLine(to: pt(368.16, 250.05))
            right.addLine(to: pt(330.74, 228.44))
            right.closeSubpath()
            context.fill(right, with: .color(bodyColor))
        }
        .frame(width: size * (392.0 / 440.0), height: size)
        .accessibilityHidden(true)
    }
}

/// Crisp two-state Lucide-style panel toggle icon (PanelLeftClose/PanelLeft or PanelRightClose/PanelRight).
struct PZPanelToggleIcon: View {
    enum Side { case left, right }
    let side: Side
    let isOpen: Bool
    var size: CGFloat = 15

    var body: some View {
        Canvas { context, sz in
            let s = min(sz.width, sz.height) / 24.0
            let stroke = StrokeStyle(lineWidth: 1.75 * s, lineCap: .round, lineJoin: .round)

            let rect = Path(roundedRect: CGRect(x: 3 * s, y: 3 * s, width: 18 * s, height: 18 * s), cornerRadius: 3 * s)
            context.stroke(rect, with: .foreground, style: stroke)

            let divX: CGFloat = side == .left ? 9 * s : 15 * s
            var divider = Path()
            divider.move(to: CGPoint(x: divX, y: 3 * s))
            divider.addLine(to: CGPoint(x: divX, y: 21 * s))
            context.stroke(divider, with: .foreground, style: stroke)

            if isOpen {
                var chev = Path()
                if side == .left {
                    chev.move(to: CGPoint(x: 16 * s, y: 15 * s))
                    chev.addLine(to: CGPoint(x: 13 * s, y: 12 * s))
                    chev.addLine(to: CGPoint(x: 16 * s, y: 9 * s))
                } else {
                    chev.move(to: CGPoint(x: 8 * s, y: 9 * s))
                    chev.addLine(to: CGPoint(x: 11 * s, y: 12 * s))
                    chev.addLine(to: CGPoint(x: 8 * s, y: 15 * s))
                }
                context.stroke(chev, with: .foreground, style: stroke)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Quiet borderless icon button (transparent at rest, subtle hover fill only).
struct PZQuietIconButton<Content: View>: View {
    let width: CGFloat
    let height: CGFloat
    let help: String?
    let disabled: Bool
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var isHovering = false

    init(
        width: CGFloat = 28,
        height: CGFloat = 26,
        help: String? = nil,
        disabled: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.width = width
        self.height = height
        self.help = help
        self.disabled = disabled
        self.action = action
        self.content = content
    }

    var body: some View {
        let base = Button(action: action) {
            content()
                .frame(width: width, height: height)
                .foregroundStyle(disabled ? PZPalette.t3.opacity(0.42) : (isHovering ? PZPalette.t1 : PZPalette.t2))
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovering && !disabled ? PZPalette.hover : .clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { over in
            withAnimation(PZMotion.hover) { isHovering = over }
        }

        if let help {
            // VoiceOver reads the action, not the SF Symbol's own name ("Move", "Do Not Disturb", …).
            base.pzHelp(help).accessibilityLabel(Text(help))
        } else {
            base
        }
    }
}

/// Native NSWindow drag region for empty space in the custom unified titlebar.
struct PZWindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        DragRegionView()
    }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragRegionView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.performZoom(nil)
            } else {
                window?.performDrag(with: event)
            }
        }
    }
}

// MARK: - Shape tokens

enum PZRadius {
    static let small: CGFloat = 6
    static let medium: CGFloat = 8
    static let large: CGFloat = 12
    static let card: CGFloat = 16
    static let hero: CGFloat = 22
}

// MARK: - Hover highlight

private struct PZHoverHighlight: ViewModifier {
    var cornerRadius: CGFloat
    var isActive: Bool
    var activeTint: Color

    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(fill)
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onHover { hovering in
                withAnimation(PZMotion.hover) { isHovering = hovering }
            }
    }

    private var fill: Color {
        if isActive { return activeTint }
        return isHovering ? Color.primary.opacity(0.07) : .clear
    }
}

extension View {
    /// Rounded hover wash used by plain, list-like controls (breadcrumb
    /// segments, tree rows). `isActive` keeps the tint on for selection.
    func pzHoverHighlight(
        cornerRadius: CGFloat = PZRadius.small,
        isActive: Bool = false,
        activeTint: Color = Color.accentColor.opacity(0.16)
    ) -> some View {
        modifier(PZHoverHighlight(cornerRadius: cornerRadius, isActive: isActive, activeTint: activeTint))
    }
}

// MARK: - Pressable button style

/// Plain button that dips slightly when pressed, for chips and capsules that
/// would otherwise give no tactile feedback.
struct PZPressableButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !PZMotion.reduceMotion ? pressedScale : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(PZMotion.reduceMotion ? .linear(duration: 0.01) : .snappy(duration: 0.16), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PZPressableButtonStyle {
    static var pzPressable: PZPressableButtonStyle { PZPressableButtonStyle() }
}

// MARK: - Welcome button hover

/// The welcome card's big buttons answer the pointer the way the Windows welcome
/// card does (styles.css `.welcome-actions .btn-lg`): a 1 pt lift, the prominent
/// button darkens and the bordered ones deepen their fill a touch. Only that
/// card uses it; ordinary controls keep the native, hover-less macOS behaviour.
private struct PZWelcomeButtonHover: ViewModifier {
    var prominent: Bool
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            // Prominent: the user's accent, about 15 % darker (Windows: #2563EB -> #1D4ED8); the label stays white.
            .tint(prominent && isHovering ? Self.hoverAccent : nil)
            .brightness(!prominent && isHovering ? (colorScheme == .dark ? 0.06 : -0.035) : 0)
            .offset(y: isHovering && !PZMotion.reduceMotion ? -1 : 0)
            .onHover { hovering in
                withAnimation(PZMotion.hover) { isHovering = hovering }
            }
    }

    private static var hoverAccent: Color {
        let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .controlAccentColor
        return Color(nsColor: accent.blended(withFraction: 0.15, of: .black) ?? accent)
    }
}

extension View {
    func pzWelcomeButtonHover(prominent: Bool = false) -> some View {
        modifier(PZWelcomeButtonHover(prominent: prominent))
    }
}

// MARK: - Hover lift (cards)

private struct PZHoverLift: ViewModifier {
    var cornerRadius: CGFloat
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(isHovering ? 0.055 : 0.03))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(isHovering ? 0.12 : 0.06), lineWidth: 1)
            )
            .shadow(color: .black.opacity(isHovering ? 0.08 : 0), radius: 10, x: 0, y: 4)
            .offset(y: isHovering && !PZMotion.reduceMotion ? -2 : 0)
            .onHover { hovering in
                withAnimation(PZMotion.snappy) { isHovering = hovering }
            }
    }
}

extension View {
    func pzHoverLift(cornerRadius: CGFloat = PZRadius.large) -> some View {
        modifier(PZHoverLift(cornerRadius: cornerRadius))
    }
}

// MARK: - Staggered entrance

private struct PZEntrance: ViewModifier {
    var delay: Double
    var offset: CGFloat
    @State private var isVisible = false

    func body(content: Content) -> some View {
        content
            .opacity(isVisible ? 1 : 0)
            .offset(y: isVisible || PZMotion.reduceMotion ? 0 : offset)
            .onAppear {
                guard !isVisible else { return }
                withAnimation(PZMotion.smooth.delay(PZMotion.reduceMotion ? 0 : delay)) {
                    isVisible = true
                }
            }
    }
}

extension View {
    /// Fades and rises the view in once when it first appears. Pass
    /// increasing delays to siblings for a staggered reveal.
    func pzEntrance(delay: Double = 0, offset: CGFloat = 10) -> some View {
        modifier(PZEntrance(delay: delay, offset: offset))
    }
}

// MARK: - Shake (validation feedback)

/// Horizontal damped shake; animate `travel` from 0 to 1 to play it once.
struct PZShakeEffect: GeometryEffect {
    var travel: CGFloat

    var animatableData: CGFloat {
        get { travel }
        set { travel = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let dx = 7 * sin(travel * .pi * 6) * (1 - travel)
        return ProjectionTransform(CGAffineTransform(translationX: dx, y: 0))
    }
}

// MARK: - Badge

/// Small rounded capsule label (archive format, layer index, status).
struct PZBadge: View {
    let text: String
    var tint: Color = .accentColor
    var systemImage: String?

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 8.5, weight: .bold))
            }
            Text(text)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(tint.opacity(0.13), in: Capsule())
        .overlay(Capsule().strokeBorder(tint.opacity(0.18), lineWidth: 0.5))
    }
}

// MARK: - Floating surface

extension View {
    /// Frosted floating card used for toasts and task progress.
    func pzFloatingSurface<S: InsettableShape>(_ shape: S) -> some View {
        self
            .background(.regularMaterial, in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.08), radius: 2, x: 0, y: 1)
            .shadow(color: .black.opacity(0.16), radius: 22, x: 0, y: 10)
    }
}

// MARK: - Opt-in animation inside animation-suppressed subtrees

/// Marks a transaction as an intentional animation. Subtrees that use
/// `pzSuppressImplicitAnimations()` (the preview panes, where fast arrow-key
/// flipping must never queue incidental layout animations) only animate
/// updates that carry this flag.
private struct PZIntentionalAnimationKey: TransactionKey {
    static let defaultValue = false
}

extension Transaction {
    var pzIsIntentionalAnimation: Bool {
        get { self[PZIntentionalAnimationKey.self] }
        set { self[PZIntentionalAnimationKey.self] = newValue }
    }
}

@MainActor
func withPZAnimation(_ animation: Animation, _ body: () -> Void) {
    var transaction = Transaction(animation: animation)
    transaction.pzIsIntentionalAnimation = true
    withTransaction(transaction, body)
}

extension PZMotion {
    /// Crossfade between consecutive previews (image → image, file → file).
    static var previewSwap: Animation {
        reduceMotion ? .linear(duration: 0.01) : .easeOut(duration: 0.18)
    }

    /// Fade-in for preview content that finished loading.
    static var previewReveal: Animation {
        reduceMotion ? .linear(duration: 0.01) : .easeOut(duration: 0.22)
    }
}

extension View {
    /// Drops every implicit animation in this subtree except ones started
    /// with `withPZAnimation`.
    func pzSuppressImplicitAnimations() -> some View {
        transaction { t in
            if !t.pzIsIntentionalAnimation { t.animation = nil }
        }
    }

    /// Fades the content in whenever `key` changes (e.g. a new file's text
    /// finished loading). Works inside `pzSuppressImplicitAnimations()`.
    func pzRevealOnChange<K: Equatable>(of key: K) -> some View {
        modifier(PZRevealOnChange(key: key))
    }
}

private struct PZRevealOnChange<K: Equatable>: ViewModifier {
    let key: K
    @State private var opacity: Double = 1
    @State private var revealGeneration = 0

    func body(content: Content) -> some View {
        content
            .opacity(opacity)
            .onChange(of: key) { _, _ in
                guard !PZMotion.reduceMotion else { return }
                revealGeneration &+= 1
                let generation = revealGeneration
                opacity = 0.15
                // Next run-loop turn, so the low starting opacity is committed
                // before the animated change begins.
                DispatchQueue.main.async {
                    guard generation == revealGeneration else { return }
                    withPZAnimation(PZMotion.previewReveal) { opacity = 1 }
                }
            }
    }
}

/// A label that always takes the width of its widest variant, so switching it (Clear ↔ Cleared,
/// Close ↔ Stop, Fit ↔ 100%) never moves the controls next to it.
struct PZStableLabel: View {
    let text: String
    let variants: [String]

    init(_ text: String, variants: [String]) {
        self.text = text
        self.variants = variants
    }

    var body: some View {
        ZStack {
            ForEach(Array(Set(variants + [text])).sorted(), id: \.self) { variant in
                Text(variant).hidden()
            }
            Text(text)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}
