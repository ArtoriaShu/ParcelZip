import AVFoundation
import AVKit
import AppKit
import ImageIO
import PDFKit
import SwiftUI
import QuickLookThumbnailing
import UniformTypeIdentifiers

// MARK: - Thumbnail Cache for Filmstrip

extension ArchiveEntry {
    var canLoadAutomaticThumbnail: Bool {
        guard !isDirectory, let size = uncompressedSize, size <= 50 * 1024 * 1024 else { return false }
        if size > 8 * 1024 * 1024, let packedSize, packedSize < size / 1000 { return false }
        return true
    }
}

extension ArchiveDocumentViewModel {
    /// What the filmstrip shows for the current folder: its images, or every file when the user
    /// picked "All files" (Settings → General, or the preview "…" menu).
    var filmstripEntriesInCurrentView: [ArchiveEntry] {
        AppSettings.shared.filmstripContent == .allFiles
            ? nonDirectoryEntriesInCurrentView
            : imageEntriesInCurrentView
    }
}

/// Freshly decoded thumbnail handed from a detached decode task to the main actor (not mutated after creation).
struct DecodedThumbnailBox: @unchecked Sendable {
    let image: NSImage?
}

final class FilmstripThumbnailCache: @unchecked Sendable {
    static let shared = FilmstripThumbnailCache()

    // The list (64 px), filmstrip (140 px) and grid (128–512 px) keep separate sizes of the same
    // pictures; a folder of a few hundred images must fit at all of them so switching views or type
    // tabs never re-extracts thumbnails.
    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 2400
        c.totalCostLimit = 256 * 1024 * 1024
        return c
    }()

    /// Latest thumbnail of each entry at whatever size was decoded, shown at once while the exact size loads.
    private let anySizeCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 1200
        c.totalCostLimit = 96 * 1024 * 1024
        return c
    }()

    func cachedImage(for key: String) -> NSImage? {
        cache.object(forKey: key as NSString)
    }

    func anySize(listing: UUID, entryID: String) -> NSImage? {
        anySizeCache.object(forKey: "\(listing.uuidString)|\(entryID)" as NSString)
    }

    func storeAnySize(_ image: NSImage, listing: UUID, entryID: String) {
        let pixels = image.representations.reduce(0.0) { $0 + Double(max(0, $1.pixelsWide)) * Double(max(0, $1.pixelsHigh)) }
        let bytes = max(pixels, Double(image.size.width * image.size.height)) * 4
        guard bytes.isFinite, bytes <= Double(anySizeCache.totalCostLimit) else { return }
        anySizeCache.setObject(image, forKey: "\(listing.uuidString)|\(entryID)" as NSString, cost: Int(bytes))
    }

    func store(_ image: NSImage, for key: String) {
        // Quick Look can supply Retina bitmaps whose point size understates their cost.
        let pixels = image.representations.reduce(0.0) { total, rep in
            total + Double(max(0, rep.pixelsWide)) * Double(max(0, rep.pixelsHigh))
        }
        let bytes = max(pixels, Double(image.size.width * image.size.height)) * 4
        guard bytes.isFinite, bytes <= Double(cache.totalCostLimit) else { return }
        cache.setObject(image, forKey: key as NSString, cost: Int(bytes))
    }

    private let videoDurations: NSCache<NSString, NSString> = {
        let c = NSCache<NSString, NSString>()
        c.countLimit = 1200
        return c
    }()

    func cachedVideoDuration(listing: UUID, entryID: String) -> String? {
        videoDurations.object(forKey: "\(listing.uuidString)|\(entryID)" as NSString) as String?
    }

    func storeVideoDuration(_ duration: String, listing: UUID, entryID: String) {
        videoDurations.setObject(duration as NSString, forKey: "\(listing.uuidString)|\(entryID)" as NSString)
    }

    func clear() {
        cache.removeAllObjects()
        anySizeCache.removeAllObjects()
        snapshots.removeAllObjects()
        videoDurations.removeAllObjects()
    }

    private final class SnapshotBox {
        let snapshot: TextThumbnailSnapshot
        init(_ snapshot: TextThumbnailSnapshot) { self.snapshot = snapshot }
    }

    /// Text tiles cache their layout (not a bitmap), so they redraw for light / dark.
    private let snapshots: NSCache<NSString, SnapshotBox> = {
        let c = NSCache<NSString, SnapshotBox>()
        c.countLimit = 300
        return c
    }()

    func cachedSnapshot(for key: String) -> TextThumbnailSnapshot? {
        snapshots.object(forKey: key as NSString)?.snapshot
    }

    func storeSnapshot(_ snapshot: TextThumbnailSnapshot, for key: String) {
        snapshots.setObject(SnapshotBox(snapshot), forKey: key as NSString)
    }

    /// Quick Look's thumbnail for any file type (only real previews, not the generic icon).
    nonisolated static func systemThumbnail(at url: URL, maxPixelSize: Int = 140) async -> DecodedThumbnailBox {
        await withCheckedContinuation { continuation in
            let side = CGFloat(maxPixelSize) / 2
            let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side),
                                                       scale: 2, representationTypes: .thumbnail)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                continuation.resume(returning: DecodedThumbnailBox(image: representation?.nsImage))
            }
        }
    }

    nonisolated static func decodeThumbnail(at url: URL, maxPixelSize: Int = 140) -> NSImage? {
        if let special = PreviewImageDecoder.decode(at: url, maxPixelSize: maxPixelSize) {
            return NSImage(cgImage: special.cgImage, size: NSSize(width: special.cgImage.width, height: special.cgImage.height))
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        if let properties = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Int,
           let height = properties[kCGImagePropertyPixelHeight] as? Int,
           width <= 0 || height <= 0 || width > 180_000_000 / max(1, height) { return nil }
        let raw = UTType(filenameExtension: url.pathExtension)?.conforms(to: .rawImage) == true
        let options: [CFString: Any] = [
            raw ? kCGImageSourceCreateThumbnailFromImageIfAbsent : kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) {
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
        return nil
    }
}

// MARK: - Bottom Image Filmstrip Bar (Fixed Native AppKit Layout — Zero Reflow / Zero Flicker)

public struct ImageFilmstripBar: View {
    @ObservedObject public var viewModel: ArchiveDocumentViewModel
    @ObservedObject private var settings = AppSettings.shared
    public let darkAppearance: Bool

    public init(viewModel: ArchiveDocumentViewModel, darkAppearance: Bool = false) {
        self.viewModel = viewModel
        self.darkAppearance = darkAppearance
    }

    public var body: some View {
        NativeFilmstripScrollView(
            images: viewModel.filmstripEntriesInCurrentView,
            selectedID: viewModel.primarySelectedEntry?.id,
            archiveURL: viewModel.canLoadThumbnails ? viewModel.archiveURL : nil,
            listingID: viewModel.archiveListingID,
            password: viewModel.sessionPassword,
            codePage: viewModel.codePage,
            explicitType: viewModel.explicitArchiveType,
            darkAppearance: darkAppearance,
            showsFormatBadges: settings.filmstripContent == .allFiles,
            onSelect: { entryID in
                viewModel.updateSelection([entryID])
            }
        )
        .frame(height: 68)
        .background(darkAppearance ? Color.black.opacity(0.45) : PZPalette.panel)
    }
}

actor ThumbnailExtractionLimiter {
    static let shared = ThumbnailExtractionLimiter(maxConcurrent: 3)
    private let maxConcurrent: Int
    private var running = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    init(maxConcurrent: Int) { self.maxConcurrent = maxConcurrent }

    func acquire() async throws {
        try Task.checkCancellation()
        if running < maxConcurrent {
            running += 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append((id, continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume()
        } else {
            running = max(0, running - 1)
        }
    }
}

private final class HorizontalFilmstripScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        // Allow vertical scroll-wheel mice to scroll the horizontal filmstrip smoothly
        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) && abs(event.scrollingDeltaX) < 0.5 {
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 14
            let visible = contentView.bounds
            let docWidth = documentView?.bounds.width ?? 0
            let maxX = max(0, docWidth - visible.width)
            let nextX = min(max(0, visible.origin.x - delta), maxX)
            if abs(nextX - visible.origin.x) > 0.25 {
                contentView.scroll(to: NSPoint(x: nextX, y: 0))
                reflectScrolledClipView(contentView)
            }
            return
        }
        super.scrollWheel(with: event)
    }
}

