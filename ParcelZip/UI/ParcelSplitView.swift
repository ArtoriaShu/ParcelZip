import AppKit
import SwiftUI

/// Native AppKit NSSplitView wrapper for buttery-smooth 2- or 3-pane resizing
/// with zero SwiftUI HSplitView divider lockups and instant proportion presets.
public struct ParcelThreePaneSplitView<Left: View, Center: View, Right: View>: NSViewRepresentable {
    public let showLeft: Bool
    public let showRight: Bool
    /// Trigger token + desired right-pane fraction (0.25 ... 0.78) when user clicks a proportion preset.
    public let proportionRequest: SplitProportionRequest?
    public let left: Left
    public let center: Center
    public let right: Right

    public init(
        showLeft: Bool,
        showRight: Bool,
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
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeNSView(context: Context) -> NSSplitView {
        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = context.coordinator

        let leftHost = NSHostingView(rootView: left)
        let centerHost = NSHostingView(rootView: center)
        let rightHost = NSHostingView(rootView: right)

        leftHost.translatesAutoresizingMaskIntoConstraints = true
        centerHost.translatesAutoresizingMaskIntoConstraints = true
        rightHost.translatesAutoresizingMaskIntoConstraints = true

        context.coordinator.leftHost = leftHost
        context.coordinator.centerHost = centerHost
        context.coordinator.rightHost = rightHost
        context.coordinator.splitView = split

        split.addArrangedSubview(leftHost)
        split.addArrangedSubview(centerHost)
        split.addArrangedSubview(rightHost)

        split.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        split.setHoldingPriority(.defaultLow - 1, forSubviewAt: 1)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 2)

        context.coordinator.applyVisibility(showLeft: showLeft, showRight: showRight, animated: false)
        DispatchQueue.main.async {
            context.coordinator.applyInitialLayoutIfNeeded(showLeft: showLeft, showRight: showRight)
        }
        return split
    }

    public func updateNSView(_ nsView: NSSplitView, context: Context) {
        let coord = context.coordinator
        coord.leftHost?.rootView = left
        coord.centerHost?.rootView = center
        coord.rightHost?.rootView = right

        if coord.lastShowLeft != showLeft || coord.lastShowRight != showRight {
            coord.applyVisibility(showLeft: showLeft, showRight: showRight, animated: false)
        }

        if let req = proportionRequest, coord.lastProportionID != req.id {
            coord.lastProportionID = req.id
            DispatchQueue.main.async {
                coord.applyRightPaneFraction(req.rightFraction)
            }
        }
    }

    @MainActor
    public final class Coordinator: NSObject, NSSplitViewDelegate {
        weak var splitView: NSSplitView?
        var leftHost: NSHostingView<Left>?
        var centerHost: NSHostingView<Center>?
        var rightHost: NSHostingView<Right>?
        var lastShowLeft: Bool?
        var lastShowRight: Bool?
        var didSetInitialPositions = false
        var lastProportionID: UUID?

        func applyVisibility(showLeft: Bool, showRight: Bool, animated: Bool) {
            lastShowLeft = showLeft
            lastShowRight = showRight
            guard let split = splitView, let leftHost, let rightHost else { return }
            leftHost.isHidden = !showLeft
            rightHost.isHidden = !showRight
            split.adjustSubviews()

            // When re-opening right preview panel, ensure it has a comfortable visible width
            if showRight && split.bounds.width > 500 {
                let targetRight = max(360, min(split.bounds.width * 0.40, split.bounds.width - 360))
                let dividerIdx = 1
                let desiredPos = split.bounds.width - targetRight
                if rightHost.frame.width < 220 {
                    split.setPosition(desiredPos, ofDividerAt: dividerIdx)
                }
            }
            if showLeft && split.bounds.width > 500 && leftHost.frame.width < 150 {
                split.setPosition(215, ofDividerAt: 0)
            }
        }

        func applyInitialLayoutIfNeeded(showLeft: Bool, showRight: Bool) {
            guard !didSetInitialPositions, let split = splitView, split.bounds.width > 400 else { return }
            didSetInitialPositions = true
            let total = split.bounds.width
            if showLeft {
                split.setPosition(min(220, total * 0.22), ofDividerAt: 0)
            }
            if showRight {
                let rightWidth = max(360, total * 0.42)
                split.setPosition(max(showLeft ? 420 : 240, total - rightWidth), ofDividerAt: 1)
            }
        }

        func applyRightPaneFraction(_ fraction: CGFloat) {
            guard let split = splitView, let rightHost, !rightHost.isHidden else { return }
            let total = split.bounds.width
            guard total > 400 else { return }
            let leftWidth = (leftHost?.isHidden == false) ? (leftHost?.frame.width ?? 210) : 0
            let minCenter: CGFloat = 200
            let maxRight = max(240, total - leftWidth - minCenter - 4)
            let desiredRight = min(max(240, total * fraction), maxRight)
            split.setPosition(total - desiredRight, ofDividerAt: 1)
        }

        // MARK: - NSSplitViewDelegate (Smooth unconstrained dragging!)

        public func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
            subview === leftHost || subview === rightHost
        }

        public func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
            if dividerIndex == 0 {
                return 140
            }
            let leftWidth = (leftHost?.isHidden == false) ? (leftHost?.frame.width ?? 0) : 0
            return leftWidth + 200
        }

        public func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
            let total = splitView.bounds.width
            if dividerIndex == 0 {
                return min(380, total * 0.40)
            }
            return max(proposedMaximumPosition - 220, 240)
        }

        public func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool {
            // When resizing the window, keep sidebar stable and scale center + preview proportionally
            return view !== leftHost
        }
    }
}

public struct SplitProportionRequest: Equatable, Sendable {
    public let id = UUID()
    public let rightFraction: CGFloat

    public init(rightFraction: CGFloat) {
        self.rightFraction = rightFraction
    }
}
