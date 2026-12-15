// @preconcurrency: NSFilePromiseProviderDelegate's completion handler is @Sendable only in newer SDKs.
@preconcurrency import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct ArchiveFileListView: NSViewRepresentable {
    @ObservedObject public var viewModel: ArchiveDocumentViewModel
    @ObservedObject private var settings = AppSettings.shared
    @AppStorage("showColExt") private var showColExt = true
    @AppStorage("showColSize") private var showColSize = true
    @AppStorage("showColRatio") private var showColRatio = true
    @AppStorage("showColModified") private var showColModified = true

    public init(viewModel: ArchiveDocumentViewModel) {
        self.viewModel = viewModel
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(viewModel: viewModel)
    }

    public func makeNSView(context: Context) -> NSScrollView {
        let scrollView = AutoFittingTableScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let tableView = ParcelTableView()
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.allowsMultipleSelection = true
        tableView.allowsColumnReordering = false
        tableView.allowsColumnResizing = true
        tableView.allowsColumnSelection = false
        tableView.floatsGroupRows = false
        tableView.rowHeight = 38
        tableView.intercellSpacing = NSSize(width: 22, height: 0)
        tableView.gridStyleMask = []
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.setDraggingSourceOperationMask(.copy, forLocal: false)

        let columns: [(id: String, title: String, width: CGFloat, minWidth: CGFloat, maxWidth: CGFloat, sortKey: ArchiveSortColumn, align: NSTextAlignment)] = [
            ("name", L10n.s("名称"), 260, 150, 1600, .name, .left),
            ("size", L10n.s("原始大小"), 76, 64, 120, .size, .right),
            ("ratio", L10n.s("压缩率"), 64, 62, 96, .ratio, .center),
            ("modified", L10n.s("修改时间"), 72, 66, 120, .modifiedDate, .right)
        ]

        for col in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(col.id))
            column.title = col.title
            column.width = col.width
            column.minWidth = col.minWidth
            column.maxWidth = col.maxWidth
            column.resizingMask = col.id == "name" ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            column.sortDescriptorPrototype = NSSortDescriptor(key: col.sortKey.rawValue, ascending: true)
            column.headerCell.alignment = col.align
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

        let headerMenu = NSMenu()
        headerMenu.delegate = context.coordinator
        tableView.headerView?.menu = headerMenu
        context.coordinator.headerMenu = headerMenu

        context.coordinator.tableView = tableView
        scrollView.documentView = tableView
        return scrollView
    }

    public func updateNSView(_ nsView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.viewModel = viewModel

        let languageChanged = coordinator.lastLanguage != settings.appLanguage
        let extChanged = coordinator.showExtLabel != showColExt
        coordinator.showExtLabel = showColExt

        if let tableView = coordinator.tableView {
            let localizedTitles: [String: String] = [
                "name": L10n.s("名称"),
                "size": L10n.s("原始大小"),
                "ratio": L10n.s("压缩率"),
                "modified": L10n.s("修改时间")
            ]
            let hiddenMap: [String: Bool] = [
                "size": !showColSize,
                "ratio": !showColRatio,
                "modified": !showColModified
            ]
            var columnsChanged = false
            for column in tableView.tableColumns {
                let id = column.identifier.rawValue
                if let newTitle = localizedTitles[id], column.title != newTitle {
                    column.title = newTitle
                }
                if let shouldHide = hiddenMap[id], column.isHidden != shouldHide {
                    column.isHidden = shouldHide
                    columnsChanged = true
                }
            }
            if columnsChanged {
                tableView.sizeToFit()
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
        let layoutRev = viewModel.listLayoutRevision
        if coordinator.entriesRevision != revision || coordinator.listLayoutRevision != layoutRev || languageChanged || extChanged {
            let oldRows = coordinator.listRows
            let presentationKey = ArchivePresentationKey(viewModel)
            let sameData = coordinator.presentationKey == presentationKey && !languageChanged && !extChanged
            coordinator.presentationKey = presentationKey
            coordinator.entriesRevision = revision
            coordinator.listLayoutRevision = layoutRev
            coordinator.entries = viewModel.displayedEntries
            coordinator.rebuildListRows(from: viewModel.listRowItems)
            coordinator.isSyncingSelectionFromSwiftUI = true
            if let tableView = coordinator.tableView {
                // Filtering by type, grouping and collapsing a group keep the surviving rows in order,
                // so those rows stay put (with their thumbnails) while the rest slide in or out.
                if !(sameData && coordinator.animateRowChanges(in: tableView, from: oldRows)) {
                    tableView.reloadData()
                }
            }
            coordinator.isSyncingSelectionFromSwiftUI = false
        }

        if let tableView = coordinator.tableView, !coordinator.isUpdatingSelectionFromTable {
            let desiredRows = IndexSet(viewModel.selectedEntryIDs.compactMap { coordinator.rowIndexByEntryID[$0] })
            if tableView.selectedRowIndexes != desiredRows {
                coordinator.isSyncingSelectionFromSwiftUI = true
                tableView.selectRowIndexes(desiredRows, byExtendingSelection: false)
                // Only a single (keyboard / programmatic) selection follows the scroll position; select-all or a
                // multi-selection must not yank the list back to the first selected row.
                if desiredRows.count == 1, let row = desiredRows.first,
                   !tableView.rows(in: tableView.visibleRect).contains(row) {
                    tableView.scrollRowToVisible(row)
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
        public var listRows: [ArchiveListRowItem] = []
        public var rowIndexByEntryID: [String: Int] = [:]
        var entriesRevision: UUID?
        var listLayoutRevision: UUID?
        var presentationKey: ArchivePresentationKey?
        public weak var tableView: NSTableView?
        weak var headerMenu: NSMenu?
        var showExtLabel = true
        var gridSide: CGFloat = 0
        var gridThumbnails = false
        var gridPassword: String?
        public var isUpdatingSelectionFromTable = false
        public var isSyncingSelectionFromSwiftUI = false
        public var isSyncingSortFromSwiftUI = false
        public var lastLanguage: AppLanguage = AppSettings.shared.appLanguage

        func rebuildListRows(from items: [ArchiveListRowItem]) {
            listRows = items
            var map: [String: Int] = [:]
            map.reserveCapacity(items.count)
            for (idx, item) in items.enumerated() {
                if case .entry(let entry) = item, map[entry.id] == nil {
                    map[entry.id] = idx
                }
            }
            rowIndexByEntryID = map
        }

        /// Applies a filter / group / collapse change as row insertions and removals. Returns false when
        /// the change is not order-preserving (sorting, a different folder) so the caller reloads instead.
        func animateRowChanges(in tableView: NSTableView, from oldRows: [ArchiveListRowItem]) -> Bool {
            guard tableView.window != nil,
                  let diff = ArchiveRowDiff(old: oldRows.map(\.id), new: listRows.map(\.id)) else { return false }
            guard !diff.isEmpty else { return false }
            let reduceMotion = PZMotion.reduceMotion
            NSAnimationContext.runAnimationGroup { context in
                context.duration = reduceMotion ? 0 : 0.22
                context.allowsImplicitAnimation = !reduceMotion
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)
                tableView.beginUpdates()
                let removal: NSTableView.AnimationOptions = reduceMotion ? [] : [.effectFade, .slideUp]
                let insertion: NSTableView.AnimationOptions = reduceMotion ? [] : [.effectFade, .slideDown]
                if !diff.removed.isEmpty { tableView.removeRows(at: diff.removed, withAnimation: removal) }
                if !diff.inserted.isEmpty { tableView.insertRows(at: diff.inserted, withAnimation: insertion) }
                tableView.endUpdates()
            }
            // Group headers that stayed get their new count / collapsed state in place (the chevron turns).
            for (row, item) in listRows.enumerated() {
                guard case .groupHeader(let group, let count, let collapsed) = item, !diff.inserted.contains(row) else { continue }
                if let cell = tableView.rowView(atRow: row, makeIfNecessary: false)?.view(atColumn: 0) as? GroupHeaderTableCellView {
                    cell.configure(group: group, count: count, collapsed: collapsed, animated: !reduceMotion) { [weak viewModel = self.viewModel] in
                        viewModel?.toggleGroupCollapsed(group)
                    }
                }
            }
            return true
        }

        private func entryAtListRow(_ row: Int) -> ArchiveEntry? {
            guard row >= 0 && row < listRows.count else { return nil }
            if case .entry(let entry) = listRows[row] { return entry }
            return nil
        }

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
            viewModel.scrollOffsets[location] = max(0, clip.bounds.minY + clip.contentInsets.top)
        }

        func restoreScroll(_ scroll: NSScrollView) {
            guard restoring, let location else { return }
            let savedOffset = viewModel.scrollOffsets[location]
            DispatchQueue.main.async { [weak self, weak scroll] in
                guard let self, self.location == location, self.restoring, let scroll else { return }
                self.restoring = false
                guard let document = scroll.documentView else { return }
                document.layoutSubtreeIfNeeded()
                let clip = scroll.contentView
                // The top of an NSTableView lies above y = 0 by clip.contentInsets.top (the floating
                // column header height); savedOffset is stored relative to that top edge.
                var rect = clip.bounds
                rect.origin.y = -clip.contentInsets.top + (savedOffset ?? 0)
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
            // Follows the user's region settings (System Settings › General › Language & Region).
            let df = DateFormatter()
            df.dateStyle = .short
            df.timeStyle = .short
            return df
        }()

        private static func shortModifiedText(for date: Date?) -> String {
            guard let date else { return "—" }
            let cal = Calendar.current
            let sameYear = cal.component(.year, from: date) == cal.component(.year, from: Date())
            return monthDayFormatter(template: sameYear ? "MMMd" : "yMd").string(from: date)
        }

        /// One formatter per UI language, so dates follow the app language rather than the system one.
        private static var monthDayFormatters: [String: DateFormatter] = [:]
        private static func monthDayFormatter(template: String) -> DateFormatter {
            let locale = L10n.currentLocale
            let cacheKey = "\(locale.identifier)|\(template)"
            if let cached = monthDayFormatters[cacheKey] { return cached }
            let df = DateFormatter()
            df.locale = locale
            df.setLocalizedDateFormatFromTemplate(template)
            monthDayFormatters[cacheKey] = df
            return df
        }

        public init(viewModel: ArchiveDocumentViewModel) {
            self.viewModel = viewModel
        }

        // MARK: - NSTableViewDataSource

        public func numberOfRows(in tableView: NSTableView) -> Int {
            listRows.count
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
            guard let entry = entryAtListRow(row) else { return nil }
            return promise(for: entry)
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

        public func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
            guard row >= 0 && row < listRows.count else { return false }
            if case .groupHeader = listRows[row] { return true }
            return false
        }

        public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            guard row >= 0 && row < listRows.count else { return false }
            if case .groupHeader = listRows[row] { return false }
            return true
        }

        public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard row >= 0 && row < listRows.count else { return 38 }
            if case .groupHeader = listRows[row] { return 36 }
            return 38
        }

        public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let id = NSUserInterfaceItemIdentifier("ParcelRowView")
            let rv = (tableView.makeView(withIdentifier: id, owner: self) as? ParcelTableRowView) ?? ParcelTableRowView()
            rv.identifier = id
            if row >= 0 && row < listRows.count, case .groupHeader = listRows[row] {
                rv.isCustomGroupRow = true
            } else {
                rv.isCustomGroupRow = false
            }
            return rv
        }

        public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0 && row < listRows.count else { return nil }
            switch listRows[row] {
            case .groupHeader(let group, let count, let collapsed):
                let id = NSUserInterfaceItemIdentifier("GroupHeaderCell")
                let cell = (tableView.makeView(withIdentifier: id, owner: self) as? GroupHeaderTableCellView) ?? GroupHeaderTableCellView(identifier: id)
                cell.configure(group: group, count: count, collapsed: collapsed, animated: false) { [weak viewModel = self.viewModel] in
                    viewModel?.toggleGroupCollapsed(group)
                }
                return cell

            case .entry(let entry):
                guard let colID = tableColumn?.identifier.rawValue else { return nil }
                switch colID {
                case "name":
                    let id = NSUserInterfaceItemIdentifier("NameCell")
                    let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NameTableCellView) ?? NameTableCellView(identifier: id)
                    cell.configure(with: entry, showExt: showExtLabel, viewModel: viewModel)
                    return cell

                case "size":
                    return makeTextCell(tableView: tableView, id: "SizeCell", text: entry.formattedSize, alignment: .right,
                                        color: PZPalette.nsT2, monospacedDigits: true)

                case "ratio":
                    let id = NSUserInterfaceItemIdentifier("RatioCapsuleCell")
                    let cell = (tableView.makeView(withIdentifier: id, owner: self) as? RatioCapsuleTableCellView) ?? RatioCapsuleTableCellView(identifier: id)
                    cell.configure(entry: entry)
                    return cell

                case "modified":
                    let text = Self.shortModifiedText(for: entry.modifiedDate)
                    let cell = makeTextCell(tableView: tableView, id: "DateCell", text: text, alignment: .right,
                                            color: PZPalette.nsT3, monospacedDigits: true)
                    cell.toolTip = entry.modifiedDate.map { Self.dateFormatter.string(from: $0) }
                    return cell

                default:
                    return nil
                }
            }
        }

        private func makeTextCell(
            tableView: NSTableView,
            id: String,
            text: String,
            alignment: NSTextAlignment,
            color: NSColor,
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
                tf.textColor = color
                tf.font = monospacedDigits
                    ? NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
                    : NSFont.systemFont(ofSize: 12.5)
            }
            return cell
        }

        public func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isSyncingSelectionFromSwiftUI, let tableView else { return }
            isUpdatingSelectionFromTable = true
            let selected = Set(tableView.selectedRowIndexes.compactMap { idx -> String? in
                entryAtListRow(idx)?.id
            })
            viewModel.updateSelection(selected)
            isUpdatingSelectionFromTable = false
        }

        // MARK: - User Actions

        @objc public func handleDoubleClick(_ sender: Any?) {
            guard let tableView else { return }
            let row = tableView.clickedRow >= 0 ? tableView.clickedRow : tableView.selectedRow
            if row >= 0 && row < listRows.count, case .groupHeader(let group, _, _) = listRows[row] {
                viewModel.toggleGroupCollapsed(group)
                return
            }
            guard let entry = entryAtListRow(row) else { return }
            viewModel.handleDoubleClick(on: entry)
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
            guard let entry = entryAtListRow(tableView.selectedRow) else { return }
            viewModel.handleDoubleClick(on: entry)
        }

        public func handleDeleteKey() {
            if viewModel.isEditableArchive && !viewModel.selectedEntries.isEmpty {
                viewModel.deleteSelectedEntries()
            }
        }

        public func handleNavigateUp() {
            viewModel.navigateUpDirectoryOrLayer()
        }

        // MARK: - Context Menu (Rows + Header Column Picker)

        public func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            if menu === headerMenu {
                let defs = UserDefaults.standard
                let cols: [(key: String, title: String)] = [
                    ("showColExt", L10n.s("类型")),
                    ("showColSize", L10n.s("原始大小")),
                    ("showColRatio", L10n.s("压缩率")),
                    ("showColModified", L10n.s("修改时间"))
                ]
                for col in cols {
                    let item = NSMenuItem(title: col.title, action: #selector(toggleColumnFromHeaderMenu(_:)), keyEquivalent: "")
                    item.representedObject = col.key
                    item.state = (defs.object(forKey: col.key) as? Bool ?? true) ? .on : .off
                    item.target = self
                    menu.addItem(item)
                }
                return
            }

            if let tableView {
                let clicked = tableView.clickedRow
                guard entryAtListRow(clicked) != nil else { return }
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

        @objc private func toggleColumnFromHeaderMenu(_ sender: NSMenuItem) {
            guard let key = sender.representedObject as? String else { return }
            let defs = UserDefaults.standard
            let cur = (defs.object(forKey: key) as? Bool) ?? true
            defs.set(!cur, forKey: key)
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
        keepTopPinnedToHeader()
    }

    override func tile() {
        super.tile()
        keepTopPinnedToHeader()
    }

    private var lastTopInset: CGFloat = 0

    /// AppKit adds the floating column header to the clip view's top inset only once the list is in a
    /// window, after the first scroll position was set at y = 0, and it doesn't move a list resting at
    /// the top along with it — so the header covered the first row. Keep a list at its top pinned there.
    private func keepTopPinnedToHeader() {
        let clip = contentView
        let inset = clip.contentInsets.top
        guard abs(inset - lastTopInset) > 0.5 else { return }
        let wasAtTop = clip.bounds.minY <= -lastTopInset + 0.5
        lastTopInset = inset
        if wasAtTop {
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: -inset))
            reflectScrolledClipView(clip)
        }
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

private final class ParcelTableRowView: NSTableRowView {
    var isCustomGroupRow = false {
        didSet { needsDisplay = true }
    }

    override var isEmphasized: Bool {
        get { false }
        set {}
    }

    override func drawBackground(in dirtyRect: NSRect) {
        if isCustomGroupRow {
            PZPalette.nsGroup.setFill()
            bounds.fill()
            PZPalette.nsLine.setFill()
            NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
            NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
            return
        }
        super.drawBackground(in: dirtyRect)
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard !isCustomGroupRow, selectionHighlightStyle != .none else { return }
        let isFocused = (window?.firstResponder as? NSView)?.isDescendant(of: superview ?? self) == true
        (isFocused ? PZPalette.nsSelectionFocus : PZPalette.nsSelection).setFill()
        bounds.fill()
        // Crisp 2pt left accent indicator bar
        PZPalette.nsT1.withAlphaComponent(0.85).setFill()
        let bar = NSBezierPath(roundedRect: NSRect(x: 0, y: 7, width: 2, height: max(4, bounds.height - 14)), xRadius: 1, yRadius: 1)
        bar.fill()
    }
}

/// Identity of the data behind the list: when it is unchanged, a new snapshot only re-filters, regroups
/// or collapses rows, which the list and grid animate instead of reloading.
struct ArchivePresentationKey: Hashable {
    let scroll: ArchiveDocumentViewModel.ScrollKey
    let listing: UUID
    let codePage: CodePageOption
    let sortColumn: ArchiveSortColumn
    let sortAscending: Bool
    let query: String

    @MainActor init(_ model: ArchiveDocumentViewModel) {
        scroll = model.scrollKey
        listing = model.archiveListingID
        codePage = model.codePage
        sortColumn = model.sortColumn
        sortAscending = model.sortAscending
        query = model.searchQuery
    }
}

/// Insertions and removals between two id sequences whose shared ids keep their relative order.
struct ArchiveRowDiff {
    let removed: IndexSet
    let inserted: IndexSet
    var isEmpty: Bool { removed.isEmpty && inserted.isEmpty }

    init?(old: [String], new: [String], limit: Int = 1500) {
        let oldSet = Set(old), newSet = Set(new)
        guard oldSet.count == old.count, newSet.count == new.count else { return nil }
        var removed = IndexSet(), inserted = IndexSet()
        var oldCommon: [String] = [], newCommon: [String] = []
        oldCommon.reserveCapacity(old.count)
        newCommon.reserveCapacity(new.count)
        for (i, id) in old.enumerated() { if newSet.contains(id) { oldCommon.append(id) } else { removed.insert(i) } }
        for (i, id) in new.enumerated() { if oldSet.contains(id) { newCommon.append(id) } else { inserted.insert(i) } }
        guard oldCommon == newCommon, removed.count + inserted.count <= limit else { return nil }
        self.removed = removed
        self.inserted = inserted
    }
}

/// Disclosure chevron drawn as a shape layer so collapsing a group turns it instead of swapping glyphs.
final class PZChevronView: NSView {
    private let shape = CAShapeLayer()
    private var collapsed = false
    var isCollapsed: Bool { collapsed }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        shape.fillColor = nil
        shape.lineWidth = 1.4
        shape.lineCap = .round
        shape.lineJoin = .round
        layer?.addSublayer(shape)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.frame = bounds
        let w = bounds.width, h = bounds.height
        let path = CGMutablePath()
        path.move(to: CGPoint(x: w * 0.25, y: h * 0.62))
        path.addLine(to: CGPoint(x: w * 0.5, y: h * 0.36))
        path.addLine(to: CGPoint(x: w * 0.75, y: h * 0.62))
        shape.path = path
        shape.setAffineTransform(CGAffineTransform(rotationAngle: collapsed ? .pi / 2 : 0))
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance { shape.strokeColor = PZPalette.nsT3.cgColor }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        effectiveAppearance.performAsCurrentDrawingAppearance { shape.strokeColor = PZPalette.nsT3.cgColor }
    }

    func setCollapsed(_ value: Bool, animated: Bool) {
        guard value != collapsed || !animated else { return }
        collapsed = value
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.22)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1))
        // Flipped view coordinates: a quarter turn points the chevron right when the group is closed.
        shape.setAffineTransform(CGAffineTransform(rotationAngle: value ? .pi / 2 : 0))
        CATransaction.commit()
    }
}

