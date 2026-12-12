@preconcurrency import AppKit
import SwiftUI
import UniformTypeIdentifiers

private final class GridCollection: NSCollectionView {
    weak var actions: ArchiveFileListView.Coordinator?

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return nil }
        if !selectionIndexPaths.contains(path) {
            selectionIndexPaths = [path]
            actions?.syncGrid(self)
        }
        return menu
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 49: actions?.handleSpacebar()
        case 36, 76: openSelection()
        case 126 where event.modifierFlags.contains(.command): actions?.handleNavigateUp()
        case 51 where event.modifierFlags.contains(.command): actions?.handleDeleteKey()
        default: super.keyDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) {
            selectionIndexPaths = [path]
            actions?.syncGrid(self)
            openSelection()
        } else { super.mouseDown(with: event) }
    }

    private func openSelection() {
        if let model = actions?.viewModel, let entry = model.primarySelectedEntry {
            model.handleDoubleClick(on: entry)
        }
    }
}

final class ArchiveTile: NSCollectionViewItem {
    static let reuse = NSUserInterfaceItemIdentifier("ParcelArchiveTile")
    var loading: Task<Void, Never>?
    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = 9
        let picture = NSImageView()
        picture.imageScaling = .scaleProportionallyUpOrDown
        let title = NSTextField(wrappingLabelWithString: "")
        title.maximumNumberOfLines = 2
        title.lineBreakMode = .byTruncatingMiddle
        title.font = .systemFont(ofSize: 12)
        title.alignment = .center
        for child in [picture, title] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
            child.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 7).isActive = true
            child.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -7).isActive = true
        }
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: view.topAnchor, constant: 7),
            picture.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -42),
            title.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 5),
            title.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -3)
        ])
        imageView = picture
        textField = title
    }

    override func prepareForReuse() {
        loading?.cancel()
        super.prepareForReuse()
    }

    override var isSelected: Bool { didSet { paintSelection() } }
    private func paintSelection() {
        view.layer?.backgroundColor = isSelected ? NSColor.selectedContentBackgroundColor.cgColor : nil
        textField?.textColor = isSelected ? .white : .labelColor
    }

    func configure(_ entry: ArchiveEntry, model: ArchiveDocumentViewModel, side: CGFloat) {
        loading?.cancel()
        textField?.stringValue = (entry.isEncrypted ? "🔒 " : "") + entry.name
        view.toolTip = entry.normalizedPath + "  " + entry.formattedSize
        view.setAccessibilityLabel(textField?.stringValue)
        let type = entry.isDirectory ? UTType.folder : UTType(filenameExtension: entry.fileExtension) ?? .data
        imageView?.image = NSWorkspace.shared.icon(for: type)
        paintSelection()
        guard !entry.isDirectory, let url = model.archiveURL,
              let bytes = entry.uncompressedSize, bytes <= 50 * 1024 * 1024,
              !entry.isEncrypted || model.sessionPassword != nil else { return }
        let key = model.archiveListingID.uuidString + ":" + entry.id
        if !entry.isEncrypted, let hit = FilmstripThumbnailCache.shared.cachedImage(for: key) {
            imageView?.image = hit
            return
        }
        let password = model.sessionPassword, cp = model.codePage, typeHint = model.explicitArchiveType
        loading = Task { [weak self] in
            // Let scroll bursts settle. Never ask for passwords during automatic loads.
            do {
                try await Task.sleep(for: .milliseconds(65))
                try await ThumbnailExtractionLimiter.shared.acquire()
            } catch { return }
            defer { Task { await ThumbnailExtractionLimiter.shared.release() } }
            guard !Task.isCancelled, let cached = try? await PreviewCacheManager.shared.cachedFileURL(
                for: url, entry: entry, password: password, codePage: cp, explicitType: typeHint
            ), !Task.isCancelled else { return }
            let image: NSImage?
            if entry.isImageFile {
                let result = await Task.detached(priority: .utility) {
                    DecodedThumbnailBox(image: FilmstripThumbnailCache.decodeThumbnail(at: cached, maxPixelSize: 512))
                }.value
                image = result.image
            } else if entry.isTextLikeFile {
                let snapshot = await Task.detached(priority: .utility) { () -> TextThumbnailSnapshot? in
                    let read = PreviewInspectorView.readTextPreview(at: cached, maxBytes: 4096, preferredCodePage: cp)
                    guard !read.isBinary, let text = read.text else { return nil }
                    return CodeHighlighter.thumbnails?.thumbnailSnapshot(text: text, fileName: entry.name, side: Double(side))
                }.value
                image = snapshot.flatMap { FilmstripTextSnapshotRenderer.image(for: $0, side: side, scale: 2) }
            } else {
                image = await FilmstripThumbnailCache.systemThumbnail(at: cached, maxPixelSize: 512).image
            }
            guard !Task.isCancelled, let image, let self else { return }
            if !entry.isEncrypted && !entry.isTextLikeFile { FilmstripThumbnailCache.shared.store(image, for: key) }
            self.imageView?.image = image
        }
    }
}

