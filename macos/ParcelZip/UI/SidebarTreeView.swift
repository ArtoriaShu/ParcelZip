import SwiftUI

public struct SidebarTreeView: View {
    @ObservedObject public var viewModel: ArchiveDocumentViewModel

    public init(viewModel: ArchiveDocumentViewModel) {
        self.viewModel = viewModel
    }

    @Namespace private var selectionNamespace
    /// Collapsed folders by path. Everything starts expanded, matching the
    /// previous behavior; reset whenever a different tree is loaded.
    @State private var collapsedPaths: Set<String> = []
    @State private var cachedRows: [SidebarRow] = []
    @State private var cachedRootID: ObjectIdentifier?

    public var body: some View {
        VStack(spacing: 0) {
            if viewModel.isInsideNestedArchive {
                VStack(spacing: 0) {
                    nestedQuickBackHeader
                    Divider()
                }
                .transition(PZMotion.bannerTransition)
            }

            if let root = viewModel.rootDirectoryNode {
                ScrollView {
                    // Flattened so LazyVStack only builds rows that are on screen,
                    // even for archives with thousands of folders.
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(cachedRows) { row in
                            DirectoryRowView(
                                node: row.node,
                                depth: row.depth,
                                isRoot: row.depth == 0,
                                isExpanded: !collapsedPaths.contains(row.node.fullPath),
                                isSelected: viewModel.selectedDirectoryPath == row.node.fullPath,
                                selectionNamespace: selectionNamespace,
                                onToggle: { toggleExpansion(of: row.node.fullPath) },
                                onSelect: { viewModel.navigateToDirectory(row.node.fullPath) }
                            )
                            .transition(PZMotion.reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 6)
                    .animation(PZMotion.snappy, value: viewModel.selectedDirectoryPath)
                }
                .onAppear {
                    rebuildRowsIfNeeded(root: root, force: true)
                }
                .onChange(of: ObjectIdentifier(root)) { _, _ in
                    collapsedPaths.removeAll()
                    rebuildRowsIfNeeded(root: root, force: true)
                }
                .onChange(of: collapsedPaths) { _, _ in
                    rebuildRowsIfNeeded(root: root, force: true)
                }
            } else {
                Spacer()
            }

            Divider()
            archiveSummaryFooter
        }
        .background(.ultraThinMaterial)
        .animation(PZMotion.smooth, value: viewModel.isInsideNestedArchive)
    }

    private func rebuildRowsIfNeeded(root: ArchiveDirectoryNode, force: Bool) {
        let rootID = ObjectIdentifier(root)
        if !force && cachedRootID == rootID { return }
        cachedRootID = rootID
        cachedRows = visibleRows(from: root)
    }

    private func visibleRows(from root: ArchiveDirectoryNode) -> [SidebarRow] {
        var rows: [SidebarRow] = []
        func walk(_ node: ArchiveDirectoryNode, depth: Int) {
            rows.append(SidebarRow(node: node, depth: depth))
            guard !collapsedPaths.contains(node.fullPath) else { return }
            for child in node.children {
                walk(child, depth: depth + 1)
            }
        }
        walk(root, depth: 0)
        return rows
    }

    private func toggleExpansion(of path: String) {
        withAnimation(PZMotion.smooth) {
            if collapsedPaths.contains(path) {
                collapsedPaths.remove(path)
            } else {
                collapsedPaths.insert(path)
            }
        }
    }

    private var nestedQuickBackHeader: some View {
        HStack(spacing: 6) {
            Button {
                viewModel.navigateToNestedFrame(at: viewModel.nestedStack.count - 2)
            } label: {
                Label(L10n.f("返回第 %d 层", viewModel.nestedStack.count - 1), systemImage: "chevron.left")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Spacer()

            PZBadge(text: L10n.f("第 %d 层", viewModel.nestedStack.count), tint: .orange, systemImage: "square.stack.3d.down.right.fill")
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.05))
    }

    private var archiveSummaryFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let meta = viewModel.metadata {
                HStack(spacing: 5) {
                    PZBadge(text: meta.archiveType.uppercased())
                    if meta.isZip64 {
                        PZBadge(text: "ZIP64", tint: .secondary)
                    }
                    if viewModel.isInsideNestedArchive {
                        PZBadge(text: L10n.s("嵌套只读"), tint: .orange, systemImage: "lock.fill")
                    } else if meta.isEditable {
                        PZBadge(text: L10n.s("可编辑"), tint: .green, systemImage: "pencil")
                    }
                    Spacer()
                }
                Text(L10n.f("包体积：%@", formatByteCount(meta.physicalSize)))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct SidebarRow: Identifiable {
    let node: ArchiveDirectoryNode
    let depth: Int
    var id: String { node.fullPath }
}

private struct DirectoryRowView: View {
    let node: ArchiveDirectoryNode
    let depth: Int
    let isRoot: Bool
    let isExpanded: Bool
    let isSelected: Bool
    let selectionNamespace: Namespace.ID
    let onToggle: () -> Void
    let onSelect: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        HStack(spacing: 5) {
            if !node.children.isEmpty {
                Button(action: onToggle) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(isHovering ? .primary : .secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(node.name)
                .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            } else {
                Spacer().frame(width: 14)
            }

            HStack(spacing: 5) {
                Image(systemName: isRoot ? "archivebox.fill" : (isSelected ? "folder.fill" : "folder"))
                    .font(.system(size: 13))
                    .foregroundStyle(isRoot ? Color.accentColor : Color.blue.opacity(0.85))
                    .contentTransition(PZMotion.reduceMotion ? .identity : .symbolEffect(.replace))

                Text(node.name)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.primary.opacity(0.9)))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)

                Text("\(node.totalFileCount)")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        (isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06)),
                        in: Capsule()
                    )
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onSelect)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        }
        .padding(.leading, CGFloat(min(depth, 7) * 14))
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.accentColor.opacity(0.17))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.22), lineWidth: 0.5)
                    )
                    .matchedGeometryEffect(id: "sidebar-selection", in: selectionNamespace)
            } else if isHovering {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            }
        }
        .onHover { hovering in
            withAnimation(PZMotion.hover) { isHovering = hovering }
        }
        .accessibilityElement(children: .contain)
    }
}
