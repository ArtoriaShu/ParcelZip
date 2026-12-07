import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct MainWindowView: View {
    @StateObject private var viewModel: ArchiveDocumentViewModel
    @ObservedObject private var coordinator = AppCoordinator.shared
    @ObservedObject private var settings = AppSettings.shared

    @State private var isDropTargeted: Bool = false

    public init(initialURL: URL? = nil) {
        _viewModel = StateObject(wrappedValue: ArchiveDocumentViewModel(initialURL: initialURL))
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                if viewModel.isArchiveOpen {
                    archiveWorkspace
                } else {
                    welcomeDropView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDropProviders(providers)
            }

            if isDropTargeted {
                dropOverlayHighlight
            }

            if let progress = viewModel.activeTask ?? coordinator.activeBackgroundTask {
                TaskProgressOverlay(progress: progress) {
                    if viewModel.activeTask != nil {
                        viewModel.cancelActiveTask()
                    } else {
                        coordinator.cancelActiveBackgroundTask()
                    }
                }
                .padding(.bottom, 42)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if let toast = viewModel.toastBanner ?? coordinator.toastMessage {
                Text(toast)
                    .font(.system(size: 12.5, weight: .medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
                    .shadow(color: .black.opacity(0.14), radius: 10, x: 0, y: 4)
                    .padding(.bottom, 40)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeInOut(duration: 0.18), value: viewModel.activeTask != nil)
        .animation(.easeInOut(duration: 0.18), value: viewModel.toastBanner)
        .navigationTitle(windowTitle)
        .toolbar {
            mainToolbar
        }
        // Password prompt for active window
        .sheet(item: $viewModel.passwordRequest) { req in
            PasswordPromptSheet(
                title: req.title,
                subtitle: req.subtitle,
                isRetry: req.isRetry,
                showSessionReuseOption: req.showSessionReuseOption,
                onSubmit: { pw, _ in
                    viewModel.submitPassword(pw)
                },
                onCancel: {
                    viewModel.cancelPasswordPrompt()
                }
            )
        }
        // Password prompt for Finder-triggered batch tasks
        .sheet(item: $coordinator.batchPasswordPromptState) { state in
            PasswordPromptSheet(
                title: state.isRetry ? "密码错误，请重试" : "输入加密压缩包密码",
                subtitle: "正在处理「\(state.archiveURL.lastPathComponent)」",
                isRetry: state.isRetry,
                showSessionReuseOption: true,
                onSubmit: { pw, reuse in
                    coordinator.submitBatchPassword(pw, rememberForSession: reuse)
                },
                onCancel: {
                    coordinator.cancelBatchPassword()
                }
            )
        }
        // Create Archive Sheet
        .sheet(isPresented: $viewModel.showCreateSheet) {
            CreateArchiveSheet(
                initialSources: viewModel.createInitialSources,
                onCreated: { newArchiveURL in
                    viewModel.showCreateSheet = false
                    viewModel.showToast("已创建压缩包：\(newArchiveURL.lastPathComponent)")
                    Task { await viewModel.openArchive(url: newArchiveURL) }
                },
                onCancel: {
                    viewModel.showCreateSheet = false
                }
            )
        }
        // Repair Archive Sheet
        .sheet(isPresented: $viewModel.showRepairSheet) {
            if let url = viewModel.archiveURL ?? coordinator.pendingRepairURL {
                RepairArchiveSheet(
                    sourceURL: url,
                    detection: viewModel.metadata?.polyglotDetection ?? PolyglotDetector.detect(url: url),
                    initialPassword: viewModel.sessionPassword,
                    onClose: {
                        viewModel.showRepairSheet = false
                        coordinator.pendingRepairURL = nil
                    },
                    onOpenRepaired: { repairedURL in
                        viewModel.showRepairSheet = false
                        coordinator.pendingRepairURL = nil
                        Task { await viewModel.openArchive(url: repairedURL) }
                    }
                )
            }
        }
        // Rename Entry Sheet
        .sheet(item: $viewModel.renamePrompt) { prompt in
            RenameEntrySheet(state: prompt) { newName in
                viewModel.commitRename(entry: prompt.entry, newName: newName)
            } onCancel: {
                viewModel.renamePrompt = nil
            }
        }
        // Integrity Test Report Sheet
        .sheet(item: Binding(
            get: { viewModel.integrityReport.map { IdentifiableIntegrityReport(report: $0) } },
            set: { if $0 == nil { viewModel.integrityReport = nil } }
        )) { wrapper in
            IntegrityReportSheet(report: wrapper.report) {
                viewModel.integrityReport = nil
            }
        }
        // Coordinator global alerts
        .alert(
            coordinator.alertTitle ?? "提示",
            isPresented: Binding(
                get: { coordinator.alertMessage != nil },
                set: { if !$0 { coordinator.alertMessage = nil; coordinator.alertTitle = nil } }
            )
        ) {
            Button("好", role: .cancel) {}
        } message: {
            Text(coordinator.alertMessage ?? "")
        }
        // Observe coordinator open/create/repair requests from FinderSync / Dock / Open With
        .onChange(of: coordinator.pendingOpenURL) { _, url in
            if let url {
                coordinator.pendingOpenURL = nil
                Task { await viewModel.openArchive(url: url) }
            }
        }
        .onChange(of: coordinator.pendingCreateArchiveSources) { _, sources in
            if let sources, !sources.isEmpty {
                coordinator.pendingCreateArchiveSources = nil
                viewModel.openCreateArchiveSheet(with: sources)
            }
        }
        .onChange(of: coordinator.pendingRepairURL) { _, url in
            if let url {
                Task {
                    if viewModel.archiveURL != url {
                        await viewModel.openArchive(url: url)
                    }
                    viewModel.showRepairSheet = true
                }
            }
        }
        .onAppear {
            if let url = coordinator.pendingOpenURL {
                coordinator.pendingOpenURL = nil
                Task { await viewModel.openArchive(url: url) }
            } else if let sources = coordinator.pendingCreateArchiveSources, !sources.isEmpty {
                coordinator.pendingCreateArchiveSources = nil
                viewModel.openCreateArchiveSheet(with: sources)
            } else if let repairURL = coordinator.pendingRepairURL {
                Task {
                    await viewModel.openArchive(url: repairURL)
                    viewModel.showRepairSheet = true
                }
            }
        }
    }

    private var windowTitle: String {
        if let url = viewModel.archiveURL {
            return url.lastPathComponent
        }
        return "ParcelZip"
    }

    // MARK: - 3-Pane Workspace

    private var archiveWorkspace: some View {
        VStack(spacing: 0) {
            HSplitView {
                SidebarTreeView(viewModel: viewModel)
                    .frame(minWidth: 195, idealWidth: 230, maxWidth: 320)

                VStack(spacing: 0) {
                    pathAndFilterBar
                    Divider()
                    ArchiveFileListView(viewModel: viewModel)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(minWidth: 420, maxWidth: .infinity)

                if viewModel.isPreviewVisible {
                    PreviewInspectorView(viewModel: viewModel)
                        .frame(minWidth: 270, idealWidth: 330, maxWidth: 520)
                }
            }
            Divider()
            statusBar
        }
    }

    private var pathAndFilterBar: some View {
        HStack(spacing: 8) {
            Button {
                viewModel.navigateUpDirectory()
            } label: {
                Image(systemName: "arrow.up")
            }
            .buttonStyle(.borderless)
            .disabled(viewModel.selectedDirectoryPath.isEmpty)
            .help("返回上一级目录")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    Button {
                        viewModel.navigateToDirectory("")
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "archivebox")
                                .font(.system(size: 11))
                            Text(viewModel.archiveURL?.lastPathComponent ?? "根目录")
                                .font(.system(size: 12, weight: viewModel.selectedDirectoryPath.isEmpty ? .semibold : .regular))
                        }
                    }
                    .buttonStyle(.plain)

                    let segments = viewModel.selectedDirectoryPath.split(separator: "/").map(String.init)
                    ForEach(Array(segments.enumerated()), id: \.offset) { idx, seg in
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                        let fullPath = segments.prefix(idx + 1).joined(separator: "/")
                        Button(seg) {
                            viewModel.navigateToDirectory(fullPath)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: idx == segments.count - 1 ? .semibold : .regular))
                    }
                }
            }

            Spacer()

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("筛选文件名…", text: $viewModel.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .frame(width: 150)
                if !viewModel.searchQuery.isEmpty {
                    Button {
                        viewModel.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            if let badge = viewModel.metadata?.polyglotDetection?.statusBadgeText {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                    Text(badge)
                        .font(.system(size: 11, weight: .medium))
                    Button("剥离修复") {
                        viewModel.showRepairSheet = true
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(.orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.orange.opacity(0.12), in: Capsule())
            }

            Text("共 \(viewModel.totalFileCount) 个文件 · \(ByteCountFormatter.string(fromByteCount: Int64(viewModel.totalUncompressedSize), countStyle: .file))")
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)

            if !viewModel.selectedEntries.isEmpty {
                Divider().frame(height: 12)
                Text("已选 \(viewModel.selectedEntries.count) 项（\(ByteCountFormatter.string(fromByteCount: Int64(viewModel.selectedTotalSize), countStyle: .file))）")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.primary)
            }

            Spacer()

            Text("提示：拖拽任意文件到访达可直接提取 · 空格快速查看")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }

    // MARK: - Welcome Drop View

    private var welcomeDropView: some View {
        VStack(spacing: 24) {
            Spacer()

            VStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.accentColor.opacity(0.18), Color.teal.opacity(0.14)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 84, height: 84)
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: 38, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }

                VStack(spacing: 6) {
                    Text("欢迎使用 ParcelZip")
                        .font(.system(size: 24, weight: .bold))
                    Text("原生极速 macOS 压缩管理器 · 免改后缀直开视频种 / 图种伪装压缩包")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                }

                if viewModel.isLoadingArchive {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在解析压缩包结构…")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 6)
                } else if let err = viewModel.loadErrorMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(err)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                }

                HStack(spacing: 12) {
                    Button {
                        viewModel.openArchiveViaPanel()
                    } label: {
                        Label("打开压缩包…", systemImage: "folder.badge.plus")
                            .frame(minWidth: 130)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Button {
                        viewModel.openCreateArchiveSheet()
                    } label: {
                        Label("新建压缩包…", systemImage: "plus.rectangle.on.folder")
                            .frame(minWidth: 130)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
                .padding(.top, 4)
            }
            .padding(36)
            .frame(maxWidth: 560)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(
                        isDropTargeted ? Color.accentColor : Color.primary.opacity(0.12),
                        style: StrokeStyle(lineWidth: isDropTargeted ? 2.5 : 1, dash: [7, 5])
                    )
            )

            HStack(spacing: 24) {
                featureChip(icon: "film.stack", title: "免改后缀识别", detail: "直接拖入 .mp4 / .jpg 伪装包")
                featureChip(icon: "eye", title: "包内极速看图", detail: "5 GB+ 大包流式单文件秒开")
                featureChip(icon: "wrench.and.screwdriver", title: "一键剥离修复", detail: "剥离伪装头或抢救残缺包")
            }
            .padding(.top, 4)

            Spacer()
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func featureChip(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 16))
                .foregroundStyle(Color.accentColor)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var dropOverlayHighlight: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(Color.accentColor, lineWidth: 3)
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(Color.accentColor)
                    Text("松开鼠标即可打开压缩包或添加到归档")
                        .font(.system(size: 15, weight: .semibold))
                }
                .padding(20)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            )
            .padding(12)
            .allowsHitTesting(false)
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var mainToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button {
                viewModel.openArchiveViaPanel()
            } label: {
                Label("打开", systemImage: "folder")
            }
            .help("打开压缩包或伪装包 (⌘O)")

            Button {
                viewModel.openCreateArchiveSheet()
            } label: {
                Label("新建", systemImage: "plus.app")
            }
            .help("创建新压缩包 (⌘N)")
        }

        if viewModel.isArchiveOpen {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    Button("智能解压到此处") { viewModel.smartExtractCurrentArchive() }
                    Button("解压到当前文件夹") { viewModel.extractHereCurrentArchive() }
                    Button("解压到同名文件夹") { viewModel.extractToNamedFolderCurrentArchive() }
                    Divider()
                    Button("解压到指定目录…") { viewModel.extractToChosenFolder(selectedOnly: false) }
                    if !viewModel.selectedEntries.isEmpty {
                        Button("仅提取选中项到…") { viewModel.extractToChosenFolder(selectedOnly: true) }
                    }
                } label: {
                    Label("解压", systemImage: "arrow.down.circle.fill")
                } primaryAction: {
                    viewModel.smartExtractCurrentArchive()
                }
                .help("智能解压（点击下拉选择其他模式）")

                Button {
                    viewModel.testCurrentArchiveIntegrity()
                } label: {
                    Label("测试", systemImage: "checkmark.shield")
                }
                .help("测试压缩包完整性")

                Button {
                    viewModel.showRepairSheet = true
                } label: {
                    Label("修复", systemImage: "wrench.and.screwdriver")
                }
                .help("剥离伪装头 / 修复压缩包")

                Divider()

                Button {
                    viewModel.addFilesViaPanel()
                } label: {
                    Label("添加", systemImage: "doc.badge.plus")
                }
                .disabled(!viewModel.isEditableArchive)
                .help(viewModel.isEditableArchive ? "添加文件到当前压缩包" : "此格式或伪装包为只读，修复后可编辑")

                Button {
                    viewModel.deleteSelectedEntries()
                } label: {
                    Label("删除", systemImage: "trash")
                }
                .disabled(!viewModel.isEditableArchive || viewModel.selectedEntries.isEmpty)
                .help("删除选中条目")

                Menu {
                    ForEach(CodePageOption.allCases) { option in
                        Button {
                            viewModel.setCodePage(option)
                        } label: {
                            if viewModel.codePage == option {
                                Label(option.displayName, systemImage: "checkmark")
                            } else {
                                Text(option.displayName)
                            }
                        }
                    }
                } label: {
                    Label(viewModel.codePage.shortLabel, systemImage: "character.book.closed")
                }
                .help("切换文件名编码以消除乱码")

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        viewModel.isPreviewVisible.toggle()
                    }
                    if viewModel.isPreviewVisible {
                        viewModel.refreshPreviewForSelection()
                    }
                } label: {
                    Label("预览", systemImage: "sidebar.right")
                }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .help("开关右侧内置预览面板 (⌥⌘P)")
            }
        }
    }

    // MARK: - Drop Helper

    private func handleDropProviders(_ providers: [NSItemProvider]) -> Bool {
        let validProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !validProviders.isEmpty else { return false }

        Task {
            var urls: [URL] = []
            for provider in validProviders {
                if let url = await loadFileURL(from: provider) {
                    urls.append(url)
                }
            }
            if !urls.isEmpty {
                await MainActor.run {
                    viewModel.handleDroppedURLs(urls)
                }
            }
        }
        return true
    }

    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