private final class GroupHeaderTableCellView: NSTableCellView {
    private let caretView = PZChevronView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private var onToggle: (() -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        wantsLayer = true

        caretView.translatesAutoresizingMaskIntoConstraints = false

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.symbolConfiguration = .init(pointSize: 12, weight: .medium)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.textColor = PZPalette.nsT1

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        countLabel.textColor = PZPalette.nsT3

        addSubview(caretView)
        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(countLabel)

        NSLayoutConstraint.activate([
            caretView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            caretView.centerYAnchor.constraint(equalTo: centerYAnchor),
            caretView.widthAnchor.constraint(equalToConstant: 12),
            caretView.heightAnchor.constraint(equalToConstant: 12),

            iconView.leadingAnchor.constraint(equalTo: caretView.trailingAnchor, constant: 6),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 14),
            iconView.heightAnchor.constraint(equalToConstant: 14),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            countLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6),
            countLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(group: ArchiveEntryTypeGroup, count: Int, collapsed: Bool, animated: Bool = false, onToggle: @escaping () -> Void) {
        self.onToggle = onToggle
        caretView.setCollapsed(collapsed, animated: animated)
        iconView.image = NSImage(systemSymbolName: group.symbolName, accessibilityDescription: nil)
        iconView.contentTintColor = tintColor(for: group)
        titleLabel.stringValue = group.localizedTitle
        countLabel.stringValue = "\(count)"
    }

    private func tintColor(for group: ArchiveEntryTypeGroup) -> NSColor {
        switch group {
        case .dir: return PZPalette.nsFolder
        case .image: return .systemGreen
        case .media: return .systemPurple
        case .doc: return .systemBlue
        case .archive: return PZPalette.nsBrand
        case .other: return PZPalette.nsT3
        }
    }

    override func mouseDown(with event: NSEvent) {
        onToggle?()
    }

    // VoiceOver (and keyboard accessibility tools) operate the header as a disclosure button.
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .disclosureTriangle }
    override func accessibilityLabel() -> String? { "\(titleLabel.stringValue) \(countLabel.stringValue)" }
    override func accessibilityValue() -> Any? { caretView.isCollapsed ? 0 : 1 }
    override func accessibilityPerformPress() -> Bool {
        onToggle?()
        return true
    }
}

