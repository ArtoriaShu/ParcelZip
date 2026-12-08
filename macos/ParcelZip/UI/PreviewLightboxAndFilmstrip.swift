import AVFoundation
import AVKit
import AppKit
import ImageIO
import PDFKit
import SwiftUI

// MARK: - Thumbnail Cache for Filmstrip

final class FilmstripThumbnailCache: @unchecked Sendable {
    static let shared = FilmstripThumbnailCache()

    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 300
        return c
    }()

    func cachedImage(for key: String) -> NSImage? {
        cache.object(forKey: key as NSString)
    }

    func store(_ image: NSImage, for key: String) {
        cache.setObject(image, forKey: key as NSString)
    }

    func clear() {
        cache.removeAllObjects()
    }

    nonisolated static func decodeThumbnail(at url: URL, maxPixelSize: Int = 140) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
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

// MARK: - Bottom Image Filmstrip Bar (macOS & Windows Parity)

public struct ImageFilmstripBar: View {
    @ObservedObject public var viewModel: ArchiveDocumentViewModel
    public let darkAppearance: Bool

    @State private var lastClickedID: String?

    public init(viewModel: ArchiveDocumentViewModel, darkAppearance: Bool = false) {
        self.viewModel = viewModel
        self.darkAppearance = darkAppearance
    }

    public var body: some View {
        let images = viewModel.imageEntriesInCurrentView
        let selectedID = viewModel.primarySelectedEntry?.id

        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(images) { entry in
                        FilmstripThumbCell(
                            entry: entry,
                            archiveURL: viewModel.archiveURL,
                            password: viewModel.sessionPassword,
                            codePage: viewModel.codePage,
                            explicitType: viewModel.explicitArchiveType,
                            isSelected: entry.id == selectedID,
                            darkAppearance: darkAppearance
                        ) {
                            if entry.id != selectedID {
                                lastClickedID = entry.id
                            }
                            viewModel.updateSelection([entry.id])
                        }
                        .id(entry.id)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .transaction { $0.animation = nil }
            .frame(height: 68)
            .background(darkAppearance ? Color.black.opacity(0.45) : Color(nsColor: .controlBackgroundColor).opacity(0.65))
            .onAppear {
                if let id = selectedID {
                    DispatchQueue.main.async {
                        var tx = Transaction()
                        tx.disablesAnimations = true
                        withTransaction(tx) {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                }
            }
            .onChange(of: selectedID) { _, newID in
                guard let newID else { return }
                if newID == lastClickedID {
                    lastClickedID = nil
                    return
                }
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    proxy.scrollTo(newID)
                }
            }
        }
    }
}

private actor ThumbnailExtractionLimiter {
    static let shared = ThumbnailExtractionLimiter(maxConcurrent: 3)
    private let maxConcurrent: Int
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(maxConcurrent: Int) { self.maxConcurrent = maxConcurrent }

    func acquire() async {
        if running < maxConcurrent {
            running += 1
            return
        }
        await withCheckedContinuation { cont in
            waiters.append(cont)
        }
    }

    func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            running = max(0, running - 1)
        }
    }
}

private struct FilmstripThumbCell: View {
    let entry: ArchiveEntry
    let archiveURL: URL?
    let password: String?
    let codePage: CodePageOption
    let explicitType: DetectedArchiveType?
    let isSelected: Bool
    let darkAppearance: Bool
    let onSelect: () -> Void

    @State private var thumbImage: NSImage?
    private static let maxAutoThumbBytes: UInt64 = 50 * 1024 * 1024

    private var cacheKey: String {
        "\(archiveURL?.path ?? "")|\(entry.id)|\(entry.size)"
    }

    private var taskKey: String {
        "\(cacheKey)|\(password?.isEmpty == false ? 1 : 0)|\(codePage.rawValue)"
    }

