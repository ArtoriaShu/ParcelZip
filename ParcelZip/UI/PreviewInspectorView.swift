import AVFoundation
import AVKit
import AppKit
import ImageIO
import PDFKit
import SwiftUI

public struct PreviewInspectorView: View {
    @ObservedObject public var viewModel: ArchiveDocumentViewModel

    @State private var loadedImage: NSImage?
    @State private var fullResLoaded: Bool = false
    @State private var imagePixelSize: CGSize?
    @State private var loadedText: String?
    @State private var loadedTextTruncated: Bool = false
    @State private var avPlayer: AVPlayer?
    @State private var zoomActualSize: Bool = false
    @State private var decodeTask: Task<Void, Never>?

    public init(viewModel: ArchiveDocumentViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            contentArea
            if showImageFilmstrip {
                Divider()
                imageFilmstripBar
            }
            if let entry = viewModel.primarySelectedEntry {
                Divider()
                metadataFooter(for: entry)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: viewModel.previewFileURL) { _, newURL in
            loadPreviewContent(from: newURL, entry: viewModel.primarySelectedEntry)
        }
        .onChange(of: zoomActualSize) { _, isActual in
            if isActual && !fullResLoaded, let url = viewModel.previewFileURL, viewModel.primarySelectedEntry?.isImageFile == true {
                loadFullResolutionImage(from: url)
            }
        }
        .onDisappear {
            decodeTask?.cancel()
            avPlayer?.pause()
            avPlayer = nil
        }
    }

    private var showImageFilmstrip: Bool {
        let images = viewModel.imageEntriesInCurrentView
        return images.count >= 2 && (viewModel.primarySelectedEntry?.isImageFile == true)
    }

