import AppKit
import SwiftUI

public struct CreateArchiveSheet: View {
    public let initialSources: [URL]
    public let onCreated: (URL) -> Void
    public let onCancel: () -> Void

    @State private var sources: [URL] = []
    @State private var archiveName: String = L10n.s("新建压缩包")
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
    @State private var selfExtracting: Bool = false
    @State private var comment: String = ""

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
                Text(L10n.s("创建新压缩包"))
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
                            Text(L10n.f("待打包文件（%d 项）", sources.count))
                                .font(.system(size: 12.5, weight: .semibold))
                            Spacer()
                            Button(L10n.s("添加文件或文件夹…")) {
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
                                    Text(L10n.s("点击右上角添加需要压缩的文件或文件夹"))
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
                                        .accessibilityLabel(L10n.s("删除"))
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
                        Text(L10n.s("输出位置与格式"))
                            .font(.system(size: 12.5, weight: .semibold))

                        HStack(spacing: 8) {
                            TextField(L10n.s("压缩包名称"), text: $archiveName)
                                .textFieldStyle(.roundedBorder)
                            Text(".\(outputExtension)")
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
                            Button(L10n.s("选择目录…")) {
                                pickDestinationDirectory()
                            }
                            .controlSize(.small)
                        }
                    }

                    // Format & Compression Level
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                        GridRow {
                            Text(L10n.s("格式"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                            Picker("", selection: $format) {
                                ForEach(OutputArchiveFormat.allCases) { f in
                                    Text(f.displayName).tag(f)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 240, alignment: .leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        GridRow {
                            Text(L10n.s("压缩级别"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                            Picker("", selection: $level) {
                                ForEach(CompressionLevel.allCases) { l in
                                    Text(l.displayName).tag(l)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 240, alignment: .leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    Divider()

                    // Encryption
                    if format.supportsEncryption {
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle(L10n.s("设置密码加密（AES-256）"), isOn: $useEncryption)
                                .font(.system(size: 12.5, weight: .medium))

                            if useEncryption {
                                HStack(spacing: 8) {
                                    SecureField(L10n.s("输入密码"), text: $password)
                                        .textFieldStyle(.roundedBorder)
                                    SecureField(L10n.s("确认密码"), text: $confirmPassword)
                                        .textFieldStyle(.roundedBorder)
                                }
                                if !confirmPassword.isEmpty && password != confirmPassword {
                                    Text(L10n.s("两次输入的密码不一致"))
                                        .font(.system(size: 11))
                                        .foregroundStyle(.red)
                                }
                                if format == .zip {
                                    Toggle(L10n.s("使用强加密 AES-256（取消则使用兼容 ZipCrypto）"), isOn: $useAES256)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                } else if format == .sevenZip {
                                    Toggle(L10n.s("同时加密文件名（-mhe=on）"), isOn: $encryptFileNames)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    // Self-extracting archive (Windows .exe)
                    if format.supportsSelfExtracting {
                        VStack(alignment: .leading, spacing: 4) {
                            Toggle(L10n.s("创建自解压程序（.exe，适用于 Windows）"), isOn: $selfExtracting)
                                .font(.system(size: 12.5, weight: .medium))
                            if selfExtracting {
                                Text(L10n.s("接收方无需安装解压软件，双击即可选择位置解压。自解压包不支持分卷，且未签名的 .exe 可能触发 Windows SmartScreen 提示。"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    // Split volumes
                    if format.supportsSplitVolumes && !isSelfExtracting {
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle(L10n.s("分卷压缩"), isOn: $enableSplit)
                                .font(.system(size: 12.5, weight: .medium))

                            if enableSplit {
                                HStack(spacing: 8) {
                                    Text(L10n.s("每卷大小 (MB)"))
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

                    // ZIP archive comment
                    if format.supportsComment {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.s("压缩包注释（可选）"))
                                .font(.system(size: 12.5, weight: .medium))
                            if isSplitEnabled {
                                Text(L10n.s("分卷压缩包暂不支持写入注释。"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            } else {
                                TextEditor(text: $comment)
                                    .font(.system(size: 12))
                                    .scrollContentBackground(.hidden)
                                    .padding(6)
                                    .frame(height: 68)
                                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                                    )
                                if isCommentTooLong {
                                    Text(L10n.f("注释过长：ZIP 注释最多 %d 字节（UTF-8 编码后）。", ArchiveCommentService.maxZipCommentBytes))
                                        .font(.system(size: 11))
                                        .foregroundStyle(.red)
                                }
                            }
                        }
                    }

                    Toggle(L10n.s("排除 macOS 元数据文件（.DS_Store / __MACOSX）"), isOn: $excludeMacJunk)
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
                                Text(prog.currentItem.isEmpty ? L10n.s("正在写入压缩包…") : prog.currentItem)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer()
                                if prog.fractionCompleted >= 0 {
                                    Text("\(Int((min(max(prog.fractionCompleted, 0), 1) * 100).rounded()))%")
                                        .font(.system(size: 11.5).monospacedDigit())
                                }
                            }
                            if prog.fractionCompleted >= 0 {
                                ProgressView(value: min(max(prog.fractionCompleted, 0), 1))
                            } else {
                                ProgressView()
                            }
                        }
                    }
                }
                .disabled(isCreating)
                .padding(20)
            }

            Divider()

            HStack {
                Spacer()
                Button(role: .cancel) {
                    if isCreating {
                        taskHandle?.cancel()
                    } else {
                        onCancel()
                    }
                } label: {
            PZStableLabel(isCreating ? L10n.s("停止") : L10n.s("取消"),
                          variants: [L10n.s("停止"), L10n.s("取消")])
        }
                .keyboardShortcut(.cancelAction)

                Button(L10n.s("开始压缩")) {
                    startCompression()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!canStart || isCreating)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 520, height: 620)
        .onDisappear {
            taskHandle?.cancel()
            taskHandle = nil
            progress = nil
            isCreating = false
        }
        .onAppear {
            sources = initialSources
            if let first = initialSources.first {
                destinationDirectory = first.deletingLastPathComponent()
                if initialSources.count == 1 {
                    let stem = first.deletingPathExtension().lastPathComponent
                    archiveName = (stem.isEmpty || stem == "/") ? L10n.s("新建压缩包") : stem
                } else {
                    let parentName = first.deletingLastPathComponent().lastPathComponent
                    archiveName = (parentName.isEmpty || parentName == "/") ? L10n.s("新建压缩包") : parentName
                }
            }
        }
    }

    private var canStart: Bool {
        let trimmed = archiveName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sources.isEmpty,
              !trimmed.isEmpty,
              trimmed != ".",
              trimmed != "..",
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("\0") else {
            return false
        }
        if isSplitEnabled && splitSizeMB <= 0 {
            return false
        }
        if effectiveComment != nil && isCommentTooLong {
            return false
        }
        if useEncryption && format.supportsEncryption {
            return !password.isEmpty && password == confirmPassword
        }
        return true
    }

    private var isSelfExtracting: Bool { selfExtracting && format.supportsSelfExtracting }

    private var isSplitEnabled: Bool { enableSplit && format.supportsSplitVolumes && !isSelfExtracting }

    private var outputExtension: String { isSelfExtracting ? "exe" : format.fileExtension }

    private var effectiveComment: String? {
        guard format.supportsComment, !isSplitEnabled,
              !comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return comment
    }

    private var isCommentTooLong: Bool {
        let lineBreaks = comment.reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
        return comment.utf8.count + lineBreaks > ArchiveCommentService.maxZipCommentBytes
    }

    private func pickSourceFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = L10n.s("添加")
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
        panel.prompt = L10n.s("选择")
        if panel.runModal() == .OK, let url = panel.url {
            destinationDirectory = url
        }
    }

    private func startCompression() {
        guard taskHandle == nil, canStart else { return }
        let selectedSources = sources
        errorMessage = nil
        isCreating = true
        let cleanName = archiveName.trimmingCharacters(in: .whitespacesAndNewlines)
        let outputURL = destinationDirectory.appendingPathComponent("\(cleanName).\(outputExtension)")
        let options = CompressionOptions(
            outputURL: outputURL,
            format: format,
            level: level,
            password: (useEncryption && format.supportsEncryption && !password.isEmpty) ? password : nil,
            encryptFileNames: encryptFileNames,
            useAES256: useAES256,
            splitVolumeSizeMB: (isSplitEnabled && splitSizeMB > 0) ? splitSizeMB : nil,
            excludeMacJunk: excludeMacJunk,
            selfExtracting: isSelfExtracting,
            comment: effectiveComment
        )
        let handle = ArchiveTaskHandle()
        taskHandle = handle
        progress = ArchiveTaskProgress(title: L10n.f("正在创建 %@", outputURL.lastPathComponent), fractionCompleted: -1)

        Task {
            defer {
                if taskHandle === handle {
                    taskHandle = nil
                    progress = nil
                    isCreating = false
                }
            }
            do {
                try await ArchiveWriter.shared.acquire(outputURL.lastPathComponent, handle: handle)
                defer { ArchiveWriter.shared.release(handle) }
                let finalURL = try await SevenZipEngine.shared.createArchive(
                    sources: selectedSources,
                    options: options,
                    taskHandle: handle,
                    onProgress: { prog in
                        Task { @MainActor in
                            guard self.taskHandle === handle, !handle.isCancelled else { return }
                            self.progress = prog
                        }
                    }
                )
                guard taskHandle === handle else { return }
                onCreated(finalURL)
            } catch ArchiveEngineError.cancelled {
                guard taskHandle === handle else { return }
                BrowserTasks.shared.record(outputURL.lastPathComponent, state: L10n.s("已取消"))
                errorMessage = L10n.s("已取消压缩")
            } catch {
                guard taskHandle === handle else { return }
                BrowserTasks.shared.record(outputURL.lastPathComponent, state: error.localizedDescription)
                errorMessage = error.localizedDescription
            }
        }
    }
}