/// Style C uniform 62pt capsule `[○ 99%]` centered in the Ratio column.
private final class RatioCapsuleTableCellView: NSTableCellView {
    private let pill = NSView()
    private let ringView = RatioRingNSView()
    private let valueLabel = NSTextField(labelWithString: "")
    private let dashLabel = NSTextField(labelWithString: "—")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 10.5
        pill.layer?.borderWidth = 0.75

        ringView.translatesAutoresizingMaskIntoConstraints = false

        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        valueLabel.textColor = PZPalette.nsT1

        dashLabel.translatesAutoresizingMaskIntoConstraints = false
        dashLabel.font = NSFont.systemFont(ofSize: 12)
        dashLabel.textColor = PZPalette.nsT3
        dashLabel.alignment = .center

        let stack = NSStackView(views: [ringView, valueLabel])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        pill.addSubview(stack)

        addSubview(pill)
        addSubview(dashLabel)

        NSLayoutConstraint.activate([
            pill.centerXAnchor.constraint(equalTo: centerXAnchor),
            pill.centerYAnchor.constraint(equalTo: centerYAnchor),
            pill.widthAnchor.constraint(greaterThanOrEqualToConstant: 62),
            pill.heightAnchor.constraint(equalToConstant: 21),

            ringView.widthAnchor.constraint(equalToConstant: 11),
            ringView.heightAnchor.constraint(equalToConstant: 11),

            stack.centerXAnchor.constraint(equalTo: pill.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: pill.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: pill.trailingAnchor, constant: -6),

            dashLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            dashLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            pill.layer?.backgroundColor = PZPalette.nsGhost.cgColor
            pill.layer?.borderColor = PZPalette.nsLine.cgColor
        }
    }

