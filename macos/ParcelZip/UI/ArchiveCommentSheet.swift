import AppKit
import SwiftUI

/// Shows the archive comment (ZIP / RAR) as plain, selectable text, and lets the user edit it for plain ZIP archives.
/// Comments frequently carry advertising links, so nothing is rendered as a clickable link.
struct ArchiveCommentSheet: View {
    let archiveName: String
    let initialComment: String
    let isEditable: Bool
    let onSave: (String) -> Void
    let onClose: () -> Void

    @State private var text: String = ""

    private var byteCount: Int {
        // ZIP comments are stored as UTF-8 with CRLF line endings.
        let lineBreaks = text.reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
        return text.utf8.count + lineBreaks
    }

    private var isTooLong: Bool { byteCount > ArchiveCommentService.maxZipCommentBytes }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 16))
                    .foregroundStyle(Color.accentColor)
                Text(isEditable ? L10n.s("编辑压缩包注释") : L10n.s("压缩包注释"))
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
            }
            Text(archiveName)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            if isEditable {
                TextEditor(text: $text)
                    .font(.system(size: 12.5, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                    )
                    .frame(minHeight: 220, maxHeight: 380)
                HStack {
                    Text(L10n.s("以 UTF-8 编码保存，留空则删除注释。"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(L10n.f("%d / %d 字节", byteCount, ArchiveCommentService.maxZipCommentBytes))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(isTooLong ? .red : .secondary)
                }
            } else {
                ScrollView {
                    Text(text)
                        .font(.system(size: 12.5, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(minHeight: 220, maxHeight: 380)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                )
                Text(L10n.s("注释内容来自压缩包作者，其中的链接不会自动打开，请谨慎访问。"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button(L10n.s("复制注释")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                .buttonStyle(.bordered)
                .disabled(text.isEmpty)
                Spacer()
                if isEditable {
                    Button(L10n.s("取消"), role: .cancel, action: onClose)
                        .keyboardShortcut(.cancelAction)
                    Button(L10n.s("保存")) { onSave(text) }
                        .keyboardShortcut("s", modifiers: .command)
                        .buttonStyle(.borderedProminent)
                        .disabled(isTooLong || text == initialComment)
                } else {
                    Button(L10n.s("完成"), action: onClose)
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear { text = initialComment }
        .onExitCommand(perform: onClose)
    }
}
