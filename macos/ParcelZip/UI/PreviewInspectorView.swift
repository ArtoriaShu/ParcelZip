import AVFoundation
import AVKit
import AppKit
import ImageIO
import PDFKit
@preconcurrency import Quartz
import SwiftUI

final class CachedDisplayImage: @unchecked Sendable {
    let image: NSImage?
    let animatedURL: URL?
    let animatedFrameCount: Int
    let originalPixelSize: CGSize?
    let isFullRes: Bool
    let cameraModel: String?

    init(
        image: NSImage?,
        animatedURL: URL?,
        animatedFrameCount: Int,
        originalPixelSize: CGSize?,
        isFullRes: Bool,
        cameraModel: String?
    ) {
        self.image = image
        self.animatedURL = animatedURL
        self.animatedFrameCount = animatedFrameCount
        self.originalPixelSize = originalPixelSize
        self.isFullRes = isFullRes
        self.cameraModel = cameraModel
    }
}

final class PreviewDisplayImageCache: @unchecked Sendable {
    static let shared = PreviewDisplayImageCache()

    private let cache: NSCache<NSString, CachedDisplayImage> = {
        let c = NSCache<NSString, CachedDisplayImage>()
        c.countLimit = 44
        c.totalCostLimit = 180 * 1024 * 1024
        return c
    }()

    private func makeKey(url: URL, maxPixelSize: Int) -> NSString {
        "\(url.path)|\(maxPixelSize)" as NSString
    }

    func cached(for url: URL, maxPixelSize: Int) -> CachedDisplayImage? {
        cache.object(forKey: makeKey(url: url, maxPixelSize: maxPixelSize))
    }

    func store(_ item: CachedDisplayImage, for url: URL, maxPixelSize: Int) {
        let cost: Int
        if let cg = item.image?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            cost = cg.bytesPerRow * cg.height
        } else {
            cost = 64 * 1024
        }
        cache.setObject(item, forKey: makeKey(url: url, maxPixelSize: maxPixelSize), cost: cost)
    }

    func clear() {
        cache.removeAllObjects()
    }
}

/// Soft drop shadow under a previewed picture. Shadowing the picture itself makes SwiftUI blur a
/// multi-megapixel bitmap offscreen on every selection change; a layer with an explicit shadow path
/// is drawn by Core Animation directly and costs next to nothing.
private struct PZImageShadow: NSViewRepresentable {
    final class ShadowView: NSView {
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.masksToBounds = false
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = 0.16
            layer?.shadowRadius = 12
            layer?.shadowOffset = CGSize(width: 0, height: -6)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if bounds.width > 0 && bounds.height > 0 {
                let r = min(4, bounds.width / 2, bounds.height / 2)
                layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: r, cornerHeight: r, transform: nil)
            } else {
                layer?.shadowPath = nil
            }
            CATransaction.commit()
        }
    }
    func makeNSView(context: Context) -> ShadowView { ShadowView() }
    func updateNSView(_ view: ShadowView, context: Context) { view.needsLayout = true }
}

