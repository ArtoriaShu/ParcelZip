@preconcurrency import AppKit
import SwiftUI
import AVFoundation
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

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = frame.width != newSize.width
        super.setFrameSize(newSize)
        if widthChanged, let first = selectionIndexPaths.min() {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.selectionIndexPaths.contains(first) else { return }
                self.scrollToItems(at: [first], scrollPosition: .nearestVerticalEdge)
            }
        }
    }

    override func keyDown(with event: NSEvent) {
        let noActionModifiers = event.modifierFlags.intersection([.command, .option, .control]).isEmpty
        switch event.keyCode {
        case 49 where noActionModifiers: actions?.handleSpacebar()
        case 36 where noActionModifiers, 76 where noActionModifiers: openSelection()
        case 126 where event.modifierFlags.contains(.command): actions?.handleNavigateUp()
        case 51 where event.modifierFlags.contains(.command), 117 where event.modifierFlags.contains(.command): actions?.handleDeleteKey()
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

private final class SelectionTileView: NSView {
    var isTileSelected = false {
        didSet { needsDisplay = true }
    }
    private var keyObservers: [NSObjectProtocol] = []

    override var wantsUpdateLayer: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for token in keyObservers {
            NotificationCenter.default.removeObserver(token)
        }
        keyObservers.removeAll()
        if let window {
            keyObservers.append(NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.needsDisplay = true }
            })
            keyObservers.append(NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.needsDisplay = true }
            })
        }
        needsDisplay = true
    }

    deinit {
        for token in keyObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    override func updateLayer() {
        guard let layer else { return }
        layer.cornerRadius = 9
        guard isTileSelected else {
            layer.backgroundColor = nil
            return
        }
        let isKey = window?.isKeyWindow ?? true
        let color: NSColor = isKey ? PZPalette.nsSelectionFocus : PZPalette.nsSelection
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = color.cgColor
        }
    }
}

final class ArchiveTile: NSCollectionViewItem {
    static let reuse = NSUserInterfaceItemIdentifier("ParcelArchiveTile")
    private let badge = NSTextField(labelWithString: "")
    private var tileView: SelectionTileView?
    private var currentEntryID: String?
    private var currentListingID: UUID?
    private var currentPixelBucket: Int = 0
    private var hasLoadedThumbnail = false
    var loading: Task<Void, Never>?
    override func loadView() {
        let root = SelectionTileView()
        root.wantsLayer = true
        tileView = root
        view = root
        let picture = NSImageView()
        picture.imageScaling = .scaleProportionallyUpOrDown
        let title = NSTextField(wrappingLabelWithString: "")
        title.maximumNumberOfLines = 2
        title.usesSingleLineMode = false
        title.lineBreakMode = .byWordWrapping
        title.cell?.truncatesLastVisibleLine = true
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
        badge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        badge.textColor = .white
        badge.backgroundColor = NSColor.black.withAlphaComponent(0.74)
        badge.drawsBackground = true
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 4
        badge.layer?.masksToBounds = true
        badge.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(badge)
        badge.trailingAnchor.constraint(equalTo: picture.trailingAnchor, constant: -4).isActive = true
        badge.bottomAnchor.constraint(equalTo: picture.bottomAnchor, constant: -4).isActive = true
        imageView = picture
        textField = title
    }

    override func prepareForReuse() {
        loading?.cancel()
        currentEntryID = nil
        currentListingID = nil
        currentPixelBucket = 0
        hasLoadedThumbnail = false
        super.prepareForReuse()
    }

    override var isSelected: Bool { didSet { paintSelection() } }
    private func paintSelection() {
        tileView?.isTileSelected = isSelected
        textField?.textColor = PZPalette.nsT1
    }