private final class FlippedFilmstripDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// Draws a text thumbnail: page background, then the first lines in the preview's monospace font
/// and colours, inside the same insets the Windows WebUI uses (4 pt; the badge row below).
@MainActor
enum FilmstripTextSnapshotRenderer {
    static func image(for snapshot: TextThumbnailSnapshot, side: CGFloat, scale: CGFloat) -> NSImage? {
        let pixels = Int((side * scale).rounded())
        guard pixels > 0, let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: side, height: side)
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        defer { NSGraphicsContext.restoreGraphicsState() }

        NSColor.textBackgroundColor.setFill()
        NSRect(x: 0, y: 0, width: side, height: side).fill()

        let font = NSFont.monospacedSystemFont(ofSize: snapshot.fontSize, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        let lineHeight = (snapshot.fontSize * snapshot.lineHeight).rounded(.toNearestOrEven)
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        paragraph.lineBreakMode = .byClipping
        let text = NSMutableAttributedString(string: snapshot.text, attributes: [
            .font: font, .paragraphStyle: paragraph,
            .foregroundColor: CodePalette.dynamic(light: 0x24292F, dark: 0xE6EDF3),
        ])
        for token in snapshot.tokens where NSMaxRange(token.range) <= text.length {
            var attributes = CodePalette.attributes(for: token.role)
            if attributes[.font] != nil {
                attributes[.font] = token.role == .comment || token.role == .emphasis
                    ? NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
                    : NSFont.monospacedSystemFont(ofSize: snapshot.fontSize, weight: .semibold)
            }
            attributes.removeValue(forKey: .backgroundColor)
            text.addAttributes(attributes, range: token.range)
        }
        // Text box: 4 pt from the top and sides, ending 15 pt above the bottom (badge row).
        let box = NSRect(x: 4, y: 15, width: side - 8, height: side - 19)
        NSBezierPath(rect: box).setClip()
        text.draw(with: box, options: [.usesLineFragmentOrigin])

        let image = NSImage(size: NSSize(width: side, height: side))
        image.addRepresentation(rep)
        return image
    }
}

private final class FilmstripTileNSView: NSView {
    let entryID: String
    private let imageLayer = CALayer()
    private let borderLayer = CALayer()
    private let badgeLabel = NSTextField(labelWithString: "")
    /// "All files" format badge (bottom-left): a frosted pill with the type colour in a dot, same
    /// geometry and colours as the Windows WebUI.
    private let formatBadgeLayer = CALayer()
    private let formatBadgeDot = CALayer()
    private let formatBadgeText = CATextLayer()
    private var formatBadge: FileBadge?
    private var textSnapshot: TextThumbnailSnapshot?
    private var isSelectedState: Bool = false
    private var darkAppearance: Bool = false
    var onClick: (() -> Void)?
    var loadTask: Task<Void, Never>?

    init(frame: NSRect, entry: ArchiveEntry, darkAppearance: Bool) {
        self.entryID = entry.id
        self.darkAppearance = darkAppearance
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.masksToBounds = true

        imageLayer.frame = bounds
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.masksToBounds = true
        imageLayer.cornerRadius = 7
        layer?.addSublayer(imageLayer)

        badgeLabel.stringValue = entry.fileExtension.isEmpty ? "IMG" : String(entry.fileExtension.uppercased().prefix(4))
        badgeLabel.font = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .bold)
        badgeLabel.alignment = .center
        badgeLabel.isBezeled = false
        badgeLabel.drawsBackground = false
        badgeLabel.isEditable = false
        badgeLabel.isSelectable = false
        badgeLabel.frame = NSRect(x: 2, y: (bounds.height - 14) / 2, width: bounds.width - 4, height: 14)
        addSubview(badgeLabel)

        formatBadgeLayer.cornerRadius = 5.5
        formatBadgeLayer.borderWidth = 0.5
        formatBadgeLayer.shadowOffset = CGSize(width: 0, height: -0.5)
        formatBadgeLayer.shadowRadius = 1
        formatBadgeLayer.isHidden = true
        formatBadgeDot.cornerRadius = 2
        formatBadgeText.alignmentMode = .left
        formatBadgeLayer.addSublayer(formatBadgeDot)
        formatBadgeLayer.addSublayer(formatBadgeText)
        layer?.addSublayer(formatBadgeLayer)

        borderLayer.frame = bounds
        borderLayer.cornerRadius = 7
        borderLayer.backgroundColor = NSColor.clear.cgColor
        layer?.addSublayer(borderLayer)

        toolTip = entry.name
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        loadTask?.cancel()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
        layoutFormatBadge()
        if let textSnapshot { setTextSnapshot(textSnapshot) }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layoutFormatBadge()
        if let textSnapshot { setTextSnapshot(textSnapshot) }
    }

    func setFormatBadge(_ badge: FileBadge?) {
        formatBadge = badge
        layoutFormatBadge()
    }

    private static let badgeFont = NSFont.systemFont(ofSize: 6.8, weight: .semibold)

    private func layoutFormatBadge() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let badge = formatBadge else {
            formatBadgeLayer.isHidden = true
            return
        }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let text = NSAttributedString(string: badge.label, attributes: [
            .font: Self.badgeFont,
            .kern: 6.8 * 0.03,
            .foregroundColor: dark ? NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1)
                                   : NSColor(srgbRed: 0.114, green: 0.114, blue: 0.122, alpha: 1),
        ])
        let textSize = text.size()
        // Pill: 11 pt high, 3 pt + 4 pt dot + 2.5 pt gap + label + 4 pt, 3.5 pt from the corner.
        let width = ceil(3 + 4 + 2.5 + textSize.width + 4)
        formatBadgeLayer.frame = NSRect(x: 3.5, y: 3.5, width: width, height: 11)
        formatBadgeLayer.backgroundColor = (dark ? NSColor(srgbRed: 0.157, green: 0.157, blue: 0.165, alpha: 0.86)
                                                 : NSColor.white.withAlphaComponent(0.88)).cgColor
        formatBadgeLayer.borderColor = (dark ? NSColor.white.withAlphaComponent(0.14)
                                             : NSColor.black.withAlphaComponent(0.12)).cgColor
        formatBadgeLayer.shadowColor = NSColor.black.cgColor
        formatBadgeLayer.shadowOpacity = dark ? 0.4 : 0.12
        formatBadgeDot.frame = NSRect(x: 3, y: 3.5, width: 4, height: 4)
        formatBadgeDot.backgroundColor = CodePalette.color(hex: badge.colorHex ?? 0x8E8E93).cgColor
        formatBadgeText.string = text
        formatBadgeText.contentsScale = scale
        // CATextLayer draws from the top of its frame: a frame exactly one line tall centres it.
        let lineHeight = ceil(Self.badgeFont.ascender - Self.badgeFont.descender)
        formatBadgeText.frame = NSRect(x: 3 + 4 + 2.5, y: (11 - lineHeight) / 2, width: ceil(textSize.width) + 1, height: lineHeight)
        formatBadgeLayer.isHidden = false
    }

    /// Text / code: draws the first lines like the preview (colours, monospace) at the tile's size.
    func setTextSnapshot(_ snapshot: TextThumbnailSnapshot) {
        textSnapshot = snapshot
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let side = bounds.width
        var rendered: NSImage?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            rendered = FilmstripTextSnapshotRenderer.image(for: snapshot, side: side, scale: scale)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.frame = bounds
        imageLayer.contentsScale = scale
        imageLayer.contents = rendered?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        badgeLabel.isHidden = true
        CATransaction.commit()
    }

    func setDarkAppearance(_ dark: Bool) {
        guard darkAppearance != dark else { return }
        darkAppearance = dark
        applyAppearance()
    }

    func setSelected(_ selected: Bool) {
        guard isSelectedState != selected else { return }
        isSelectedState = selected
        applyAppearance()
    }

    /// `fitted`: show the whole image inset (file-type icons, document pages) instead of filling the tile.
    func setImage(_ image: NSImage?, fitted: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        textSnapshot = nil
        imageLayer.contentsGravity = fitted ? .resizeAspect : .resizeAspectFill
        // Icons and pages sit above the format badge instead of under it (same as Windows).
        let fittedRect = formatBadge == nil
            ? bounds.insetBy(dx: 5, dy: 5)
            : NSRect(x: 7, y: 14, width: bounds.width - 14, height: bounds.height - 17)
        imageLayer.frame = fitted ? fittedRect : bounds
        if let image {
            let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
            imageLayer.contentsScale = scale
            imageLayer.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil) ?? image
            badgeLabel.isHidden = true
        } else {
            imageLayer.contents = nil
            badgeLabel.isHidden = formatBadge != nil // the corner badge already names the format
        }
        CATransaction.commit()
    }

    private func applyAppearance() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let bg = darkAppearance
            ? NSColor.white.withAlphaComponent(0.08)
            : NSColor.labelColor.withAlphaComponent(0.06)
        layer?.backgroundColor = bg.cgColor
        badgeLabel.textColor = darkAppearance
            ? NSColor.white.withAlphaComponent(0.55)
            : NSColor.secondaryLabelColor

        if isSelectedState {
            borderLayer.borderColor = (darkAppearance ? NSColor.white : PZPalette.nsT1).cgColor
            borderLayer.borderWidth = 2.0
            alphaValue = 1.0
        } else {
            let stroke = darkAppearance
                ? NSColor.white.withAlphaComponent(0.16)
                : NSColor.labelColor.withAlphaComponent(0.12)
            borderLayer.borderColor = stroke.cgColor
            borderLayer.borderWidth = 1.0
            alphaValue = 0.80
        }
        CATransaction.commit()
    }

    private var mouseDownInside: Bool = false

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        mouseDownInside = bounds.contains(pt)
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownInside = false }
        guard mouseDownInside else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onClick?()
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}