public struct PreviewInspectorView: View {
    @ObservedObject public var viewModel: ArchiveDocumentViewModel
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.displayScale) private var displayScale
    public let isExpandedLayout: Bool
    public let onToggleExpandedLayout: () -> Void
    public let onSelectProportion: (CGFloat) -> Void
    /// False while this inspector is hidden (collapsed preview panel, or the side panel while the gallery shows its
    /// own inspector). An inactive inspector stops playback, drops decoded content and does not decode anything.
    public let isActive: Bool

    @State private var turns = 0
    @State private var showDetails = true
    @State private var loadedImage: NSImage?
    @State private var animatedImageURL: URL?
    @State private var animatedFrameCount: Int = 0
    @State private var imageDecodeFailed: Bool = false
    @State private var fullResLoaded: Bool = false
    @State private var imagePixelSize: CGSize?
    @State private var cameraModel: String?
    @State private var loadedText: String?
    @State private var textIsBinaryFallback: Bool = false
    @State private var parsedMarkdownBlocks: [MarkdownBlock]?
    @State private var parsedSubtitleDocument: ParsedSubtitleDocument?
    @State private var parsedTabularData: ParsedTabularData?
    @State private var hexPreview: HexPreviewModel?
    /// The file's name says nothing, but its content is readable text.
    @State private var sniffedAsText: Bool = false
    @State private var isProbingContent: Bool = false
    @State private var webMediaURL: URL?
    @State private var midiURL: URL?
    @State private var showHexInspector: Bool = false
    @State private var loadedTextTruncated: Bool = false
    @State private var markdownShowSource: Bool = false
    @State private var avPlayer: AVPlayer?
    @State private var isCheckingMedia: Bool = false
    @State private var mediaUnsupported: Bool = false
    @State private var zoomActualSize: Bool = false
    @State private var decodeTask: Task<Void, Never>?
    @State private var slowDecodeTask: Task<Void, Never>?
    @State private var isDecodingSlowly: Bool = false
    @State private var loadGeneration: UInt64 = 0
    @State private var loadedPreviewURL: URL?
    @State private var loadedPreviewEntryID: String?

    public init(
        viewModel: ArchiveDocumentViewModel,
        isExpandedLayout: Bool = false,
        onToggleExpandedLayout: @escaping () -> Void = {},
        onSelectProportion: @escaping (CGFloat) -> Void = { _ in },
        isActive: Bool = true
    ) {
        self.viewModel = viewModel
        self.isActive = isActive
        self.isExpandedLayout = isExpandedLayout
        self.onToggleExpandedLayout = onToggleExpandedLayout
        self.onSelectProportion = onSelectProportion
    }

    private var previewToken: String {
        "\(viewModel.previewEntryID ?? "")|\(viewModel.previewFileURL?.path ?? "")"
    }

    /// Changes when non-image content becomes ready (or the selection moves to
    /// a different kind of item), triggering a soft fade-in. Image flips are
    /// excluded: they crossfade on their own and must not dip to transparent.
    private var contentRevealKey: String {
        guard let entry = viewModel.primarySelectedEntry else { return "none" }
        if entry.isDirectory { return "dir:\(entry.id)" }
        let state = viewModel.previewSkippedTooLarge ? "large"
            : viewModel.previewNeedsPassword ? "locked"
            : viewModel.previewErrorMessage != nil ? "error"
            : "ok"
        if entry.isImageFile && state == "ok" {
            return imageDecodeFailed ? "image-fallback:\(entry.id)" : "image"
        }
        let ready = loadedText != nil || avPlayer != nil || webMediaURL != nil || midiURL != nil || hexPreview != nil || mediaUnsupported || textIsBinaryFallback
        return "\(entry.id)|\(state)|\(ready)"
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

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            PZPalette.line.frame(height: 1)
            contentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .pzRevealOnChange(of: contentRevealKey)
            if viewModel.filmstripEntriesInCurrentView.count >= 2 && !viewModel.isLightboxPresented {
                PZPalette.line.frame(height: 1)
                ImageFilmstripBar(viewModel: viewModel, darkAppearance: false)
            }
            if let entry = viewModel.primarySelectedEntry, showDetails {
                PZPalette.line.frame(height: 1)
                metadataFooter(for: entry)
            }
        }
        .pzSuppressImplicitAnimations()
        .background(PZPalette.panel)
        .onAppear {
            if isActive, !viewModel.isLightboxPresented,
               loadedImage == nil && animatedImageURL == nil && loadedText == nil && avPlayer == nil && !mediaUnsupported && !imageDecodeFailed,
               let url = viewModel.previewFileURL {
                loadedPreviewURL = url
                loadedPreviewEntryID = viewModel.previewEntryID
                loadPreviewContent(from: url, entry: resolvedPreviewEntry)
            }
        }
        .onChange(of: previewToken) { _, _ in
            turns = 0
            if viewModel.previewFileURL == nil {
                loadedPreviewURL = nil
                loadedPreviewEntryID = nil
                resetDecodedState()
            } else if isActive && !viewModel.isLightboxPresented {
                let newURL = viewModel.previewFileURL
                let newEntry = resolvedPreviewEntry
                if loadedPreviewURL != newURL || loadedPreviewEntryID != newEntry?.id {
                    loadedPreviewURL = newURL
                    loadedPreviewEntryID = newEntry?.id
                    loadPreviewContent(from: newURL, entry: newEntry)
                }
            }
        }
        .onChange(of: viewModel.isLightboxPresented) { _, presented in
            if presented {
                avPlayer?.pause()
            } else if isActive, let url = viewModel.previewFileURL,
                      let entry = resolvedPreviewEntry,
                      (loadedPreviewURL != url || loadedPreviewEntryID != entry.id) {
                loadedPreviewURL = url
                loadedPreviewEntryID = entry.id
                loadPreviewContent(from: url, entry: entry)
            }
        }
        .onChange(of: isActive) { _, active in
            if !active {
                // Hidden: stop the player and release decoded content so nothing plays or decodes off screen.
                loadedPreviewURL = nil
                loadedPreviewEntryID = nil
                resetDecodedState()
            } else if !viewModel.isLightboxPresented, let url = viewModel.previewFileURL {
                loadedPreviewURL = url
                loadedPreviewEntryID = resolvedPreviewEntry?.id
                loadPreviewContent(from: url, entry: resolvedPreviewEntry)
            }
        }
        .onChange(of: zoomActualSize) { _, isActual in
            if isActual && !fullResLoaded,
               let url = viewModel.previewFileURL,
               let entry = resolvedPreviewEntry,
               entry.isImageFile,
               animatedImageURL == nil {
                loadFullResolutionImage(from: url)
            }
        }
        .onDisappear {
            loadGeneration &+= 1
            decodeTask?.cancel()
            slowDecodeTask?.cancel()
            avPlayer?.pause()
            avPlayer = nil
        }
    }

    private var currentImageIndex: Int? {
        guard let current = viewModel.primarySelectedEntry, current.isImageFile else { return nil }
        return viewModel.imageEntriesInCurrentView.firstIndex(where: { $0.id == current.id })
    }

    private var isPreviewMatchingSelection: Bool {
        guard let selectedID = viewModel.primarySelectedEntry?.id else { return false }
        return viewModel.previewEntryID == selectedID
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            if let entry = viewModel.primarySelectedEntry {
                Text(entry.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PZPalette.t1)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(-1)
                    .pzHelp(entry.normalizedPath)
            } else {
                Text(L10n.s("快速预览"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(PZPalette.t2)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
            }
            if let idx = currentImageIndex {
                let total = viewModel.imageEntriesInCurrentView.count
                let digitCount = max(2, String(total).count)
                let widthTemplate = "\(String(repeating: "8", count: digitCount)) / \(total)"
                ZStack {
                    Text(widthTemplate)
                        .hidden()
                    Text("\(idx + 1) / \(total)")
                }
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 6.5)
                .padding(.vertical, 1.5)
                .background(PZPalette.sub, in: Capsule())
                .overlay(Capsule().strokeBorder(PZPalette.line, lineWidth: 0.75))
                .foregroundStyle(PZPalette.t2)
            }
            Spacer(minLength: 4)
            if viewModel.layout == .gallery {
                if viewModel.primarySelectedEntry?.isImageFile == true {
                    Button {
                        withPZAnimation(PZMotion.snappy) { turns = (turns + 1) % 4 }
                    } label: {
                        Image(systemName: "rotate.right")
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .pzHelp(L10n.s("旋转"))
                    .accessibilityLabel(L10n.s("旋转"))
                }
                Button {
                    withPZAnimation(PZMotion.snappy) { showDetails.toggle() }
                } label: {
                    Image(systemName: showDetails ? "info.circle.fill" : "info.circle")
                        .foregroundStyle(showDetails ? Color.accentColor : Color.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .pzHelp(L10n.s("显示详情"))
                .accessibilityLabel(L10n.s("显示详情"))
            }

            if let entry = viewModel.primarySelectedEntry,
               (entry.isMarkdownFile || entry.isSubtitleFile || entry.isHTMLFile || entry.isTabularFile || entry.isRTFFile) {
                Button {
                    markdownShowSource.toggle()
                } label: {
                    Image(systemName: markdownShowSource ? "doc.richtext" : "chevron.left.forwardslash.chevron.right")
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(!isPreviewMatchingSelection || loadedText == nil)
                .pzHelp(markdownShowSource ? L10n.s("切换为渲染视图") : L10n.s("切换为源码视图"))
                .accessibilityLabel(markdownShowSource ? L10n.s("切换为渲染视图") : L10n.s("切换为源码视图"))
            }

            if let entry = viewModel.primarySelectedEntry,
               (entry.isTextLikeFile || sniffedAsText || entry.isRTFFile || (showHexInspector && hexPreview != nil)) {
                let textToCopy = isPreviewMatchingSelection ? (loadedText ?? (showHexInspector ? hexPreview?.dumpText : nil)) : nil
                Button {
                    if isPreviewMatchingSelection, let textToCopy, !textToCopy.isEmpty {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(textToCopy, forType: .string)
                        viewModel.showToast(L10n.s("已复制文本"))
                    }
                } label: {
                    Image(systemName: "doc.on.doc")
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(!isPreviewMatchingSelection || textToCopy?.isEmpty != false)
                .pzHelp(L10n.s("复制文本"))
                .accessibilityLabel(L10n.s("复制文本"))
            }

            if let entry = viewModel.primarySelectedEntry, entry.isImageFile {
                Button {
                    zoomActualSize.toggle()
                } label: {
                    Image(systemName: zoomActualSize ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(!isPreviewMatchingSelection || loadedImage == nil || animatedImageURL != nil)
                .pzHelp(zoomActualSize ? L10n.s("适应窗口（双击图片也可切换）") : L10n.s("查看原图尺寸 1:1（双击图片也可切换）"))
                .accessibilityLabel(zoomActualSize ? L10n.s("适应窗口（双击图片也可切换）") : L10n.s("查看原图尺寸 1:1（双击图片也可切换）"))
            }

            // Prev / Next sit right next to "…"; controls that come and go with the file type stay to
            // their left, so stepping through files never moves these two buttons.
            HStack(spacing: 2) {
                Button {
                    viewModel.selectPreviousPreviewItem()
                } label: {
                    Image(systemName: "chevron.up")
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .pzHelp(L10n.s("上一项 / 上一张图 (↑)"))
                .accessibilityLabel(L10n.s("上一项 / 上一张图 (↑)"))

                Button {
                    viewModel.selectNextPreviewItem()
                } label: {
                    Image(systemName: "chevron.down")
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .pzHelp(L10n.s("下一项 / 下一张图 (↓)"))
                .accessibilityLabel(L10n.s("下一项 / 下一张图 (↓)"))
            }

            Menu {
                Button {
                    viewModel.toggleLightboxForSelected()
                } label: {
                    Label(settings.useLightboxOnSpacebar ? L10n.s("全窗口预览 (空格)") : L10n.s("全窗口预览"), systemImage: "viewfinder")
                }
                .disabled(viewModel.primarySelectedEntry == nil || viewModel.primarySelectedEntry?.isDirectory == true)

                Button {
                    Task { await viewModel.toggleQuickLookForSelected() }
                } label: {
                    Label(settings.useLightboxOnSpacebar ? L10n.s("系统快速查看") : L10n.s("系统快速查看 (空格)"), systemImage: "eye")
                }
                .disabled(viewModel.primarySelectedEntry == nil || viewModel.primarySelectedEntry?.isDirectory == true)

                Button {
                    if isPreviewMatchingSelection, let url = viewModel.previewFileURL {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label(L10n.s("用默认应用打开"), systemImage: "arrow.up.forward.app")
                }
                .disabled(!isPreviewMatchingSelection || viewModel.previewFileURL == nil || viewModel.primarySelectedEntry?.isDirectory != false)

                Divider()

                Picker(selection: $settings.filmstripContent) {
                    Text(L10n.s("仅图片")).tag(FilmstripContent.images)
                    Text(L10n.s("所有文件")).tag(FilmstripContent.allFiles)
                } label: {
                    Label(L10n.s("缩略图栏"), systemImage: "photo.on.rectangle")
                }

                if viewModel.layout != .gallery {
                    Menu {
                        Button(L10n.s("紧凑预览（26% 宽）")) { onSelectProportion(0.26) }
                        Button(L10n.s("标准预览（40% 宽）")) { onSelectProportion(0.40) }
                        Button(L10n.s("半屏预览（55% 宽）")) { onSelectProportion(0.55) }
                        Button(L10n.s("沉浸大图（72% 宽）")) { onSelectProportion(0.72) }
                    } label: {
                        Label(L10n.s("预览区占比"), systemImage: "rectangle.split.2x1")
                    }

                    Button(isExpandedLayout ? L10n.s("恢复三栏布局") : L10n.s("隐藏侧边栏 · 专注看图")) {
                        onToggleExpandedLayout()
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .frame(width: 22, height: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .pzHelp(L10n.s("更多"))
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(PZPalette.panel)
    }

    @ViewBuilder
    private var contentArea: some View {
        if let entry = viewModel.primarySelectedEntry {
            if entry.isDirectory {
                VStack(spacing: 10) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(.blue.opacity(0.8))
                    Text(entry.name)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    Button(L10n.s("进入此文件夹")) {
                        viewModel.navigateToDirectory(entry.normalizedPath)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            } else if viewModel.previewSkippedTooLarge {
                largeFileGuardCard(for: entry)
            } else if viewModel.previewNeedsPassword {
                VStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Color.orange.opacity(0.14))
                            .frame(width: 56, height: 56)
                        Image(systemName: "lock.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(.orange)
                    }
                    Text(L10n.s("加密文件预览"))
                        .font(.system(size: 14, weight: .semibold))
                    Text(L10n.s("输入密码后即可在包内直接上下翻图、预览文本或视频。"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if let err = viewModel.previewErrorMessage {
                        Text(err)
                            .font(.system(size: 11))
                            .foregroundStyle(.red)
                    }
                    Button(L10n.s("输入密码解锁预览")) {
                        viewModel.unlockAndPreviewSelected()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(20)
            } else if let err = viewModel.previewErrorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 28))
                        .foregroundStyle(.orange)
                    Text(L10n.s("无法预览此文件"))
                        .font(.system(size: 13, weight: .semibold))
                    Text(err)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            } else if let url = viewModel.previewFileURL, let activeEntry = resolvedPreviewEntry {
                ZStack {
                    previewContentBody(for: activeEntry, cachedURL: url)
                    if viewModel.isLoadingPreview || isDecodingSlowly {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text(L10n.s("正在加载预览…"))
                                .font(.system(size: 11, weight: .medium))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if viewModel.isLoadingPreview {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.regular)
                    Text(L10n.s("正在加载预览…"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Color.black.opacity(0.035)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 36))
                    .foregroundStyle(.tertiary)
                Text(L10n.s("选中任意文件即可预览"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(L10n.s("按 ↑↓ 切换文件，按空格键快速查看"))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(20)
        }
    }

    private func largeFileGuardCard(for entry: ArchiveEntry) -> some View {
        let space = NestedWorkspaceManager.shared.checkDiskSpace(requiredBytes: entry.size)
        return VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
                    .frame(width: 56, height: 56)
                Image(systemName: entry.isPotentiallyNestedArchive ? "square.stack.3d.down.right.fill" : "doc.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(Color.accentColor)
            }
            Text(entry.name)
                .font(.system(size: 13.5, weight: .semibold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text(L10n.f("文件体积为 %@，为避免占用临时空间与等待，默认不自动提取预览。", formatByteCount(entry.size)))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 6) {
                Image(systemName: space.isSufficient ? "internaldrive" : "exclamationmark.triangle.fill")
                    .foregroundStyle(space.isSufficient ? Color.secondary : Color.red)
                Text(L10n.f("临时盘可用：%@", formatByteCount(space.availableBytes)))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(space.isSufficient ? Color.secondary : Color.red)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.05), in: Capsule())

            VStack(spacing: 8) {
                if entry.isPotentiallyNestedArchive {
                    Button {
                        Task { await viewModel.drillIntoNestedArchive(entry) }
                    } label: {
                        Label(L10n.s("打开内层压缩包"), systemImage: "square.stack.3d.down.right")
                            .frame(maxWidth: 210)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!space.isSufficient)

                    Button {
                        viewModel.recursiveExtractCurrentArchive()
                    } label: {
                        Label(L10n.s("逐层解压全部内容"), systemImage: "arrow.down.to.line.compact")
                            .frame(maxWidth: 210)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!space.isSufficient)
                }
                HStack(spacing: 8) {
                    Button(L10n.s("提取并预览")) {
                        viewModel.forcePreviewSelected()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!space.isSufficient)

                    Button(L10n.s("提取到…")) {
                        viewModel.extractToChosenFolder(selectedOnly: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(20)
    }

    @ViewBuilder
    private func previewContentBody(for entry: ArchiveEntry, cachedURL: URL) -> some View {
        if entry.isImageFile, let animURL = animatedImageURL {
            animatedImageBody(for: entry, url: animURL)
                .id(animURL)
                .transition(.opacity)
        } else if entry.isImageFile, let img = loadedImage {
            // New identity per decoded image: the outgoing image stays on
            // screen until the next one is ready, then the two crossfade.
            staticImageBody(for: entry, image: img)
                .id(ObjectIdentifier(img))
                .transition(.opacity)
        } else if entry.isImageFile && imageDecodeFailed {
            inlineQuickLookContainer(for: entry, cachedURL: cachedURL)
        } else if entry.isImageFile {
            VStack(spacing: 10) {
                ProgressView().controlSize(.regular)
                Text(entry.isCameraRAWFile ? L10n.s("正在解码相机 RAW 预览…") : L10n.s("正在解码图片…"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.secondary.opacity(0.08))
                    }
                    if entry.isMarkdownFile && !markdownShowSource, let blocks = parsedMarkdownBlocks {
                        MarkdownPreviewView(blocks: blocks)
                    } else if entry.isSubtitleFile && !markdownShowSource, let doc = parsedSubtitleDocument {
                        SubtitlePreviewView(document: doc)
                    } else if entry.isTabularFile && !markdownShowSource, let table = parsedTabularData {
                        TabularPreviewView(data: table)
                    } else if entry.isHTMLFile && !markdownShowSource {
                        SandboxedHTMLPreviewView(html: text)
                            .background(Color(nsColor: .textBackgroundColor))
                    } else {
                        CodeTextView(text: text, fileName: entry.name)
                    }
                }
            } else {
                ProgressView()
                    .controlSize(.regular)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if entry.isRTFFile {
            if markdownShowSource, let text = loadedText {
                CodeTextView(text: text, fileName: entry.name)
            } else {
                RTFPreviewView(url: cachedURL)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if entry.isFontFile {
            FontPreviewView(url: cachedURL, fileName: entry.name)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if (entry.isVideoFile || entry.isAudioFile) {
            if let player = avPlayer {
                AVPlayerKitView(player: player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(8)
            } else if let webMediaURL, !viewModel.isLightboxPresented {
                WebMediaPreviewView(url: webMediaURL)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(8)
            } else if let midiURL, !viewModel.isLightboxPresented {
                MIDIPreviewView(url: midiURL, fileName: entry.name)
            } else if mediaUnsupported {
                unsupportedMediaCard(for: entry, cachedURL: cachedURL)
            } else {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.regular)
                    Text(L10n.s("正在加载媒体预览…"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if entry.isPDFFile {
            PDFKitPreviewView(url: cachedURL)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if entry.isKnownArchiveFile {
            nestedArchiveCard(for: entry, cachedURL: cachedURL)
        } else if isProbingContent {
            ProgressView()
                .controlSize(.regular)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            inlineQuickLookContainer(for: entry, cachedURL: cachedURL)
        }
    }

    private func animatedImageBody(for entry: ArchiveEntry, url: URL) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if entry.fileExtension == "gif" {
                    AnimatedGIFNSView(url: url)
                } else {
                    AnimatedCGImageView(url: url)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(10)

            HStack(spacing: 5) {
                Text(entry.fileExtension.uppercased())
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                if let px = imagePixelSize {
                    Text("\(Int(px.width)) × \(Int(px.height)) px")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                }
                if animatedFrameCount > 1 {
                    Text("· \(animatedFrameCount)f")
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(PZPalette.stage)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(PZPalette.line, lineWidth: 0.75)
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func staticImageBody(for entry: ArchiveEntry, image img: NSImage) -> some View {
        let sideways = turns % 2 != 0
        let scale = max(displayScale, 1)
        let actualW = (imagePixelSize?.width ?? img.size.width) / scale
        let actualH = (imagePixelSize?.height ?? img.size.height) / scale
        return ZStack(alignment: .bottomTrailing) {
            if zoomActualSize {
                GeometryReader { proxy in
                    ScrollView([.horizontal, .vertical]) {
                        ZStack {
                            Image(nsImage: img)
                                .resizable()
                                .frame(width: actualW, height: actualH)
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                .background(PZImageShadow())
                                .rotationEffect(.degrees(Double(turns) * 90))
                        }
                        .frame(
                            width: sideways ? actualH : actualW,
                            height: sideways ? actualW : actualH
                        )
                        .padding(14)
                        .frame(
                            minWidth: proxy.size.width,
                            minHeight: proxy.size.height,
                            alignment: .center
                        )
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) {
                            zoomActualSize.toggle()
                        }
                    }
                }
            } else {
                GeometryReader { proxy in
                    let pad: CGFloat = 24
                    let availW = max(1, proxy.size.width - pad)
                    let availH = max(1, proxy.size.height - pad)
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .background(PZImageShadow())
                        .frame(
                            maxWidth: sideways ? availH : availW,
                            maxHeight: sideways ? availW : availH
                        )
                        .rotationEffect(.degrees(Double(turns) * 90))
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) {
                            zoomActualSize.toggle()
                        }
                }
            }

            if let px = imagePixelSize {
                HStack(spacing: 5) {
                    if entry.isCameraRAWFile {
                        Text("RAW")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(PZPalette.brand)
                    }
                    Text("\(Int(px.width)) × \(Int(px.height)) px\(zoomActualSize ? " · 1:1" : "")")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(PZPalette.t1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(PZPalette.pop.opacity(0.92), in: Capsule())
                .overlay(Capsule().strokeBorder(PZPalette.line, lineWidth: 0.75))
                .shadow(color: .black.opacity(0.08), radius: 4, y: 1)
                .padding(10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(PZPalette.stage)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(PZPalette.line, lineWidth: 0.75)
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func unsupportedMediaCard(for entry: ArchiveEntry, cachedURL: URL) -> some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.secondary.opacity(0.12))
                    .frame(width: 56, height: 56)
                Image(systemName: entry.isAudioFile ? "waveform" : "film")
                    .font(.system(size: 24))
                    .foregroundStyle(.secondary)
            }
            Text(entry.name)
                .font(.system(size: 13.5, weight: .semibold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text(L10n.s("系统内置播放器暂不支持此媒体格式或编码，可使用默认应用打开或空格快速查看。"))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 8) {
                if entry.isPotentiallyNestedArchive {
                    Button(L10n.s("打开内层压缩包")) {
                        Task { await viewModel.drillIntoNestedArchive(entry) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                Button(L10n.s("用默认应用打开")) {
                    NSWorkspace.shared.open(cachedURL)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(L10n.s("快速查看 (空格)")) {
                    QuickLookCoordinator.shared.showPreview(url: cachedURL, title: entry.name)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(20)
    }

    private func nestedArchiveCard(for entry: ArchiveEntry, cachedURL: URL) -> some View {
        VStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: cachedURL.path))
                .resizable()
                .frame(width: 64, height: 64)
            Text(entry.name)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
            HStack(spacing: 8) {
                Button(L10n.s("打开内层压缩包")) {
                    Task { await viewModel.drillIntoNestedArchive(entry) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button(L10n.s("快速查看 (空格)")) {
                    QuickLookCoordinator.shared.showPreview(url: cachedURL, title: entry.name)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private func inlineQuickLookContainer(for entry: ArchiveEntry, cachedURL: URL) -> some View {
        VStack(spacing: 0) {
            if showHexInspector, let hex = hexPreview {
                HexPreviewView(model: hex)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !viewModel.isLightboxPresented {
                InlineQuickLookView(url: cachedURL)
                    .id(cachedURL)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    inlineQuickLookActions(for: entry, cachedURL: cachedURL)
                }
                .fixedSize(horizontal: true, vertical: false)

                VStack(alignment: .leading, spacing: 6) {
                    inlineQuickLookActions(for: entry, cachedURL: cachedURL)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .controlSize(.small)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
        }
    }

    @ViewBuilder
    private func inlineQuickLookActions(for entry: ArchiveEntry, cachedURL: URL) -> some View {
        if entry.isPotentiallyNestedArchive {
            Button {
                Task { await viewModel.drillIntoNestedArchive(entry) }
            } label: {
                Text(L10n.s("打开内层压缩包"))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.borderedProminent)
        }
        if hexPreview != nil {
            Button {
                showHexInspector.toggle()
            } label: {
                PZStableLabel(showHexInspector ? L10n.s("返回快速预览") : L10n.s("十六进制查看"),
                              variants: [L10n.s("返回快速预览"), L10n.s("十六进制查看")])
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.bordered)
        }
        Button {
            NSWorkspace.shared.open(cachedURL)
        } label: {
            Text(L10n.s("用默认应用打开"))
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.bordered)

        Button {
            QuickLookCoordinator.shared.showPreview(url: cachedURL, title: entry.name)
        } label: {
            Text(L10n.s("快速查看 (空格)"))
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.bordered)
    }

    private func metadataRow(icon: String, label: String, value: String, monospaced: Bool = false, secondaryValue: String? = nil, muted: Bool = false) -> some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(PZPalette.t3)
                    .frame(width: 13, alignment: .center)
                Text(label)
                    .font(.system(size: 11.5))
                    .foregroundStyle(PZPalette.t2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(width: 92, alignment: .leading)

            HStack(spacing: 4) {
                Text(value)
                    .font(monospaced ? .system(size: 11.5, design: .monospaced) : .system(size: 11.5).monospacedDigit())
                    .foregroundStyle(muted ? PZPalette.t3 : PZPalette.t1)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let secondaryValue, !secondaryValue.isEmpty {
                    Text(secondaryValue)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(PZPalette.t3)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 18, alignment: .leading)
    }

    private func metadataFooter(for entry: ArchiveEntry) -> some View {
        let firstRowLabel = entry.isImageFile ? L10n.s("分辨率") : L10n.s("格式")
        let firstRowIcon = entry.isImageFile ? "viewfinder" : "doc"
        let firstRowValue: String
        let firstRowMuted: Bool
        if entry.isImageFile {
            if let px = imagePixelSize {
                let res = L10n.f("%d × %d 像素", Int(px.width), Int(px.height))
                if let cam = cameraModel, !cam.isEmpty {
                    firstRowValue = "\(res) · \(cam)"
                } else {
                    firstRowValue = res
                }
                firstRowMuted = false
            } else {
                firstRowValue = "—"
                firstRowMuted = true
            }
        } else {
            firstRowValue = entry.isDirectory
                ? L10n.s("文件夹")
                : (entry.fileExtension.isEmpty ? "—" : entry.fileExtension.uppercased())
            firstRowMuted = !entry.isDirectory && entry.fileExtension.isEmpty
        }

        let packedSize = entry.isDirectory ? nil : entry.packedSize
        let packedValue = packedSize.map { formatByteCount($0) } ?? "—"
        let ratioText: String? = (!entry.isDirectory && entry.compressionRatio != nil)
            ? "(\(Int(((entry.compressionRatio ?? 0) * 100).rounded()))%)"
            : nil
        let methodValue = (entry.method?.isEmpty == false) ? entry.method! : "—"
        let crcValue = (entry.crc?.isEmpty == false) ? entry.crc! : "—"

        return VStack(alignment: .leading, spacing: 6) {
            Text(L10n.s("属性"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(PZPalette.t3)
                .tracking(0.2)

            VStack(alignment: .leading, spacing: 2.5) {
                metadataRow(icon: firstRowIcon, label: firstRowLabel, value: firstRowValue, muted: firstRowMuted)
                metadataRow(icon: "internaldrive", label: L10n.s("原始大小"), value: entry.formattedSize + (entry.uncompressedSize.map { $0 >= 1024 ? " (\($0) B)" : "" } ?? ""), muted: entry.isDirectory || entry.uncompressedSize == nil)
                metadataRow(icon: "archivebox", label: L10n.s("压缩后"), value: packedValue, secondaryValue: ratioText, muted: packedSize == nil)
                metadataRow(icon: "gearshape", label: L10n.s("方式"), value: methodValue, muted: entry.method?.isEmpty != false)
                metadataRow(icon: "number", label: "CRC32", value: crcValue, monospaced: true, muted: entry.crc?.isEmpty != false)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, minHeight: 136, maxHeight: 136, alignment: .topLeading)
        .background(PZPalette.panel)
    }

    // MARK: - Off-Main-Thread Decoding (Images, RAW, Animated, Text, Media)

    private func resetDecodedState() {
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
        imageDecodeFailed = false
        fullResLoaded = false
        imagePixelSize = nil
        cameraModel = nil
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
        markdownShowSource = false
        isCheckingMedia = false
        mediaUnsupported = false
        zoomActualSize = false
    }

    private func clearNonImageDecodedState() {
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
        markdownShowSource = false
        isCheckingMedia = false
        mediaUnsupported = false
    }

    private func applyCachedImage(_ cached: CachedDisplayImage) {
        clearNonImageDecodedState()
        loadedImage = cached.image
        animatedImageURL = cached.animatedURL
        animatedFrameCount = cached.animatedFrameCount
        imagePixelSize = cached.originalPixelSize
        fullResLoaded = cached.isFullRes
        cameraModel = cached.cameraModel
        imageDecodeFailed = false
        zoomActualSize = false
        isDecodingSlowly = false
    }

    private func loadPreviewContent(from url: URL?, entry: ArchiveEntry?) {
        guard let url, let entry else {
            resetDecodedState()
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

            // Zero-latency synchronous RAM cache hit!
            if let hit = PreviewDisplayImageCache.shared.cached(for: url, maxPixelSize: 2200) {
                withPZAnimation(PZMotion.previewSwap) { applyCachedImage(hit) }
                return
            }

            // Stale-while-revalidate: keep previous image visible while decoding the next image!
            let hadVisibleImage = (loadedImage != nil || animatedImageURL != nil)
            if !hadVisibleImage {
                clearNonImageDecodedState()
                imageDecodeFailed = false
                zoomActualSize = false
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
                let cached = Self.decodeAndCacheDisplayImage(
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
                        self.clearNonImageDecodedState()
                        self.loadedImage = nil
                        self.animatedImageURL = nil
                        self.animatedFrameCount = 0
                        self.imagePixelSize = nil
                        self.cameraModel = nil
                        self.fullResLoaded = false
                        self.zoomActualSize = false
                        self.imageDecodeFailed = true
                    }
                }
            }
            return
        }

        resetDecodedState()
        let gen = loadGeneration

        if entry.isTextLikeFile || entry.isRTFFile {
            let isMarkdown = entry.isMarkdownFile
            let isSubtitle = entry.isSubtitleFile
            let isTabular = entry.isTabularFile
            let isTSV = entry.fileExtension == "tsv"
            let fileExt = entry.fileExtension
            let entrySize = entry.uncompressedSize
            let preferredCP = viewModel.codePage
            decodeTask = Task.detached(priority: .userInitiated) {
                let result = Self.readTextPreview(at: url, maxBytes: 512 * 1024, preferredCodePage: preferredCP)
                if result.isBinary {
                    if entry.isVideoFile || entry.isAudioFile {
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
                let blocks = (isMarkdown && result.text != nil)
                    ? MarkdownBlockParser.parse(result.text ?? "")
                    : nil
                let subDoc = (isSubtitle && result.text != nil)
                    ? SubtitleParser.parse(result.text ?? "", fileExtension: fileExt)
                    : nil
                let tabData = (isTabular && result.text != nil)
                    ? ParsedTabularData.parse(result.text ?? "", isTSV: isTSV)
                    : nil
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
            isCheckingMedia = true
            decodeTask = Task {
                let media = await PreviewMediaSource.resolve(url)
                guard !Task.isCancelled, self.loadGeneration == gen else { return }
                self.isCheckingMedia = false
                self.applyMedia(media)
            }
        } else if !entry.isPDFFile && !entry.isFontFile && !entry.isKnownArchiveFile {
            let entrySize = entry.uncompressedSize
            let sniffsText = entry.allowsTextSniffing
            let preferredCP = viewModel.codePage
            isProbingContent = sniffsText
            decodeTask = Task.detached(priority: .userInitiated) {
                if sniffsText, PreviewTextSniffer.isLikelyText(at: url) {
                    let result = Self.readTextPreview(at: url, maxBytes: 512 * 1024, preferredCodePage: preferredCP)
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

    nonisolated static func decodeAndCacheDisplayImage(
        at url: URL,
        maxPixelSize: Int,
        isRAW: Bool,
        checkAnimated: Bool
    ) -> CachedDisplayImage? {
        if let hit = PreviewDisplayImageCache.shared.cached(for: url, maxPixelSize: maxPixelSize) {
            return hit
        }
        let decoded = decodeDisplayImage(
            at: url,
            maxPixelSize: maxPixelSize,
            isRAW: isRAW,
            checkAnimated: checkAnimated
        )
        let entry: CachedDisplayImage?
        switch decoded {
        case .animated(let size, let frameCount):
            entry = CachedDisplayImage(
                image: nil,
                animatedURL: url,
                animatedFrameCount: frameCount,
                originalPixelSize: size,
                isFullRes: true,
                cameraModel: nil
            )
        case .staticImage(let cg, let size, let isFull, let camera):
            let nsImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            entry = CachedDisplayImage(
                image: nsImage,
                animatedURL: nil,
                animatedFrameCount: 0,
                originalPixelSize: size,
                isFullRes: isFull,
                cameraModel: camera
            )
        case .failed:
            if let fallback = NSImage(contentsOf: url) {
                entry = CachedDisplayImage(
                    image: fallback,
                    animatedURL: nil,
                    animatedFrameCount: 0,
                    originalPixelSize: fallback.size,
                    isFullRes: true,
                    cameraModel: nil
                )
            } else {
                entry = nil
            }
        }
        if let entry {
            PreviewDisplayImageCache.shared.store(entry, for: url, maxPixelSize: maxPixelSize)
        }
        return entry
    }

    private func loadFullResolutionImage(from url: URL) {
        let gen = loadGeneration
        decodeTask?.cancel()
        decodeTask = Task.detached(priority: .userInitiated) {
            let full = Self.decodeFullResolutionImage(at: url)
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

    enum DecodedImageResult: @unchecked Sendable {
        case animated(originalPixelSize: CGSize?, frameCount: Int)
        case staticImage(cgImage: CGImage, originalPixelSize: CGSize, isFullRes: Bool, cameraModel: String?)
        case failed
    }

    nonisolated static func decodeDisplayImage(
        at url: URL,
        maxPixelSize: Int,
        isRAW: Bool,
        checkAnimated: Bool
    ) -> DecodedImageResult {
        if let special = PreviewImageDecoder.decode(at: url, maxPixelSize: maxPixelSize) {
            let maxOrig = max(special.pixelSize.width, special.pixelSize.height)
            let isFull = maxOrig.isFinite && maxOrig <= CGFloat(max(special.cgImage.width, special.cgImage.height))
            return .staticImage(cgImage: special.cgImage, originalPixelSize: special.pixelSize, isFullRes: isFull, cameraModel: nil)
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return .failed }

        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let (origW, origH) = extractOrientedPixelSize(from: props)
        let camera = extractCameraModel(from: props)

        if checkAnimated {
            let count = CGImageSourceGetCount(src)
            if count > 1 {
                let size = (origW > 0 && origH > 0) ? CGSize(width: origW, height: origH) : nil
                return .animated(originalPixelSize: size, frameCount: count)
            }
        }

        var decodedCG: CGImage?

        // For camera RAW files, try the fast embedded preview JPEG first (milliseconds vs full Bayer demosaic).
        // If the embedded thumbnail is tiny (< 600px) while the RAW is larger, fall back to full hardware RAW decode.
        if isRAW {
            let fastOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let fastCG = CGImageSourceCreateThumbnailAtIndex(src, 0, fastOptions as CFDictionary) {
                let maxDecoded = max(fastCG.width, fastCG.height)
                let origMax = Int(max(origW, origH))
                if maxDecoded >= 600 || (origMax > 0 && maxDecoded >= origMax) {
                    decodedCG = fastCG
                }
            }
        }

        if decodedCG == nil {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ]
            decodedCG = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
        }

        guard let cg = decodedCG else { return .failed }
        let finalSize = (origW > 0 && origH > 0)
            ? CGSize(width: origW, height: origH)
            : CGSize(width: cg.width, height: cg.height)
        let maxFinal = max(finalSize.width, finalSize.height)
        let isFull = maxFinal.isFinite && maxFinal <= CGFloat(max(cg.width, cg.height))
        return .staticImage(cgImage: cg, originalPixelSize: finalSize, isFullRes: isFull, cameraModel: camera)
    }

    nonisolated static func decodeFullResolutionImage(at url: URL) -> NSImage? {
        if let special = PreviewImageDecoder.decode(at: url, maxPixelSize: 8192) {
            return NSImage(cgImage: special.cgImage, size: NSSize(width: special.cgImage.width, height: special.cgImage.height))
        }
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
            let (origW, origH) = extractOrientedPixelSize(from: props)
            let maxDim = Int(max(origW, origH))
            if maxDim > 0 {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxDim,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true
                ]
                if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) {
                    return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                }
            }
        }
        return NSImage(contentsOf: url)
    }

    private nonisolated static func extractOrientedPixelSize(from props: [CFString: Any]?) -> (CGFloat, CGFloat) {
        guard let props else { return (0, 0) }
        let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        let orient = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if (5...8).contains(orient) {
            return (h, w)
        }
        return (w, h)
    }

    private nonisolated static func extractCameraModel(from props: [CFString: Any]?) -> String? {
        guard let tiff = props?[kCGImagePropertyTIFFDictionary] as? [CFString: Any] else { return nil }
        let make = (tiff[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (make, model) {
        case (let mk?, let md?) where !mk.isEmpty && !md.isEmpty:
            if md.localizedCaseInsensitiveContains(mk) {
                return md
            }
            return "\(mk) \(md)"
        case (_, let md?) where !md.isEmpty:
            return md
        case (let mk?, _) where !mk.isEmpty:
            return mk
        default:
            return nil
        }
    }

    nonisolated static func readTextPreview(
        at url: URL,
        maxBytes: Int,
        preferredCodePage: CodePageOption = .auto
    ) -> (text: String?, truncated: Bool, isBinary: Bool) {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return (nil, false, false) }
        defer { try? fh.close() }
        let data = (try? fh.read(upToCount: maxBytes + 1)) ?? Data()
        let truncated = data.count > maxBytes
        let rawSlice = data.prefix(maxBytes)
        let bytes = [UInt8](rawSlice)
        if bytes.isEmpty { return ("", false, false) }

        // 0. Apple Binary Property List ("bplist00") -> pretty XML text (size-checked before loading!)
        if bytes.count >= 8 && bytes[0] == 0x62 && bytes[1] == 0x70 && bytes[2] == 0x6C && bytes[3] == 0x69 &&
            bytes[4] == 0x73 && bytes[5] == 0x74,
           let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize),
           fileSize <= 4 * 1024 * 1024,
           let fullData = try? Data(contentsOf: url),
           let plistObj = try? PropertyListSerialization.propertyList(from: fullData, options: [], format: nil),
           let xmlData = try? PropertyListSerialization.data(fromPropertyList: plistObj, format: .xml, options: 0) {
            let xmlTruncated = xmlData.count > maxBytes
            let xmlSlice = xmlTruncated ? trimTruncatedUTF8(xmlData.prefix(maxBytes), truncated: true) : xmlData
            let xmlStr = String(decoding: xmlSlice, as: UTF8.self)
            return (xmlStr, xmlTruncated, false)
        }

        // 1. UTF-32 BOMs first (must precede UTF-16 LE check because FF FE 00 00 starts with FF FE)
        if bytes.count >= 4 {
            if bytes[0] == 0xFF && bytes[1] == 0xFE && bytes[2] == 0x00 && bytes[3] == 0x00 {
                let body = trimTruncatedUTF32(Data(bytes.dropFirst(4)), truncated: truncated)
                if let str = String(data: body, encoding: .utf32LittleEndian) {
                    return (str, truncated, false)
                }
            }
            if bytes[0] == 0x00 && bytes[1] == 0x00 && bytes[2] == 0xFE && bytes[3] == 0xFF {
                let body = trimTruncatedUTF32(Data(bytes.dropFirst(4)), truncated: truncated)
                if let str = String(data: body, encoding: .utf32BigEndian) {
                    return (str, truncated, false)
                }
            }
        }

        // 2. UTF-8 BOM (EF BB BF) — strip BOM so LRC/VTT/SRT parsers see clean line 1
        if bytes.count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
            let trimmed = trimTruncatedUTF8(Data(bytes.dropFirst(3)), truncated: truncated)
            if let utf8 = String(data: trimmed, encoding: .utf8) {
                return (utf8, truncated, false)
            }
        }

        // 3. UTF-16 LE / BE BOM (FF FE / FE FF)
        if bytes.count >= 2 && ((bytes[0] == 0xFF && bytes[1] == 0xFE) || (bytes[0] == 0xFE && bytes[1] == 0xFF)) {
            let isLE = bytes[0] == 0xFF
            let body = trimTruncatedUTF16(Data(bytes.dropFirst(2)), littleEndian: isLE, truncated: truncated)
            if let utf16 = String(data: body, encoding: isLE ? .utf16LittleEndian : .utf16BigEndian) {
                return (utf16, truncated, false)
            }
        }

        // 4. BOM-less UTF-16 cadence detection (alternating NULs) vs binary file sniffing (e.g. VobSub .sub)
        let sampleLen = min(bytes.count, 4096)
        var nulCount = 0
        var evenNuls = 0
        var oddNuls = 0
        for i in 0..<sampleLen {
            if bytes[i] == 0 {
                nulCount += 1
                if i % 2 == 0 { evenNuls += 1 } else { oddNuls += 1 }
            }
        }
        if nulCount > 0 {
            let ratio = Double(nulCount) / Double(sampleLen)
            if ratio > 0.15 && (oddNuls > evenNuls * 4 || evenNuls > oddNuls * 4) {
                let isLE = oddNuls > evenNuls
                let body = trimTruncatedUTF16(rawSlice, littleEndian: isLE, truncated: truncated)
                if let utf16 = String(data: body, encoding: isLE ? .utf16LittleEndian : .utf16BigEndian) {
                    return (utf16, truncated, false)
                }
            }
            // Genuine binary content (e.g. VobSub binary .sub) — fall back to Quick Look
            if nulCount >= 4 || ratio > 0.01 {
                return (nil, false, true)
            }
        }

        // 5. Strict UTF-8 (after trimming incomplete trailing multi-byte sequence if truncated)
        let utf8Slice = trimTruncatedUTF8(rawSlice, truncated: truncated)
        if let utf8 = String(data: utf8Slice, encoding: .utf8) {
            return (utf8, truncated, false)
        }

        // 6. Honor explicit user-selected CodePage first, then smart CJK encoding detection
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let big5 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5_HKSCS_1999.rawValue)))
        let eucKR = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.EUC_KR.rawValue)))

        let explicitEnc: String.Encoding? = {
            switch preferredCodePage {
            case .gbk: return gb18030
            case .shiftJIS: return .shiftJIS
            case .big5: return big5
            case .eucKR: return eucKR
            default: return nil
            }
        }()

        if let enc = explicitEnc, let decoded = decodeWithTailRetry(rawSlice, encoding: enc, truncated: truncated) {
            return (decoded, truncated, false)
        }

        // Let Foundation's statistical detector pick among CJK encodings without GB18030 blindly shadowing Shift-JIS
        var converted: NSString?
        var usedLossy: ObjCBool = false
        let suggested: [UInt] = [
            String.Encoding.shiftJIS.rawValue,
            gb18030.rawValue,
            big5.rawValue,
            eucKR.rawValue
        ]
        let detected = NSString.stringEncoding(
            for: rawSlice,
            encodingOptions: [
                .suggestedEncodingsKey: suggested,
                .allowLossyKey: false
            ],
            convertedString: &converted,
            usedLossyConversion: &usedLossy
        )
        if detected != 0 && !usedLossy.boolValue, let str = converted as String? {
            return (str, truncated, false)
        }

        for enc in [gb18030, .shiftJIS, big5, eucKR] {
            if let decoded = decodeWithTailRetry(rawSlice, encoding: enc, truncated: truncated) {
                return (decoded, truncated, false)
            }
        }

        return (String(decoding: utf8Slice, as: UTF8.self), truncated, false)
    }

    private nonisolated static func trimTruncatedUTF8(_ data: Data, truncated: Bool) -> Data {
        guard truncated, !data.isEmpty else { return data }
        let count = data.count
        let inspect = min(4, count)
        var i = count - 1
        var continuations = 0
        while i >= count - inspect && (data[data.index(data.startIndex, offsetBy: i)] & 0xC0) == 0x80 {
            continuations += 1
            if i == 0 { break }
            i -= 1
        }
        let lead = data[data.index(data.startIndex, offsetBy: i)]
        let expected: Int
        if lead < 0x80 {
            expected = 1
        } else if (lead & 0xE0) == 0xC0 {
            expected = 2
        } else if (lead & 0xF0) == 0xE0 {
            expected = 3
        } else if (lead & 0xF8) == 0xF0 {
            expected = 4
        } else {
            return data
        }
        let actual = continuations + 1
        if actual < expected {
            return data.prefix(i)
        }
        return data
    }

    private nonisolated static func trimTruncatedUTF16(_ data: Data, littleEndian: Bool, truncated: Bool) -> Data {
        var trimmed = data
        if trimmed.count % 2 != 0 {
            trimmed = trimmed.dropLast(1)
        }
        if truncated && trimmed.count >= 2 {
            let b0 = trimmed[trimmed.index(trimmed.endIndex, offsetBy: -2)]
            let b1 = trimmed[trimmed.index(trimmed.endIndex, offsetBy: -1)]
            let codeUnit: UInt16 = littleEndian ? (UInt16(b0) | (UInt16(b1) << 8)) : ((UInt16(b0) << 8) | UInt16(b1))
            if (0xD800...0xDBFF).contains(codeUnit) {
                trimmed = trimmed.dropLast(2)
            }
        }
        return trimmed
    }

    private nonisolated static func trimTruncatedUTF32(_ data: Data, truncated: Bool) -> Data {
        let rem = data.count % 4
        return (truncated && rem != 0) ? data.dropLast(rem) : data
    }

    private nonisolated static func decodeWithTailRetry(_ data: Data, encoding: String.Encoding, truncated: Bool) -> String? {
        if let str = String(data: data, encoding: encoding) { return str }
        guard truncated else { return nil }
        for drop in 1...3 where data.count > drop {
            if let str = String(data: data.dropLast(drop), encoding: encoding) {
                return str
            }
        }
        return nil
    }
}

// MARK: - Native AppKit Preview Views (Animated GIF / WebP / APNG, AVPlayer, PDFKit, QuickLook)

struct AnimatedGIFNSView: NSViewRepresentable {
    let url: URL

    final class Coordinator {
        var currentURL: URL?
        var loadTask: Task<Void, Never>?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.animates = !PZMotion.reduceMotion
        view.imageScaling = .scaleProportionallyDown
        view.imageAlignment = .alignCenter
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        return view
    }

    func updateNSView(_ nsView: NSImageView, context: Context) {
        let shouldAnimate = !PZMotion.reduceMotion
        if nsView.animates != shouldAnimate {
            nsView.animates = shouldAnimate
        }
        guard context.coordinator.currentURL != url else { return }
        context.coordinator.currentURL = url
        context.coordinator.loadTask?.cancel()
        let targetURL = url
        context.coordinator.loadTask = Task {
            let data = await Task.detached(priority: .userInitiated) {
                try? Data(contentsOf: targetURL, options: .mappedIfSafe)
            }.value
            guard !Task.isCancelled, context.coordinator.currentURL == targetURL else { return }
            nsView.image = data.flatMap(NSImage.init(data:))
            nsView.animates = !PZMotion.reduceMotion
        }
    }

    static func dismantleNSView(_ nsView: NSImageView, coordinator: Coordinator) {
        coordinator.loadTask?.cancel()
        coordinator.loadTask = nil
        nsView.animates = false
        nsView.image = nil
        coordinator.currentURL = nil
    }
}

struct AnimatedCGImageView: NSViewRepresentable {
    let url: URL

    private final class FrameDecoder: @unchecked Sendable {
        static let queue = DispatchQueue(label: "com.parcelzip.animated-preview", qos: .userInitiated)
        private let url: URL
        // ImageIO state stays on the decoding queue.
        private lazy var imageSource = CGImageSourceCreateWithURL(url as CFURL, nil)

        init(url: URL) { self.url = url }

        func frame(at index: Int) -> (image: CGImage?, nextIndex: Int?, delay: Double) {
            guard let imageSource else { return (nil, nil, 0) }
            let count = CGImageSourceGetCount(imageSource)
            guard index < count else { return (nil, nil, 0) }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ]
            let image = CGImageSourceCreateThumbnailAtIndex(imageSource, index, options as CFDictionary)
            guard count > 1 else { return (image, nil, 0) }
            return (image, (index + 1) % count, Self.frameDelay(in: imageSource, at: index))
        }

        private static func frameDelay(in src: CGImageSource, at index: Int) -> Double {
            guard let props = CGImageSourceCopyPropertiesAtIndex(src, index, nil) as? [CFString: Any] else {
                return 0.1
            }
            let dicts: [(CFString, CFString, CFString)] = [
                (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
                (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
                (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime)
            ]
            for (dictKey, unclampedKey, delayKey) in dicts {
                if let sub = props[dictKey] as? [CFString: Any] {
                    if let d = (sub[unclampedKey] as? NSNumber)?.doubleValue, d.isFinite, d > 0.01, d <= 86_400 { return d }
                    if let d = (sub[delayKey] as? NSNumber)?.doubleValue, d.isFinite, d > 0.01, d <= 86_400 { return d }
                }
            }
            return 0.1
        }
    }

    @MainActor
    final class Coordinator {
        private(set) var currentURL: URL?
        private var decoder: FrameDecoder?
        nonisolated(unsafe) private var timer: DispatchSourceTimer?

        func start(url: URL, in imageView: NSImageView) {
            stop()
            currentURL = url
            imageView.image = nil
            let decoder = FrameDecoder(url: url)
            self.decoder = decoder
            showFrame(at: 0, from: decoder, in: imageView)
        }

        private func showFrame(at index: Int, from decoder: FrameDecoder, in imageView: NSImageView) {
            FrameDecoder.queue.async { [weak self, weak imageView] in
                let frame = decoder.frame(at: index)
                DispatchQueue.main.async { [weak self, weak imageView] in
                    guard let self, let imageView, self.decoder === decoder else { return }
                    if let image = frame.image {
                        imageView.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
                    }
                    guard let next = frame.nextIndex else { return }
                    let timer = DispatchSource.makeTimerSource(queue: .main)
                    timer.schedule(deadline: .now() + frame.delay)
                    timer.setEventHandler { [weak self, weak imageView] in
                        MainActor.assumeIsolated {
                            guard let self, let imageView, self.decoder === decoder else { return }
                            self.timer?.cancel()
                            self.timer = nil
                            self.showFrame(at: next, from: decoder, in: imageView)
                        }
                    }
                    self.timer = timer
                    timer.resume()
                }
            }
        }

        func stop() {
            timer?.cancel()
            timer = nil
            decoder = nil
            currentURL = nil
        }

        deinit { timer?.cancel() }
    }


    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyDown
        view.imageAlignment = .alignCenter
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        return view
    }

    func updateNSView(_ nsView: NSImageView, context: Context) {
        guard context.coordinator.currentURL != url else { return }
        context.coordinator.start(url: url, in: nsView)
    }

    static func dismantleNSView(_ nsView: NSImageView, coordinator: Coordinator) {
        coordinator.stop()
        nsView.image = nil
    }
}

struct AVPlayerKitView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: ()) {
        nsView.player?.pause()
        nsView.player = nil
    }
}

struct PDFKitPreviewView: NSViewRepresentable {
    let url: URL

    final class Coordinator {
        var currentURL: URL?
        var loadTask: Task<Void, Never>?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        loadPDF(url, into: view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if context.coordinator.currentURL != url {
            loadPDF(url, into: nsView, coordinator: context.coordinator)
        }
    }

    static func dismantleNSView(_ nsView: PDFView, coordinator: Coordinator) {
        coordinator.loadTask?.cancel()
        coordinator.loadTask = nil
        coordinator.currentURL = nil
        nsView.document = nil
    }

    private struct SendablePDFBox: @unchecked Sendable {
        let document: PDFDocument?
    }

    private func loadPDF(_ targetURL: URL, into view: PDFView, coordinator: Coordinator) {
        coordinator.loadTask?.cancel()
        coordinator.currentURL = targetURL
        coordinator.loadTask = Task {
            let box = await Task.detached(priority: .userInitiated) {
                SendablePDFBox(document: PDFDocument(url: targetURL))
            }.value
            guard !Task.isCancelled, coordinator.currentURL == targetURL else { return }
            view.document = box.document
        }
    }
}

struct InlineQuickLookView: NSViewRepresentable {
    let url: URL

    final class Coordinator {
        var currentURL: URL?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.autostarts = true
        // dismantleNSView closes the view. With `true`, Quick Look also closes itself when SwiftUI takes it out of
        // the window first, and the second close() aborts the app.
        view.shouldCloseWithWindow = false
        return view
    }

    func updateNSView(_ nsView: QLPreviewView, context: Context) {
        guard context.coordinator.currentURL != url else { return }
        context.coordinator.currentURL = url
        nsView.previewItem = url as NSURL
        nsView.refreshPreviewItem()
    }

    static func dismantleNSView(_ nsView: QLPreviewView, coordinator: Coordinator) {
        nsView.previewItem = nil
        nsView.close()
        coordinator.currentURL = nil
    }
}
