import AppKit
import SwiftUI

public struct BatchResultsSheet: View {
    public let title: String
    public let results: [BatchItemResult]
    public let onRetry: (BatchItemResult) -> Void
    public let onClose: () -> Void

    public init(
        title: String,
        results: [BatchItemResult],
        onRetry: @escaping (BatchItemResult) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.title = title
        self.results = results
        self.onRetry = onRetry
        self.onClose = onClose
    }

    private var succeededCount: Int { results.filter(\.succeeded).count }
    private var skippedCount: Int { results.filter(\.skipped).count }
    private var failedCount: Int { results.filter { !$0.succeeded && !$0.skipped }.count }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: failedCount == 0 ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(failedCount == 0 ? .green : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15, weight: .bold))
                    Text(L10n.f("成功 %d 项 · 跳过 %d 项 · 失败 %d 项", succeededCount, skippedCount, failedCount))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(results, id: \.id) { (item: BatchItemResult) in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: iconName(for: item))
                                .font(.system(size: 15))
                                .foregroundStyle(iconColor(for: item))
                                .padding(.top, 2)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.archiveURL.lastPathComponent)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(item.errorMessage ?? item.summary)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(item.succeeded ? Color.secondary : (item.skipped ? Color.orange : Color.red))
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            Spacer(minLength: 8)

                            if let out = item.outputURL, item.succeeded {
                                Button(L10n.s("定位")) {
                                    NSWorkspace.shared.activateFileViewerSelecting([out])
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            } else if !item.succeeded {
                                Button(L10n.s("重试")) {
                                    onRetry(item)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(10)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                }
                .padding(16)
            }

            Divider()

            HStack {
                let revealable = results.compactMap { $0.succeeded ? $0.outputURL : nil }
                if !revealable.isEmpty {
                    Button(L10n.s("在访达中显示全部结果")) {
                        NSWorkspace.shared.activateFileViewerSelecting(revealable)
                    }
                }
                Spacer()
                Button(L10n.s("完成"), action: onClose)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 520, height: 420)
        .onExitCommand(perform: onClose)
    }

    private func iconName(for item: BatchItemResult) -> String {
        if item.succeeded { return "checkmark.circle.fill" }
        if item.skipped { return "forward.circle.fill" }
        return "xmark.circle.fill"
    }

    private func iconColor(for item: BatchItemResult) -> Color {
        if item.succeeded { return .green }
        if item.skipped { return .orange }
        return .red
    }
}