    func configure(entry: ArchiveEntry) {
        applyColors()
        guard !entry.isDirectory, let ratio = entry.compressionRatio else {
            pill.isHidden = true
            dashLabel.isHidden = false
            toolTip = nil
            return
        }
        let pct = Int((ratio * 100).rounded())
        pill.isHidden = false
        dashLabel.isHidden = true
        valueLabel.stringValue = "\(pct)%"
        ringView.setProgress(min(max(CGFloat(ratio), 0), 1), highlight: pct <= 60)
        toolTip = L10n.f("压缩后：%@", entry.packedSize.map { formatByteCount($0) } ?? "—")
    }
}

private final class RatioRingNSView: NSView {
    private var progress: CGFloat = 0
    private var highlight = false

    func setProgress(_ value: CGFloat, highlight: Bool) {
        self.progress = value
        self.highlight = highlight
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let radius = min(bounds.width, bounds.height) / 2 - 1.2

        let track = NSBezierPath()
        track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
        track.lineWidth = 1.9
        PZPalette.nsLine2.setStroke()
        track.stroke()

        if progress > 0.005 {
            let arc = NSBezierPath()
            let start: CGFloat = 90
            let end = start - 360 * progress
            arc.appendArc(withCenter: center, radius: radius, startAngle: start, endAngle: end, clockwise: true)
            arc.lineWidth = 1.9
            arc.lineCapStyle = .round
            (highlight ? PZPalette.nsBrand : PZPalette.nsT1).setStroke()
            arc.stroke()
        }
    }
}