struct ArchiveGrid: NSViewRepresentable {
    @ObservedObject var viewModel: ArchiveDocumentViewModel
    let side: CGFloat
    func makeCoordinator() -> ArchiveFileListView.Coordinator { .init(viewModel: viewModel) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let grid = GridCollection(frame: scroll.bounds)
        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 4
        layout.minimumLineSpacing = 5
        layout.sectionInset = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        grid.collectionViewLayout = layout
        grid.autoresizingMask = [.width]
        grid.backgroundColors = [.clear]
        grid.register(ArchiveTile.self, forItemWithIdentifier: ArchiveTile.reuse)
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.setDraggingSourceOperationMask(.copy, forLocal: false)
        grid.dataSource = context.coordinator
        grid.delegate = context.coordinator
        grid.actions = context.coordinator
        grid.menu = NSMenu()
        grid.menu?.delegate = context.coordinator
        scroll.documentView = grid
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let grid = scroll.documentView as? GridCollection,
              let layout = grid.collectionViewLayout as? NSCollectionViewFlowLayout else { return }
        let c = context.coordinator
        c.isSyncingSelectionFromSwiftUI = true
        defer { c.isSyncingSelectionFromSwiftUI = false }
        let resized = c.gridSide != side
        if resized {
            c.gridSide = side
            layout.itemSize = NSSize(width: side + 14, height: side + 49)
        }
        if c.entriesRevision != viewModel.displayedEntriesRevision || c.gridPassword != viewModel.sessionPassword {
            c.gridPassword = viewModel.sessionPassword
            c.entries = viewModel.displayedEntries
            c.entriesRevision = viewModel.displayedEntriesRevision
            grid.reloadData()
        }
        let selection = Set(viewModel.selectedEntryIDs.compactMap { id in
            viewModel.displayedRow(for: id).map { IndexPath(item: $0, section: 0) }
        })
        if grid.selectionIndexPaths != selection || resized {
            grid.selectionIndexPaths = selection
            if let first = selection.min() { grid.scrollToItems(at: [first], scrollPosition: .nearestVerticalEdge) }
        }
    }
}

extension ArchiveFileListView.Coordinator: NSCollectionViewDelegate, NSCollectionViewDataSource {
    public func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { entries.count }
    public func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let tile = collectionView.makeItem(withIdentifier: ArchiveTile.reuse, for: path) as! ArchiveTile
        tile.configure(entries[path.item], model: viewModel, side: gridSide)
        return tile
    }
    public func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt path: IndexPath) {
        (item as? ArchiveTile)?.loading?.cancel()
    }
    public func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) { syncGrid(collectionView) }
    public func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt paths: Set<IndexPath>) { syncGrid(collectionView) }
    func syncGrid(_ grid: NSCollectionView) {
        guard !isSyncingSelectionFromSwiftUI else { return }
        viewModel.updateSelection(Set(grid.selectionIndexPaths.compactMap { entries.indices.contains($0.item) ? entries[$0.item].id : nil }))
    }
    public func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt path: IndexPath) -> NSPasteboardWriting? {
        guard entries.indices.contains(path.item) else { return nil }
        return promise(for: entries[path.item])
    }
}
