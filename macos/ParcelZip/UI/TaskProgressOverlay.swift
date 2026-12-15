import SwiftUI

public struct TaskProgressOverlay: View {
    public let progress: ArchiveTaskProgress
    public let showCancel: Bool
    public let onCancel: () -> Void

    public init(progress: ArchiveTaskProgress, showCancel: Bool = true, onCancel: @escaping () -> Void) {
        self.progress = progress
        self.showCancel = showCancel
        self.onCancel = onCancel
    }

    private var clampedFraction: Double {
        min(max(progress.fractionCompleted, 0), 1)
    }

    private var isDeterminate: Bool { progress.fractionCompleted >= 0 }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.accentColor.gradient.opacity(0.16))
                        .frame(width: 30, height: 30)
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.tint)
                        .symbolEffect(.pulse, options: .repeating, isActive: !PZMotion.reduceMotion)
                }
                Text(progress.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if isDeterminate {
                    Text("\(Int((clampedFraction * 100).rounded()))%")
                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.tint)
                        .contentTransition(.numericText(value: clampedFraction))
                        .animation(PZMotion.snappy, value: Int((clampedFraction * 100).rounded()))
                }
                if showCancel {
                    Button(role: .cancel, action: onCancel) {
                        Text(L10n.s("取消"))
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            PZProgressBar(fraction: isDeterminate ? clampedFraction : nil, label: progress.title)

            HStack(spacing: 12) {
                Text(progress.currentItem.isEmpty ? L10n.s("正在处理数据…") : progress.currentItem)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if let speed = progress.bytesPerSecond, speed.isFinite, speed > 0 {
                    Text(formatSpeed(speed))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
                if let eta = progress.estimatedRemainingSeconds, eta.isFinite, eta >= 1 {
                    Text(L10n.f("剩余 %@", formatETA(eta)))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
        .padding(14)
        .frame(maxWidth: 420)
        .pzFloatingSurface(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func formatSpeed(_ bytesPerSec: Double) -> String {
        guard bytesPerSec.isFinite && bytesPerSec > 0 else { return "0 B/s" }
        let clamped = Int64(min(bytesPerSec, Double(Int64.max / 2)))
        let str = formatByteCount(UInt64(clamped))
        return "\(str)/s"
    }

    private func formatETA(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite && seconds >= 0 else { return L10n.f("%d 秒", 0) }
        let s = Int(min(seconds.rounded(), 3600 * 999))
        if s < 60 { return L10n.f("%d 秒", s) }
        let m = s / 60
        let rem = s % 60
        if m < 60 { return L10n.f("%d 分 %d 秒", m, rem) }
        let h = m / 60
        return L10n.f("%d 小时 %d 分", h, m % 60)
    }
}

/// Slim capsule progress bar with a gradient fill, a travelling sheen while
/// work is running, and a sweeping segment when progress is indeterminate.
struct PZProgressBar: View {
    /// `nil` renders the indeterminate sweep.
    let fraction: Double?
    var height: CGFloat = 6
    var label: String = ""

    @State private var sweep = false

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))

                if let fraction {
                    Capsule()
                        .fill(fillGradient)
                        .frame(width: max(height, width * fraction))
                        .overlay(sheen(width: width * fraction))
                        .clipShape(Capsule())
                        .animation(PZMotion.smooth, value: fraction)
                } else if PZMotion.reduceMotion {
                    Capsule()
                        .fill(Color.accentColor.opacity(0.45))
                        .frame(width: width)
                } else {
                    Capsule()
                        .fill(fillGradient)
                        .frame(width: width * 0.32)
                        .offset(x: sweep ? width : -width * 0.32)
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: height)
        .onAppear { startSweepIfNeeded() }
        .onChange(of: fraction == nil) { _, _ in startSweepIfNeeded() }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(fraction.map { "\(Int(($0 * 100).rounded()))%" } ?? "")
    }

    private var fillGradient: LinearGradient {
        LinearGradient(
            colors: [Color.accentColor.opacity(0.75), Color.accentColor],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    @ViewBuilder
    private func sheen(width: CGFloat) -> some View {
        if !PZMotion.reduceMotion, width > 24 {
            ProgressSheen(width: width)
                .allowsHitTesting(false)
        }
    }

    private func startSweepIfNeeded() {
        guard fraction == nil, !PZMotion.reduceMotion else {
            sweep = false
            return
        }
        sweep = false
        DispatchQueue.main.async {
            guard fraction == nil else { return }
            withAnimation(.easeInOut(duration: 1.25).repeatForever(autoreverses: false)) {
                sweep = true
            }
        }
    }
}

/// Highlight that sweeps across the filled part of the bar. Driven by a
/// repeating animation (render-side interpolation), so the progress view's
/// body is not re-evaluated every frame during long extractions.
private struct ProgressSheen: View {
    let width: CGFloat
    @State private var travel = false

    var body: some View {
        LinearGradient(colors: [.clear, .white.opacity(0.4), .clear], startPoint: .leading, endPoint: .trailing)
            .frame(width: 60)
            .offset(x: travel ? width : -60)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onAppear {
                // Reduce motion: no endlessly repeating sweep; the sheen simply stays off-bar.
                guard !PZMotion.reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.1).delay(0.4).repeatForever(autoreverses: false)) {
                    travel = true
                }
            }
    }
}