    func configure(_ entry: ArchiveEntry, model: ArchiveDocumentViewModel, side: CGFloat) {
        let sameEntry = currentEntryID == entry.id && currentListingID == model.archiveListingID
        let pixels = min(512, max(128, ((Int(side * (view.window?.backingScaleFactor ?? 2)) + 127) / 128) * 128))
        textField?.stringValue = (entry.isEncrypted ? "🔒 " : "") + entry.name
        view.toolTip = entry.normalizedPath + "  " + entry.formattedSize
        view.setAccessibilityLabel(textField?.stringValue)
        paintSelection()

        if !sameEntry {
            loading?.cancel()
            currentEntryID = entry.id
            currentListingID = model.archiveListingID
            currentPixelBucket = 0
            hasLoadedThumbnail = false
            imageView?.image = ArchiveIconCache.icon(for: entry)
            badge.isHidden = true
        } else if hasLoadedThumbnail && currentPixelBucket == pixels && !entry.isTextLikeFile {
            // Keep rendered thumbnail smoothly during slider resize within the same pixel bucket.
            return
        } else {
            loading?.cancel()
        }

        guard model.canLoadThumbnails, entry.canLoadAutomaticThumbnail, let url = model.archiveURL,
              !entry.isEncrypted || model.sessionPassword != nil else { return }
        currentPixelBucket = pixels
        let listingID = model.archiveListingID
        let key = listingID.uuidString + ":\(pixels):" + entry.id
        if entry.isVideoFile, let dur = FilmstripThumbnailCache.shared.cachedVideoDuration(listing: listingID, entryID: entry.id) {
            badge.stringValue = dur
            badge.isHidden = false
        }
        if entry.isTextLikeFile {
            let snapKey = listingID.uuidString + ":txt:\(Int(side.rounded())):" + entry.id
            if let snap = FilmstripThumbnailCache.shared.cachedSnapshot(for: snapKey),
               let rendered = FilmstripTextSnapshotRenderer.image(for: snap, side: side, scale: view.window?.backingScaleFactor ?? 2) {
                imageView?.image = rendered
                hasLoadedThumbnail = true
                return
            }
        } else if let hit = FilmstripThumbnailCache.shared.cachedImage(for: key) {
            imageView?.image = hit
            hasLoadedThumbnail = true
            return
        } else if let near = FilmstripThumbnailCache.shared.anySize(listing: listingID, entryID: entry.id) {
            // Another size of this picture/video is already decoded: show it now, sharpen when the exact size arrives.
            imageView?.image = near
        }
        let password = model.sessionPassword, cp = model.codePage, typeHint = model.explicitArchiveType
        loading = Task { [weak self] in
            // Let scroll bursts settle. Never ask for passwords during automatic loads.
            do {
                try await Task.sleep(for: .milliseconds(65))
                try await ThumbnailExtractionLimiter.shared.acquire()
            } catch { return }
            defer { Task { await ThumbnailExtractionLimiter.shared.release() } }
            let request = Task {
                try await PreviewCacheManager.shared.cachedFileURL(
                    for: url, entry: entry, password: password, codePage: cp, explicitType: typeHint
                )
            }
            let deadline = Task {
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                request.cancel()
            }
            let cached = await withTaskCancellationHandler {
                try? await request.value
            } onCancel: { request.cancel() }
            deadline.cancel()
            guard !Task.isCancelled, let cached else { return }
            if entry.isVideoFile {
                let asset = AVURLAsset(url: cached)
                if let time = try? await asset.load(.duration), !Task.isCancelled,
                   time.seconds.isFinite, time.seconds >= 0, time.seconds < 1e9 {
                    let seconds = Int(time.seconds.rounded())
                    let durText = String(format: " %d:%02d ", seconds / 60, seconds % 60)
                    FilmstripThumbnailCache.shared.storeVideoDuration(durText, listing: listingID, entryID: entry.id)
                    if let self, self.currentEntryID == entry.id, self.currentListingID == listingID {
                        self.badge.stringValue = durText
                        self.badge.isHidden = false
                    }
                }
            }
            let image: NSImage?
            if entry.isImageFile {
                let result = await Task.detached(priority: .utility) {
                    DecodedThumbnailBox(image: FilmstripThumbnailCache.decodeThumbnail(at: cached, maxPixelSize: pixels))
                }.value
                image = result.image
            } else if entry.isTextLikeFile {
                let snapshot = await Task.detached(priority: .utility) { () -> TextThumbnailSnapshot? in
                    let read = PreviewInspectorView.readTextPreview(at: cached, maxBytes: 4096, preferredCodePage: cp)
                    guard !read.isBinary, let text = read.text else { return nil }
                    return CodeHighlighter.thumbnails?.thumbnailSnapshot(text: text, fileName: entry.name, side: Double(side))
                }.value
                if let snapshot {
                    let snapKey = listingID.uuidString + ":txt:\(Int(side.rounded())):" + entry.id
                    FilmstripThumbnailCache.shared.storeSnapshot(snapshot, for: snapKey)
                }
                image = snapshot.flatMap { FilmstripTextSnapshotRenderer.image(for: $0, side: side, scale: 2) }
            } else {
                image = await FilmstripThumbnailCache.systemThumbnail(at: cached, maxPixelSize: pixels).image
            }
            guard !Task.isCancelled, let image, let self,
                  self.currentEntryID == entry.id, self.currentListingID == listingID else { return }
            if !entry.isTextLikeFile {
                FilmstripThumbnailCache.shared.store(image, for: key)
                FilmstripThumbnailCache.shared.storeAnySize(image, listing: listingID, entryID: entry.id)
            }
            self.imageView?.image = image
            self.hasLoadedThumbnail = true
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
        c.viewModel = viewModel
        c.trackScroll(scroll)
        defer { c.restoreScroll(scroll) }
        c.isSyncingSelectionFromSwiftUI = true
        defer { c.isSyncingSelectionFromSwiftUI = false }
        let previousSide = c.gridSide
        let resized = previousSide != side
        if resized {
            c.gridSide = side
            let newSize = NSSize(width: side + 14, height: side + 49)
            // Preset buttons jump the size: let tiles glide to their new places. Slider drags step
            // a few points at a time and stay direct.
            if previousSide > 0 && abs(previousSide - side) >= 24 && grid.window != nil && !PZMotion.reduceMotion {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.26
                    context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)
                    context.allowsImplicitAnimation = true
                    layout.itemSize = newSize
                    grid.animator().performBatchUpdates(nil)
                }
            } else {
                layout.itemSize = newSize
            }
        }
        if c.entriesRevision != viewModel.displayedEntriesRevision || c.gridPassword != viewModel.sessionPassword ||
            c.gridThumbnails != viewModel.canLoadThumbnails {
            let oldIDs = c.entries.map(\.id)
            let presentationKey = ArchivePresentationKey(viewModel)
            let sameData = c.presentationKey == presentationKey && c.gridPassword == viewModel.sessionPassword &&
                c.gridThumbnails == viewModel.canLoadThumbnails
            c.presentationKey = presentationKey
            c.gridThumbnails = viewModel.canLoadThumbnails
            c.gridPassword = viewModel.sessionPassword
            c.entries = viewModel.displayedEntries
            c.entriesRevision = viewModel.displayedEntriesRevision
            // Type tabs only narrow or widen the same folder: tiles that stay keep their thumbnails and move.
            if sameData, grid.window != nil, let diff = ArchiveRowDiff(old: oldIDs, new: c.entries.map(\.id)), !diff.isEmpty {
                // Reduce motion: apply the same batch update without the animated glide.
                let reduceMotion = PZMotion.reduceMotion
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = reduceMotion ? 0 : 0.24
                    context.allowsImplicitAnimation = !reduceMotion
                    context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)
                    (reduceMotion ? grid : grid.animator()).performBatchUpdates {
                        if !diff.removed.isEmpty {
                            grid.deleteItems(at: Set(diff.removed.map { IndexPath(item: $0, section: 0) }))
                        }
                        if !diff.inserted.isEmpty {
                            grid.insertItems(at: Set(diff.inserted.map { IndexPath(item: $0, section: 0) }))
                        }
                    }
                }
            } else {
                grid.reloadData()
            }
        }
        if resized {
            for tile in grid.visibleItems().compactMap({ $0 as? ArchiveTile }) {
                guard let path = grid.indexPath(for: tile), c.entries.indices.contains(path.item) else { continue }
                tile.configure(c.entries[path.item], model: viewModel, side: side)
            }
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
