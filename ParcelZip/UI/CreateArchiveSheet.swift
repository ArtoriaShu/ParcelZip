import AppKit
import SwiftUI

public struct CreateArchiveSheet: View {
    public let initialSources: [URL]
    public let onCreated: (URL) -> Void
    public let onCancel: () -> Void

    @State private var sources: [URL] = []
    @State private var archiveName: String = "新建压缩包"
    @State private var destinationDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
    @State private var format: OutputArchiveFormat = .zip
    @State private var level: CompressionLevel = .normal
    @State private var useEncryption: Bool = false
    @State private var password: String = ""
    @State private var confirmPassword: String = ""
    @State private var useAES256: Bool = true
    @State private var encryptFileNames: Bool = true
    @State private var enableSplit: Bool = false
    @State private var splitSizeMB: Int = 500
    @State private var excludeMacJunk: Bool = true

    @State private var isCreating: Bool = false
    @State private var progress: ArchiveTaskProgress?
    @State private var taskHandle: ArchiveTaskHandle?
    @State private var errorMessage: String?

    public init(
        initialSources: [URL] = [],
        onCreated: @escaping (URL) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.initialSources = initialSources
        self.onCreated = onCreated
        self.onCancel = onCancel
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Image(systemName: "shippingbox.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(Color.accentColor)
                Text("创建新压缩包")
                    .font(.system(size: 16, weight: .bold))
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Source files box
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("待打包文件（\(sources.count) 项）")
                                .font(.system(size: 12.5, weight: .semibold))
                            Spacer()
                            Button("添加文件或文件夹…") {
                                pickSourceFiles()
                            }
                            .controlSize(.small)
                        }

                        if sources.isEmpty {
                            HStack {
                                Spacer()
                                VStack(spacing: 6) {
                                    Image(systemName: "doc.badge.plus")
                                        .font(.system(size: 22))
                                        .foregroundStyle(.secondary)
                                    Text("点击右上角添加需要压缩的文件或文件夹")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 18)
                                Spacer()
                            }
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                        } else {
                            VStack(spacing: 4) {
                                ForEach(sources, id: \.path) { url in
                                    HStack(spacing: 8) {
                                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                            .resizable()
                                            .frame(width: 16, height: 16)
                                        Text(url.lastPathComponent)
                                            .font(.system(size: 12))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        Button {
                                            sources.removeAll { $0 == url }
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                }
                            }
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }

                    // Output location & name
                    VStack(alignment: .leading, spacing: 8) {
                        Text("输出位置与格式")
                            .font(.system(size: 12.5, weight: .semibold))

                        HStack(spacing: 8) {
                            TextField("压缩包名称", text: $archiveName)
                                .textFieldStyle(.roundedBorder)
                            Text(".\(format.fileExtension)")
                                .font(.system(size: 12.5, weight: .medium).monospaced())
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 8) {
                            Image(systemName: "folder")
                                .foregroundStyle(.secondary)
                            Text(destinationDirectory.path)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                            Spacer()
                            Button("选择目录…") {
                                pickDestinationDirectory()
                            }
                            .controlSize(.small)
                        }
                    }

                    // Format & Compression Level
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                        GridRow {
                            Text("格式")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                            Picker("", selection: $format) {
                                ForEach(OutputArchiveFormat.allCases) { f in
                                    Text(f.displayName).tag(f)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        GridRow {
                            Text("压缩级别")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                            Picker("", selection: $level) {
                                ForEach(CompressionLevel.allCases) { l in
                                    Text(l.displayName).tag(l)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    Divider()

                    // Encryption
                    if format.supportsEncryption {
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle("设置密码加密（AES-256）", isOn: $useEncryption)
                                .font(.system(size: 12.5, weight: .medium))

                            if useEncryption {
                                HStack(spacing: 8) {
                                    SecureField("输入密码", text: $password)
                                        .textFieldStyle(.roundedBorder)
                                    SecureField("确认密码", text: $confirmPassword)
                                        .textFieldStyle(.roundedBorder)
                                }
                                if !confirmPassword.isEmpty && password != confirmPassword {
                                    Text("两次输入的密码不一致")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.red)
                                }
                                if format == .zip {
                                    Toggle("使用强加密 AES-256（取消则使用兼容 ZipCrypto）", isOn: $useAES256)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                } else if format == .sevenZip {
                                    Toggle("同时加密文件名（-mhe=on）", isOn: $encryptFileNames)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    // Split volumes
                    if format.supportsSplitVolumes {
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle("分卷压缩", isOn: $enableSplit)
                                .font(.system(size: 12.5, weight: .medium))

                            if enableSplit {
                                HStack(spacing: 8) {
                                    Text("每卷大小 (MB)")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                    TextField("MB", value: $splitSizeMB, format: .number)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 90)
                                    ForEach([100, 500, 1024, 4096], id: \.self) { preset in
                                        Button(preset >= 1024 ? "\(preset / 1024) GB" : "\(preset) MB") {
                                            splitSizeMB = preset
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                    }
                                }
                            }
                        }
                    }

                    Toggle("自动排除 macOS 系统垃圾文件（.DS_Store / __MACOSX）", isOn: $excludeMacJunk)
                        .font(.system(size: 12))

                    if let err = errorMessage {
                        Text(err)
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }

                    if isCreating, let prog = progress {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(prog.currentItem.isEmpty ? "正在写入压缩包…" : prog.currentItem)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer()
                                if prog.fractionCompleted >= 0 {
                                    Text("\(Int((prog.fractionCompleted * 100).rounded()))%")
                                        .font(.system(size: 11.5).monospacedDigit())
                                }
                            }
                            if prog.fractionCompleted >= 0 {
                                ProgressView(value: prog.fractionCompleted)
                            } else {
                                ProgressView()
                            }
                        }
                    }
                }
                .padding(20)
            }

            Divider()

            HStack {
                Spacer()
                Button(isCreating ? "停止" : "取消", role: .cancel) {
                    if isCreating {
                        taskHandle?.cancel()
                    } else {
                        onCancel()
                    }
                }
                .keyboardShortcut(.cancelAction)

                Button("开始压缩") {
                    startCompression()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!canStart || isCreating)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 520, height: 560)
        .onAppear {
            sources = initialSources
            if let first = initialSources.first {
                destinationDirectory = first.deletingLastPathComponent()
                if initialSources.count == 1 {
                    let stem = first.deletingPathExtension().lastPathComponent
                    archiveName = stem.isEmpty ? first.lastPathComponent : stem
                } else {
                    archiveName = first.deletingLastPathComponent().lastPathComponent
                }
            }
        }
    }

    private var canStart: Bool {
        guard !sources.isEmpty, !archiveName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        if useEncryption && format.supportsEncryption {
            return !password.isEmpty && password == confirmPassword
        }
        return true
    }

    private func pickSourceFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "添加"
        if panel.runModal() == .OK {
            for url in panel.urls where !sources.contains(url) {
                sources.append(url)
            }
            if sources.count == panel.urls.count, let first = sources.first {
                destinationDirectory = first.deletingLastPathComponent()
                let stem = first.deletingPathExtension().lastPathComponent
                if !stem.isEmpty { archiveName = stem }
            }
        }
    }

    private func pickDestinationDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = destinationDirectory
        panel.prompt = "选择"
        if panel.runModal() == .OK, let url = panel.url {
            destinationDirectory = url
        }
    }

    private func startCompression() {
        errorMessage = nil
        isCreating = true
        let cleanName = archiveName.trimmingCharacters(in: .whitespacesAndNewlines)
        let outputURL = destinationDirectory.appendingPathComponent("\(cleanName).\(format.fileExtension)")
        let options = CompressionOptions(
            outputURL: outputURL,
            format: format,
            level: level,
            password: (useEncryption && format.supportsEncryption && !password.isEmpty) ? password : nil,
            encryptFileNames: encryptFileNames,
            useAES256: useAES256,
            splitVolumeSizeMB: (enableSplit && format.supportsSplitVolumes && splitSizeMB > 0) ? splitSizeMB : nil,
            excludeMacJunk: excludeMacJunk
        )
        let handle = ArchiveTaskHandle()
        taskHandle = handle
        progress = ArchiveTaskProgress(title: "正在创建 \(outputURL.lastPathComponent)", fractionCompleted: -1)

        Task {
            do {
                let finalURL = try await SevenZipEngine.shared.createArchive(
                    sources: sources,
                    options: options,
                    taskHandle: handle,
                    onProgress: { prog in
                        Task { @MainActor in
                            self.progress = prog
                        }
                    }
                )
                isCreating = false
                taskHandle = nil
                progress = nil
                onCreated(finalURL)
            } catch ArchiveEngineError.cancelled {
                isCreating = false
                taskHandle = nil
                progress = nil
                errorMessage = "已取消压缩"
            } catch {
                isCreating = false
                taskHandle = nil
                progress = nil
                errorMessage = error.localizedDescription
            }
        }
    }
}
