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
