import SwiftUI

public struct SidebarTreeView: View {
    @ObservedObject public var viewModel: ArchiveDocumentViewModel

    public init(viewModel: ArchiveDocumentViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            if viewModel.nestedStack.count > 1 {
                nestedBreadcrumbHeader
                Divider()
            }

            if let root = viewModel.rootDirectoryNode {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        DirectoryRowView(
                            node: root,
                            depth: 0,
                            isRoot: true,
                            selectedPath: viewModel.selectedDirectoryPath,
                            onSelect: { path in
                                viewModel.navigateToDirectory(path)
                            }
                        )
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 6)
                }
            } else {
                Spacer()
            }

            Divider()
            archiveSummaryFooter
        }
        .background(.ultraThinMaterial)
    }

    private var nestedBreadcrumbHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "square.stack.3d.down.right.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("嵌套压缩包层级")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(viewModel.nestedStack.enumerated()), id: \.element.id) { idx, frame in
                        if idx > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        Button {
                            viewModel.navigateToNestedFrame(at: idx)
                        } label: {
                            Text(frame.displayName)
                                .font(.system(size: 11, weight: idx == viewModel.nestedStack.count - 1 ? .semibold : .regular))
                                .lineLimit(1)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    idx == viewModel.nestedStack.count - 1
                                        ? Color.accentColor.opacity(0.16)
                                        : Color.primary.opacity(0.06),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(idx == viewModel.nestedStack.count - 1)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.06))
    }

    private var archiveSummaryFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let meta = viewModel.metadata {
                HStack(spacing: 6) {
                    Text(meta.archiveType.uppercased())
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                    if meta.isZip64 {
                        Text("ZIP64")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.15), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                    if meta.isEditable {
                        Text("可编辑")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.green)
                    }
                    Spacer()
                }
                Text("包体积：\(ByteCountFormatter.string(fromByteCount: Int64(meta.physicalSize), countStyle: .file))")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct DirectoryRowView: View {
    let node: ArchiveDirectoryNode
    let depth: Int
    let isRoot: Bool
    let selectedPath: String
    let onSelect: (String) -> Void

    @State private var isExpanded: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                if !node.children.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            isExpanded.toggle()
                        }
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(.plain)
                } else {
                    Spacer().frame(width: 14)
                }

                Image(systemName: isRoot ? "archivebox.fill" : (selectedPath == node.fullPath ? "folder.fill" : "folder"))
                    .font(.system(size: 13))
                    .foregroundStyle(isRoot ? Color.accentColor : Color.blue.opacity(0.85))

                Text(node.name)
                    .font(.system(size: 12.5, weight: selectedPath == node.fullPath ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)

                Text("\(node.totalFileCount)")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.06), in: Capsule())
            }
            .padding(.leading, CGFloat(depth * 14))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .background(
                selectedPath == node.fullPath
                    ? Color.accentColor.opacity(0.18)
                    : Color.clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .onTapGesture {
                onSelect(node.fullPath)
            }

            if isExpanded && !node.children.isEmpty {
                ForEach(node.children) { child in
                    DirectoryRowView(
                        node: child,
                        depth: depth + 1,
                        isRoot: false,
                        selectedPath: selectedPath,
                        onSelect: onSelect
                    )
                }
            }
        }
    }
}