private struct NativeFilmstripScrollView: NSViewRepresentable {
    let images: [ArchiveEntry]
    let selectedID: String?
    let archiveURL: URL?
    let listingID: UUID
    let password: String?
    let codePage: CodePageOption
    let explicitType: DetectedArchiveType?
    let darkAppearance: Bool
    let showsFormatBadges: Bool
    let onSelect: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelect: onSelect)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = HorizontalFilmstripScrollView()
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.scrollerStyle = .overlay
        scrollView.horizontalScrollElasticity = .allowed
        scrollView.verticalScrollElasticity = .none

        let docView = FlippedFilmstripDocumentView(frame: NSRect(x: 0, y: 0, width: 100, height: 68))
        scrollView.documentView = docView
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.postsFrameChangedNotifications = true

        context.coordinator.attach(scrollView: scrollView, documentView: docView)
        context.coordinator.update(
            images: images,
            selectedID: selectedID,
            archiveURL: archiveURL,
            listingID: listingID,
            password: password,
            codePage: codePage,
            explicitType: explicitType,
            darkAppearance: darkAppearance,
            showsFormatBadges: showsFormatBadges,
            onSelect: onSelect
        )
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.update(
            images: images,
            selectedID: selectedID,
            archiveURL: archiveURL,
            listingID: listingID,
            password: password,
            codePage: codePage,
            explicitType: explicitType,
            darkAppearance: darkAppearance,
            showsFormatBadges: showsFormatBadges,
            onSelect: onSelect
        )
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    @MainActor
    final class Coordinator: NSObject {
        private static let tileSize: CGFloat = 50
        private static let tileSpacing: CGFloat = 6
        private static let horizontalPadding: CGFloat = 10
        private static let verticalPadding: CGFloat = 9
        private static let stripHeight: CGFloat = 68
        private static let maxAutoThumbBytes: UInt64 = 50 * 1024 * 1024

        private weak var scrollView: NSScrollView?
        private weak var documentView: FlippedFilmstripDocumentView?
        private var onSelect: (String) -> Void

        private var images: [ArchiveEntry] = []
        private var indexByID: [String: Int] = [:]
        private var selectedID: String?
        private var archiveURL: URL?
        private var listingID: UUID = UUID()
        private var archiveIdentity: FastZipExtractor.IndexIdentity?
        private var password: String?
        private var codePage: CodePageOption = .auto
        private var explicitType: DetectedArchiveType?
        private var darkAppearance: Bool = false
        private var showsFormatBadges: Bool = false

        private var mountedTiles: [Int: FilmstripTileNSView] = [:]
        private var lastClickedID: String?
        private var needsInitialCenterScroll: Bool = true
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

        init(onSelect: @escaping (String) -> Void) {
            self.onSelect = onSelect
        }

        func teardown() {
            clearAllMountedTiles()
            for obs in observers {
                NotificationCenter.default.removeObserver(obs)
            }
            observers.removeAll()
        }

        deinit {
            for obs in observers {
                NotificationCenter.default.removeObserver(obs)
            }
        }

        func attach(scrollView: NSScrollView, documentView: FlippedFilmstripDocumentView) {
            self.scrollView = scrollView
            self.documentView = documentView

            let boundsObs = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.syncVisibleTiles()
                }
            }
            let frameObs = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleContainerResize()
                }
            }
            observers = [boundsObs, frameObs]
        }

        private func tileRect(for index: Int) -> NSRect {
            let x = Self.horizontalPadding + CGFloat(index) * (Self.tileSize + Self.tileSpacing)
            return NSRect(x: x, y: Self.verticalPadding, width: Self.tileSize, height: Self.tileSize)
        }

        private func contentWidth(for count: Int) -> CGFloat {
            guard count > 0 else { return 0 }
            return Self.horizontalPadding * 2 + CGFloat(count) * (Self.tileSize + Self.tileSpacing) - Self.tileSpacing
        }

        private func handleContainerResize() {
            guard let scrollView, let documentView else { return }
            let targetWidth = max(scrollView.contentView.bounds.width, contentWidth(for: images.count))
            if abs(documentView.frame.width - targetWidth) > 0.5 {
                documentView.frame = NSRect(x: 0, y: 0, width: targetWidth, height: Self.stripHeight)
            }
            if needsInitialCenterScroll, scrollView.contentView.bounds.width > 10, let selectedID, let idx = indexByID[selectedID] {
                needsInitialCenterScroll = false
                scrollToCenterIfOutOfView(index: idx)
            }
            syncVisibleTiles()
        }

        func update(
            images newImages: [ArchiveEntry],
            selectedID newSelectedID: String?,
            archiveURL newArchiveURL: URL?,
            listingID newListingID: UUID,
            password newPassword: String?,
            codePage newCodePage: CodePageOption,
            explicitType newExplicitType: DetectedArchiveType?,
            darkAppearance newDark: Bool,
            showsFormatBadges newBadges: Bool,
            onSelect newOnSelect: @escaping (String) -> Void
        ) {
            self.onSelect = newOnSelect
            let badgesChanged = newBadges != showsFormatBadges
            if badgesChanged {
                showsFormatBadges = newBadges
            }

            let listChanged = newImages.count != images.count || zip(newImages, images).contains { $0.id != $1.id }
            let urlChanged = newArchiveURL != archiveURL || newListingID != listingID
            let newIdentity = (urlChanged || listChanged)
                ? newArchiveURL.flatMap(FastZipExtractor.IndexIdentity.readArchive(at:))
                : archiveIdentity
            let contextChanged = urlChanged
                || newIdentity != archiveIdentity
                || newPassword != password
                || newCodePage != codePage
                || newExplicitType != explicitType
            listingID = newListingID

            if listChanged || contextChanged || badgesChanged {
                images = newImages
                indexByID = Dictionary(newImages.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
                archiveURL = newArchiveURL
                archiveIdentity = newIdentity
                password = newPassword
                codePage = newCodePage
                explicitType = newExplicitType
                darkAppearance = newDark
                selectedID = newSelectedID
                lastClickedID = nil
                needsInitialCenterScroll = true

                clearAllMountedTiles()
                if let scrollView, let documentView {
                    let targetWidth = max(scrollView.contentView.bounds.width, contentWidth(for: images.count))
                    documentView.frame = NSRect(x: 0, y: 0, width: targetWidth, height: Self.stripHeight)
                    if scrollView.contentView.bounds.width > 10, let id = newSelectedID, let idx = indexByID[id] {
                        needsInitialCenterScroll = false
                        scrollToCenterIfOutOfView(index: idx)
                    }
                }
                syncVisibleTiles()
                return
            }

            if newDark != darkAppearance {
                darkAppearance = newDark
                for tile in mountedTiles.values {
                    tile.setDarkAppearance(newDark)
                }
            }

            if newSelectedID != selectedID {
                let previousID = selectedID
                selectedID = newSelectedID

                if let previousID, let prevIdx = indexByID[previousID], let prevTile = mountedTiles[prevIdx] {
                    prevTile.setSelected(false)
                }
                if let newSelectedID, let nextIdx = indexByID[newSelectedID] {
                    if let nextTile = mountedTiles[nextIdx] {
                        nextTile.setSelected(true)
                    }
                    if newSelectedID == lastClickedID {
                        lastClickedID = nil
                    } else {
                        ensureVisibleWithoutJumping(index: nextIdx)
                    }
                }
            }
        }

        private func clearAllMountedTiles() {
            for tile in mountedTiles.values {
                tile.loadTask?.cancel()
                tile.removeFromSuperview()
            }
            mountedTiles.removeAll()
        }

        private func scrollToCenterIfOutOfView(index: Int) {
            guard let scrollView, let documentView else { return }
            let vis = scrollView.contentView.bounds
            guard vis.width > 1 else { return }
            let rect = tileRect(for: index)
            if rect.minX >= vis.minX + 6 && rect.maxX <= vis.maxX - 6 {
                return
            }
            let maxX = max(0, documentView.frame.width - vis.width)
            let desiredX = min(max(0, rect.midX - vis.width / 2), maxX)
            scrollView.contentView.scroll(to: NSPoint(x: desiredX, y: 0))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        /// Only scrolls when the newly selected thumbnail is actually outside the visible strip.
        /// If it is already visible, the strip stays 100% stationary — zero jump or re-arrangement!
        private func ensureVisibleWithoutJumping(index: Int) {
            guard let scrollView, let documentView else { return }
            let vis = scrollView.contentView.bounds
            guard vis.width > 1 else { return }
            let rect = tileRect(for: index)
            let margin: CGFloat = 6

            if rect.minX >= vis.minX + margin && rect.maxX <= vis.maxX - margin {
                return
            }

            let maxX = max(0, documentView.frame.width - vis.width)
            let newX: CGFloat
            if rect.minX < vis.minX + margin {
                newX = max(0, rect.minX - Self.horizontalPadding)
            } else {
                newX = min(maxX, rect.maxX + Self.horizontalPadding - vis.width)
            }

            if abs(newX - vis.origin.x) > 0.5 {
                scrollView.contentView.scroll(to: NSPoint(x: newX, y: 0))
                scrollView.reflectScrolledClipView(scrollView.contentView)
                syncVisibleTiles()
            }
        }

        private func syncVisibleTiles() {
            guard let scrollView, let documentView, !images.isEmpty else { return }
            let vis = scrollView.contentView.bounds
            let step = Self.tileSize + Self.tileSpacing
            let rawFirst = Int(floor((vis.minX - Self.horizontalPadding) / step))
            let rawLast = Int(ceil((vis.maxX - Self.horizontalPadding) / step))
            let buffer = 6
            let lower = min(images.count - 1, max(0, rawFirst - buffer))
            let upper = min(images.count - 1, max(lower, rawLast + buffer))
            let visibleRange = lower...upper

            // Unmount offscreen tiles outside buffer
            for (idx, tile) in mountedTiles where !visibleRange.contains(idx) {
                tile.loadTask?.cancel()
                tile.removeFromSuperview()
                mountedTiles.removeValue(forKey: idx)
            }

            // Queue the selected tile and visible neighbors before the offscreen buffer.
            let selected = visibleRange.first { images[$0].id == selectedID }
            let unmounted = visibleRange.filter { mountedTiles[$0] == nil }
            let mountOrder = unmounted.sorted { left, right in
                let lhs = left == selected ? 0 : ((rawFirst..<rawLast).contains(left) ? 1 : 2)
                let rhs = right == selected ? 0 : ((rawFirst..<rawLast).contains(right) ? 1 : 2)
                return lhs < rhs
            }
            for idx in mountOrder {
                let entry = images[idx]
                let rect = tileRect(for: idx)
                let tile = FilmstripTileNSView(frame: rect, entry: entry, darkAppearance: darkAppearance)
                tile.setSelected(entry.id == selectedID)
                tile.onClick = { [weak self] in
                    guard let self else { return }
                    if entry.id != self.selectedID {
                        self.lastClickedID = entry.id
                    }
                    self.onSelect(entry.id)
                }
                documentView.addSubview(tile)
                mountedTiles[idx] = tile

                // Pictures speak for themselves; only documents and media carry a format badge.
                if showsFormatBadges && !entry.isImageFile {
                    tile.setFormatBadge(CodeHighlighter.thumbnails?.badge(forFileName: entry.name, isText: entry.isTextLikeFile))
                }
                let cacheKey = thumbnailCacheKey(for: entry)
                let isPicture = entry.isImageFile
                if !canExtractForThumbnail(entry) {
                    tile.setImage(Self.typeIcon(for: entry), fitted: true)
                } else if let cacheKey, let snapshot = FilmstripThumbnailCache.shared.cachedSnapshot(for: cacheKey) {
                    tile.setTextSnapshot(snapshot)
                } else if let cacheKey, let hit = FilmstripThumbnailCache.shared.cachedImage(for: cacheKey) {
                    tile.setImage(hit, fitted: !isPicture)
                } else if isPicture {
                    startThumbnailLoad(for: tile, entry: entry, cacheKey: cacheKey)
                } else if entry.isTextLikeFile, canExtractForThumbnail(entry) {
                    // Text and code: the first lines as a snapshot (an empty page until it is read).
                    tile.setImage(nil, fitted: true)
                    startTextSnapshotLoad(for: tile, entry: entry, cacheKey: cacheKey)
                } else {
                    // Other files: the type icon right away, then the system preview when there is one.
                    tile.setImage(Self.typeIcon(for: entry), fitted: true)
                    startSystemThumbnailLoad(for: tile, entry: entry, cacheKey: cacheKey)
                }
            }
        }

        private func thumbnailCacheKey(for entry: ArchiveEntry) -> String? {
            guard let archiveURL else { return nil }
            if entry.isEncrypted {
                guard !(password?.isEmpty ?? true) else { return nil }
                return "enc\0\(listingID.uuidString)\0\(entry.id)\0\(entry.size)\0\(codePage.rawValue)"
            }
            guard let identity = archiveIdentity else { return nil }
            return [archiveURL.path, entry.id, String(entry.size), codePage.rawValue, explicitType?.rawValue ?? "",
                    String(identity.device), String(identity.inode), String(identity.size), String(identity.modifiedSeconds),
                    String(identity.modifiedNanos), String(identity.changedSeconds), String(identity.changedNanos)]
                .joined(separator: "\0")
        }

        private func canExtractForThumbnail(_ entry: ArchiveEntry) -> Bool {
            archiveURL != nil && entry.canLoadAutomaticThumbnail && entry.size <= Self.maxAutoThumbBytes
                && (!entry.isEncrypted || !(password?.isEmpty ?? true))
        }

        /// Reads the first 4 KB like the text preview does and lays it out with the shared rules;
        /// binary content after all falls back to the system thumbnail / icon.
        private func startTextSnapshotLoad(for tile: FilmstripTileNSView, entry: ArchiveEntry, cacheKey: String?) {
            guard let archiveURL else { return }
            let pw = password
            let cp = codePage
            let explicit = explicitType
            let side = Double(Self.tileSize)
            tile.loadTask = Task { [weak self, weak tile] in
                do { try await ThumbnailExtractionLimiter.shared.acquire() } catch { return }
                defer { Task { await ThumbnailExtractionLimiter.shared.release() } }
                guard !Task.isCancelled else { return }
                guard let cached = try? await PreviewCacheManager.shared.cachedFileURL(
                    for: archiveURL,
                    entry: entry,
                    password: pw,
                    codePage: cp,
                    explicitType: explicit
                ) else { return }
                guard !Task.isCancelled else { return }
                let name = entry.name
                let snapshot = await Task.detached(priority: .utility) { () -> TextThumbnailSnapshot? in
                    let read = PreviewInspectorView.readTextPreview(at: cached, maxBytes: 4096, preferredCodePage: cp)
                    guard let text = read.text, !read.isBinary else { return nil }
                    return CodeHighlighter.thumbnails?.thumbnailSnapshot(text: text, fileName: name, side: side)
                }.value
                guard !Task.isCancelled, let tile else { return }
                if let snapshot {
                    if let cacheKey { FilmstripThumbnailCache.shared.storeSnapshot(snapshot, for: cacheKey) }
                    tile.setTextSnapshot(snapshot)
                } else {
                    tile.setImage(Self.typeIcon(for: entry), fitted: true)
                    self?.startSystemThumbnailLoad(for: tile, entry: entry, cacheKey: cacheKey)
                }
            }
        }

        private static func typeIcon(for entry: ArchiveEntry) -> NSImage {
            let type = UTType(filenameExtension: entry.fileExtension) ?? .data
            return NSWorkspace.shared.icon(for: type)
        }

        /// Finder-style preview (PDF page, video frame, document…) from Quick Look; keeps the icon when
        /// the system has none. Files above the auto-thumbnail size limit are never extracted for it.
        private func startSystemThumbnailLoad(for tile: FilmstripTileNSView, entry: ArchiveEntry, cacheKey: String?) {
            guard let archiveURL,
                  entry.size <= Self.maxAutoThumbBytes,
                  (!entry.isEncrypted || !(password?.isEmpty ?? true)) else {
                return
            }
            let pw = password
            let cp = codePage
            let explicit = explicitType
            tile.loadTask = Task { [weak tile] in
                do { try await ThumbnailExtractionLimiter.shared.acquire() } catch { return }
                defer { Task { await ThumbnailExtractionLimiter.shared.release() } }
                guard !Task.isCancelled else { return }
                guard let cached = try? await PreviewCacheManager.shared.cachedFileURL(
                    for: archiveURL,
                    entry: entry,
                    password: pw,
                    codePage: cp,
                    explicitType: explicit
                ) else { return }
                guard !Task.isCancelled else { return }
                let preview = await FilmstripThumbnailCache.systemThumbnail(at: cached, maxPixelSize: 140)
                guard !Task.isCancelled, let img = preview.image else { return }
                if let cacheKey { FilmstripThumbnailCache.shared.store(img, for: cacheKey) }
                tile?.setImage(img, fitted: true)
            }
        }

        private func startThumbnailLoad(for tile: FilmstripTileNSView, entry: ArchiveEntry, cacheKey: String?) {
            guard let archiveURL,
                  entry.size <= Self.maxAutoThumbBytes,
                  (!entry.isEncrypted || !(password?.isEmpty ?? true)) else {
                return
            }
            let pw = password
            let cp = codePage
            let explicit = explicitType
            tile.loadTask = Task { [weak tile] in
                do { try await ThumbnailExtractionLimiter.shared.acquire() } catch { return }
                defer { Task { await ThumbnailExtractionLimiter.shared.release() } }
                guard !Task.isCancelled else { return }
                guard let cached = try? await PreviewCacheManager.shared.cachedFileURL(
                    for: archiveURL,
                    entry: entry,
                    password: pw,
                    codePage: cp,
                    explicitType: explicit
                ) else { return }
                guard !Task.isCancelled else { return }
                // NSImage is not Sendable in the macOS 15 SDK; box it across the detached hop.
                let decoded = await Task.detached(priority: .utility) {
                    DecodedThumbnailBox(image: FilmstripThumbnailCache.decodeThumbnail(at: cached, maxPixelSize: 140))
                }.value
                guard !Task.isCancelled, let img = decoded.image else { return }
                if let cacheKey { FilmstripThumbnailCache.shared.store(img, for: cacheKey) }
                tile?.setImage(img)
            }
        }
    }
}