private final class NameTableCellView: NSTableCellView {
    private let extLabel = NSTextField(labelWithString: "")
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let nestedBadge = NSTextField(labelWithString: "")
    private var extWidthConstraint: NSLayoutConstraint!
    private var iconLeadingConstraint: NSLayoutConstraint!
    private var nestedWidthConstraint: NSLayoutConstraint!
    private var currentEntryID: String?
    private var currentListingID: UUID?
    private var hasImageThumbBorder = false
    nonisolated(unsafe) private var thumbTask: Task<Void, Never>?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        extLabel.translatesAutoresizingMaskIntoConstraints = false
        extLabel.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
        extLabel.textColor = PZPalette.nsT3
        extLabel.lineBreakMode = .byClipping

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.wantsLayer = true
        iconView.layer?.cornerRadius = 4.5
        iconView.layer?.masksToBounds = true

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = PZPalette.nsT1

        nestedBadge.translatesAutoresizingMaskIntoConstraints = false
        nestedBadge.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        nestedBadge.textColor = PZPalette.nsT2
        nestedBadge.alignment = .center
        nestedBadge.wantsLayer = true
        nestedBadge.layer?.cornerRadius = 4
        nestedBadge.layer?.borderWidth = 0.75
        nestedBadge.isHidden = true

        addSubview(extLabel)
        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(nestedBadge)

