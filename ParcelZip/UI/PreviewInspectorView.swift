import AVFoundation
import AVKit
import AppKit
import ImageIO
import PDFKit
@preconcurrency import Quartz
import SwiftUI

public struct PreviewInspectorView: View {
    @ObservedObject public var viewModel: ArchiveDocumentViewModel
    public let isExpandedLayout: Bool
    public let onToggleExpandedLayout: () -> Void
    public let onSelectProportion: (CGFloat) -> Void

    @State private var loadedImage: NSImage?
    @State private var animatedImageURL: URL?
    @State private var animatedFrameCount: Int = 0
    @State private var imageDecodeFailed: Bool = false
    @State private var fullResLoaded: Bool = false
    @State private var imagePixelSize: CGSize?
    @State private var cameraModel: String?
    @State private var loadedText: String?
    @State private var parsedMarkdownBlocks: [MarkdownBlock]?
    @State private var loadedTextTruncated: Bool = false
    @State private var markdownShowSource: Bool = false
    @State private var avPlayer: AVPlayer?
    @State private var isCheckingMedia: Bool = false
    @State private var mediaUnsupported: Bool = false
    @State private var zoomActualSize: Bool = false
    @State private var decodeTask: Task<Void, Never>?

    public init(
        viewModel: ArchiveDocumentViewModel,
        isExpandedLayout: Bool = false,
        onToggleExpandedLayout: @escaping () -> Void = {},
        onSelectProportion: @escaping (CGFloat) -> Void = { _ in }
    ) {
        self.viewModel = viewModel
        self.isExpandedLayout = isExpandedLayout
        self.onToggleExpandedLayout = onToggleExpandedLayout
        self.onSelectProportion = onSelectProportion
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            contentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let entry = viewModel.primarySelectedEntry {
                Divider()
                metadataFooter(for: entry)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            if loadedImage == nil && animatedImageURL == nil && loadedText == nil && avPlayer == nil && !mediaUnsupported && !imageDecodeFailed,
               let url = viewModel.previewFileURL {
                loadPreviewContent(from: url, entry: viewModel.primarySelectedEntry)
            }
        }
        .onChange(of: viewModel.previewFileURL) { _, newURL in
            loadPreviewContent(from: newURL, entry: viewModel.primarySelectedEntry)
        }
        .onChange(of: zoomActualSize) { _, isActual in
            if isActual && !fullResLoaded,
               let url = viewModel.previewFileURL,
               let entry = viewModel.primarySelectedEntry,
               entry.isImageFile,
               animatedImageURL == nil {
                loadFullResolutionImage(from: url)
            }
        }
        .onDisappear {
            decodeTask?.cancel()
            avPlayer?.pause()
            avPlayer = nil
        }
    }