// MARK: - Full-Window Spacebar Lightbox Overlay (← / → Navigation + Zoom + Filmstrip)

public struct PreviewLightboxOverlay: View {
    @ObservedObject public var viewModel: ArchiveDocumentViewModel
    public let windowBox: WeakWindowBox

    private var hostedWindow: NSWindow? { windowBox.window }

    @State private var loadedImage: NSImage?
    @State private var animatedImageURL: URL?
    @State private var animatedFrameCount: Int = 0
    @State private var imagePixelSize: CGSize?
    @State private var imageDecodeFailed: Bool = false
    @State private var fullResLoaded: Bool = false
    @State private var loadedText: String?
    @State private var textIsBinaryFallback: Bool = false
    @State private var parsedMarkdownBlocks: [MarkdownBlock]?
    @State private var parsedSubtitleDocument: ParsedSubtitleDocument?
    @State private var parsedTabularData: ParsedTabularData?
    @State private var hexPreview: HexPreviewModel?
    @State private var sniffedAsText: Bool = false
    @State private var isProbingContent: Bool = false
    @State private var webMediaURL: URL?
    @State private var midiURL: URL?
    @State private var showHexInspector: Bool = false
    @State private var loadedTextTruncated: Bool = false
    @State private var showRawSource: Bool = false
    @State private var avPlayer: AVPlayer?
    @State private var mediaUnsupported: Bool = false
    @State private var decodeTask: Task<Void, Never>?
    @State private var slowDecodeTask: Task<Void, Never>?
    @State private var isDecodingSlowly: Bool = false
    @State private var loadGeneration: UInt64 = 0
    @State private var loadedPreviewURL: URL?
    @State private var loadedPreviewEntryID: String?

