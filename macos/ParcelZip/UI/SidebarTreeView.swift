@preconcurrency import AppKit
import SwiftUI
import UniformTypeIdentifiers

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

    @AppStorage("recordRecent") private var recordRecent = true
    @AppStorage("recentArchives") private var recentData = Data()
    @AppStorage("recentArchiveTimes") private var recentTimesData = Data()
    @AppStorage("sidebarRecentFolded") private var recentFolded = false

    private var recentDisplayPaths: [String] {
        guard recordRecent else { return [] }
        let all = (try? JSONDecoder().decode([String].self, from: recentData)) ?? []
        let current = viewModel.isInsideNestedArchive ? nil : viewModel.archiveURL?.path
        let others = current.map { cur in all.filter { $0 != cur } } ?? all
        return Array((others.isEmpty ? all : others).prefix(5))
    }

    private var recentTimesMap: [String: Double] {
        (try? JSONDecoder().decode([String: Double].self, from: recentTimesData)) ?? [:]
    }

    public var body: some View {
        VStack(spacing: 0) {
            if viewModel.isInsideNestedArchive {
                VStack(spacing: 0) {
                    nestedQuickBackHeader
                    Divider().overlay(PZPalette.line)
                }
                .transition(PZMotion.bannerTransition)
            }

            HStack(spacing: 5) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(PZPalette.t3)
                Text(L10n.s("目录"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(PZPalette.t3)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 3)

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
                                isDisguisedRoot: row.depth == 0 && (viewModel.metadata?.polyglotDetection?.isDisguised == true || (viewModel.metadata?.payloadOffset ?? 0) > 0),
                                isExpanded: !collapsedPaths.contains(row.node.fullPath),
                                isSelected: viewModel.selectedDirectoryPath == row.node.fullPath,
                                selectionNamespace: selectionNamespace,
                                onToggle: { toggleExpansion(of: row.node.fullPath) },
                                onSelect: { viewModel.navigateToDirectory(row.node.fullPath) },
                                makeDragProvider: {
                                    guard let snapshot = viewModel.makeDirectoryDragSnapshot(for: row.node) else { return nil }
                                    return ArchiveDragPromiseController.makeProvider(for: snapshot, viewModel: viewModel)
                                }
                            )
                            .transition(PZMotion.reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 8)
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

            // 4B: Bottom-pinned collapsible Recent Archives drawer (trigger fixed at bottom, opens upward)
            let recents = recentDisplayPaths
            if !recents.isEmpty {
                sidebarRecentDrawer(paths: recents)
            }
        }
        .background(Color.clear)
        .animation(PZMotion.smooth, value: viewModel.isInsideNestedArchive)
    }

    private func formatRecentTime(_ timestamp: Double?) -> String {
        guard let ts = timestamp, ts.isFinite else { return "" }
        let date = Date(timeIntervalSince1970: ts)
        let cal = Calendar.current
        let locale = L10n.currentLocale
        if cal.isDateInToday(date) || cal.isDateInYesterday(date) {
            let fmt = RelativeDateTimeFormatter()
            fmt.locale = locale
            fmt.dateTimeStyle = .named
            return fmt.localizedString(from: DateComponents(day: cal.isDateInToday(date) ? 0 : -1))
        }
        let sameYear = cal.component(.year, from: date) == cal.component(.year, from: Date())
        guard sameYear else {
            let comps = cal.dateComponents([.year, .month, .day], from: date)
            return "\(comps.year ?? 0)/\(comps.month ?? 0)/\(comps.day ?? 0)"
        }
        let df = DateFormatter()
        df.locale = locale
        df.setLocalizedDateFormatFromTemplate("MMMd")
        return df.string(from: date)
    }

    private func sidebarRecentDrawer(paths: [String]) -> some View {
        let currentPath = viewModel.isInsideNestedArchive ? nil : viewModel.archiveURL?.path
        let times = recentTimesMap
        return VStack(spacing: 0) {
            Rectangle()
                .fill(PZPalette.line)
                .frame(height: 1)
                .padding(.bottom, 6)

            if !recentFolded {
                VStack(spacing: 1) {
                    ForEach(paths, id: \.self) { path in
                        let name = URL(fileURLWithPath: path).lastPathComponent
                        let isCur = path == currentPath
                        let timeText = formatRecentTime(times[path])
                        SidebarRecentRowButton(
                            name: name,
                            timeText: timeText,
                            isCurrent: isCur,
                            tooltip: path
                        ) {
                            if !isCur {
                                Task { await viewModel.openArchive(url: URL(fileURLWithPath: path)) }
                            }
                        }
                    }
                }
                .padding(.bottom, 4)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            // Trigger fixed at very bottom -> 0pt vertical jump when toggling!
            Button {
                withAnimation(PZMotion.snappy) {
                    recentFolded.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(PZPalette.t3)
                        .rotationEffect(.degrees(recentFolded ? 0 : 180))
                    Text(L10n.s("最近打开"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(PZPalette.t3)
                    Spacer()
                    Text("\(paths.count)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(PZPalette.t3.opacity(0.8))
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .pzHoverHighlight(cornerRadius: 6, activeTint: PZPalette.selection)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.s("最近打开"))
            .accessibilityValue(recentFolded ? "Collapsed" : "Expanded")
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
        .clipped()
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

            PZBadge(text: L10n.f("第 %d 层", viewModel.nestedStack.count), tint: PZPalette.brand, systemImage: "square.stack.3d.down.right.fill")
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(PZPalette.brand.opacity(0.06))
    }
}

private struct SidebarRecentRowButton: View {
    let name: String
    let timeText: String
    let isCurrent: Bool
    let tooltip: String
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                PZBrandLogoView(size: 14)
                Text(name)
                    .font(.system(size: 12.5, weight: isCurrent ? .medium : .regular))
                    .foregroundStyle(isCurrent || isHovering ? PZPalette.t1 : PZPalette.side)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if !timeText.isEmpty {
                    Text(timeText)
                        .font(.system(size: 11))
                        .foregroundStyle(PZPalette.t3)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovering ? PZPalette.hover : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(PZMotion.hover) { isHovering = over } }
        .pzHelp(tooltip)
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
    let isDisguisedRoot: Bool
    let isExpanded: Bool
    let isSelected: Bool
    let selectionNamespace: Namespace.ID
    let onToggle: () -> Void
    let onSelect: () -> Void
    let makeDragProvider: () -> NSFilePromiseProvider?

    @State private var isHovering: Bool = false

    var body: some View {
        HStack(spacing: 5) {
            if !node.children.isEmpty {
                Button(action: onToggle) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(isHovering ? PZPalette.t1 : PZPalette.t3)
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

            HStack(spacing: 6) {
                if isRoot {
                    PZBrandLogoView(size: 14)
                } else {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(PZPalette.folder)
                }

                Text(node.name)
                    .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected || isHovering ? PZPalette.t1 : PZPalette.side)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if isDisguisedRoot {
                    Text(L10n.s("伪装"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(PZPalette.brandText)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(PZPalette.brand.opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .fixedSize()
                }

                Spacer(minLength: 4)

                Text("\(node.totalFileCount)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(PZPalette.t3)
                    .fixedSize()
            }
            .contentShape(Rectangle())
            .overlay {
                SidebarFolderDragOverlay(
                    label: node.name,
                    onSelect: onSelect,
                    makeDragProvider: makeDragProvider
                )
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        }
        .padding(.leading, CGFloat(min(depth, 7) * 14))
        .padding(.horizontal, 8)
        .frame(height: 29)
        .contentShape(Rectangle())
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(PZPalette.selection)
                    .matchedGeometryEffect(id: "sidebar-selection", in: selectionNamespace)
            } else if isHovering {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(PZPalette.hover)
            }
        }
        .onHover { hovering in
            withAnimation(PZMotion.hover) { isHovering = hovering }
        }
        .accessibilityElement(children: .contain)
    }
}

/// Transparent AppKit mouse handler enabling click-to-select and native NSFilePromiseProvider
/// drag-out directly from sidebar directory rows to Desktop / Finder.
private struct SidebarFolderDragOverlay: NSViewRepresentable {
    let label: String
    let onSelect: () -> Void
    let makeDragProvider: () -> NSFilePromiseProvider?

    func makeNSView(context: Context) -> SidebarDragHostView {
        let view = SidebarDragHostView()
        view.label = label
        view.onSelect = onSelect
        view.makeDragProvider = makeDragProvider
        return view
    }

    func updateNSView(_ nsView: SidebarDragHostView, context: Context) {
        nsView.label = label
        nsView.onSelect = onSelect
        nsView.makeDragProvider = makeDragProvider
    }
}

private final class SidebarDragHostView: NSView, NSDraggingSource {
    var label: String = ""
    var onSelect: (() -> Void)?
    var makeDragProvider: (() -> NSFilePromiseProvider?)?

    private var mouseDownEvent: NSEvent?
    private var mouseDownPoint: NSPoint = .zero
    private var didStartDrag = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag else { return }
        let current = convert(event.locationInWindow, from: nil)
        let dist = hypot(current.x - mouseDownPoint.x, current.y - mouseDownPoint.y)
        guard dist >= 4 else { return }

        didStartDrag = true
        guard let provider = makeDragProvider?() else { return }
        let item = NSDraggingItem(pasteboardWriter: provider)
        let preview = Self.makeFolderDragImage(label: label)
        let origin = NSPoint(x: current.x - 16, y: current.y - preview.size.height / 2)
        item.setDraggingFrame(NSRect(origin: origin, size: preview.size), contents: preview)
        beginDraggingSession(with: [item], event: mouseDownEvent ?? event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            mouseDownEvent = nil
            didStartDrag = false
        }
        guard !didStartDrag else { return }
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) {
            onSelect?()
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    private static func makeFolderDragImage(label: String) -> NSImage {
        let icon = NSWorkspace.shared.icon(for: .folder)
        let title = label.count > 26 ? String(label.prefix(25)) + "…" : label
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
            .foregroundColor: NSColor.labelColor
        ]
        let textSize = (title as NSString).size(withAttributes: attrs)
        let width = min(240, max(72, ceil(textSize.width) + 42))
        let height: CGFloat = 28
        return NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            let bgRect = NSRect(x: 0.5, y: 0.5, width: width - 1, height: height - 1)
            let path = NSBezierPath(roundedRect: bgRect, xRadius: 7, yRadius: 7)
            NSColor.windowBackgroundColor.withAlphaComponent(0.92).setFill()
            path.fill()
            NSColor.separatorColor.withAlphaComponent(0.6).setStroke()
            path.lineWidth = 1
            path.stroke()

            icon.draw(in: NSRect(x: 6, y: 4, width: 20, height: 20))
            let textRect = NSRect(x: 31, y: (height - textSize.height) / 2, width: width - 38, height: textSize.height)
            (title as NSString).draw(in: textRect, withAttributes: attrs)
            return true
        }
    }
}
