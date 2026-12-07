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

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "shippingbox.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.tint)
                Text(progress.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                if progress.fractionCompleted >= 0 {
                    Text("\(Int((progress.fractionCompleted * 100).rounded()))%")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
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

            if progress.fractionCompleted >= 0 {
                ProgressView(value: min(max(progress.fractionCompleted, 0), 1))
                    .progressViewStyle(.linear)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }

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
                }
                if let eta = progress.estimatedRemainingSeconds, eta.isFinite, eta >= 1 {
                    Text(L10n.f("剩余 %@", formatETA(eta)))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(width: 420)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.18), radius: 18, x: 0, y: 8)
    }

    private func formatSpeed(_ bytesPerSec: Double) -> String {
        guard bytesPerSec.isFinite && bytesPerSec > 0 else { return "0 B/s" }
        let clamped = Int64(min(bytesPerSec, Double(Int64.max / 2)))
        let str = ByteCountFormatter.string(fromByteCount: clamped, countStyle: .file)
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