    // Zoom & pan state (scale == 1.0 means Fit-to-Window; > 1.0 zooms relative to fit)
    @Environment(\.displayScale) private var displayScale
    @State private var zoomScale: CGFloat = 1.0
    /// Zoom bounds and keyboard/button step, identical to the Windows lightbox.
    private static let zoomRange: ClosedRange<CGFloat> = 0.1...8.0
    private static let zoomStep: CGFloat = 1.25

    private static func clampedZoom(_ value: CGFloat) -> CGFloat {
        let clamped = min(max(value, zoomRange.lowerBound), zoomRange.upperBound)
        // Stepping by ×1.25 / ÷1.25 returns to "Fit" exactly instead of 99.99%.
        return abs(clamped - 1.0) < 0.001 ? 1.0 : clamped
    }

    private func zoomIn() {
        isActualSizeMode = false
        zoomScale = Self.clampedZoom(zoomScale * Self.zoomStep)
        if !fullResLoaded, let url = viewModel.previewFileURL {
            loadFullRes(from: url)
        }
    }

    private func zoomOut() {
        isActualSizeMode = false
        zoomScale = Self.clampedZoom(zoomScale / Self.zoomStep)
        if zoomScale <= 1.0 { panOffset = .zero; dragStartOffset = .zero }
    }
    @State private var pinchStartScale: CGFloat?
    @State private var isActualSizeMode: Bool = false
    @State private var panOffset: CGSize = .zero
    @State private var dragStartOffset: CGSize = .zero
    @State private var keyMonitor: Any?

    public init(viewModel: ArchiveDocumentViewModel, windowBox: WeakWindowBox) {
        self.viewModel = viewModel
        self.windowBox = windowBox
    }

    private var currentEntry: ArchiveEntry? {
        viewModel.primarySelectedEntry
    }

    private var isPreviewMatchingSelection: Bool {
        guard let selectedID = currentEntry?.id else { return false }
        return viewModel.previewEntryID == selectedID
    }

    private var previewToken: String {
        "\(viewModel.previewEntryID ?? "")|\(viewModel.previewFileURL?.path ?? "")"
    }

    private var resolvedPreviewEntry: ArchiveEntry? {
        if let pid = viewModel.previewEntryID {
            if let primary = viewModel.primarySelectedEntry, primary.id == pid {
                return primary
            }
            return viewModel.displayedEntries.first(where: { $0.id == pid })
        }
        return viewModel.primarySelectedEntry
    }

    private var currentImagePosition: (index: Int, total: Int)? {
        guard let entry = currentEntry, entry.isImageFile else { return nil }
        let images = viewModel.imageEntriesInCurrentView
        guard let idx = images.firstIndex(where: { $0.id == entry.id }) else { return nil }
        return (idx + 1, images.count)
    }

    private var canNavigatePrevNext: Bool {
        if let entry = currentEntry, entry.isImageFile {
            return viewModel.imageEntriesInCurrentView.count >= 2
        }
        return viewModel.nonDirectoryEntriesInCurrentView.count >= 2
    }

