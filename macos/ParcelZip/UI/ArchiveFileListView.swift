// @preconcurrency: NSFilePromiseProviderDelegate's completion handler is @Sendable only in newer SDKs.
@preconcurrency import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct ArchiveFileListView: NSViewRepresentable {
    @ObservedObject public var viewModel: ArchiveDocumentViewModel
    @ObservedObject private var settings = AppSettings.shared

    public init(viewModel: ArchiveDocumentViewModel) {
        self.viewModel = viewModel
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(viewModel: viewModel)
    }

    public func makeNSView(context: Context) -> NSScrollView {
        let scrollView = AutoFittingTableScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let tableView = ParcelTableView()
        tableView.style = .inset
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.allowsMultipleSelection = true
        tableView.allowsColumnReordering = false
        tableView.allowsColumnResizing = true
        tableView.allowsColumnSelection = false
        tableView.rowHeight = 28
        tableView.intercellSpacing = NSSize(width: 8, height: 2)
        tableView.gridStyleMask = []
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.setDraggingSourceOperationMask(.copy, forLocal: false)

        let columns: [(id: String, title: String, width: CGFloat, minWidth: CGFloat, maxWidth: CGFloat, sortKey: ArchiveSortColumn)] = [
            ("name", L10n.s("名称"), 240, 140, 1200, .name),
            ("size", L10n.s("原始大小"), 80, 66, 130, .size),
            ("ratio", L10n.s("压缩率"), 64, 56, 110, .ratio),
            ("modified", L10n.s("修改时间"), 128, 112, 170, .modifiedDate),
            ("method", L10n.s("方式"), 96, 76, 180, .method)
        ]

        for col in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(col.id))
            column.title = col.title
            column.width = col.width
            column.minWidth = col.minWidth
            column.maxWidth = col.maxWidth
            column.resizingMask = col.id == "name" ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            column.sortDescriptorPrototype = NSSortDescriptor(key: col.sortKey.rawValue, ascending: true)
            if col.id == "size" || col.id == "ratio" {
                column.headerCell.alignment = .right
            }
            tableView.addTableColumn(column)
        }

        tableView.delegate = context.coordinator
        tableView.dataSource = context.coordinator
        tableView.target = context.coordinator
        tableView.doubleAction = #selector(Coordinator.handleDoubleClick(_:))
        tableView.onSpacebar = { [weak coordinator = context.coordinator] in
            coordinator?.handleSpacebar()
        }
        tableView.onReturnKey = { [weak coordinator = context.coordinator] in
            coordinator?.handleReturnKey()
        }
        tableView.onDeleteKey = { [weak coordinator = context.coordinator] in
            coordinator?.handleDeleteKey()
        }
        tableView.onNavigateUp = { [weak coordinator = context.coordinator] in
            coordinator?.handleNavigateUp()
        }

        let contextMenu = NSMenu()
        contextMenu.delegate = context.coordinator
        tableView.menu = contextMenu

        context.coordinator.tableView = tableView
        scrollView.documentView = tableView
        return scrollView
    }

    public func updateNSView(_ nsView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.viewModel = viewModel

        let languageChanged = coordinator.lastLanguage != settings.appLanguage
        if let tableView = coordinator.tableView {
            let localizedTitles: [String: String] = [
                "name": L10n.s("名称"),
                "size": L10n.s("原始大小"),
                "ratio": L10n.s("压缩率"),
                "modified": L10n.s("修改时间"),
                "method": L10n.s("方式")
            ]
            for column in tableView.tableColumns {
                if let newTitle = localizedTitles[column.identifier.rawValue], column.title != newTitle {
                    column.title = newTitle
                }
            }
            let desiredKey = viewModel.sortColumn.rawValue
            let desiredAsc = viewModel.sortAscending
            let currentFirst = tableView.sortDescriptors.first
            if currentFirst?.key != desiredKey || currentFirst?.ascending != desiredAsc {
                coordinator.isSyncingSortFromSwiftUI = true
                tableView.sortDescriptors = [NSSortDescriptor(key: desiredKey, ascending: desiredAsc)]
                coordinator.isSyncingSortFromSwiftUI = false
            }
            if languageChanged {
                coordinator.lastLanguage = settings.appLanguage
                tableView.headerView?.needsDisplay = true
            }
        }

        coordinator.trackScroll(nsView)
        defer { coordinator.restoreScroll(nsView) }
        let revision = viewModel.displayedEntriesRevision
        if coordinator.entriesRevision != revision || languageChanged {
            coordinator.entriesRevision = revision
            coordinator.entries = viewModel.displayedEntries
            coordinator.isSyncingSelectionFromSwiftUI = true
            coordinator.tableView?.reloadData()
            coordinator.isSyncingSelectionFromSwiftUI = false
        }

        if let tableView = coordinator.tableView, !coordinator.isUpdatingSelectionFromTable {
            let desiredRows = IndexSet(viewModel.selectedEntryIDs.compactMap { viewModel.displayedRow(for: $0) })
            if tableView.selectedRowIndexes != desiredRows {
                coordinator.isSyncingSelectionFromSwiftUI = true
                tableView.selectRowIndexes(desiredRows, byExtendingSelection: false)
                if let first = desiredRows.first {
                    tableView.scrollRowToVisible(first)
                }
                coordinator.isSyncingSelectionFromSwiftUI = false
            }
        }
    }

    // MARK: - Coordinator

    @MainActor
    public final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        public var viewModel: ArchiveDocumentViewModel
        public var entries: [ArchiveEntry] = []
        var entriesRevision: UUID?
        public weak var tableView: NSTableView?
        var gridSide: CGFloat = 0
        var gridThumbnails = false
        var gridPassword: String?
        public var isUpdatingSelectionFromTable = false
        public var isSyncingSelectionFromSwiftUI = false
        public var isSyncingSortFromSwiftUI = false
        public var lastLanguage: AppLanguage = AppSettings.shared.appLanguage

        private var location: ArchiveDocumentViewModel.ScrollKey?
        private var restoring = false
        private var observed = false
        private var currentDragBatchID: UUID?

        func trackScroll(_ scroll: NSScrollView) {
            if !observed {
                observed = true
                scroll.contentView.postsBoundsChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)),
                    name: NSView.boundsDidChangeNotification, object: scroll.contentView)
            }
            let next = viewModel.scrollKey
            if location != next {
                location = next
                restoring = true
            }
        }

        @objc private func scrolled(_ note: Notification) {
            guard !restoring, let location, location == viewModel.scrollKey,
                  let clip = note.object as? NSClipView else { return }
            viewModel.scrollOffsets[location] = max(0, clip.bounds.minY)
        }

        func restoreScroll(_ scroll: NSScrollView) {
            guard restoring, let location else { return }
            let offset = viewModel.scrollOffsets[location] ?? 0
            DispatchQueue.main.async { [weak self, weak scroll] in
                guard let self, self.location == location, self.restoring, let scroll else { return }
                self.restoring = false
                guard let document = scroll.documentView else { return }
                document.layoutSubtreeIfNeeded()
                let clip = scroll.contentView
                var rect = clip.bounds
                rect.origin.y = offset
                clip.scroll(to: clip.constrainBoundsRect(rect).origin)
                scroll.reflectScrolledClipView(clip)
                if let table = document as? NSTableView, table.selectedRow >= 0 {
                    table.scrollRowToVisible(table.selectedRow)
                } else if let grid = document as? NSCollectionView, let first = grid.selectionIndexPaths.min() {
                    grid.scrollToItems(at: [first], scrollPosition: .nearestVerticalEdge)
                }
                if let window = scroll.window, window.firstResponder === window {
                    window.makeFirstResponder(document)
                }
            }
        }

        private static let dateFormatter: DateFormatter = {
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd HH:mm"
            return df
        }()

        public init(viewModel: ArchiveDocumentViewModel) {
            self.viewModel = viewModel
        }

        // MARK: - NSTableViewDataSource

        public func numberOfRows(in tableView: NSTableView) -> Int {
            entries.count
        }

        public func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !isSyncingSortFromSwiftUI,
                  let first = tableView.sortDescriptors.first,
                  let key = first.key,
                  let col = ArchiveSortColumn(rawValue: key) else { return }
            if viewModel.sortColumn != col {
                viewModel.sortColumn = col
            }
            if viewModel.sortAscending != first.ascending {
                viewModel.sortAscending = first.ascending
            }
        }

        /// Native drag-out single-file / folder extraction via NSFilePromiseProvider with batched DragPromiseSnapshot.
        public func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            guard row >= 0 && row < entries.count else { return nil }
            return promise(for: entries[row])
        }

        private func activeDragBatchID() -> UUID {
            if let existing = currentDragBatchID { return existing }
            let id = UUID()
            currentDragBatchID = id
            DispatchQueue.main.async { [weak self] in
                if self?.currentDragBatchID == id {
                    self?.currentDragBatchID = nil
                }
            }
            return id
        }

        func promise(for entry: ArchiveEntry) -> NSPasteboardWriting? {
            let batchID = activeDragBatchID()
            guard let snapshot = viewModel.makeDragSnapshot(for: entry, batchID: batchID) else { return nil }
            return ArchiveDragPromiseController.makeProvider(for: snapshot, viewModel: viewModel)
        }

        // MARK: - NSTableViewDelegate

        public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0 && row < entries.count, let colID = tableColumn?.identifier.rawValue else { return nil }
            let entry = entries[row]

            switch colID {
            case "name":
                let id = NSUserInterfaceItemIdentifier("NameCell")
                let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NameTableCellView) ?? NameTableCellView(identifier: id)
                cell.configure(with: entry)
                return cell

            case "size":
                return makeTextCell(tableView: tableView, id: "SizeCell", text: entry.formattedSize, alignment: .right,
                                    secondary: entry.isDirectory || entry.uncompressedSize == nil, monospacedDigits: true)

            case "ratio":
                // Same rounding as the Windows list; the packed size stays one hover away.
                let text = entry.compressionRatio.map { "\(Int(($0 * 100).rounded()))%" } ?? "—"
                let cell = makeTextCell(tableView: tableView, id: "RatioCell", text: text, alignment: .right, secondary: true, monospacedDigits: true)
                cell.toolTip = entry.isDirectory ? nil : L10n.f("压缩后：%@", entry.packedSize.map { formatByteCount($0) } ?? "—")
                return cell

            case "modified":
                let text = entry.modifiedDate.map { Self.dateFormatter.string(from: $0) } ?? "—"
                return makeTextCell(tableView: tableView, id: "DateCell", text: text, alignment: .left, secondary: true, monospacedDigits: true)

            case "method":
                var parts: [String] = []
                if let method = entry.method, !method.isEmpty {
                    parts.append(method)
                } else if entry.isDirectory {
                    parts.append(L10n.s("文件夹"))
                }
                return makeTextCell(tableView: tableView, id: "MethodCell", text: parts.isEmpty ? "—" : parts.joined(separator: " "), alignment: .left, secondary: true, monospacedDigits: false)

            default:
                return nil
            }
        }

        private func makeTextCell(
            tableView: NSTableView,
            id: String,
            text: String,
            alignment: NSTextAlignment,
            secondary: Bool,
            monospacedDigits: Bool
        ) -> NSTableCellView {
            let identifier = NSUserInterfaceItemIdentifier(id)
            let cell: NSTableCellView
            if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
                cell = reused
            } else {
                cell = NSTableCellView()
                cell.identifier = identifier
                let tf = NSTextField(labelWithString: "")
                tf.translatesAutoresizingMaskIntoConstraints = false
                tf.lineBreakMode = .byTruncatingTail
                cell.addSubview(tf)
                cell.textField = tf
                NSLayoutConstraint.activate([
                    tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                    tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                    tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
                ])
            }
            if let tf = cell.textField {
                tf.stringValue = text
                tf.alignment = alignment
                tf.textColor = secondary ? .secondaryLabelColor : .labelColor
                tf.font = monospacedDigits
                    ? NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
                    : NSFont.systemFont(ofSize: 12)
            }
            return cell
        }

        public func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isSyncingSelectionFromSwiftUI, let tableView else { return }
            isUpdatingSelectionFromTable = true
            let selected = Set(tableView.selectedRowIndexes.compactMap { idx -> String? in
                guard idx >= 0 && idx < entries.count else { return nil }
                return entries[idx].id
            })
            viewModel.updateSelection(selected)
            isUpdatingSelectionFromTable = false
        }

        // MARK: - User Actions

        @objc public func handleDoubleClick(_ sender: Any?) {
            guard let tableView else { return }
            let row = tableView.clickedRow >= 0 ? tableView.clickedRow : tableView.selectedRow
            guard row >= 0 && row < entries.count else { return }
            viewModel.handleDoubleClick(on: entries[row])
        }

        public func handleSpacebar() {
            if AppSettings.shared.useLightboxOnSpacebar {
                viewModel.toggleLightboxForSelected()
            } else {
                Task { await viewModel.toggleQuickLookForSelected() }
            }
        }

        public func handleReturnKey() {
            guard let tableView else { return }
            let row = tableView.selectedRow
            guard row >= 0 && row < entries.count else { return }
            viewModel.handleDoubleClick(on: entries[row])
        }

        public func handleDeleteKey() {
            if viewModel.isEditableArchive && !viewModel.selectedEntries.isEmpty {
                viewModel.deleteSelectedEntries()
            }
        }

        public func handleNavigateUp() {
            viewModel.navigateUpDirectoryOrLayer()
        }

        // MARK: - Context Menu

        public func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            if let tableView {
                let clicked = tableView.clickedRow
                guard clicked >= 0 && clicked < entries.count else { return }
                if !tableView.selectedRowIndexes.contains(clicked) {
                    tableView.selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
                }
            }

            let selected = viewModel.selectedEntries
            guard !selected.isEmpty else { return }

            if selected.count == 1, let item = selected.first {
                if !item.isDirectory && (viewModel.imageScope == 2 || !viewModel.searchQuery.isEmpty) {
                    menu.addItem(withTitle: L10n.s("在原目录中显示"), action: #selector(contextLocate), keyEquivalent: "").target = self
                }
                if item.isDirectory {
                    menu.addItem(withTitle: L10n.s("打开文件夹"), action: #selector(contextOpenItem), keyEquivalent: "").target = self
                } else {
                    if AppSettings.shared.useLightboxOnSpacebar {
                        menu.addItem(withTitle: L10n.s("全窗口预览 (空格)"), action: #selector(contextLightbox), keyEquivalent: "").target = self
                        menu.addItem(withTitle: L10n.s("系统快速查看"), action: #selector(contextQuickLook), keyEquivalent: "").target = self
                    } else {
                        menu.addItem(withTitle: L10n.s("系统快速查看 (空格)"), action: #selector(contextQuickLook), keyEquivalent: "").target = self
                        menu.addItem(withTitle: L10n.s("全窗口预览"), action: #selector(contextLightbox), keyEquivalent: "").target = self
                    }
                    if item.isPotentiallyNestedArchive {
                        menu.addItem(withTitle: L10n.s("打开内层或伪装压缩包"), action: #selector(contextDrillNested), keyEquivalent: "").target = self
                    }
                }
                menu.addItem(.separator())
            }

            menu.addItem(withTitle: L10n.s("提取选中项到…"), action: #selector(contextExtractSelected), keyEquivalent: "").target = self

            if viewModel.isEditableArchive {
                menu.addItem(.separator())
                if selected.count == 1 {
                    menu.addItem(withTitle: L10n.s("重命名…"), action: #selector(contextRename), keyEquivalent: "").target = self
                }
                menu.addItem(withTitle: L10n.s("从压缩包删除"), action: #selector(contextDelete), keyEquivalent: "").target = self
            }
        }

        @objc private func contextLocate() {
            guard let entry = viewModel.primarySelectedEntry else { return }
            viewModel.navigateToDirectory(entry.parentPath)
            viewModel.updateSelection([entry.id])
        }

        @objc private func contextOpenItem() {
            if let entry = viewModel.primarySelectedEntry {
                viewModel.handleDoubleClick(on: entry)
            }
        }

        @objc private func contextLightbox() {
            viewModel.toggleLightboxForSelected()
        }

        @objc private func contextQuickLook() {
            Task { await viewModel.toggleQuickLookForSelected() }
        }

        @objc private func contextDrillNested() {
            if let entry = viewModel.primarySelectedEntry {
                Task { await viewModel.drillIntoNestedArchive(entry) }
            }
        }

        @objc private func contextExtractSelected() {
            viewModel.extractToChosenFolder(selectedOnly: true)
        }

        @objc private func contextRename() {
            viewModel.beginRenameSelectedEntry()
        }

        @objc private func contextDelete() {
            viewModel.deleteSelectedEntries()
        }
    }
}

// MARK: - Auto-Fitting ScrollView, Custom NSTableView & Name Cell

private final class AutoFittingTableScrollView: NSScrollView {
    private var lastFittedContentWidth: CGFloat = 0

    override func layout() {
        super.layout()
        fitColumnsToViewportIfNeeded()
    }

    private func fitColumnsToViewportIfNeeded() {
        guard let tableView = documentView as? NSTableView else { return }
        let width = contentSize.width
        guard width > 100, abs(width - lastFittedContentWidth) > 0.5 else { return }
        lastFittedContentWidth = width
        tableView.sizeToFit()
    }
}

private final class ParcelTableView: NSTableView {
    var onSpacebar: (() -> Void)?
    var onReturnKey: (() -> Void)?
    var onDeleteKey: (() -> Void)?
    var onNavigateUp: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let noActionModifiers = event.modifierFlags.intersection([.command, .option, .control]).isEmpty
        switch event.keyCode {
        case 49 where noActionModifiers: // Spacebar
            onSpacebar?()
        case 36 where noActionModifiers, 76 where noActionModifiers: // Return / Enter
            onReturnKey?()
        case 126: // Up arrow
            if event.modifierFlags.contains(.command) {
                onNavigateUp?()
            } else {
                super.keyDown(with: event)
            }
        case 51, 117: // Delete / Forward Delete
            if event.modifierFlags.contains(.command) {
                onDeleteKey?()
            } else {
                super.keyDown(with: event)
            }
        default:
            super.keyDown(with: event)
        }
    }
}

@MainActor
enum ArchiveIconCache {
    private static var cache: [String: NSImage] = [:]

    static func icon(for entry: ArchiveEntry) -> NSImage {
        let key = entry.isDirectory ? "__folder__" : (entry.fileExtension.isEmpty ? "__data__" : entry.fileExtension)
        if let hit = cache[key] { return hit }
        let image: NSImage
        if entry.isDirectory {
            image = NSWorkspace.shared.icon(for: .folder)
        } else if let ut = UTType(filenameExtension: entry.fileExtension) {
            image = NSWorkspace.shared.icon(for: ut)
        } else {
            image = NSWorkspace.shared.icon(for: .data)
        }
        if cache.count >= 256 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[key] = image
        return image
    }
}

private final class NameTableCellView: NSTableCellView {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let lockBadge = NSImageView()
    private var lockWidthConstraint: NSLayoutConstraint!
    private var titleTrailingConstraint: NSLayoutConstraint!

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateLockBadgeTint() }
    }

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.font = NSFont.systemFont(ofSize: 12.5)

        lockBadge.translatesAutoresizingMaskIntoConstraints = false
        lockBadge.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: L10n.s("已加密"))
        lockBadge.contentTintColor = .systemOrange
        lockBadge.isHidden = true

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(lockBadge)

        self.imageView = iconView
        self.textField = titleLabel

        lockWidthConstraint = lockBadge.widthAnchor.constraint(equalToConstant: 0)
        titleTrailingConstraint = titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: lockBadge.leadingAnchor, constant: 0)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 7),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleTrailingConstraint,

            lockBadge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            lockBadge.centerYAnchor.constraint(equalTo: centerYAnchor),
            lockWidthConstraint,
            lockBadge.heightAnchor.constraint(equalToConstant: 12)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func updateLockBadgeTint() {
        lockBadge.contentTintColor = backgroundStyle == .emphasized ? .white : .systemOrange
    }

    func configure(with entry: ArchiveEntry) {
        titleLabel.stringValue = entry.name
        lockBadge.isHidden = !entry.isEncrypted
        lockWidthConstraint.constant = entry.isEncrypted ? 12 : 0
        titleTrailingConstraint.constant = entry.isEncrypted ? -6 : 0
        updateLockBadgeTint()
        iconView.image = ArchiveIconCache.icon(for: entry)
    }
}

/// Dedicated NSFilePromiseProviderDelegate retained strongly by the provider's userInfo payload
/// (single-direction ownership: provider -> payload -> controller, while provider.delegate is weak)
/// so switching between list, grid, or sidebar views mid-drag never invalidates an in-flight promise.
final class ArchiveDragPromiseController: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    private static let sharedQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.parcelzip.dragPromiseQueue"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInitiated
        return q
    }()

    private final class Payload: @unchecked Sendable {
        let snapshot: DragPromiseSnapshot
        let controller: ArchiveDragPromiseController

        init(snapshot: DragPromiseSnapshot, controller: ArchiveDragPromiseController) {
            self.snapshot = snapshot
            self.controller = controller
        }
    }

    private weak var viewModel: ArchiveDocumentViewModel?

    private init(viewModel: ArchiveDocumentViewModel) {
        self.viewModel = viewModel
    }

    @MainActor
    static func makeProvider(for snapshot: DragPromiseSnapshot, viewModel: ArchiveDocumentViewModel) -> NSFilePromiseProvider {
        let fileType: String
        if snapshot.isArchiveRoot || snapshot.entry.isDirectory {
            fileType = UTType.folder.identifier
        } else if let ut = UTType(filenameExtension: snapshot.entry.fileExtension), !ut.isDynamic {
            fileType = ut.identifier
        } else {
            fileType = UTType.data.identifier
        }
        let controller = ArchiveDragPromiseController(viewModel: viewModel)
        let provider = NSFilePromiseProvider(fileType: fileType, delegate: controller)
        provider.userInfo = Payload(snapshot: snapshot, controller: controller)
        return provider
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        if let payload = filePromiseProvider.userInfo as? Payload {
            return payload.snapshot.suggestedName
        }
        return "ExtractedItem"
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        Self.sharedQueue
    }

    func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        writePromiseTo url: URL,
        completionHandler: @escaping @Sendable ((any Error)?) -> Void
    ) {
        guard let payload = filePromiseProvider.userInfo as? Payload,
              let viewModel = self.viewModel else {
            completionHandler(ArchiveEngineError.cancelled)
            return
        }
        let snapshot = payload.snapshot
        let done = DispatchSemaphore(value: 0)
        Task { @MainActor in
            defer { done.signal() }
            do {
                try await viewModel.fulfillDragPromise(snapshot: snapshot, to: url)
                viewModel.showToast(L10n.f("已拖出提取：%@", snapshot.suggestedName))
                completionHandler(nil)
            } catch ArchiveEngineError.cancelled {
                completionHandler(ArchiveEngineError.cancelled)
            } catch {
                viewModel.showToast(L10n.f("拖出提取失败：%@", error.localizedDescription))
                completionHandler(error)
            }
        }
        done.wait()
    }
}
