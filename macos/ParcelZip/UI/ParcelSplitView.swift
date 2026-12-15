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
        self.initialRightFraction = Self.clampFraction(initialRightFraction)
        self.proportionRequest = proportionRequest
        self.left = left()
        self.center = center()
        self.right = right()
        self._rightFraction = State(initialValue: Self.clampFraction(initialRightFraction))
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
                            rightFraction = Self.clampFraction(newRight / totalWidth)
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
                rightFraction = Self.clampFraction(req.rightFraction)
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

/// Linear Mist-White Inset Workspace Split:
/// Outer split separates the chrome-surface `sidebar` from the elevated rounded `panel` card;
/// inside the `panel` card, `panelTop` spans full width above the inner `center | right` split.
public struct ParcelInsetWorkspaceSplitView<Sidebar: View, PanelTop: View, Center: View, Right: View>: View {
    public let showSidebar: Bool
    public let showPreview: Bool
    public let initialRightFraction: CGFloat
    public let proportionRequest: SplitProportionRequest?
    public let sidebar: Sidebar
    public let panelTop: PanelTop
    public let center: Center
    public let right: Right

    @State private var sidebarWidth: CGFloat = 216
    @State private var rightFraction: CGFloat
    @State private var dragStartSidebarWidth: CGFloat?
    @State private var dragStartRightWidth: CGFloat?
    @State private var lastProportionID: UUID?

    private let minSidebarWidth: CGFloat = 168
    private let maxSidebarWidth: CGFloat = 330
    private let minCenterWidth: CGFloat = 280
    private let minRightWidth: CGFloat = 260
    private let insetPad: CGFloat = 8

    public init(
        showSidebar: Bool,
        showPreview: Bool,
        initialRightFraction: CGFloat = 0.40,
        proportionRequest: SplitProportionRequest? = nil,
        @ViewBuilder sidebar: () -> Sidebar,
        @ViewBuilder panelTop: () -> PanelTop,
        @ViewBuilder center: () -> Center,
        @ViewBuilder right: () -> Right
    ) {
        self.showSidebar = showSidebar
        self.showPreview = showPreview
        self.initialRightFraction = Self.clampFraction(initialRightFraction)
        self.proportionRequest = proportionRequest
        self.sidebar = sidebar()
        self.panelTop = panelTop()
        self.center = center()
        self.right = right()
        self._rightFraction = State(initialValue: Self.clampFraction(initialRightFraction))
    }

