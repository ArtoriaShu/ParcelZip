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

            HStack(spacing: 0) {
                if showLeft {
                    // Pane and divider share one transition so the line rides the sliding edge;
                    // as separate views the divider faded in place and flashed over the center pane.
                    HStack(spacing: 0) {
                        left
                            .frame(width: layout.left, height: geo.size.height)
                            .clipped()

                        SplitDividerHandle { translationX in
                            if dragStartLeftWidth == nil {
                                dragStartLeftWidth = layout.left
                            }
                            let base = dragStartLeftWidth ?? layout.left
                            let maxAllowedLeft = min(maxLeftWidth, totalWidth - minCenterWidth - (showRight ? minRightWidth + 1 : 0) - 1)
                            leftWidth = min(max(minLeftWidth, base + translationX), max(minLeftWidth, maxAllowedLeft))
                        } onEnd: {
                            dragStartLeftWidth = nil
                        }
                    }
                    .transition(.move(edge: .leading))
                    .zIndex(1)
                }

                center
                    .frame(width: layout.center, height: geo.size.height)
                    .clipped()

                if showRight {
                    HStack(spacing: 0) {
                        SplitDividerHandle { translationX in
                            if dragStartRightWidth == nil {
                                dragStartRightWidth = layout.right
                            }
                            let base = dragStartRightWidth ?? layout.right
                            let maxAllowedRight = max(minRightWidth, totalWidth - (showLeft ? layout.left + 1 : 0) - minCenterWidth - 1)
                            let newRight = min(max(minRightWidth, base - translationX), maxAllowedRight)
                            rightFraction = newRight / totalWidth
                        } onEnd: {
                            dragStartRightWidth = nil
                        }

                        right
                            .frame(width: layout.right, height: geo.size.height)
                            .clipped()
                    }
                    .transition(.move(edge: .trailing))
                    .zIndex(1)
                }
            }
            .frame(width: totalWidth, height: geo.size.height, alignment: .leading)
        }
        .onChange(of: proportionRequest) { _, req in
            guard let req, req.id != lastProportionID else { return }
            lastProportionID = req.id
            withAnimation(PZMotion.smooth) {
                rightFraction = min(max(req.rightFraction, 0.18), 0.78)
            }
        }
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

        // If window is unusually narrow, gracefully shrink left first so center stays usable
        if l + r + minCenterWidth > usable {
            let overflow = (l + r + minCenterWidth) - usable
            if showLeft && l > minLeftWidth {
                let take = min(l - minLeftWidth, overflow)
                l -= take
            }
            let remainingOverflow = (l + r + minCenterWidth) - usable
            if remainingOverflow > 0 && showRight {
                r = max(200, r - remainingOverflow)
            }
        }

        let c = max(1, usable - l - r)
        return (l, c, r)
    }
}

private struct SplitDividerHandle: View {
    let onDrag: (CGFloat) -> Void
    let onEnd: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Rectangle()
            .fill(isHovering ? Color.accentColor.opacity(0.6) : Color(nsColor: .separatorColor))
            .frame(width: 1)
            .animation(PZMotion.hover, value: isHovering)
            .padding(.horizontal, 0)
            .overlay(
                Color.clear
                    .frame(width: 7)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        if hovering && !isHovering {
                            isHovering = true
                            NSCursor.resizeLeftRight.push()
                        } else if !hovering && isHovering {
                            isHovering = false
                            NSCursor.pop()
                        }
                    }
                    .onDisappear {
                        if isHovering {
                            isHovering = false
                            NSCursor.pop()
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                onDrag(value.translation.width)
                            }
                            .onEnded { _ in
                                onEnd()
                            }
                    )
            )
            .zIndex(5)
    }
}