// MARK: - Helper Sub-Sheets

private struct IdentifiableIntegrityReport: Identifiable {
    let id = UUID()
    let report: IntegrityTestReport
}

private struct IntegrityReportSheet: View {
    let report: IntegrityTestReport
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: report.passed ? "checkmark.seal.fill" : "xmark.octagon.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(report.passed ? .green : .red)
                VStack(alignment: .leading, spacing: 3) {
                    Text(report.passed ? "完整性校验通过" : "检测到压缩包错误")
                        .font(.system(size: 16, weight: .bold))
                    Text(report.archiveURL.lastPathComponent)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    Text("校验文件数").foregroundStyle(.secondary)
                    Text("\(report.testedFilesCount) 个").monospacedDigit()
                }
                GridRow {
                    Text("校验数据总量").foregroundStyle(.secondary)
                    Text(ByteCountFormatter.string(fromByteCount: Int64(report.totalUncompressedBytes), countStyle: .file)).monospacedDigit()
                }
                GridRow {
                    Text("耗时").foregroundStyle(.secondary)
                    Text(String(format: "%.2f 秒", report.durationSeconds)).monospacedDigit()
                }
            }
            .font(.system(size: 12.5))

            if !report.errors.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("错误详情（\(report.errors.count) 条）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.red)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(report.errors.enumerated()), id: \.offset) { _, err in
                                Text(err)
                                    .font(.system(size: 11, design: .monospaced))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 160)
                    .background(Color.red.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                }
            }

            HStack {
                Spacer()
                Button("完成", action: onClose)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

private struct RenameEntrySheet: View {
    let state: RenamePromptState
    let onCommit: (String) -> Void
    let onCancel: () -> Void

    @State private var name: String = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("重命名条目")
                .font(.system(size: 15, weight: .semibold))
            Text("原路径：\(state.entry.id)")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(2)
            TextField("输入新名称", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { onCommit(name) }
            HStack {
                Spacer()
                Button("取消", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("重命名") { onCommit(name) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name == state.entry.name || name.contains("/"))
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear {
            name = state.newName
            focused = true
        }
    }
}