    private var currentImageIndex: Int? {
        guard let current = viewModel.primarySelectedEntry, current.isImageFile else { return nil }
        return viewModel.imageEntriesInCurrentView.firstIndex(where: { $0.id == current.id })
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Text(L10n.s("快速预览"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
            if let idx = currentImageIndex {
                Text("\(idx + 1) / \(viewModel.imageEntriesInCurrentView.count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            }
            Spacer(minLength: 4)

            // Quick proportion switcher + drag divider hint
            Menu {
                Button(L10n.s("紧凑预览（26% 宽）")) { onSelectProportion(0.26) }
                Button(L10n.s("标准预览（40% 宽）")) { onSelectProportion(0.40) }
                Button(L10n.s("半屏预览（55% 宽）")) { onSelectProportion(0.55) }
                Button(L10n.s("沉浸大图（72% 宽）")) { onSelectProportion(0.72) }
                Divider()
                Button(isExpandedLayout ? L10n.s("恢复三栏布局") : L10n.s("隐藏侧边栏 · 专注看图")) {
                    onToggleExpandedLayout()
                }
            } label: {
                Image(systemName: isExpandedLayout ? "rectangle.inset.filled.and.person.filled" : "rectangle.split.2x1")
                    .frame(width: 22, height: 22)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(L10n.s("调整预览区占比（也可直接拖动分栏线自由缩放）"))

            HStack(spacing: 2) {
                Button {
                    viewModel.selectPreviousPreviewItem()
                } label: {
                    Image(systemName: "chevron.up")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help(L10n.s("上一项 / 上一张图 (↑)"))

                Button {
                    viewModel.selectNextPreviewItem()
                } label: {
                    Image(systemName: "chevron.down")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help(L10n.s("下一项 / 下一张图 (↓)"))
            }

            if let entry = viewModel.primarySelectedEntry, entry.isMarkdownFile, loadedText != nil {
                Button {
                    markdownShowSource.toggle()
                } label: {
                    Image(systemName: markdownShowSource ? "doc.richtext" : "chevron.left.forwardslash.chevron.right")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help(markdownShowSource ? L10n.s("切换为 Markdown 渲染视图") : L10n.s("切换为 Markdown 源码视图"))
            }

            if let entry = viewModel.primarySelectedEntry, entry.isImageFile, loadedImage != nil, animatedImageURL == nil {
                Button {
                    zoomActualSize.toggle()
                } label: {
                    Image(systemName: zoomActualSize ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help(zoomActualSize ? L10n.s("适应窗口（双击图片也可切换）") : L10n.s("查看原图尺寸 1:1（双击图片也可切换）"))
            }

            Button {
                Task { await viewModel.toggleQuickLookForSelected() }
            } label: {
                Image(systemName: "eye")
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .disabled(viewModel.primarySelectedEntry == nil || viewModel.primarySelectedEntry?.isDirectory == true)
            .help(L10n.s("系统 Quick Look (空格)"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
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
            } else if viewModel.isLoadingPreview {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.regular)
                    Text(L10n.s("正在按需流式提取预览…"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            } else if let url = viewModel.previewFileURL {
                previewContentBody(for: entry, cachedURL: url)
            } else {
                Spacer()
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 36))
                    .foregroundStyle(.tertiary)
                Text(L10n.s("选中任意文件即可预览"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(L10n.s("支持方向键 ↑↓ 快速翻图 · 拖动分栏线自由调整占比 · 空格 Quick Look"))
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
                        Label(L10n.s("穿透浏览下一层"), systemImage: "square.stack.3d.down.right")
                            .frame(maxWidth: 210)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!space.isSufficient)

                    Button {
                        viewModel.recursiveExtractCurrentArchive()
                    } label: {
                        Label(L10n.s("一键穿透解压到底"), systemImage: "arrow.down.to.line.compact")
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
        } else if entry.isImageFile, let img = loadedImage {
            staticImageBody(for: entry, image: img)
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
        } else if entry.isTextLikeFile {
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
                    } else {
                        ScrollView([.vertical, .horizontal]) {
                            Text(text)
                                .font(.system(size: 11.5, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                        }
                    }
                }
            } else {
                ProgressView()
                    .controlSize(.regular)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if (entry.isVideoFile || entry.isAudioFile) {
            if let player = avPlayer {
                AVPlayerKitView(player: player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(8)
            } else if mediaUnsupported {
                unsupportedMediaCard(for: entry, cachedURL: cachedURL)
            } else if isCheckingMedia {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.regular)
                    Text(L10n.s("正在加载媒体预览…"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                unsupportedMediaCard(for: entry, cachedURL: cachedURL)
            }
        } else if entry.isPDFFile {
            PDFKitPreviewView(url: cachedURL)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if entry.isKnownArchiveFile {
            nestedArchiveCard(for: entry, cachedURL: cachedURL)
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
        .background(Color.black.opacity(0.035))
    }

    private func staticImageBody(for entry: ArchiveEntry, image img: NSImage) -> some View {
        ZStack(alignment: .bottomTrailing) {
            if zoomActualSize {
                ScrollView([.horizontal, .vertical]) {
                    Image(nsImage: img)
                        .resizable()
                        .frame(
                            width: imagePixelSize?.width ?? img.size.width,
                            height: imagePixelSize?.height ?? img.size.height
                        )
                        .padding(12)
                        .onTapGesture(count: 2) {
                            zoomActualSize.toggle()
                        }
                }
            } else {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(10)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        zoomActualSize.toggle()
                    }
            }

            if let px = imagePixelSize {
                HStack(spacing: 5) {
                    if entry.isCameraRAWFile {
                        Text("RAW")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.orange)
                    }
                    Text("\(Int(px.width)) × \(Int(px.height)) px\(zoomActualSize ? " · 1:1" : "")")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.035))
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
                    Button(L10n.s("穿透打开嵌套包")) {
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
                Button(L10n.s("穿透打开嵌套包")) {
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
            InlineQuickLookView(url: cachedURL)
                .id(cachedURL)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 8) {
                if entry.isPotentiallyNestedArchive {
                    Button(L10n.s("穿透打开嵌套包")) {
                        Task { await viewModel.drillIntoNestedArchive(entry) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                Spacer()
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
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
        }
    }

    private func metadataFooter(for entry: ArchiveEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(entry.name)
                .font(.system(size: 12.5, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                if let px = imagePixelSize, entry.isImageFile {
                    GridRow {
                        Text(L10n.s("分辨率")).foregroundStyle(.secondary)
                        Text(L10n.f("%d × %d 像素", Int(px.width), Int(px.height))).monospacedDigit()
                    }
                }
                if let cam = cameraModel, !cam.isEmpty, entry.isImageFile {
                    GridRow {
                        Text(L10n.s("相机")).foregroundStyle(.secondary)
                        Text(cam)
                    }
                }
                if !entry.isDirectory {
                    GridRow {
                        Text(L10n.s("原始大小")).foregroundStyle(.secondary)
                        Text(formatByteCount(entry.size)).monospacedDigit()
                    }
                    GridRow {
                        Text(L10n.s("压缩后")).foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            Text(formatByteCount(entry.packedSize)).monospacedDigit()
                            if let ratio = entry.compressionRatio {
                                Text("(\(Int((ratio * 100).rounded()))%)")
                                    .foregroundStyle(.tertiary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                if let method = entry.method, !method.isEmpty {
                    GridRow {
                        Text(L10n.s("方式")).foregroundStyle(.secondary)
                        Text(method)
                    }
                }
                if let crc = entry.crc, !crc.isEmpty {
                    GridRow {
                        Text("CRC32").foregroundStyle(.secondary)
                        Text(crc).font(.system(size: 11, design: .monospaced))
                    }
                }
            }
            .font(.system(size: 11))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial)
    }

    // MARK: - Off-Main-Thread Decoding (Images, RAW, Animated, Text, Media)

    private func loadPreviewContent(from url: URL?, entry: ArchiveEntry?) {
        decodeTask?.cancel()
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
        parsedMarkdownBlocks = nil
        loadedTextTruncated = false
        markdownShowSource = false
        isCheckingMedia = false
        mediaUnsupported = false
        zoomActualSize = false

        guard let url, let entry else { return }

        if entry.isImageFile {
            let isRAW = entry.isCameraRAWFile
            let checkAnimated = entry.isAnimatedImageCandidate
            decodeTask = Task.detached(priority: .userInitiated) {
                let decoded = Self.decodeDisplayImage(
                    at: url,
                    maxPixelSize: 2200,
                    isRAW: isRAW,
                    checkAnimated: checkAnimated
                )
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    switch decoded {
                    case .animated(let size, let frameCount):
                        self.animatedImageURL = url
                        self.animatedFrameCount = frameCount
                        self.imagePixelSize = size
                        self.fullResLoaded = true
                    case .staticImage(let cg, let size, let isFull, let camera):
                        self.loadedImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                        self.imagePixelSize = size
                        self.fullResLoaded = isFull
                        self.cameraModel = camera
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
        } else if entry.isTextLikeFile {
            let isMarkdown = entry.isMarkdownFile
            decodeTask = Task.detached(priority: .userInitiated) {
                let result = Self.readTextPreview(at: url, maxBytes: 512 * 1024)
                let blocks = (isMarkdown && result.text != nil)
                    ? MarkdownBlockParser.parse(result.text ?? "")
                    : nil
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.loadedText = result.text ?? ""
                    self.parsedMarkdownBlocks = blocks
                    self.loadedTextTruncated = result.truncated
                }
            }
        } else if entry.isVideoFile || entry.isAudioFile {
            isCheckingMedia = true
            decodeTask = Task {
                let asset = AVURLAsset(url: url)
                let playable = (try? await asset.load(.isPlayable)) ?? false
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.isCheckingMedia = false
                    if playable {
                        self.avPlayer = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                        self.mediaUnsupported = false
                    } else {
                        self.avPlayer = nil
                        self.mediaUnsupported = true
                    }
                }
            }
        }
    }

    private func loadFullResolutionImage(from url: URL) {
        decodeTask?.cancel()
        decodeTask = Task.detached(priority: .userInitiated) {
            let full = Self.decodeFullResolutionImage(at: url)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if let full {
                    self.loadedImage = full
                    self.fullResLoaded = true
                }
            }
        }
    }

    private enum DecodedImageResult: @unchecked Sendable {
        case animated(originalPixelSize: CGSize?, frameCount: Int)
        case staticImage(cgImage: CGImage, originalPixelSize: CGSize, isFullRes: Bool, cameraModel: String?)
        case failed
    }

    private nonisolated static func decodeDisplayImage(
        at url: URL,
        maxPixelSize: Int,
        isRAW: Bool,
        checkAnimated: Bool
    ) -> DecodedImageResult {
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
        let isFull = Int(max(finalSize.width, finalSize.height)) <= max(cg.width, cg.height)
        return .staticImage(cgImage: cg, originalPixelSize: finalSize, isFullRes: isFull, cameraModel: camera)
    }

    private nonisolated static func decodeFullResolutionImage(at url: URL) -> NSImage? {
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

    private nonisolated static func readTextPreview(at url: URL, maxBytes: Int) -> (text: String?, truncated: Bool) {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return (nil, false) }
        defer { try? fh.close() }
        let data = (try? fh.read(upToCount: maxBytes + 1)) ?? Data()
        let truncated = data.count > maxBytes
        let slice = data.prefix(maxBytes)
        if let utf8 = String(data: slice, encoding: .utf8) {
            return (utf8, truncated)
        }
        let gbkEnc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let decoded = String(data: slice, encoding: gbkEnc) ?? String(decoding: slice, as: UTF8.self)
        return (decoded, truncated)
    }
}

// MARK: - Native AppKit Preview Views (Animated GIF / WebP / APNG, AVPlayer, PDFKit, QuickLook)

private struct AnimatedGIFNSView: NSViewRepresentable {
    let url: URL

    final class Coordinator {
        var currentURL: URL?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.animates = true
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
        context.coordinator.currentURL = url
        nsView.image = NSImage(contentsOf: url)
        nsView.animates = true
    }

    static func dismantleNSView(_ nsView: NSImageView, coordinator: Coordinator) {
        nsView.animates = false
        nsView.image = nil
        coordinator.currentURL = nil
    }
}

private struct AnimatedCGImageView: NSViewRepresentable {
    let url: URL

    @MainActor
    final class Coordinator {
        var currentURL: URL?
        var imageSource: CGImageSource?
        var frameCount: Int = 0
        var frameIndex: Int = 0
        nonisolated(unsafe) var timer: DispatchSourceTimer?

        func start(url: URL, in imageView: NSImageView) {
            stop()
            currentURL = url
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return }
            let count = CGImageSourceGetCount(src)
            guard count > 0 else { return }
            imageSource = src
            frameCount = count
            frameIndex = 0
            showCurrentFrame(in: imageView)
        }

        private func showCurrentFrame(in imageView: NSImageView) {
            guard let src = imageSource, frameCount > 0 else { return }
            let idx = frameIndex % frameCount
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(src, idx, options as CFDictionary) {
                imageView.image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
            guard frameCount > 1 else { return }
            let delay = Self.frameDelay(in: src, at: idx)
            frameIndex = (idx + 1) % frameCount

            let t = DispatchSource.makeTimerSource(queue: .main)
            t.schedule(deadline: .now() + delay)
            t.setEventHandler { [weak self, weak imageView] in
                MainActor.assumeIsolated {
                    guard let self, let imageView else { return }
                    self.timer?.cancel()
                    self.timer = nil
                    self.showCurrentFrame(in: imageView)
                }
            }
            timer = t
            t.resume()
        }

        func stop() {
            timer?.cancel()
            timer = nil
            imageSource = nil
            frameCount = 0
            frameIndex = 0
            currentURL = nil
        }

        deinit {
            timer?.cancel()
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
                    if let d = (sub[unclampedKey] as? NSNumber)?.doubleValue, d > 0.01 { return d }
                    if let d = (sub[delayKey] as? NSNumber)?.doubleValue, d > 0.01 { return d }
                }
            }
            return 0.1
        }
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

private struct AVPlayerKitView: NSViewRepresentable {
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
}

private struct PDFKitPreviewView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = PDFDocument(url: url)
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if nsView.document?.documentURL != url {
            nsView.document = PDFDocument(url: url)
        }
    }
}

private struct InlineQuickLookView: NSViewRepresentable {
    let url: URL

    final class Coordinator {
        var currentURL: URL?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.autostarts = true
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
