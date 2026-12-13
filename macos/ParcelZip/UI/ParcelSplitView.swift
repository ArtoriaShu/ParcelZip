import AppKit
import SwiftUI

public struct SplitProportionRequest: Equatable, Sendable {
    public let id = UUID()
    public let rightFraction: CGFloat

    public init(rightFraction: CGFloat) {
        self.rightFraction = rightFraction
    }
}

/// Pure SwiftUI 2- or 3-pane split container with native resize cursor, zero ghost dividers,
/// remembered widths across collapse/expand, and exact proportion presets.
public struct ParcelThreePaneSplitView<Left: View, Center: View, Right: View>: View {
    public let showLeft: Bool
    public let showRight: Bool
    public let initialRightFraction: CGFloat
    public let proportionRequest: SplitProportionRequest?
    public let left: Left
    public let center: Center
    public let right: Right

    @State private var leftWidth: CGFloat = 195
    @State private var rightFraction: CGFloat
    @State private var dragStartLeftWidth: CGFloat?
    @State private var dragStartRightWidth: CGFloat?
    @State private var lastProportionID: UUID?

    private let minLeftWidth: CGFloat = 150
    private let maxLeftWidth: CGFloat = 340
    private let minCenterWidth: CGFloat = 260
    private let minRightWidth: CGFloat = 240

    public init(
        showLeft: Bool,
        showRight: Bool,
        initialRightFraction: CGFloat = 0.26,
        proportionRequest: SplitProportionRequest? = nil,
        @ViewBuilder left: () -> Left,
        @ViewBuilder center: () -> Center,
        @ViewBuilder right: () -> Right
    ) {
        self.showLeft = showLeft
        self.showRight = showRight
        self.initialRightFraction = min(max(initialRightFraction, 0.18), 0.78)
        self.proportionRequest = proportionRequest
        self.left = left()
        self.center = center()
        self.right = right()
        self._rightFraction = State(initialValue: min(max(initialRightFraction, 0.18), 0.78))
    }

    public var body: some View {
        GeometryReader { geo in
            let totalWidth = max(geo.size.width, 1)
            let layout = computeWidths(totalWidth: totalWidth)
            let expandedLeft = expandedLeftWidth(totalWidth: totalWidth)
            let expandedRight = expandedRightWidth(totalWidth: totalWidth, leftWidth: layout.left)

            HStack(spacing: 0) {
                // Keep content at its full target width inside an animated clipped viewport so
                // collapsing/expanding slides cleanly without squishing text, leaving white voids,
                // or overlapping the center pane mid-animation.
                HStack(spacing: 0) {
                    left
                        .frame(width: expandedLeft, height: geo.size.height)
                        .modifier(AnimatedSplitWidth(width: layout.left, height: geo.size.height, alignment: .trailing))
                        .clipped()

                    SplitDividerHandle(
                        onDrag: { translationX in
                            if dragStartLeftWidth == nil {
                                dragStartLeftWidth = layout.left
                            }
                            let base = dragStartLeftWidth ?? layout.left
                            let usable = max(totalWidth - CGFloat(1 + (showRight ? 1 : 0)), 1)
                            let maxAllowedLeft = min(
                                maxLeftWidth,
                                usable * 0.36,
                                totalWidth - minCenterWidth - (showRight ? minRightWidth + 1 : 0) - 1
                            )
                            leftWidth = min(max(minLeftWidth, base + translationX), max(minLeftWidth, maxAllowedLeft))
                        },
                        onEnd: {
                            dragStartLeftWidth = nil
                        },
                        onReset: {
                            withPZAnimation(PZMotion.smooth) { leftWidth = 195 }
                        }
                    )
                    .modifier(AnimatedSplitWidth(width: showLeft ? 1 : 0, height: geo.size.height, alignment: .leading))
                    .opacity(showLeft ? 1 : 0)
                }
                .allowsHitTesting(showLeft)
                .accessibilityHidden(!showLeft)

                center
                    .modifier(AnimatedSplitWidth(width: layout.center, height: geo.size.height, alignment: .leading))
                    .clipped()

                HStack(spacing: 0) {
                    SplitDividerHandle(
                        onDrag: { translationX in
                            if dragStartRightWidth == nil {
                                dragStartRightWidth = layout.right
                            }
                            let base = dragStartRightWidth ?? layout.right
                            let maxAllowedRight = max(minRightWidth, totalWidth - (showLeft ? layout.left + 1 : 0) - minCenterWidth - 1)
                            let newRight = min(max(minRightWidth, base - translationX), maxAllowedRight)
                            rightFraction = newRight / totalWidth
                        },
                        onEnd: {
                            dragStartRightWidth = nil
                        },
                        onReset: {
                            withPZAnimation(PZMotion.smooth) { rightFraction = initialRightFraction }
                        }
                    )
                    .modifier(AnimatedSplitWidth(width: showRight ? 1 : 0, height: geo.size.height, alignment: .leading))
                    .opacity(showRight ? 1 : 0)

                    right
                        .frame(width: expandedRight, height: geo.size.height)
                        .modifier(AnimatedSplitWidth(width: layout.right, height: geo.size.height, alignment: .leading))
                        .clipped()
                }
                .allowsHitTesting(showRight)
                .accessibilityHidden(!showRight)
            }
            .frame(width: totalWidth, height: geo.size.height, alignment: .leading)
        }
        .onChange(of: proportionRequest) { _, req in
            guard let req, req.id != lastProportionID else { return }
            lastProportionID = req.id
            withPZAnimation(PZMotion.smooth) {
                rightFraction = min(max(req.rightFraction, 0.18), 0.78)
            }
        }
    }