    public var body: some View {
        ZStack {
            // Backdrop
            Color.black.opacity(0.90)
                .ignoresSafeArea()
                .onTapGesture {
                    closeLightbox()
                }

            VStack(spacing: 0) {
                topBar
                    .environment(\.colorScheme, .dark)
                ZStack {
                    stageArea
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if canNavigatePrevNext {
                        HStack {
                            navArrowButton(systemName: "chevron.left") {
                                viewModel.selectPreviousPreviewItem()
                            }
                            .accessibilityLabel(L10n.s("上一项 / 上一张图 (↑)"))
                            Spacer()
                            navArrowButton(systemName: "chevron.right") {
                                viewModel.selectNextPreviewItem()
                            }
                            .accessibilityLabel(L10n.s("下一项 / 下一张图 (↓)"))
                        }
                        .padding(.horizontal, 18)
                        .environment(\.colorScheme, .dark)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if viewModel.filmstripEntriesInCurrentView.count >= 2 {
                    ImageFilmstripBar(viewModel: viewModel, darkAppearance: true)
                }

                bottomHintBar
                    .environment(\.colorScheme, .dark)
            }
        }
        .pzSuppressImplicitAnimations()
        .onAppear {
            if let url = viewModel.previewFileURL {
                loadedPreviewURL = url
                loadedPreviewEntryID = viewModel.previewEntryID
                loadContent(from: url, entry: resolvedPreviewEntry)
            }
            installKeyMonitor()
        }
        .onChange(of: previewToken) { _, _ in
            if viewModel.previewFileURL == nil {
                loadedPreviewURL = nil
                loadedPreviewEntryID = nil
                resetState()
            } else {
                let newURL = viewModel.previewFileURL
                let newEntry = resolvedPreviewEntry
                if loadedPreviewURL != newURL || loadedPreviewEntryID != newEntry?.id {
                    loadedPreviewURL = newURL
                    loadedPreviewEntryID = newEntry?.id
                    loadContent(from: newURL, entry: newEntry)
                }
            }
        }
        .onChange(of: isActualSizeMode) { _, actual in
            if actual && !fullResLoaded,
               let url = viewModel.previewFileURL,
               let entry = resolvedPreviewEntry,
               entry.isImageFile,
               animatedImageURL == nil {
                loadFullRes(from: url)
            }
        }
        .onDisappear {
            removeKeyMonitor()
            loadGeneration &+= 1
            decodeTask?.cancel()
            slowDecodeTask?.cancel()
            avPlayer?.pause()
            avPlayer = nil
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(currentEntry?.name ?? "")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let pos = currentImagePosition {
                        let digitCount = max(2, String(pos.total).count)
                        let widthTemplate = "\(String(repeating: "8", count: digitCount)) / \(pos.total)"
                        ZStack {
                            Text(widthTemplate).hidden()
                            Text("\(pos.index) / \(pos.total)")
                        }
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.82), in: Capsule())
                    }
                }

                if let entry = currentEntry {
                    Text(metadataLine(for: entry))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 12)

            if let entry = currentEntry, entry.isImageFile, loadedImage != nil, animatedImageURL == nil {
                HStack(spacing: 2) {
                    lightboxBarButton(label: "−", help: L10n.s("缩小")) { zoomOut() }
                    Button {
                        toggleFitOrActual()
                    } label: {
                        PZStableLabel(isActualSizeMode ? "1:1" : (zoomScale == 1.0 ? L10n.s("适应") : "\(Int((zoomScale * 100).rounded()))%"),
                                      variants: ["1:1", L10n.s("适应"), "800%"])
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .pzHelp(L10n.s("适应窗口（双击图片也可切换）"))

                    lightboxBarButton(label: "+", help: L10n.s("放大")) { zoomIn() }
                }
                .padding(2)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if isPreviewMatchingSelection, let entry = currentEntry,
               (entry.isMarkdownFile || entry.isSubtitleFile || entry.isHTMLFile || entry.isTabularFile || entry.isRTFFile),
               loadedText != nil {
                Button {
                    showRawSource.toggle()
                } label: {
                    Label(
                        showRawSource ? L10n.s("切换为渲染视图") : L10n.s("切换为源码视图"),
                        systemImage: showRawSource ? "doc.richtext" : "chevron.left.forwardslash.chevron.right"
                    )
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .pzHelp(showRawSource ? L10n.s("切换为渲染视图") : L10n.s("切换为源码视图"))
            } else if isPreviewMatchingSelection, hexPreview != nil {
                Button {
                    showHexInspector.toggle()
                } label: {
                    Text(showHexInspector ? "QL" : "HEX")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .pzHelp(showHexInspector ? L10n.s("返回快速预览") : L10n.s("十六进制查看"))
            }

            if isPreviewMatchingSelection, let url = viewModel.previewFileURL, let entry = currentEntry {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .pzHelp(L10n.s("用默认应用打开"))

                Button {
                    QuickLookCoordinator.shared.showPreview(url: url, title: entry.name)
                } label: {
                    Image(systemName: "eye")
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .pzHelp(L10n.s("系统快速查看"))
            }

            Button {
                closeLightbox()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.16), in: Circle())
            }
            .buttonStyle(.plain)
            .pzHelp("Esc / Space")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.55))
    }

    private func lightboxBarButton(label: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
        }
        .buttonStyle(.plain)
        .pzHelp(help)
    }