    public var body: some View {
        GeometryReader { geo in
            let totalW = max(geo.size.width, 1)
            let totalH = max(geo.size.height, 1)
            let maxAllowedSidebar = min(maxSidebarWidth, totalW * 0.34, max(minSidebarWidth, totalW - minCenterWidth - (showPreview ? minRightWidth : 0) - 24))
            let expandedSide = min(max(minSidebarWidth, sidebarWidth), max(minSidebarWidth, maxAllowedSidebar))
            let activeSide = showSidebar ? expandedSide : 0
            let gutterW: CGFloat = showSidebar ? 6 : insetPad
            let panelW = max(1, totalW - activeSide - gutterW - insetPad)
            let panelH = max(1, totalH - insetPad)

            HStack(spacing: 0) {
                sidebar
                    .frame(width: expandedSide, height: totalH)
                    .modifier(AnimatedSplitWidth(width: activeSide, height: totalH, alignment: .trailing))
                    .clipped()
                    .allowsHitTesting(showSidebar)
                    .accessibilityHidden(!showSidebar)

                SplitDividerHandle(
                    isInvisibleResting: true,
                    onDrag: { dx in
                        if dragStartSidebarWidth == nil { dragStartSidebarWidth = activeSide }
                        let base = dragStartSidebarWidth ?? activeSide
                        sidebarWidth = min(max(minSidebarWidth, base + dx), max(minSidebarWidth, maxAllowedSidebar))
                    },
                    onEnd: { dragStartSidebarWidth = nil },
                    onReset: { withPZAnimation(PZMotion.smooth) { sidebarWidth = 216 } }
                )
                .modifier(AnimatedSplitWidth(width: gutterW, height: totalH, alignment: .leading))
                .allowsHitTesting(showSidebar)

                // Rounded Mist-White Inset Panel
                VStack(spacing: 0) {
                    panelTop

                    GeometryReader { innerGeo in
                        let bodyW = max(innerGeo.size.width, 1)
                        let bodyH = max(innerGeo.size.height, 1)
                        let innerLayout = computeInnerWidths(bodyWidth: bodyW)
                        let expandedRight = computeExpandedRight(bodyWidth: bodyW)

                        HStack(spacing: 0) {
                            center
                                .modifier(AnimatedSplitWidth(width: innerLayout.center, height: bodyH, alignment: .leading))
                                .clipped()

                            HStack(spacing: 0) {
                                SplitDividerHandle(
                                    onDrag: { dx in
                                        if dragStartRightWidth == nil { dragStartRightWidth = innerLayout.right }
                                        let base = dragStartRightWidth ?? innerLayout.right
                                        let maxR = max(minRightWidth, bodyW - minCenterWidth - 1)
                                        let nextR = min(max(minRightWidth, base - dx), maxR)
                                        rightFraction = Self.clampFraction(nextR / bodyW)
                                    },
                                    onEnd: { dragStartRightWidth = nil },
                                    onReset: { withPZAnimation(PZMotion.smooth) { rightFraction = initialRightFraction } }
                                )
                                .modifier(AnimatedSplitWidth(width: showPreview ? 1 : 0, height: bodyH, alignment: .leading))
                                .opacity(showPreview ? 1 : 0)

                                right
                                    .frame(width: expandedRight, height: bodyH)
                                    .modifier(AnimatedSplitWidth(width: innerLayout.right, height: bodyH, alignment: .leading))
                                    .clipped()
                            }
                            .allowsHitTesting(showPreview)
                            .accessibilityHidden(!showPreview)
                        }
                        .frame(width: bodyW, height: bodyH, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .modifier(AnimatedSplitWidth(width: panelW, height: panelH, alignment: .leading))
                .background(PZPalette.panel)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(PZPalette.line, lineWidth: 1)
                        .allowsHitTesting(false)
                )
                .shadow(color: .black.opacity(0.045), radius: 2, x: 0, y: 1)
                .padding(.bottom, insetPad)
                .padding(.trailing, insetPad)
            }
            .frame(width: totalW, height: totalH, alignment: .topLeading)
        }
        .onChange(of: proportionRequest) { _, req in
            guard let req, req.id != lastProportionID else { return }
            lastProportionID = req.id
            withPZAnimation(PZMotion.smooth) {
                rightFraction = Self.clampFraction(req.rightFraction)
            }
        }
    }

    private func computeExpandedRight(bodyWidth: CGFloat) -> CGFloat {
        let usable = max(bodyWidth - 1, 1)
        let maxR = max(minRightWidth, usable - minCenterWidth)
        return min(max(minRightWidth, bodyWidth * rightFraction), maxR)
    }

    private func computeInnerWidths(bodyWidth: CGFloat) -> (center: CGFloat, right: CGFloat) {
        guard showPreview else { return (bodyWidth, 0) }
        let usable = max(bodyWidth - 1, 1)
        var r = computeExpandedRight(bodyWidth: bodyWidth)
        if r + minCenterWidth > usable {
            r = max(min(200, usable * 0.45), usable - minCenterWidth)
        }
        let c = max(1, usable - r)
        return (c, r)
    }
}

/// Interpolates pane width per animation frame so collapsing/expanding panes stay locked
/// edge-to-edge without snapping the outgoing pane to 0pt on frame 0.
/// Preview-panel width fraction bounds, identical to `AppSettings.previewFractionRange` and the Windows app.
private func clampPreviewFraction(_ value: CGFloat) -> CGFloat {
    min(max(value, CGFloat(AppSettings.previewFractionRange.lowerBound)), CGFloat(AppSettings.previewFractionRange.upperBound))
}

extension ParcelThreePaneSplitView {
    static func clampFraction(_ value: CGFloat) -> CGFloat { clampPreviewFraction(value) }
}

extension ParcelInsetWorkspaceSplitView {
    static func clampFraction(_ value: CGFloat) -> CGFloat { clampPreviewFraction(value) }
}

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
    var isInvisibleResting: Bool = false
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
            .fill((isHovering || isDragging) ? PZPalette.brand.opacity(0.65) : (isInvisibleResting ? Color.clear : PZPalette.line))
            .frame(width: isInvisibleResting ? 6 : 1)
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
