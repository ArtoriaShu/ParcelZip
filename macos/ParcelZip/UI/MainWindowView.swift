import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct MainWindowView: View {
    public let launchPayload: WindowLaunchPayload

    @StateObject private var viewModel = ArchiveDocumentViewModel()
    @StateObject private var windowBox = WeakWindowBox()
    @ObservedObject private var coordinator = AppCoordinator.shared
    @ObservedObject private var settings = AppSettings.shared

    @State private var windowID = UUID()
    @State private var isDropTargeted: Bool = false
    @State private var didApplyLaunchPayload: Bool = false
    @State private var isSidebarVisible: Bool = AppSettings.shared.showSidebarByDefault
    @State private var splitProportionRequest: SplitProportionRequest?
    @FocusState private var isSearchFocused: Bool

    private var hostedWindow: NSWindow? { windowBox.window }

    public init(launchPayload: WindowLaunchPayload = WindowLaunchPayload()) {
        self.launchPayload = launchPayload
    }

    public init(initialURL: URL? = nil) {
        self.launchPayload = WindowLaunchPayload(openURL: initialURL)
    }

    public var body: some View {
        let _ = settings.appLanguage
        ZStack(alignment: .bottom) {
            Group {
                if viewModel.isArchiveOpen {
                    archiveWorkspace
                } else {
                    welcomeDropView
                }
            }
            .id(settings.appLanguage)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDropProviders(providers)
            }

            if isDropTargeted {
                dropOverlayHighlight
            }

            if viewModel.isLightboxPresented {
                PreviewLightboxOverlay(viewModel: viewModel, windowBox: windowBox)
                    .transition(.opacity)
                    .zIndex(50)
            }

            VStack(spacing: 8) {
                if let toast = viewModel.toastBanner ?? (isActiveWindowForCoordinator ? coordinator.toastMessage : nil) {
                    Text(toast)
                        .font(.system(size: 12.5, weight: .medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
                        .shadow(color: .black.opacity(0.14), radius: 10, x: 0, y: 4)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }

                if let progress = viewModel.activeTask ?? (isActiveWindowForCoordinator ? coordinator.activeBackgroundTask : nil) {
                    let canCancel = viewModel.activeTask != nil ? viewModel.activeTaskCancellable : true
                    TaskProgressOverlay(progress: progress, showCancel: canCancel) {
                        if viewModel.activeTask != nil {
                            viewModel.cancelActiveTask()
                        } else {
                            coordinator.cancelActiveBackgroundTask()
                        }
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.bottom, 40)
            .zIndex(65)
        }
        .background(WindowHostObserver(windowBox: windowBox))
        .animation(.easeInOut(duration: 0.18), value: viewModel.activeTask != nil)
        .animation(.easeInOut(duration: 0.18), value: viewModel.toastBanner)
        .animation(.easeInOut(duration: 0.15), value: viewModel.isLightboxPresented)
        .navigationTitle(windowTitle)
        .toolbar {
            mainToolbar
        }
        // Password prompt for this window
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
        // Password prompt for Finder-triggered batch tasks (only presented by key/primary window)
        .sheet(item: Binding(
            get: { isActiveWindowForCoordinator ? coordinator.batchPasswordPromptState : nil },
            set: { if $0 == nil { coordinator.cancelBatchPassword() } }
        )) { state in
            PasswordPromptSheet(
                title: state.isRetry ? L10n.s("密码错误，请重试") : L10n.s("输入加密压缩包密码"),
                subtitle: state.remainingCount > 1
                    ? L10n.f("正在处理「%@」（本批还剩 %d 个）", state.archiveURL.lastPathComponent, state.remainingCount)
                    : L10n.f("正在处理「%@」", state.archiveURL.lastPathComponent),
                isRetry: state.isRetry,
                showSessionReuseOption: true,
                onSubmit: { pw, reuse in
                    coordinator.submitBatchPassword(pw, rememberForSession: reuse)
                },
                onSkip: state.remainingCount > 1 ? {
                    coordinator.skipCurrentBatchArchive()
                } : nil,
                onCancel: {
                    coordinator.cancelBatchPassword()
                }
            )
        }
        // Finder Batch Results Sheet
        .sheet(isPresented: Binding(
            get: { isActiveWindowForCoordinator && coordinator.batchResults != nil },
            set: { if !$0 { coordinator.dismissBatchResults() } }
        )) {
            if let results = coordinator.batchResults {
                BatchResultsSheet(
                    title: coordinator.batchResultsTitle ?? L10n.s("批量操作结果"),
                    results: results,
                    onRetry: { item in
                        coordinator.retryBatchItem(item)
                    },
                    onClose: {
                        coordinator.dismissBatchResults()
                    }
                )
            }
        }
        // Create Archive Sheet
        .sheet(isPresented: $viewModel.showCreateSheet) {
            CreateArchiveSheet(
                initialSources: viewModel.createInitialSources,
                onCreated: { newArchiveURL in
                    viewModel.showCreateSheet = false
                    viewModel.showToast(L10n.f("已创建压缩包：%@", newArchiveURL.lastPathComponent))
                    Task { await viewModel.openArchive(url: newArchiveURL) }
                },
                onCancel: {
                    viewModel.showCreateSheet = false
                }
            )
        }
        // Immutable-target Repair Sheet
        .sheet(item: $viewModel.repairTargetRequest) { req in
            RepairArchiveSheet(
                sourceURL: req.sourceURL,
                displayName: req.displayName,
                defaultOutputDirectory: req.defaultOutputDirectory,
                detection: req.detection,
                initialPassword: req.initialPassword,
                onClose: {
                    viewModel.repairTargetRequest = nil
                },
                onOpenRepaired: { repairedURL in
                    viewModel.repairTargetRequest = nil
                    Task { await viewModel.openArchive(url: repairedURL) }
                }
            )
        }
        // Rename Entry Sheet
        .sheet(item: $viewModel.renamePrompt) { prompt in
            RenameEntrySheet(state: prompt) { newName in
                viewModel.commitRename(entry: prompt.entry, newName: newName)
            } onCancel: {
                viewModel.renamePrompt = nil
            }
        }
        // Archive Comment Sheet
        .sheet(isPresented: $viewModel.showCommentSheet) {
            ArchiveCommentSheet(
                archiveName: viewModel.currentDisplayName,
                initialComment: viewModel.archiveComment ?? "",
                isEditable: viewModel.canEditArchiveComment,
                onSave: { comment in viewModel.saveArchiveComment(comment) },
                onClose: { viewModel.showCommentSheet = false }
            )
        }
        // Integrity Test Report Sheet
        .sheet(item: $viewModel.integrityReport) { report in
            IntegrityReportSheet(report: report) {
                viewModel.integrityReport = nil
            }
        }
        // Coordinator global alerts
        .alert(
            coordinator.alertTitle ?? L10n.s("提示"),
            isPresented: Binding(
                get: { isActiveWindowForCoordinator && coordinator.alertMessage != nil },
                set: { if !$0 { coordinator.alertMessage = nil; coordinator.alertTitle = nil } }
            )
        ) {
            Button(L10n.s("好"), role: .cancel) {}
        } message: {
            Text(coordinator.alertMessage ?? "")
        }
        // Focused-window keyboard command listeners
        .onReceive(NotificationCenter.default.publisher(for: .parcelZipFocusSearch)) { _ in
            if isKeyWindow && !viewModel.isLightboxPresented { isSearchFocused = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .parcelZipNavigateUp)) { _ in
            if isKeyWindow && !viewModel.isLightboxPresented && viewModel.isArchiveOpen {
                viewModel.navigateUpDirectoryOrLayer()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .parcelZipOpenInFocusedWindow)) { _ in
            if isKeyWindow && !viewModel.isLightboxPresented { viewModel.openArchiveViaPanel() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .parcelZipCreateInFocusedWindow)) { _ in
            if isKeyWindow && !viewModel.isLightboxPresented { viewModel.openCreateArchiveSheet() }
        }
        .onAppear {
            coordinator.registerWindow(id: windowID)
            if !didApplyLaunchPayload {
                didApplyLaunchPayload = true
                applyLaunchPayload(launchPayload)
            }
            syncEmptyWindowClaim()
        }
        .onChange(of: viewModel.isArchiveOpen) { _, open in
            if open { coordinator.markUserInteractiveSession() }
            syncEmptyWindowClaim()
        }
        .onChange(of: viewModel.isLoadingArchive) { _, loading in
            if loading { coordinator.markUserInteractiveSession() }
            syncEmptyWindowClaim()
        }
        .onChange(of: viewModel.showCreateSheet) { _, showing in
            if showing { coordinator.markUserInteractiveSession() }
            syncEmptyWindowClaim()
        }
        .onChange(of: viewModel.repairTargetRequest != nil) { _, showing in
            if showing { coordinator.markUserInteractiveSession() }
            syncEmptyWindowClaim()
        }
        .onChange(of: settings.showSidebarByDefault) { _, newValue in
            withAnimation(.easeInOut(duration: 0.16)) {
                isSidebarVisible = newValue
            }
        }
        .onChange(of: settings.showPreviewInspectorByDefault) { _, newValue in
            withAnimation(.easeInOut(duration: 0.16)) {
                viewModel.isPreviewVisible = newValue
            }
            if newValue {
                viewModel.refreshPreviewForSelection()
            }
        }
        .onChange(of: settings.defaultPreviewWidthFraction) { _, newFraction in
            splitProportionRequest = SplitProportionRequest(rightFraction: CGFloat(newFraction))
        }
        .onDisappear {
            coordinator.unregisterWindow(id: windowID)
            viewModel.cleanupAllOwnedScratchDirectories()
        }
    }

    private var isKeyWindow: Bool {
        hostedWindow?.isKeyWindow == true
    }

    private var isActiveWindowForCoordinator: Bool {
        if coordinator.isUsingCompactHUD { return false }
        if let hostID = coordinator.coordinatorHostWindowID {
            return hostID == windowID
        }
        return hostedWindow?.isKeyWindow == true
    }

    private var windowTitle: String {
        if viewModel.isInsideNestedArchive {
            return L10n.f("%@（第 %d 层）", viewModel.currentDisplayName, viewModel.nestedStack.count)
        }
        return viewModel.isArchiveOpen ? viewModel.currentDisplayName : "ParcelZip"
    }

    private func applyLaunchPayload(_ payload: WindowLaunchPayload) {
        if let openURL = payload.openURL {
            coordinator.markUserInteractiveSession()
            Task { await viewModel.openArchive(url: openURL) }
        } else if let repairURL = payload.repairURL {
            coordinator.markUserInteractiveSession()
            // Open repair sheet directly without concurrently triggering an interactive password sheet collision.
            viewModel.openRepairSheetForExternalURL(repairURL)
        } else if let createSources = payload.createSources, !createSources.isEmpty {
            coordinator.markUserInteractiveSession()
            viewModel.openCreateArchiveSheet(with: createSources)
        }
    }

    private func syncEmptyWindowClaim() {
        let isIdleEmpty = !viewModel.isArchiveOpen && !viewModel.isLoadingArchive &&
            viewModel.repairTargetRequest == nil && !viewModel.showCreateSheet
        if isIdleEmpty {
            let box = windowBox
            let id = windowID
            coordinator.registerEmptyWindowClaim(id: id) { [weak viewModel, weak box] payload in
                guard let viewModel,
                      box?.window?.isVisible == true,
                      !viewModel.isArchiveOpen,
                      !viewModel.isLoadingArchive,
                      viewModel.repairTargetRequest == nil,
                      !viewModel.showCreateSheet else { return false }
                if let openURL = payload.openURL {
                    Task { await viewModel.openArchive(url: openURL) }
                    return true
                } else if let repairURL = payload.repairURL {
                    viewModel.openRepairSheetForExternalURL(repairURL)
                    return true
                } else if let sources = payload.createSources, !sources.isEmpty {
                    viewModel.openCreateArchiveSheet(with: sources)
                    return true
                }
                return false
            }
        } else {
            coordinator.clearEmptyWindowClaim(id: windowID)
        }
    }

    // MARK: - 3-Pane Workspace

    private var archiveWorkspace: some View {
        VStack(spacing: 0) {
            if let err = viewModel.workspaceErrorMessage {
                inlineErrorBanner(err)
                Divider()
            }

            ParcelThreePaneSplitView(
                showLeft: isSidebarVisible,
                showRight: viewModel.isPreviewVisible,
                initialRightFraction: CGFloat(settings.defaultPreviewWidthFraction),
                proportionRequest: splitProportionRequest
            ) {
                SidebarTreeView(viewModel: viewModel)
            } center: {
                VStack(spacing: 0) {
                    unifiedBreadcrumbAndFilterBar
                    Divider()

                    if let nestedCandidate = viewModel.singleNestedCandidate {
                        singleNestedBanner(for: nestedCandidate)
                        Divider()
                    }

                    ArchiveFileListView(viewModel: viewModel)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } right: {
                PreviewInspectorView(
                    viewModel: viewModel,
                    isExpandedLayout: !isSidebarVisible,
                    onToggleExpandedLayout: {
                        isSidebarVisible.toggle()
                        if !isSidebarVisible {
                            splitProportionRequest = SplitProportionRequest(rightFraction: 0.65)
                        } else {
                            splitProportionRequest = SplitProportionRequest(rightFraction: CGFloat(settings.defaultPreviewWidthFraction))
                        }
                    },
                    onSelectProportion: { fraction in
                        if fraction >= 0.65 {
                            isSidebarVisible = false
                        }
                        splitProportionRequest = SplitProportionRequest(rightFraction: fraction)
                    }
                )
            }
            Divider()
            statusBar
        }
    }

    private func inlineErrorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.system(size: 12))
                .lineLimit(2)
            Spacer()
            Button {
                viewModel.workspaceErrorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.11))
    }

    /// Unified Top Breadcrumb Bar: Nesting Layer Capsules + Folder Segments + Layer Export/Repair Menu + Search
    private var unifiedBreadcrumbAndFilterBar: some View {
        HStack(spacing: 8) {
            Button {
                viewModel.navigateUpDirectoryOrLayer()
            } label: {
                Image(systemName: "arrow.up")
            }
            .buttonStyle(.borderless)
            .disabled(viewModel.selectedDirectoryPath.isEmpty && !viewModel.isInsideNestedArchive)
            .help(L10n.s("返回上一级目录或上一层压缩包 (⌘↑)"))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    // Archive Layer Capsules
                    ForEach(Array(viewModel.nestedStack.enumerated()), id: \.element.id) { idx, frame in
                        let isCurrentLayer = idx == viewModel.nestedStack.count - 1
                        if idx > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.orange)
                        }
                        if isCurrentLayer {
                            Menu {
                                Button(L10n.s("返回此层根目录")) {
                                    viewModel.navigateToDirectory("")
                                }
                                if !viewModel.isInsideNestedArchive, let rootURL = viewModel.archiveURL {
                                    Divider()
                                    Button(L10n.s("在访达中显示原文件")) {
                                        NSWorkspace.shared.activateFileViewerSelecting([rootURL])
                                    }
                                    Button(L10n.s("剥离伪装头 / 修复此压缩包…")) {
                                        viewModel.openRepairSheetForCurrentArchive()
                                    }
                                }
                                if viewModel.isInsideNestedArchive {
                                    Divider()
                                    Button(L10n.s("将此层导出到原目录…")) {
                                        viewModel.exportCurrentNestedLayer()
                                    }
                                    Button(L10n.s("剥离伪装头并另存到原目录…")) {
                                        viewModel.openRepairSheetForCurrentArchive()
                                    }
                                    Button(L10n.s("返回上一层（并释放临时缓存）")) {
                                        viewModel.navigateToNestedFrame(at: idx - 1)
                                    }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: frame.isDisguised ? "film.stack" : "archivebox.fill")
                                        .font(.system(size: 10.5))
                                    Text(frame.displayName)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .lineLimit(1)
                                    if viewModel.nestedStack.count > 1 {
                                        Text(L10n.f("第 %d 层", idx + 1))
                                            .font(.system(size: 9.5, weight: .bold))
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
                                            .background(Color.orange.opacity(0.22), in: Capsule())
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    (frame.isDisguised ? Color.orange : Color.accentColor).opacity(0.14),
                                    in: Capsule()
                                )
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                        } else {
                            Button {
                                viewModel.navigateToNestedFrame(at: idx)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "archivebox")
                                        .font(.system(size: 10))
                                    Text(frame.displayName)
                                        .font(.system(size: 11.5))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .help(L10n.f("点击返回第 %d 层：%@", idx + 1, frame.displayName))
                        }
                    }

                    // Directory Segments inside current layer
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

            Spacer(minLength: 8)

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField(L10n.s("筛选文件名… (⌘F)"), text: $viewModel.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .frame(width: 150)
                    .focused($isSearchFocused)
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

    private func singleNestedBanner(for candidate: ArchiveEntry) -> some View {
        let titleText = L10n.f("检测到单层嵌套 / 潜在伪装压缩包：%@（%@）", candidate.name, formatByteCount(candidate.size))
        let subtitleText = L10n.s("可直接穿透预览下一层，或一键剥开全部嵌套直接解压到原目录")

        let actionButtons = HStack(spacing: 8) {
            Button(L10n.s("穿透浏览下一层")) {
                Task { await viewModel.drillIntoNestedArchive(candidate) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .fixedSize()

            Button(L10n.s("一键穿透解压到底")) {
                viewModel.recursiveExtractCurrentArchive()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
        }

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Image(systemName: "square.stack.3d.down.right.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text(titleText)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Text(subtitleText)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Spacer(minLength: 12)
                actionButtons
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "square.stack.3d.down.right.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.orange)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(titleText)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(subtitleText)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack {
                    Spacer(minLength: 0)
                    actionButtons
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.08))
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            if let badge = viewModel.metadata?.polyglotDetection?.statusBadgeText {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                    Text(badge)
                        .font(.system(size: 11, weight: .medium))
                    Button(L10n.s("剥离修复")) {
                        viewModel.openRepairSheetForCurrentArchive()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(.orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.orange.opacity(0.12), in: Capsule())
            }

            if viewModel.isLoadingArchive {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text(L10n.s("正在解析目录…"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(L10n.f("共 %d 个文件 · %@", viewModel.totalFileCount, formatByteCount(viewModel.totalUncompressedSize)))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if !viewModel.isLoadingArchive, viewModel.archiveComment != nil || viewModel.canEditArchiveComment {
                Button {
                    viewModel.openCommentSheet()
                } label: {
                    Label(viewModel.archiveComment != nil ? L10n.s("注释") : L10n.s("添加注释"),
                          systemImage: viewModel.archiveComment != nil ? "text.bubble.fill" : "text.bubble")
                        .font(.system(size: 11, weight: viewModel.archiveComment != nil ? .semibold : .regular))
                }
                .buttonStyle(.link)
                .help(viewModel.archiveComment != nil ? L10n.s("查看压缩包注释") : L10n.s("为当前 ZIP 添加注释"))
            }

            if !viewModel.selectedEntries.isEmpty {
                Divider().frame(height: 12)
                Text(L10n.f("已选 %d 项（%@）", viewModel.selectedEntries.count, formatByteCount(viewModel.selectedTotalSize)))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.primary)
            }

            Spacer()

            Text(L10n.s("拖出任意文件到访达直接提取 · 空格快速查看 · ⌘↑ 返回上级"))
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
                    Text(L10n.s("欢迎使用 ParcelZip"))
                        .font(.system(size: 24, weight: .bold))
                    Text(L10n.s("原生极速 macOS 压缩管理器 · 免改后缀直开视频种 / 图种伪装压缩包"))
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                }

                if viewModel.isLoadingArchive {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L10n.s("正在解析压缩包结构…"))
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
                        Label(L10n.s("打开压缩包…"), systemImage: "folder.badge.plus")
                            .frame(minWidth: 130)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Button {
                        viewModel.openCreateArchiveSheet()
                    } label: {
                        Label(L10n.s("新建压缩包…"), systemImage: "plus.rectangle.on.folder")
                            .frame(minWidth: 130)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)

                    Button {
                        viewModel.openRepairSheetViaPanel()
                    } label: {
                        Label(L10n.s("剥离伪装头 / 修复压缩包"), systemImage: "wrench.and.screwdriver")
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
                featureChip(icon: "film.stack", title: L10n.s("免改后缀识别"), detail: L10n.s("直接拖入 .mp4 / .jpg 伪装包"))
                featureChip(icon: "eye", title: L10n.s("包内极速看图"), detail: L10n.s("5 GB+ 大包流式秒切 + 胶片条"))
                featureChip(icon: "square.stack.3d.down.right", title: L10n.s("套娃一键穿透"), detail: L10n.s("多层嵌套直解到底自动清缓存"))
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
                    Text(L10n.s("松开鼠标即可打开压缩包或添加到归档"))
                        .font(.system(size: 15, weight: .semibold))
                }
                .padding(20)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            )
            .padding(12)
            .allowsHitTesting(false)
    }

    // MARK: - Toolbar

    private func toolbarIconLabel(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.system(size: 13))
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
        }
        .fixedSize()
    }

    @ToolbarContentBuilder
    private var mainToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            if viewModel.isArchiveOpen {
                Button {
                    isSidebarVisible.toggle()
                } label: {
                    Label(L10n.s("侧边栏"), systemImage: "sidebar.left")
                }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .help(L10n.s("显示或隐藏左侧目录树 (⌥⌘S)"))
            }

            Button {
                viewModel.openArchiveViaPanel()
            } label: {
                toolbarIconLabel(L10n.s("打开"), systemImage: "folder")
            }
            .help(L10n.s("打开压缩包或伪装包 (⌘O)"))

            Button {
                viewModel.openCreateArchiveSheet()
            } label: {
                toolbarIconLabel(L10n.s("新建"), systemImage: "plus.app")
            }
            .help(L10n.s("创建新压缩包 (⌘N)"))
        }

        if viewModel.isArchiveOpen {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    Button(viewModel.smartExtractMenuTitle) { viewModel.smartExtractCurrentArchive() }
                    Button(L10n.s("解压到原目录")) { viewModel.extractHereCurrentArchive() }
                    Button(L10n.s("解压到同名文件夹")) { viewModel.extractToNamedFolderCurrentArchive() }
                    if viewModel.singleNestedCandidate != nil {
                        Divider()
                        Button(L10n.s("一键穿透解压到底（跳过中间套娃）")) { viewModel.recursiveExtractCurrentArchive() }
                    }
                    Divider()
                    Button(L10n.s("解压到指定目录…")) { viewModel.extractToChosenFolder(selectedOnly: false) }
                    if !viewModel.selectedEntries.isEmpty {
                        Button(L10n.s("仅提取选中项到…")) { viewModel.extractToChosenFolder(selectedOnly: true) }
                    }
                } label: {
                    toolbarIconLabel(L10n.s("解压"), systemImage: "arrow.down.circle.fill")
                } primaryAction: {
                    viewModel.smartExtractCurrentArchive()
                }
                .help(L10n.s("智能解压（下拉查看精确目标路径与更多模式）"))

                Button {
                    viewModel.testCurrentArchiveIntegrity()
                } label: {
                    toolbarIconLabel(L10n.s("测试"), systemImage: "checkmark.shield")
                }
                .help(L10n.s("测试压缩包完整性"))

                Button {
                    viewModel.openRepairSheetForCurrentArchive()
                } label: {
                    toolbarIconLabel(L10n.s("修复"), systemImage: "wrench.and.screwdriver")
                }
                .help(L10n.s("剥离伪装头 / 修复压缩包"))

                Divider()

                Button {
                    viewModel.addFilesViaPanel()
                } label: {
                    toolbarIconLabel(L10n.s("添加"), systemImage: "doc.badge.plus")
                }
                .disabled(!viewModel.isEditableArchive)
                .help(viewModel.isEditableArchive ? L10n.s("添加文件到当前压缩包") : L10n.s("此格式、嵌套层或伪装包为只读"))

                Button {
                    viewModel.deleteSelectedEntries()
                } label: {
                    toolbarIconLabel(L10n.s("删除"), systemImage: "trash")
                }
                .disabled(!viewModel.isEditableArchive || viewModel.selectedEntries.isEmpty)
                .help(L10n.s("删除选中条目"))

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
                    toolbarIconLabel(viewModel.codePage.shortLabel, systemImage: "character.book.closed")
                }
                .help(L10n.s("切换文件名编码以消除乱码"))

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        viewModel.isPreviewVisible.toggle()
                    }
                    if viewModel.isPreviewVisible {
                        viewModel.refreshPreviewForSelection()
                    }
                } label: {
                    toolbarIconLabel(L10n.s("预览"), systemImage: "sidebar.right")
                }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .help(L10n.s("开关右侧内置预览面板 (⌥⌘P)"))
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

// MARK: - Window Host Observer & Helper Sub-Sheets

@MainActor
public final class WeakWindowBox: ObservableObject {
    public weak var window: NSWindow?
    public init() {}
}

private struct WindowHostObserver: NSViewRepresentable {
    let windowBox: WeakWindowBox

    func makeNSView(context: Context) -> NSView {
        let view = ObserverNSView()
        view.windowBox = windowBox
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        if let obs = nsView as? ObserverNSView {
            obs.windowBox = nil
        }
    }

    private final class ObserverNSView: NSView {
        weak var windowBox: WeakWindowBox?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            windowBox?.window = window
        }
    }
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
                    Text(report.passed ? L10n.s("完整性校验通过") : L10n.s("检测到压缩包错误"))
                        .font(.system(size: 16, weight: .bold))
                    Text(report.archiveURL.lastPathComponent)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    Text(L10n.s("校验文件数")).foregroundStyle(.secondary)
                    Text(L10n.f("%d 个", report.testedFilesCount)).monospacedDigit()
                }
                GridRow {
                    Text(L10n.s("校验数据总量")).foregroundStyle(.secondary)
                    Text(formatByteCount(report.totalUncompressedBytes)).monospacedDigit()
                }
                GridRow {
                    Text(L10n.s("耗时")).foregroundStyle(.secondary)
                    Text(L10n.f("%.2f 秒", report.durationSeconds)).monospacedDigit()
                }
            }
            .font(.system(size: 12.5))

            if !report.errors.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.f("错误详情（%d 条）", report.errors.count))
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
                Button(L10n.s("复制报告")) {
                    let lines = [
                        "ParcelZip Integrity Report",
                        "Archive: \(report.archiveURL.path)",
                        "Result: \(report.passed ? "PASSED" : "FAILED")",
                        "Files: \(report.testedFilesCount)",
                        "Total Size: \(formatByteCount(report.totalUncompressedBytes))",
                        String(format: "Duration: %.2fs", report.durationSeconds),
                        report.errors.isEmpty ? "" : "Errors:\n" + report.errors.joined(separator: "\n")
                    ].filter { !$0.isEmpty }.joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(lines, forType: .string)
                }
                .buttonStyle(.bordered)

                Spacer()
                Button(L10n.s("完成"), action: onClose)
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

    private var isValidName: Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != state.entry.name && trimmed != "." && trimmed != ".." &&
            !trimmed.contains("/") && !trimmed.contains("\\") && !trimmed.contains("\0")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.s("重命名条目"))
                .font(.system(size: 15, weight: .semibold))
            Text(L10n.f("原路径：%@", state.entry.normalizedPath))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(2)
            TextField(L10n.s("输入新名称"), text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit {
                    if isValidName { onCommit(name) }
                }
            HStack {
                Spacer()
                Button(L10n.s("取消"), role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(L10n.s("重命名")) { onCommit(name) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!isValidName)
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