        self.imageView = iconView
        self.textField = titleLabel

        extWidthConstraint = extLabel.widthAnchor.constraint(equalToConstant: 32)
        iconLeadingConstraint = iconView.leadingAnchor.constraint(equalTo: extLabel.trailingAnchor, constant: 10)
        nestedWidthConstraint = nestedBadge.widthAnchor.constraint(equalToConstant: 0)

        NSLayoutConstraint.activate([
            extLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            extLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            extWidthConstraint,

            iconLeadingConstraint,
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 22),
            iconView.heightAnchor.constraint(equalToConstant: 22),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: nestedBadge.leadingAnchor, constant: -6),

            nestedBadge.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            nestedBadge.centerYAnchor.constraint(equalTo: centerYAnchor),
            nestedWidthConstraint,
            nestedBadge.heightAnchor.constraint(equalToConstant: 17)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        thumbTask?.cancel()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLayerColors()
    }

    private func applyLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if !nestedBadge.isHidden {
                nestedBadge.layer?.borderColor = PZPalette.nsLine2.cgColor
            }
            if hasImageThumbBorder {
                iconView.layer?.borderColor = PZPalette.nsLine2.cgColor
            }
        }
    }

    override func prepareForReuse() {
        thumbTask?.cancel()
        thumbTask = nil
        currentEntryID = nil
        currentListingID = nil
        hasImageThumbBorder = false
        super.prepareForReuse()
    }

    func configure(with entry: ArchiveEntry, showExt: Bool, viewModel: ArchiveDocumentViewModel) {
        let sameEntry = currentEntryID == entry.id && currentListingID == viewModel.archiveListingID
        currentEntryID = entry.id
        currentListingID = viewModel.archiveListingID

        extLabel.isHidden = !showExt
        extWidthConstraint.constant = showExt ? 32 : 0
        iconLeadingConstraint.constant = showExt ? 10 : 0
        extLabel.stringValue = entry.isDirectory ? "" : String(entry.fileExtension.uppercased().prefix(4))

        titleLabel.stringValue = entry.name
        titleLabel.textColor = PZPalette.nsT1

        let showNested = entry.isKnownArchiveFile
        nestedBadge.isHidden = !showNested
        if showNested {
            let label = L10n.s("归档")
            nestedBadge.stringValue = label
            nestedWidthConstraint.constant = max(32, ceil((label as NSString).size(withAttributes: [.font: nestedBadge.font!]).width) + 10)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                nestedBadge.layer?.borderColor = PZPalette.nsLine2.cgColor
            }
        } else {
            nestedWidthConstraint.constant = 0
        }

        if entry.isDirectory {
            thumbTask?.cancel()
            hasImageThumbBorder = false
            iconView.layer?.borderWidth = 0
            let folderImg = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)
            iconView.contentTintColor = PZPalette.nsFolder
            iconView.image = folderImg
            return
        }

        iconView.contentTintColor = nil
        if !sameEntry {
            thumbTask?.cancel()
            hasImageThumbBorder = false
            iconView.layer?.borderWidth = 0
            iconView.image = ArchiveIconCache.icon(for: entry)
        }

        guard entry.isImageFile, viewModel.canLoadThumbnails, let url = viewModel.archiveURL,
              !entry.isEncrypted || viewModel.sessionPassword != nil else { return }

        let cacheKey = viewModel.archiveListingID.uuidString + ":row:" + entry.id
        if let cachedImg = FilmstripThumbnailCache.shared.cachedImage(for: cacheKey)
            ?? FilmstripThumbnailCache.shared.anySize(listing: viewModel.archiveListingID, entryID: entry.id) {
            iconView.image = cachedImg
            hasImageThumbBorder = true
            effectiveAppearance.performAsCurrentDrawingAppearance {
                iconView.layer?.borderWidth = 0.5
                iconView.layer?.borderColor = PZPalette.nsLine2.cgColor
            }
            return
        }

        let password = viewModel.sessionPassword
        let cp = viewModel.codePage
        let typeHint = viewModel.explicitArchiveType
        let listingID = viewModel.archiveListingID
        thumbTask?.cancel()
        thumbTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(35))
                try await ThumbnailExtractionLimiter.shared.acquire()
            } catch { return }
            defer { Task { await ThumbnailExtractionLimiter.shared.release() } }
            guard let cachedURL = try? await PreviewCacheManager.shared.cachedFileURL(
                for: url, entry: entry, password: password, codePage: cp, explicitType: typeHint
            ), !Task.isCancelled else { return }
            let box = await Task.detached(priority: .utility) {
                DecodedThumbnailBox(image: FilmstripThumbnailCache.decodeThumbnail(at: cachedURL, maxPixelSize: 64))
            }.value
            guard !Task.isCancelled, let img = box.image, let self,
                  self.currentEntryID == entry.id, self.currentListingID == listingID else { return }
            FilmstripThumbnailCache.shared.store(img, for: cacheKey)
            FilmstripThumbnailCache.shared.storeAnySize(img, listing: listingID, entryID: entry.id)
            self.iconView.image = img
            self.hasImageThumbBorder = true
            self.effectiveAppearance.performAsCurrentDrawingAppearance {
                self.iconView.layer?.borderWidth = 0.5
                self.iconView.layer?.borderColor = PZPalette.nsLine2.cgColor
            }
        }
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