    var body: some View {
        let displayImage = thumbImage ?? FilmstripThumbnailCache.shared.cachedImage(for: cacheKey)
        Button(action: onSelect) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(darkAppearance ? Color.white.opacity(0.08) : Color.primary.opacity(0.06))

                if let img = displayImage {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 50, height: 50)
                        .clipped()
                } else {
                    Text(entry.fileExtension.isEmpty ? "IMG" : String(entry.fileExtension.uppercased().prefix(4)))
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(darkAppearance ? Color.white.opacity(0.55) : Color.secondary)
                }
            }
            .frame(width: 50, height: 50)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor : (darkAppearance ? Color.white.opacity(0.16) : Color.primary.opacity(0.12)),
                        lineWidth: isSelected ? 2.2 : 1
                    )
            )
            .shadow(color: isSelected ? Color.accentColor.opacity(0.32) : .clear, radius: 4, y: 1)
            .opacity(isSelected ? 1.0 : 0.80)
        }
        .buttonStyle(.plain)
        .help(entry.name)
        .task(id: taskKey) {
            if let hit = FilmstripThumbnailCache.shared.cachedImage(for: cacheKey) {
                thumbImage = hit
                return
            }
            thumbImage = nil
            guard let archiveURL,
                  entry.size <= Self.maxAutoThumbBytes,
                  (!entry.isEncrypted || (password != nil && password?.isEmpty == false)) else {
                return
            }
            let key = cacheKey
            await ThumbnailExtractionLimiter.shared.acquire()
            defer { Task { await ThumbnailExtractionLimiter.shared.release() } }
            guard !Task.isCancelled else { return }
            guard let cached = try? await PreviewCacheManager.shared.cachedFileURL(
                for: archiveURL,
                entry: entry,
                password: password,
                codePage: codePage,
                explicitType: explicitType
            ) else { return }
            guard !Task.isCancelled else { return }
            let img: NSImage? = await Task.detached(priority: .utility) {
                FilmstripThumbnailCache.decodeThumbnail(at: cached, maxPixelSize: 140)
            }.value
            guard !Task.isCancelled, let img else { return }
            FilmstripThumbnailCache.shared.store(img, for: key)
            thumbImage = img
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
    @State private var showHexInspector: Bool = false
    @State private var loadedTextTruncated: Bool = false
    @State private var showRawSource: Bool = false
    @State private var avPlayer: AVPlayer?
    @State private var mediaUnsupported: Bool = false
    @State private var decodeTask: Task<Void, Never>?
    @State private var loadGeneration: UInt64 = 0

    // Zoom & pan state (scale == 1.0 means Fit-to-Window; > 1.0 zooms relative to fit)
    @State private var zoomScale: CGFloat = 1.0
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
        return viewModel.displayedEntries.filter({ !$0.isDirectory }).count >= 2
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
                ZStack {
                    stageArea
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if canNavigatePrevNext {
                        HStack {
                            navArrowButton(systemName: "chevron.left") {
                                viewModel.selectPreviousPreviewItem()
                            }
                            Spacer()
                            navArrowButton(systemName: "chevron.right") {
                                viewModel.selectNextPreviewItem()
                            }
                        }
                        .padding(.horizontal, 18)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if viewModel.imageEntriesInCurrentView.count >= 2 {
                    ImageFilmstripBar(viewModel: viewModel, darkAppearance: true)
                }

                bottomHintBar
            }
        }
        .onAppear {
            if let url = viewModel.previewFileURL {
                loadContent(from: url, entry: currentEntry)
            }
            installKeyMonitor()
        }
        .onChange(of: viewModel.previewEntryID) { _, _ in
            if viewModel.previewFileURL == nil {
                resetState()
            }
        }
        .onChange(of: viewModel.previewFileURL) { _, newURL in
            loadContent(from: newURL, entry: currentEntry)
        }
        .onChange(of: isActualSizeMode) { _, actual in
            if actual && !fullResLoaded,
               let url = viewModel.previewFileURL,
               let entry = currentEntry,
               entry.isImageFile,
               animatedImageURL == nil {
                loadFullRes(from: url)
            }
        }
        .onDisappear {
            removeKeyMonitor()
            loadGeneration &+= 1
            decodeTask?.cancel()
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
                        Text("\(pos.index) / \(pos.total)")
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
                    lightboxBarButton(label: "−", help: L10n.s("缩小")) {
                        isActualSizeMode = false
                        zoomScale = max(0.5, zoomScale - 0.25)
                        if zoomScale <= 1.0 { panOffset = .zero; dragStartOffset = .zero }
                    }
                    Button {
                        toggleFitOrActual()
                    } label: {
                        Text(isActualSizeMode ? "1:1" : (zoomScale == 1.0 ? L10n.s("适应") : "\(Int((zoomScale * 100).rounded()))%"))
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.s("适应窗口（双击图片也可切换）"))

                    lightboxBarButton(label: "+", help: L10n.s("放大")) {
                        isActualSizeMode = false
                        zoomScale = min(5.0, zoomScale + 0.25)
                        if !fullResLoaded, let url = viewModel.previewFileURL {
                            loadFullRes(from: url)
                        }
                    }
                }
                .padding(2)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if let entry = currentEntry,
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
                .help(showRawSource ? L10n.s("切换为渲染视图") : L10n.s("切换为源码视图"))
            } else if hexPreview != nil {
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
                .help(showHexInspector ? L10n.s("返回快速预览") : L10n.s("十六进制查看"))
            }

            if let url = viewModel.previewFileURL, let entry = currentEntry {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(L10n.s("用默认应用打开"))

                Button {
                    QuickLookCoordinator.shared.showPreview(url: url, title: entry.name)
                } label: {
                    Image(systemName: "eye")
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(L10n.s("系统 Quick Look"))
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
            .help("Esc / Space")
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
        .help(help)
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
            } else if viewModel.isLoadingPreview {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.regular)
                        .colorScheme(.dark)
                    Text(L10n.s("正在按需流式提取预览…"))
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.75))
                }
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
            } else if viewModel.previewEntryID == entry.id, let url = viewModel.previewFileURL {
                stageBody(for: entry, cachedURL: url)
            } else {
                ProgressView().controlSize(.regular).colorScheme(.dark)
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
        } else if entry.isImageFile, let img = loadedImage {
            if isActualSizeMode {
                ScrollView([.horizontal, .vertical]) {
                    Image(nsImage: img)
                        .resizable()
                        .frame(
                            width: imagePixelSize?.width ?? img.size.width,
                            height: imagePixelSize?.height ?? img.size.height
                        )
                        .padding(24)
                        .onTapGesture(count: 2) {
                            toggleFitOrActual()
                        }
                }
            } else {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .scaleEffect(zoomScale)
                    .offset(panOffset)
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                guard zoomScale > 1.0 else { return }
                                panOffset = CGSize(
                                    width: dragStartOffset.width + value.translation.width,
                                    height: dragStartOffset.height + value.translation.height
                                )
                            }
                            .onEnded { _ in
                                dragStartOffset = panOffset
                            }
                    )
                    .onTapGesture(count: 2) {
                        toggleFitOrActual()
                    }
            }
        } else if entry.isImageFile && !imageDecodeFailed {
            ProgressView().controlSize(.regular).colorScheme(.dark)
        } else if entry.isTextLikeFile && !textIsBinaryFallback {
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
                            ScrollView([.vertical, .horizontal]) {
                                Text(text)
                                    .font(.system(size: 12, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(16)
                            }
                            .background(Color(nsColor: .textBackgroundColor))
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
                    ScrollView([.vertical, .horizontal]) {
                        Text(text)
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    }
                    .background(Color(nsColor: .textBackgroundColor))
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
                        Button(L10n.s("穿透打开嵌套包")) {
                            closeLightbox()
                            Task { await viewModel.drillIntoNestedArchive(entry) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Button(L10n.s("用默认应用打开")) {
                        NSWorkspace.shared.open(cachedURL)
                    }
                    .buttonStyle(.bordered)
                    Button(L10n.s("系统 Quick Look")) {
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
            parts.append(formatByteCount(entry.size))
            if let ratio = entry.compressionRatio {
                parts.append("\(formatByteCount(entry.packedSize)) (\(Int((ratio * 100).rounded()))%)")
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
        showHexInspector = false
        loadedTextTruncated = false
        showRawSource = false
        mediaUnsupported = false
        zoomScale = 1.0
        isActualSizeMode = false
        panOffset = .zero
        dragStartOffset = .zero
    }

    private func loadContent(from url: URL?, entry: ArchiveEntry?) {
        resetState()
        let gen = loadGeneration
        guard let url, let entry else { return }

        if entry.isImageFile {
            let isRAW = entry.isCameraRAWFile
            let checkAnimated = entry.isAnimatedImageCandidate
            decodeTask = Task.detached(priority: .userInitiated) {
                let decoded = PreviewInspectorView.decodeDisplayImage(
                    at: url,
                    maxPixelSize: 2800,
                    isRAW: isRAW,
                    checkAnimated: checkAnimated
                )
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard !Task.isCancelled, self.loadGeneration == gen else { return }
                    switch decoded {
                    case .animated(let size, let frameCount):
                        self.animatedImageURL = url
                        self.animatedFrameCount = frameCount
                        self.imagePixelSize = size
                        self.fullResLoaded = true
                    case .staticImage(let cg, let size, let isFull, _):
                        self.loadedImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                        self.imagePixelSize = size
                        self.fullResLoaded = isFull
                    case .failed:
                        if let fallback = NSImage(contentsOf: url) {
                            self.loadedImage = fallback
                            self.imagePixelSize = fallback.size
                            self.fullResLoaded = true
                        } else {
                            self.imageDecodeFailed = true
                        }
                    }
                }
            }
        } else if entry.isTextLikeFile || entry.isRTFFile {
            let isMarkdown = entry.isMarkdownFile
            let isSubtitle = entry.isSubtitleFile
            let isTabular = entry.isTabularFile
            let isTSV = entry.fileExtension == "tsv"
            let fileExt = entry.fileExtension
            let entrySize = entry.size
            let isMediaExt = entry.isVideoFile || entry.isAudioFile
            let preferredCP = viewModel.codePage
            decodeTask = Task.detached(priority: .userInitiated) {
                let result = PreviewInspectorView.readTextPreview(at: url, maxBytes: 512 * 1024, preferredCodePage: preferredCP)
                if result.isBinary {
                    if isMediaExt {
                        let asset = AVURLAsset(url: url)
                        let playable = (try? await asset.load(.isPlayable)) ?? false
                        let hex = playable ? nil : HexPreviewModel.inspect(at: url, totalBytes: entrySize)
                        guard !Task.isCancelled else { return }
                        await MainActor.run {
                            guard !Task.isCancelled, self.loadGeneration == gen else { return }
                            self.textIsBinaryFallback = true
                            self.hexPreview = hex
                            if playable {
                                self.avPlayer = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                                self.mediaUnsupported = false
                            } else {
                                self.avPlayer = nil
                                self.mediaUnsupported = true
                            }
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
                let asset = AVURLAsset(url: url)
                let playable = (try? await asset.load(.isPlayable)) ?? false
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard !Task.isCancelled, self.loadGeneration == gen else { return }
                    if playable {
                        self.avPlayer = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                        self.mediaUnsupported = false
                    } else {
                        self.avPlayer = nil
                        self.mediaUnsupported = true
                    }
                }
            }
        } else if !entry.isPDFFile && !entry.isFontFile && !entry.isKnownArchiveFile {
            let entrySize = entry.size
            decodeTask = Task.detached(priority: .utility) {
                let hex = HexPreviewModel.inspect(at: url, totalBytes: entrySize)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard !Task.isCancelled, self.loadGeneration == gen else { return }
                    self.hexPreview = hex
                }
            }
        }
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
            if let responder = event.window?.firstResponder, responder is NSTextView {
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
                isActualSizeMode = false
                zoomScale = min(5.0, zoomScale + 0.25)
                if !fullResLoaded, let url = viewModel.previewFileURL {
                    loadFullRes(from: url)
                }
                return nil
            case 27, 78: // '-' / Keypad '-'
                guard currentEntry?.isImageFile == true, loadedImage != nil, animatedImageURL == nil else { return event }
                isActualSizeMode = false
                zoomScale = max(0.5, zoomScale - 0.25)
                if zoomScale <= 1.0 { panOffset = .zero; dragStartOffset = .zero }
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
