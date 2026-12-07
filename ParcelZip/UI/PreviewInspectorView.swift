import AVFoundation
import AVKit
import AppKit
import PDFKit
import SwiftUI

public struct PreviewInspectorView: View {
    @ObservedObject public var viewModel: ArchiveDocumentViewModel

    @State private var loadedImage: NSImage?
    @State private var imagePixelSize: CGSize?
    @State private var loadedText: String?
    @State private var loadedTextTruncated: Bool = false
    @State private var avPlayer: AVPlayer?
    @State private var zoomActualSize: Bool = false

    public init(viewModel: ArchiveDocumentViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            contentArea
            if let entry = viewModel.primarySelectedEntry {
                Divider()
                metadataFooter(for: entry)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: viewModel.previewFileURL) { _, newURL in
            loadPreviewContent(from: newURL, entry: viewModel.primarySelectedEntry)
        }
        .onDisappear {
            avPlayer?.pause()
            avPlayer = nil
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Text("快速预览")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            HStack(spacing: 2) {
                Button {
                    viewModel.selectPreviousPreviewItem()
                } label: {
                    Image(systemName: "chevron.up")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help("上一个文件 (↑)")

                Button {
                    viewModel.selectNextPreviewItem()
                } label: {
                    Image(systemName: "chevron.down")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help("下一个文件 (↓)")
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
                        viewModel.navigateToDirectory(entry.id)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            } else if viewModel.previewSkippedTooLarge {
                VStack(spacing: 12) {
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
                    Text("文件较大（\(ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file))），为避免自动提取耗时或占用临时空间，默认不自动预览。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    VStack(spacing: 8) {
                        if entry.isPotentiallyNestedArchive {
                            Button {
                                Task { await viewModel.drillIntoNestedArchive(entry) }
                            } label: {
                                Label("穿透打开嵌套 / 伪装包", systemImage: "arrow.right.doc.on.clipboard")
                                    .frame(maxWidth: 210)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)
                        }
                        HStack(spacing: 8) {
                            Button("提取并预览") {
                                viewModel.forcePreviewSelected()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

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
                    Text("\(Int(px.width)) × \(Int(px.height)) px")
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
                        QuickLookCoordinator.shared.showPreview(url: cachedURL)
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
                        Text(ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file)).monospacedDigit()
                    }
                    GridRow {
                        Text("压缩后").foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            Text(ByteCountFormatter.string(fromByteCount: Int64(entry.packedSize), countStyle: .file)).monospacedDigit()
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

    private func loadPreviewContent(from url: URL?, entry: ArchiveEntry?) {
        avPlayer?.pause()
        avPlayer = nil
        loadedImage = nil
        imagePixelSize = nil
        loadedText = nil
        loadedTextTruncated = false
        zoomActualSize = false

        guard let url, let entry else { return }

        if entry.isImageFile {
            if let img = NSImage(contentsOf: url) {
                loadedImage = img
                if let rep = img.representations.first, rep.pixelsWide > 0 && rep.pixelsHigh > 0 {
                    imagePixelSize = CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
                } else {
                    imagePixelSize = img.size
                }
            }
        } else if entry.isTextLikeFile {
            if let fh = try? FileHandle(forReadingFrom: url) {
                defer { try? fh.close() }
                let maxBytes = 512 * 1024
                if let data = try? fh.read(upToCount: maxBytes + 1) {
                    loadedTextTruncated = data.count > maxBytes
                    let slice = data.prefix(maxBytes)
                    if let utf8 = String(data: slice, encoding: .utf8) {
                        loadedText = utf8
                    } else {
                        let gbkEnc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
                        loadedText = String(data: slice, encoding: gbkEnc) ?? String(decoding: slice, as: UTF8.self)
                    }
                }
            }
        } else if entry.isVideoFile || entry.isAudioFile {
            avPlayer = AVPlayer(url: url)
        }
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