    private func expandedLeftWidth(totalWidth: CGFloat) -> CGFloat {
        let usable = max(totalWidth - 1, 1)
        let maxL = min(maxLeftWidth, usable * 0.36)
        return min(max(minLeftWidth, leftWidth), max(minLeftWidth, maxL))
    }

    private func expandedRightWidth(totalWidth: CGFloat, leftWidth currentLeft: CGFloat) -> CGFloat {
        let usable = max(totalWidth - CGFloat((showLeft ? 1 : 0) + 1), 1)
        let desiredR = totalWidth * rightFraction
        let maxR = max(minRightWidth, usable - currentLeft - minCenterWidth)
        return min(max(minRightWidth, desiredR), maxR)
    }

    private func computeWidths(totalWidth: CGFloat) -> (left: CGFloat, center: CGFloat, right: CGFloat) {
        let dividerCount = (showLeft ? 1 : 0) + (showRight ? 1 : 0)
        let usable = max(totalWidth - CGFloat(dividerCount), 1)

        var l: CGFloat = 0
        var r: CGFloat = 0

        if showLeft {
            let maxL = min(maxLeftWidth, usable * 0.36)
            l = min(max(minLeftWidth, leftWidth), max(minLeftWidth, maxL))
        }

        if showRight {
            let desiredR = totalWidth * rightFraction
            let maxR = max(minRightWidth, usable - l - minCenterWidth)
            r = min(max(minRightWidth, desiredR), maxR)
        }

        // If window is unusually narrow, gracefully shrink left then right so panes never overflow totalWidth
        if l + r + minCenterWidth > usable {
            let overflow = (l + r + minCenterWidth) - usable
            if showLeft && l > minLeftWidth {
                let take = min(l - minLeftWidth, overflow)
                l -= take
            }
            let remainingOverflow = (l + r + minCenterWidth) - usable
            if remainingOverflow > 0 && showRight {
                r = max(min(200, usable * 0.45), r - remainingOverflow)
            }
            if l + r > usable - 1 {
                let scale = max(0, (usable - 1) / max(l + r, 1))
                l *= scale
                r *= scale
            }
        }

        let c = max(1, usable - l - r)
        return (l, c, r)
    }
}

/// Interpolates pane width per animation frame so collapsing/expanding panes stay locked
/// edge-to-edge without snapping the outgoing pane to 0pt on frame 0.
private struct AnimatedSplitWidth: ViewModifier, Animatable {
    var width: CGFloat
    let height: CGFloat
    let alignment: Alignment

    nonisolated var animatableData: CGFloat {
        get { width }
        set { width = newValue }
    }

    @MainActor
    func body(content: Content) -> some View {
        content.frame(width: max(0, width), height: height, alignment: alignment)
    }
}

private struct SplitDividerHandle: View {
    let onDrag: (CGFloat) -> Void
    let onEnd: () -> Void
    let onReset: () -> Void

    @State private var isHovering: Bool = false
    @State private var isDragging: Bool = false
    @State private var cursorPushed: Bool = false

    private func syncCursor() {
        let want = isHovering || isDragging
        if want && !cursorPushed {
            cursorPushed = true
            NSCursor.resizeLeftRight.push()
        } else if !want && cursorPushed {
            cursorPushed = false
            NSCursor.pop()
        }
    }

    var body: some View {
        Rectangle()
            .fill((isHovering || isDragging) ? Color.accentColor.opacity(0.6) : Color(nsColor: .separatorColor))
            .frame(width: 1)
            .animation(PZMotion.hover, value: isHovering || isDragging)
            .padding(.horizontal, 0)
            .overlay(
                Color.clear
                    .frame(width: 7)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        isHovering = hovering
                        syncCursor()
                    }
                    .onDisappear {
                        isHovering = false
                        isDragging = false
                        syncCursor()
                    }
                    .onTapGesture(count: 2) {
                        onReset()
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                if !isDragging {
                                    isDragging = true
                                    syncCursor()
                                }
                                onDrag(value.translation.width)
                            }
                            .onEnded { _ in
                                isDragging = false
                                syncCursor()
                                onEnd()
                            }
                    )
            )
            .zIndex(5)
    }
}