    private var currentImageIndex: Int? {
        guard let current = viewModel.primarySelectedEntry, current.isImageFile else { return nil }
        return viewModel.imageEntriesInCurrentView.firstIndex(where: { $0.id == current.id })
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Text("快速预览")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            if let idx = currentImageIndex {
                Text("\(idx + 1) / \(viewModel.imageEntriesInCurrentView.count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            }
            Spacer()
            HStack(spacing: 2) {
                Button {
                    viewModel.selectPreviousPreviewItem()
                } label: {
                    Image(systemName: "chevron.up")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help("上一项 / 上一张图 (↑)")

                Button {
                    viewModel.selectNextPreviewItem()
                } label: {
                    Image(systemName: "chevron.down")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help("下一项 / 下一张图 (↓)")
            }
            if let entry = viewModel.primarySelectedEntry, entry.isImageFile, loadedImage != nil {
                Button {
                    zoomActualSize.toggle()
                } label: {
                    Image(systemName: zoomActualSize ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help(zoomActualSize ? "适应窗口" : "查看原图尺寸 (1:1)")
            }
            Button {
                Task { await viewModel.toggleQuickLookForSelected() }
            } label: {
                Image(systemName: "eye")
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .disabled(viewModel.primarySelectedEntry == nil || viewModel.primarySelectedEntry?.isDirectory == true)
            .help("系统 Quick Look (空格)")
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
                    Button("进入此文件夹") {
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
                    Text("加密文件预览")
                        .font(.system(size: 14, weight: .semibold))
                    Text("输入密码后即可在包内直接上下翻图、预览文本或视频。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if let err = viewModel.previewErrorMessage {
                        Text(err)
                            .font(.system(size: 11))
                            .foregroundStyle(.red)
                    }
                    Button("输入密码解锁预览") {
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
                    Text("正在按需流式提取预览…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let err = viewModel.previewErrorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 28))
                        .foregroundStyle(.orange)
                    Text("无法预览此文件")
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
                Text("选中任意文件即可预览")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("支持方向键 ↑↓ 快速翻图 · 按空格键触发系统 Quick Look")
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
            Text("文件体积为 \(formatByteCount(entry.size))，为避免占用临时空间与等待，默认不自动提取预览。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 6) {
                Image(systemName: space.isSufficient ? "internaldrive" : "exclamationmark.triangle.fill")
                    .foregroundStyle(space.isSufficient ? Color.secondary : Color.red)
                Text("临时盘可用：\(formatByteCount(space.availableBytes))")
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
                        Label("穿透浏览下一层", systemImage: "square.stack.3d.down.right")
                            .frame(maxWidth: 210)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!space.isSufficient)

                    Button {
                        viewModel.recursiveExtractCurrentArchive()
                    } label: {
                        Label("一键穿透解压到底", systemImage: "arrow.down.to.line.compact")
                            .frame(maxWidth: 210)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!space.isSufficient)
                }
                HStack(spacing: 8) {
                    Button("提取并预览") {
                        viewModel.forcePreviewSelected()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!space.isSufficient)

                    Button("提取到…") {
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

    private var imageFilmstripBar: some View {
        let images = viewModel.imageEntriesInCurrentView
        let selectedID = viewModel.primarySelectedEntry?.id
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(Array(images.enumerated()), id: \.element.id) { idx, item in
                        let isSelected = item.id == selectedID
                        Button {
                            viewModel.updateSelection([item.id])
                        } label: {
                            VStack(spacing: 2) {
                                Image(systemName: isSelected ? "photo.fill" : "photo")
                                    .font(.system(size: 13))
                                    .foregroundStyle(isSelected ? Color.white : Color.secondary)
                                Text("\(idx + 1)")
                                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                                    .foregroundStyle(isSelected ? Color.white.opacity(0.92) : Color.secondary)
                            }
                            .frame(width: 36, height: 34)
                            .background(
                                isSelected ? Color.accentColor : Color.primary.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .id(item.id)
                        .help(item.name)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
            .onChange(of: selectedID) { _, newID in
                if let newID {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        proxy.scrollTo(newID, anchor: .center)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func previewContentBody(for entry: ArchiveEntry, cachedURL: URL) -> some View {
        if entry.isImageFile, let img = loadedImage {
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
                    }
                } else {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(12)
                }

                if let px = imagePixelSize {
                    Text("\(Int(px.width)) × \(Int(px.height)) px\(zoomActualSize ? " · 1:1" : "")")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(10)
                }
            }
            .background(Color.black.opacity(0.04))
        } else if entry.isTextLikeFile, let text = loadedText {
            VStack(spacing: 0) {
                if loadedTextTruncated {
                    HStack {
                        Image(systemName: "info.circle")
                        Text("文件较大，仅展示前 512 KB 预览")
                        Spacer()
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.secondary.opacity(0.08))
                }
                ScrollView([.vertical, .horizontal]) {
                    Text(text)
                        .font(.system(size: 11.5, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
            }
        } else if (entry.isVideoFile || entry.isAudioFile), let player = avPlayer {
            AVPlayerKitView(player: player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(8)
        } else if entry.isPDFFile {
            PDFKitPreviewView(url: cachedURL)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: cachedURL.path))
                    .resizable()
                    .frame(width: 64, height: 64)
                Text(entry.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                HStack(spacing: 8) {
                    Button("快速查看 (空格)") {
                        QuickLookCoordinator.shared.showPreview(url: cachedURL, title: entry.name)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if entry.isPotentiallyNestedArchive {
                        Button("穿透打开嵌套包") {
                            Task { await viewModel.drillIntoNestedArchive(entry) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
        }
    }

    private func metadataFooter(for entry: ArchiveEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(entry.name)
                .font(.system(size: 12.5, weight: .semibold))
                .lineLimit(2)
                .truncationMode(.middle)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                if let px = imagePixelSize, entry.isImageFile {
                    GridRow {
                        Text("分辨率").foregroundStyle(.secondary)
                        Text("\(Int(px.width)) × \(Int(px.height)) 像素").monospacedDigit()
                    }
                }
                if !entry.isDirectory {
                    GridRow {
                        Text("原始大小").foregroundStyle(.secondary)
                        Text(formatByteCount(entry.size)).monospacedDigit()
                    }
                    GridRow {
                        Text("压缩后").foregroundStyle(.secondary)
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
                        Text("方式").foregroundStyle(.secondary)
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
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial)
    }

    // MARK: - Off-Main-Thread ImageIO Downsampled Decoding

    private func loadPreviewContent(from url: URL?, entry: ArchiveEntry?) {
        decodeTask?.cancel()
        avPlayer?.pause()
        avPlayer = nil
        loadedImage = nil
        fullResLoaded = false
        imagePixelSize = nil
        loadedText = nil
        loadedTextTruncated = false
        zoomActualSize = false

        guard let url, let entry else { return }

        if entry.isImageFile {
            decodeTask = Task.detached(priority: .userInitiated) {
                let decoded = Self.decodeDisplayThumbnail(at: url, maxPixelSize: 1800)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    if let decoded {
                        self.loadedImage = NSImage(cgImage: decoded.cgImage, size: NSSize(width: decoded.cgImage.width, height: decoded.cgImage.height))
                        self.imagePixelSize = decoded.originalPixelSize
                        self.fullResLoaded = decoded.isFullRes
                    } else if let fallback = NSImage(contentsOf: url) {
                        self.loadedImage = fallback
                        self.imagePixelSize = fallback.size
                        self.fullResLoaded = true
                    }
                }
            }
        } else if entry.isTextLikeFile {
            decodeTask = Task.detached(priority: .userInitiated) {
                let result = Self.readTextPreview(at: url, maxBytes: 512 * 1024)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.loadedText = result.text
                    self.loadedTextTruncated = result.truncated
                }
            }
        } else if entry.isVideoFile || entry.isAudioFile {
            avPlayer = AVPlayer(url: url)
        }
    }

    private func loadFullResolutionImage(from url: URL) {
        decodeTask?.cancel()
        decodeTask = Task.detached(priority: .userInitiated) {
            let full = NSImage(contentsOf: url)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if let full {
                    self.loadedImage = full
                    self.fullResLoaded = true
                }
            }
        }
    }

    private nonisolated static func decodeDisplayThumbnail(at url: URL, maxPixelSize: Int) -> (cgImage: CGImage, originalPixelSize: CGSize, isFullRes: Bool)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        var origW: CGFloat = 0
        var origH: CGFloat = 0
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
            let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
            let orient = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            if (5...8).contains(orient) {
                origW = h
                origH = w
            } else {
                origW = w
                origH = h
            }
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        let finalSize = (origW > 0 && origH > 0) ? CGSize(width: origW, height: origH) : CGSize(width: cg.width, height: cg.height)
        let isFull = Int(max(finalSize.width, finalSize.height)) <= maxPixelSize
        return (cg, finalSize, isFull)
    }

    private nonisolated static func readTextPreview(at url: URL, maxBytes: Int) -> (text: String?, truncated: Bool) {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return (nil, false) }
        defer { try? fh.close() }
        guard let data = try? fh.read(upToCount: maxBytes + 1) else { return (nil, false) }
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