    private func navArrowButton(systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(Color.black.opacity(0.48), in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var bottomHintBar: some View {
        HStack {
            Spacer()
            Text(L10n.s("← → 翻图 · 双击缩放 · Space / Esc 关闭"))
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.55))
            Spacer()
        }
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.55))
    }

    // MARK: - Stage Content

    @ViewBuilder
    private var stageArea: some View {
        if let entry = currentEntry {
            if viewModel.previewSkippedTooLarge {
                VStack(spacing: 12) {
                    Image(systemName: "doc.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(.white.opacity(0.7))
                    Text(L10n.f("文件体积为 %@，为避免占用临时空间与等待，默认不自动提取预览。", formatByteCount(entry.size)))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.82))
                        .multilineTextAlignment(.center)
                    Button(L10n.s("提取并预览")) {
                        viewModel.forcePreviewSelected()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(24)
            } else if viewModel.previewNeedsPassword {
                VStack(spacing: 12) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(.orange)
                    Text(L10n.s("加密文件预览"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                    Button(L10n.s("输入密码解锁预览")) {
                        viewModel.unlockAndPreviewSelected()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(24)
            } else if let err = viewModel.previewErrorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 30))
                        .foregroundStyle(.orange)
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.8))
                        .multilineTextAlignment(.center)
                }
                .padding(24)
            } else if let url = viewModel.previewFileURL, let activeEntry = resolvedPreviewEntry {
                ZStack {
                    stageBody(for: activeEntry, cachedURL: url)
                    if viewModel.isLoadingPreview || isDecodingSlowly {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                                .colorScheme(.dark)
                            Text(L10n.s("正在加载预览…"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.65), in: Capsule())
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if viewModel.isLoadingPreview {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.regular)
                        .colorScheme(.dark)
                    Text(L10n.s("正在加载预览…"))
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.75))
                }
            } else {
                Color.clear
            }
        }
    }

    @ViewBuilder
    private func stageBody(for entry: ArchiveEntry, cachedURL: URL) -> some View {
        if entry.isImageFile, let animURL = animatedImageURL {
            Group {
                if entry.fileExtension == "gif" {
                    AnimatedGIFNSView(url: animURL)
                } else {
                    AnimatedCGImageView(url: animURL)
                }
            }
            .padding(24)
            .id(animURL)
            .transition(.opacity)
        } else if entry.isImageFile, let img = loadedImage {
            let scale = max(displayScale, 1)
            Group {
                if isActualSizeMode {
                    ScrollView([.horizontal, .vertical]) {
                        Image(nsImage: img)
                            .resizable()
                            .frame(
                                width: (imagePixelSize?.width ?? img.size.width) / scale,
                                height: (imagePixelSize?.height ?? img.size.height) / scale
                            )
                            .padding(24)
                            .onTapGesture(count: 2) {
                                toggleFitOrActual()
                            }
                    }
                } else {
                    GeometryReader { proxy in
                        let maxPanX = max(0, proxy.size.width * (zoomScale - 1) * 0.5)
                        let maxPanY = max(0, proxy.size.height * (zoomScale - 1) * 0.5)
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .scaleEffect(zoomScale)
                            .offset(panOffset)
                            .padding(20)
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .clipped()
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture()
                                    .onChanged { value in
                                        guard zoomScale > 1.0 else { return }
                                        let rawW = dragStartOffset.width + value.translation.width
                                        let rawH = dragStartOffset.height + value.translation.height
                                        panOffset = CGSize(
                                            width: min(max(rawW, -maxPanX), maxPanX),
                                            height: min(max(rawH, -maxPanY), maxPanY)
                                        )
                                    }
                                    .onEnded { _ in
                                        dragStartOffset = panOffset
                                    }
                            )
                            .simultaneousGesture(
                                MagnifyGesture()
                                    .onChanged { value in
                                        let base = pinchStartScale ?? zoomScale
                                        if pinchStartScale == nil { pinchStartScale = base }
                                        let next = Self.clampedZoom(base * value.magnification)
                                        zoomScale = next
                                        if next <= 1.0 {
                                            panOffset = .zero
                                            dragStartOffset = .zero
                                        }
                                    }
                                    .onEnded { _ in
                                        pinchStartScale = nil
                                        let clampedX = max(0, proxy.size.width * (zoomScale - 1) * 0.5)
                                        let clampedY = max(0, proxy.size.height * (zoomScale - 1) * 0.5)
                                        panOffset = CGSize(
                                            width: min(max(panOffset.width, -clampedX), clampedX),
                                            height: min(max(panOffset.height, -clampedY), clampedY)
                                        )
                                        dragStartOffset = panOffset
                                    }
                            )
                            .onTapGesture(count: 2) {
                                toggleFitOrActual()
                            }
                    }
                }
            }
            .id(ObjectIdentifier(img))
            .transition(.opacity)
        } else if entry.isImageFile && !imageDecodeFailed {
            ProgressView().controlSize(.regular).colorScheme(.dark)
        } else if (entry.isTextLikeFile || sniffedAsText) && !textIsBinaryFallback {
            if let text = loadedText {
                VStack(spacing: 0) {
                    if loadedTextTruncated {
                        HStack {
                            Image(systemName: "info.circle")
                            Text(L10n.s("文件较大，仅展示前 512 KB 预览"))
                            Spacer()
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color(nsColor: .controlBackgroundColor))
                        Divider()
                    }
                    Group {
                        if entry.isMarkdownFile && !showRawSource, let blocks = parsedMarkdownBlocks {
                            MarkdownPreviewView(blocks: blocks)
                        } else if entry.isSubtitleFile && !showRawSource, let doc = parsedSubtitleDocument {
                            SubtitlePreviewView(document: doc)
                        } else if entry.isTabularFile && !showRawSource, let table = parsedTabularData {
                            TabularPreviewView(data: table)
                                .background(Color(nsColor: .textBackgroundColor))
                        } else if entry.isHTMLFile && !showRawSource {
                            SandboxedHTMLPreviewView(html: text)
                                .background(Color(nsColor: .textBackgroundColor))
                        } else {
                            CodeTextView(text: text, fileName: entry.name)
                        }
                    }
                }
                .frame(maxWidth: 880, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.4), radius: 24, y: 10)
                .padding(.horizontal, 68)
                .padding(.vertical, 16)
            } else {
                ProgressView().controlSize(.regular).colorScheme(.dark)
            }
        } else if entry.isRTFFile {
            Group {
                if showRawSource, let text = loadedText {
                    CodeTextView(text: text, fileName: entry.name)
                } else {
                    RTFPreviewView(url: cachedURL)
                }
            }
            .frame(maxWidth: 880, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.4), radius: 24, y: 10)
            .padding(.horizontal, 68)
            .padding(.vertical, 16)
        } else if entry.isFontFile {
            FontPreviewView(url: cachedURL, fileName: entry.name)
                .background(Color(nsColor: .windowBackgroundColor))
                .frame(maxWidth: 860, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.4), radius: 24, y: 10)
                .padding(.horizontal, 68)
                .padding(.vertical, 16)
        } else if (entry.isVideoFile || entry.isAudioFile), let player = avPlayer {
            AVPlayerKitView(player: player)
                .frame(maxWidth: 1040, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 68)
                .padding(.vertical, 16)
        } else if let webMediaURL {
            WebMediaPreviewView(url: webMediaURL)
                .frame(maxWidth: 1040, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 68)
                .padding(.vertical, 16)
        } else if let midiURL {
            MIDIPreviewView(url: midiURL, fileName: entry.name)
                .colorScheme(.dark)
        } else if isProbingContent {
            ProgressView().controlSize(.regular).colorScheme(.dark)
        } else if entry.isPDFFile {
            PDFKitPreviewView(url: cachedURL)
                .frame(maxWidth: 960, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 68)
                .padding(.vertical, 16)
        } else if (entry.isVideoFile || entry.isAudioFile) && !mediaUnsupported {
            ProgressView().controlSize(.regular).colorScheme(.dark)
        } else if showHexInspector, let hex = hexPreview {
            HexPreviewView(model: hex)
                .background(Color(nsColor: .textBackgroundColor))
                .frame(maxWidth: 960, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.4), radius: 24, y: 10)
                .padding(.horizontal, 68)
                .padding(.vertical, 16)
        } else if !entry.isKnownArchiveFile && !(entry.isVideoFile || entry.isAudioFile) {
            InlineQuickLookView(url: cachedURL)
                .id(cachedURL)
                .frame(maxWidth: 960, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.4), radius: 24, y: 10)
                .padding(.horizontal, 68)
                .padding(.vertical, 16)
        } else {
            VStack(spacing: 14) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: cachedURL.path))
                    .resizable()
                    .frame(width: 64, height: 64)
                Text(entry.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                Text(metadataLine(for: entry))
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.7))
                HStack(spacing: 10) {
                    if entry.isPotentiallyNestedArchive {
                        Button(L10n.s("打开内层压缩包")) {
                            closeLightbox()
                            Task { await viewModel.drillIntoNestedArchive(entry) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Button(L10n.s("用默认应用打开")) {
                        NSWorkspace.shared.open(cachedURL)
                    }
                    .buttonStyle(.bordered)
                    Button(L10n.s("系统快速查看")) {
                        QuickLookCoordinator.shared.showPreview(url: cachedURL, title: entry.name)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(28)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    // MARK: - Helpers & Decoding

    private func toggleFitOrActual() {
        if isActualSizeMode || zoomScale != 1.0 {
            isActualSizeMode = false
            zoomScale = 1.0
            panOffset = .zero
            dragStartOffset = .zero
        } else {
            isActualSizeMode = true
        }
    }

    private func closeLightbox() {
        removeKeyMonitor()
        viewModel.isLightboxPresented = false
    }

    private func metadataLine(for entry: ArchiveEntry) -> String {
        var parts: [String] = []
        if let px = imagePixelSize, entry.isImageFile {
            parts.append(L10n.f("%d × %d 像素", Int(px.width), Int(px.height)))
        }
        if !entry.isDirectory {
            parts.append(entry.formattedSize)
            if let ratio = entry.compressionRatio, let packedSize = entry.packedSize {
                parts.append("\(formatByteCount(packedSize)) (\(Int((ratio * 100).rounded()))%)")
            }
        }
        if let method = entry.method, !method.isEmpty {
            parts.append(method)
        }
        if let crc = entry.crc, !crc.isEmpty {
            parts.append("CRC32 \(crc)")
        }
        return parts.joined(separator: " · ")
    }

    private func resetState() {
        loadGeneration &+= 1
        decodeTask?.cancel()
        decodeTask = nil
        slowDecodeTask?.cancel()
        slowDecodeTask = nil
        isDecodingSlowly = false
        avPlayer?.pause()
        avPlayer = nil
        loadedImage = nil
        animatedImageURL = nil
        animatedFrameCount = 0
        imagePixelSize = nil
        imageDecodeFailed = false
        fullResLoaded = false
        loadedText = nil
        textIsBinaryFallback = false
        parsedMarkdownBlocks = nil
        parsedSubtitleDocument = nil
        parsedTabularData = nil
        hexPreview = nil
        sniffedAsText = false
        isProbingContent = false
        webMediaURL = nil
        midiURL = nil
        showHexInspector = false
        loadedTextTruncated = false
        showRawSource = false
        mediaUnsupported = false
        zoomScale = 1.0
        isActualSizeMode = false
        panOffset = .zero
        dragStartOffset = .zero
    }

    private func clearNonImageState() {
        avPlayer?.pause()
        avPlayer = nil
        loadedText = nil
        textIsBinaryFallback = false
        parsedMarkdownBlocks = nil
        parsedSubtitleDocument = nil
        parsedTabularData = nil
        hexPreview = nil
        sniffedAsText = false
        isProbingContent = false
        webMediaURL = nil
        midiURL = nil
        showHexInspector = false
        loadedTextTruncated = false
        showRawSource = false
        mediaUnsupported = false
    }

    private func applyCachedImage(_ cached: CachedDisplayImage) {
        clearNonImageState()
        loadedImage = cached.image
        animatedImageURL = cached.animatedURL
        animatedFrameCount = cached.animatedFrameCount
        imagePixelSize = cached.originalPixelSize
        fullResLoaded = cached.isFullRes
        imageDecodeFailed = false
        zoomScale = 1.0
        isActualSizeMode = false
        panOffset = .zero
        dragStartOffset = .zero
        isDecodingSlowly = false
    }

    private func loadContent(from url: URL?, entry: ArchiveEntry?) {
        guard let url, let entry else {
            resetState()
            return
        }

        if entry.isImageFile {
            loadGeneration &+= 1
            let gen = loadGeneration
            decodeTask?.cancel()
            decodeTask = nil
            slowDecodeTask?.cancel()
            slowDecodeTask = nil
            avPlayer?.pause()
            avPlayer = nil

            if let hit = PreviewDisplayImageCache.shared.cached(for: url, maxPixelSize: 2200) {
                withPZAnimation(PZMotion.previewSwap) { applyCachedImage(hit) }
                return
            }

            let hadVisibleImage = (loadedImage != nil || animatedImageURL != nil)
            if !hadVisibleImage {
                clearNonImageState()
                imageDecodeFailed = false
                zoomScale = 1.0
                isActualSizeMode = false
                panOffset = .zero
                dragStartOffset = .zero
            } else {
                isDecodingSlowly = false
                slowDecodeTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    guard !Task.isCancelled, self.loadGeneration == gen else { return }
                    self.isDecodingSlowly = true
                }
            }

            let isRAW = entry.isCameraRAWFile
            let checkAnimated = entry.isAnimatedImageCandidate
            decodeTask = Task.detached(priority: .userInitiated) {
                let cached = PreviewInspectorView.decodeAndCacheDisplayImage(
                    at: url,
                    maxPixelSize: 2200,
                    isRAW: isRAW,
                    checkAnimated: checkAnimated
                )
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard !Task.isCancelled, self.loadGeneration == gen else { return }
                    self.slowDecodeTask?.cancel()
                    self.slowDecodeTask = nil
                    self.isDecodingSlowly = false
                    if let cached {
                        withPZAnimation(PZMotion.previewSwap) { self.applyCachedImage(cached) }
                    } else {
                        self.clearNonImageState()
                        self.loadedImage = nil
                        self.animatedImageURL = nil
                        self.animatedFrameCount = 0
                        self.imagePixelSize = nil
                        self.fullResLoaded = false
                        self.zoomScale = 1.0
                        self.isActualSizeMode = false
                        self.panOffset = .zero
                        self.dragStartOffset = .zero
                        self.imageDecodeFailed = true
                    }
                }
            }
            return
        }

        resetState()
        let gen = loadGeneration

        if entry.isTextLikeFile || entry.isRTFFile {
            let isMarkdown = entry.isMarkdownFile
            let isSubtitle = entry.isSubtitleFile
            let isTabular = entry.isTabularFile
            let isTSV = entry.fileExtension == "tsv"
            let fileExt = entry.fileExtension
            let entrySize = entry.uncompressedSize
            let isMediaExt = entry.isVideoFile || entry.isAudioFile
            let preferredCP = viewModel.codePage
            decodeTask = Task.detached(priority: .userInitiated) {
                let result = PreviewInspectorView.readTextPreview(at: url, maxBytes: 512 * 1024, preferredCodePage: preferredCP)
                if result.isBinary {
                    if isMediaExt {
                        let media = await PreviewMediaSource.resolve(url)
                        let hex = media == nil ? HexPreviewModel.inspect(at: url, totalBytes: entrySize) : nil
                        guard !Task.isCancelled else { return }
                        await MainActor.run {
                            guard !Task.isCancelled, self.loadGeneration == gen else { return }
                            self.textIsBinaryFallback = true
                            self.hexPreview = hex
                            self.applyMedia(media)
                        }
                        return
                    }
                    let hex = HexPreviewModel.inspect(at: url, totalBytes: entrySize)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard !Task.isCancelled, self.loadGeneration == gen else { return }
                        self.textIsBinaryFallback = true
                        self.hexPreview = hex
                    }
                    return
                }
                let blocks = (isMarkdown && result.text != nil) ? MarkdownBlockParser.parse(result.text ?? "") : nil
                let subDoc = (isSubtitle && result.text != nil) ? SubtitleParser.parse(result.text ?? "", fileExtension: fileExt) : nil
                let tabData = (isTabular && result.text != nil) ? ParsedTabularData.parse(result.text ?? "", isTSV: isTSV) : nil
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard !Task.isCancelled, self.loadGeneration == gen else { return }
                    self.loadedText = result.text ?? ""
                    self.parsedMarkdownBlocks = blocks
                    self.parsedSubtitleDocument = subDoc
                    self.parsedTabularData = tabData
                    self.loadedTextTruncated = result.truncated
                }
            }
        } else if entry.isVideoFile || entry.isAudioFile {
            decodeTask = Task {
                let media = await PreviewMediaSource.resolve(url)
                guard !Task.isCancelled, self.loadGeneration == gen else { return }
                self.applyMedia(media)
            }
        } else if !entry.isPDFFile && !entry.isFontFile && !entry.isKnownArchiveFile {
            let entrySize = entry.uncompressedSize
            let sniffsText = entry.allowsTextSniffing
            let preferredCP = viewModel.codePage
            isProbingContent = sniffsText
            decodeTask = Task.detached(priority: .userInitiated) {
                if sniffsText, PreviewTextSniffer.isLikelyText(at: url) {
                    let result = PreviewInspectorView.readTextPreview(at: url, maxBytes: 512 * 1024, preferredCodePage: preferredCP)
                    if let text = result.text, !result.isBinary {
                        guard !Task.isCancelled else { return }
                        await MainActor.run {
                            guard !Task.isCancelled, self.loadGeneration == gen else { return }
                            self.loadedText = text
                            self.loadedTextTruncated = result.truncated
                            self.sniffedAsText = true
                            self.isProbingContent = false
                        }
                        return
                    }
                }
                let hex = HexPreviewModel.inspect(at: url, totalBytes: entrySize)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard !Task.isCancelled, self.loadGeneration == gen else { return }
                    self.hexPreview = hex
                    self.isProbingContent = false
                }
            }
        }
    }

    private func applyMedia(_ media: PreviewMediaSource?) {
        switch media {
        case .native(let url): avPlayer = AVPlayer(playerItem: AVPlayerItem(asset: AVURLAsset(url: url)))
        case .web(let url): webMediaURL = url
        case .midi(let url): midiURL = url
        case nil: break
        }
        mediaUnsupported = media == nil
    }

    private func loadFullRes(from url: URL) {
        let gen = loadGeneration
        decodeTask?.cancel()
        decodeTask = Task.detached(priority: .userInitiated) {
            let full = PreviewInspectorView.decodeFullResolutionImage(at: url)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard !Task.isCancelled, self.loadGeneration == gen else { return }
                if let full {
                    self.loadedImage = full
                    self.fullResLoaded = true
                }
            }
        }
    }

    // MARK: - Keyboard Monitor (←/→/↑/↓, Space, Esc, +/-/0)

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard viewModel.isLightboxPresented else { return event }
            // Only intercept events belonging to this lightbox's window
            if let win = hostedWindow, event.window !== win {
                return event
            }
            // Don't hijack typing in any modal sheet or text input
            if hostedWindow?.attachedSheet != nil {
                return event
            }
            if let tv = event.window?.firstResponder as? NSTextView, tv.isEditable || tv.isFieldEditor {
                return event
            }
            let mods = event.modifierFlags.intersection([.command, .option, .control])
            if !mods.isEmpty {
                return event
            }

            let isImageItem = currentEntry?.isImageFile == true
            let hasPlayableMedia = avPlayer != nil

            switch event.keyCode {
            case 53: // Esc always closes
                closeLightbox()
                return nil
            case 49: // Space closes unless playing video/audio (let AVPlayer play/pause)
                if hasPlayableMedia { return event }
                closeLightbox()
                return nil
            case 123: // Left Arrow
                viewModel.selectPreviousPreviewItem()
                return nil
            case 124: // Right Arrow
                viewModel.selectNextPreviewItem()
                return nil
            case 126: // Up Arrow (only hijack for images; let documents/PDFs scroll natively)
                guard isImageItem else { return event }
                viewModel.selectPreviousPreviewItem()
                return nil
            case 125: // Down Arrow
                guard isImageItem else { return event }
                viewModel.selectNextPreviewItem()
                return nil
            case 24, 69: // '+' / '=' / Keypad '+'
                guard currentEntry?.isImageFile == true, loadedImage != nil, animatedImageURL == nil else { return event }
                zoomIn()
                return nil
            case 27, 78: // '-' / Keypad '-'
                guard currentEntry?.isImageFile == true, loadedImage != nil, animatedImageURL == nil else { return event }
                zoomOut()
                return nil
            case 29, 82: // '0' / Keypad '0'
                guard currentEntry?.isImageFile == true, loadedImage != nil, animatedImageURL == nil else { return event }
                isActualSizeMode = false
                zoomScale = 1.0
                panOffset = .zero
                dragStartOffset = .zero
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}
