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
    @FocusState private var isGalleryFocused: Bool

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
                        .transition(.opacity)
                } else {
                    welcomeDropView
                        .transition(.opacity.combined(with: .scale(scale: 0.985)))
                }
            }
            .animation(PZMotion.smooth, value: viewModel.isArchiveOpen)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDropProviders(providers)
            }

            if isDropTargeted && viewModel.isArchiveOpen {
                dropOverlayHighlight
                    .transition(.opacity.combined(with: .scale(scale: 1.02)))
                    .zIndex(40)
            }

            if viewModel.isLightboxPresented {
                PreviewLightboxOverlay(viewModel: viewModel, windowBox: windowBox)
                    .transition(.opacity)
                    .zIndex(50)
            }

            // With an archive open the stack sits on the file list column (see archiveWorkspace);
            // the welcome screen and the lightbox keep it centred on the window.
            if !viewModel.isArchiveOpen || viewModel.isLightboxPresented {
                floatingStack
                    .padding(.bottom, 40)
                    .zIndex(65)
            }
        }
        .sheet(isPresented: $searching) { ArchiveSearchView(model: viewModel) }
        .background(WindowHostObserver(windowBox: windowBox))
        .animation(PZMotion.bouncy, value: viewModel.activeTask != nil)
        .animation(PZMotion.bouncy, value: coordinator.activeBackgroundTask != nil)
        .animation(PZMotion.bouncy, value: viewModel.toastBanner)
        .animation(PZMotion.bouncy, value: coordinator.toastMessage)
        .animation(PZMotion.smooth, value: viewModel.isLightboxPresented)
        .animation(PZMotion.snappy, value: isDropTargeted)
        .navigationTitle(windowTitle)
        .toolbar {
            mainToolbar
        }
        // Password prompt for this window
        .sheet(item: passwordSheet) { req in
            PasswordPromptSheet(
                title: req.title,
                subtitle: req.subtitle,
                isRetry: req.isRetry,
                showSessionReuseOption: req.showSessionReuseOption,
                onSubmit: { pw, _ in
                    try await viewModel.submitPassword(pw, for: req.id)
                },
                onCancel: {
                    viewModel.cancelPasswordPrompt(for: req.id)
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
                    try await coordinator.submitBatchPassword(pw, rememberForSession: reuse, for: state.id)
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
                    BrowserTasks.shared.record(newArchiveURL.lastPathComponent, output: newArchiveURL)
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
            withAnimation(PZMotion.smooth) {
                isSidebarVisible = newValue
            }
        }
        .onChange(of: settings.showPreviewInspectorByDefault) { _, newValue in
            withAnimation(PZMotion.smooth) {
                viewModel.setListPreview(newValue)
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

    private var passwordSheet: Binding<PendingPasswordRequest?> {
        let requestID = viewModel.passwordRequest?.id
        return Binding(
            get: { viewModel.passwordRequest },
            set: { request in
                // AppKit can dismiss the sheet without invoking its Cancel button.
                if request == nil, let requestID {
                    viewModel.cancelPasswordPrompt(for: requestID)
                }
            }
        )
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
            Self.openRoutedArchive(openURL, viewModel: viewModel, windowBox: windowBox)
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
                guard let viewModel, let box,
                      box.window?.isVisible == true,
                      !viewModel.isArchiveOpen,
                      !viewModel.isLoadingArchive,
                      viewModel.repairTargetRequest == nil,
                      !viewModel.showCreateSheet else { return false }
                if let openURL = payload.openURL {
                    Self.openRoutedArchive(openURL, viewModel: viewModel, windowBox: box)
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

    private static func openRoutedArchive(
        _ url: URL, viewModel: ArchiveDocumentViewModel, windowBox: WeakWindowBox
    ) {
        Task { [weak viewModel, weak windowBox] in
            guard let viewModel else { return }
            windowBox?.window?.makeKeyAndOrderFront(nil)
            await viewModel.openArchive(url: url)
            // Finder can activate a welcome window while the requested archive is opening.
            if viewModel.archiveURL == url, NSApp.isActive {
                windowBox?.window?.makeKeyAndOrderFront(nil)
            }
        }
    }

    // MARK: - Floating stack (toast above the task card)

    @ViewBuilder
    private var floatingStack: some View {
        VStack(spacing: 8) {
            if let toast = viewModel.toastBanner ?? (isActiveWindowForCoordinator ? coordinator.toastMessage : nil) {
                Text(toast)
                    .font(.system(size: 12.5, weight: .medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .frame(maxWidth: 520)
                    .fixedSize(horizontal: false, vertical: true)
                    .pzFloatingSurface(Capsule())
                    .allowsHitTesting(false)
                    .id(toast)
                    .transition(PZMotion.floatingTransition)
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
                .transition(PZMotion.floatingTransition)
            }
        }
    }

    // MARK: - 3-Pane Workspace

    private var archiveWorkspace: some View {
        VStack(spacing: 0) {
            if let err = viewModel.workspaceErrorMessage {
                VStack(spacing: 0) {
                    inlineErrorBanner(err)
                    Divider()
                }
                .transition(PZMotion.bannerTransition)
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
                        VStack(spacing: 0) {
                            singleNestedBanner(for: nestedCandidate)
                            Divider()
                        }
                        .transition(PZMotion.bannerTransition)
                    }

                    if viewModel.layout == .grid {
                        ArchiveGrid(viewModel: viewModel, side: iconSide)
                    } else if viewModel.layout == .gallery {
                        PreviewInspectorView(viewModel: viewModel)
                            .focusable()
                            .focusEffectDisabled()
                            .focused($isGalleryFocused)
                            .onAppear { isGalleryFocused = true }
                            .onMoveCommand { direction in
                                if direction == .left || direction == .up { viewModel.selectPreviousPreviewItem() }
                                else { viewModel.selectNextPreviewItem() }
                            }
                            .onKeyPress(.space) {
                                if AppSettings.shared.useLightboxOnSpacebar {
                                    viewModel.toggleLightboxForSelected()
                                } else {
                                    Task { await viewModel.toggleQuickLookForSelected() }
                                }
                                return .handled
                            }
                    } else {
                        ArchiveFileListView(viewModel: viewModel)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .animation(PZMotion.smooth, value: viewModel.singleNestedCandidate?.id)
                // Toast + task card centred on this column, 40pt above the window bottom
                // (the status bar below the split view takes the other 28pt).
                .overlay(alignment: .bottom) {
                    if !viewModel.isLightboxPresented {
                        floatingStack
                            .padding(.horizontal, 12)
                            .padding(.bottom, 12)
                    }
                }
            } right: {
                PreviewInspectorView(
                    viewModel: viewModel,
                    isExpandedLayout: !isSidebarVisible,
                    onToggleExpandedLayout: {
                        withAnimation(PZMotion.smooth) {
                            isSidebarVisible.toggle()
                        }
                        if !isSidebarVisible {
                            splitProportionRequest = SplitProportionRequest(rightFraction: 0.65)
                        } else {
                            splitProportionRequest = SplitProportionRequest(rightFraction: CGFloat(settings.defaultPreviewWidthFraction))
                        }
                    },
                    onSelectProportion: { fraction in
                        if fraction >= 0.65 {
                            withAnimation(PZMotion.smooth) {
                                isSidebarVisible = false
                            }
                        }
                        splitProportionRequest = SplitProportionRequest(rightFraction: fraction)
                    }
                )
            }
            Divider()
            statusBar
        }
        .task(id: viewModel.singleNestedProbeID) { [listingID = viewModel.singleNestedProbeID] in
            if let listingID { await viewModel.confirmSingleNestedCandidate(for: listingID) }
        }
        .animation(PZMotion.smooth, value: viewModel.workspaceErrorMessage)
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
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .pzHoverHighlight(cornerRadius: 10)
            }
            .buttonStyle(.pzPressable)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(
            LinearGradient(colors: [Color.orange.opacity(0.13), Color.orange.opacity(0.07)],
                           startPoint: .leading, endPoint: .trailing)
        )
    }

    /// Unified Top Breadcrumb Bar: Nesting Layer Capsules + Folder Segments + Layer Export/Repair Menu + Search
    @State private var showTasks = false
    @State private var searching = false
    @AppStorage("recordRecent") private var recordRecent = false
    @AppStorage("showRecentOnWelcome") private var showRecentOnWelcome = false
    @AppStorage("recentArchives") private var recentData = Data()
    private var recent: [String] { (try? JSONDecoder().decode([String].self, from: recentData)) ?? [] }
    private var showSplitWelcome: Bool { recordRecent && showRecentOnWelcome && !recent.isEmpty }
    @State private var hoveredRecentPath: String?

    private var recentToolbarMenu: some View {
        Menu {
            Toggle(L10n.s("记录最近打开"), isOn: $recordRecent)
            if recordRecent {
                Toggle(L10n.s("在欢迎页显示最近打开"), isOn: $showRecentOnWelcome)
                if !recent.isEmpty {
                    Divider()
                    ForEach(recent, id: \.self) { path in
                        Button(URL(fileURLWithPath: path).lastPathComponent) {
                            Task { await viewModel.openArchive(url: URL(fileURLWithPath: path)) }
                        }
                    }
                }
                Divider()
                Button(L10n.s("清空记录")) { recentData = Data() }
                    .disabled(recent.isEmpty)
            }
        } label: {
            Label(L10n.s("最近打开"), systemImage: "clock")
        }
        .menuIndicator(.hidden)
        .help(L10n.s("最近打开"))
        .onChange(of: recordRecent) { _, enabled in if !enabled { recentData = Data() } }
    }

    private func abbreviatedParentDirectory(for path: String) -> String {
        let dir = URL(fileURLWithPath: path).deletingLastPathComponent().path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if dir == home { return "~" }
        if dir.hasPrefix(home + "/") {
            return "~" + dir.dropFirst(home.count)
        }
        return dir
    }

    private func isDisguisedMediaExtension(_ path: String) -> Bool {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        return ["mp4", "m4v", "mov", "mkv", "avi", "webm", "jpg", "jpeg", "png", "gif", "webp"].contains(ext)
    }

    private var welcomeSplitCard: some View {
        HStack(spacing: 0) {
            VStack(spacing: 16) {
                welcomeEmblem(size: 84)
                    .pzEntrance(delay: 0.02)

                VStack(spacing: 5) {
                    Text("ParcelZip")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .tracking(-0.3)
                    Text(L10n.s("拖入 .mp4、.jpg 等文件即可识别"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .pzEntrance(delay: 0.06)

                welcomeStatusBlock

                VStack(spacing: 8) {
                    Button {
                        viewModel.openArchiveViaPanel()
                    } label: {
                        Label(L10n.s("打开压缩包…"), systemImage: "folder.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .pzWelcomeButtonHover(prominent: true)

                    Button {
                        viewModel.openCreateArchiveSheet()
                    } label: {
                        Label(L10n.s("新建压缩包…"), systemImage: "plus.rectangle.on.folder")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .pzWelcomeButtonHover()

                    Button {
                        viewModel.openRepairSheetViaPanel()
                    } label: {
                        Label(L10n.s("修复压缩包"), systemImage: "wrench.and.screwdriver")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .pzWelcomeButtonHover()
                }
                .padding(.top, 2)
                .pzEntrance(delay: 0.1)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 32)
            .frame(width: 286)

            Divider()

            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Label(L10n.s("最近打开"), systemImage: "clock")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.s("清空记录")) {
                        withAnimation(PZMotion.smooth) { recentData = Data() }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .pzHoverHighlight(cornerRadius: 6)
                }
                .padding(.horizontal, 18)
                .padding(.top, 15)
                .padding(.bottom, 11)

                Divider()

                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 3) {
                        ForEach(Array(recent.prefix(8)), id: \.self) { path in
                            let name = URL(fileURLWithPath: path).lastPathComponent
                            let parent = abbreviatedParentDirectory(for: path)
                            let isMedia = isDisguisedMediaExtension(path)
                            let isHovered = hoveredRecentPath == path
                            HStack(spacing: 11) {
                                Image(systemName: isMedia ? "film.stack" : "doc.zipper")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(isMedia ? Color.orange : Color.accentColor)
                                    .frame(width: 32, height: 32)
                                    .background(
                                        (isMedia ? Color.orange : Color.accentColor).opacity(0.11),
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(name)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text(parent)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                Button {
                                    withAnimation(PZMotion.snappy) {
                                        recentData = (try? JSONEncoder().encode(recent.filter { $0 != path })) ?? Data()
                                    }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 22, height: 22)
                                        .background(Color.primary.opacity(isHovered ? 0.08 : 0), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .opacity(isHovered ? 1 : 0)
                                .help(L10n.s("移除记录"))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.primary.opacity(isHovered ? 0.06 : 0))
                            )
                            .contentShape(Rectangle())
                            .onHover { over in hoveredRecentPath = over ? path : (hoveredRecentPath == path ? nil : hoveredRecentPath) }
                            .onTapGesture {
                                Task { await viewModel.openArchive(url: URL(fileURLWithPath: path)) }
                            }
                            .help(path)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 10)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.45))
        }
        .frame(maxWidth: 740)
        .frame(minHeight: 344, maxHeight: 410)
        .background(
            RoundedRectangle(cornerRadius: PZRadius.hero, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .clipShape(RoundedRectangle(cornerRadius: PZRadius.hero, style: .continuous))
        .overlay(welcomeCardBorder)
        .shadow(color: .black.opacity(0.05), radius: 1, x: 0, y: 1)
        .shadow(color: (isDropTargeted ? Color.accentColor : Color.black).opacity(isDropTargeted ? 0.22 : 0.08),
                radius: isDropTargeted ? 30 : 24, x: 0, y: isDropTargeted ? 8 : 12)
        .scaleEffect(isDropTargeted && !PZMotion.reduceMotion ? 1.015 : 1)
        .pzEntrance(delay: 0, offset: 14)
    }

    private var welcomeStatusBlock: some View {
        Group {
            if viewModel.isLoadingArchive {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.s("正在解析压缩包结构…"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 4)
                .transition(.opacity)
            } else if let err = viewModel.loadErrorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .symbolEffect(.bounce, value: err)
                    Text(err)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.22), lineWidth: 0.5)
                )
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(PZMotion.snappy, value: viewModel.isLoadingArchive)
        .animation(PZMotion.snappy, value: viewModel.loadErrorMessage)
    }

    @AppStorage("iconSide") private var iconSide = 128.0
    @AppStorage("layoutPolicy") private var layoutPolicy = "auto"

    private var browserControls: some View {
        HStack(spacing: 6) {
            if viewModel.layout == .grid {
                Slider(value: $iconSide, in: 64...256)
                    .controlSize(.small)
                    .frame(width: 84)
                    .accessibilityLabel(L10n.s("图标大小"))
            }
            if viewModel.imageScope > 0 {
                Button { viewModel.imageScope = 0 } label: {
                    Label(L10n.s("仅图片"), systemImage: "xmark.circle.fill")
                }.controlSize(.small)
            }
            Menu {
                Picker(L10n.s("视图"), selection: Binding(get: { viewModel.layout }, set: { viewModel.chooseLayout($0) })) {
                    Label(L10n.s("详细列表"), systemImage: "list.bullet").tag(ArchiveDocumentViewModel.Layout.list)
                    Label(L10n.s("大图标"), systemImage: "square.grid.2x2").tag(ArchiveDocumentViewModel.Layout.grid)
                    Label(L10n.s("画廊"), systemImage: "rectangle.stack").tag(ArchiveDocumentViewModel.Layout.gallery)
                }
                .pickerStyle(.inline)
                if viewModel.metadata?.isSolid == true {
                    Toggle(L10n.s("固实压缩包缩略图（可能较慢）"), isOn: $viewModel.allowSolidThumbnails)
                }
                Menu(L10n.s("图标大小")) {
                    ForEach([64, 128, 192, 256], id: \.self) { side in
                        Button([L10n.s("小"), L10n.s("中"), L10n.s("大"), L10n.s("超大")][side / 64 - 1]) {
                            iconSide = Double(side)
                            viewModel.chooseLayout(.grid)
                        }
                    }
                }
                Picker(L10n.s("仅图片"), selection: $viewModel.imageScope) {
                    Text(L10n.s("全部文件")).tag(0)
                    Text(L10n.s("仅图片")).tag(1)
                    Text(L10n.s("含子目录的图片")).tag(2)
                }
                Button(L10n.s("高级搜索")) { searching = true }
                Menu(L10n.s("排序")) {
                    sortMenuButton(L10n.s("名称"), column: .name)
                    sortMenuButton(L10n.s("原始大小"), column: .size)
                    sortMenuButton(L10n.s("类型"), column: .kind)
                    sortMenuButton(L10n.s("修改时间"), column: .modifiedDate)
                    sortMenuButton(L10n.s("压缩率"), column: .ratio)
                }
                Picker(L10n.s("默认视图"), selection: $layoutPolicy) {
                    Text(L10n.s("智能选择")).tag("auto")
                    Text(L10n.s("详细列表")).tag("list")
                    Text(L10n.s("大图标")).tag("grid")
                    Text(L10n.s("记住上次视图")).tag("last")
                }
            } label: {
                let icon = switch viewModel.layout {
                case .list: "list.bullet"
                case .grid: "square.grid.2x2"
                case .gallery: "rectangle.stack"
                }
                Label(L10n.s("视图"), systemImage: icon)
                    .labelStyle(.iconOnly)
            }
            .fixedSize()
            .pzHelp(L10n.s("视图"))
            .accessibilityLabel(L10n.s("视图"))
            .onChange(of: layoutPolicy) { _, _ in
                viewModel.restoreLayout(reset: true)
                viewModel.refreshPreviewForSelection()
            }
        }
    }

    @ViewBuilder
    private func sortMenuButton(_ title: String, column: ArchiveSortColumn) -> some View {
        Button {
            sortBy(column)
        } label: {
            if viewModel.sortColumn == column {
                Label(title, systemImage: viewModel.sortAscending ? "chevron.up" : "chevron.down")
            } else {
                Text(title)
            }
        }
    }

    private func sortBy(_ column: ArchiveSortColumn) {
        viewModel.sortAscending = viewModel.sortColumn == column ? !viewModel.sortAscending : true
        viewModel.sortColumn = column
    }

    private var unifiedBreadcrumbAndFilterBar: some View {
        let searchWidth: CGFloat = isSearchFocused || !viewModel.searchQuery.isEmpty ? 190 : 150

        return HStack(spacing: 8) {
            Button {
                viewModel.navigateUpDirectoryOrLayer()
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 24, height: 22)
                    .pzHoverHighlight()
            }
            .buttonStyle(.pzPressable)
            .disabled(viewModel.selectedDirectoryPath.isEmpty && !viewModel.isInsideNestedArchive)
            .opacity(viewModel.selectedDirectoryPath.isEmpty && !viewModel.isInsideNestedArchive ? 0.35 : 1)
            .accessibilityLabel(L10n.s("返回上一级目录或上一层压缩包 (⌘↑)"))
            .pzHelp(L10n.s("返回上一级目录或上一层压缩包 (⌘↑)"))

            breadcrumbPath
                .frame(maxWidth: .infinity, alignment: .leading)

            browserControls

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: isSearchFocused ? .semibold : .regular))
                    .foregroundStyle(isSearchFocused ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                TextField(L10n.s("筛选文件名… (⌘F)"), text: $viewModel.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .frame(minWidth: 64, idealWidth: searchWidth, maxWidth: searchWidth)
                    .focused($isSearchFocused)
                    .onExitCommand {
                        if viewModel.searchQuery.isEmpty {
                            isSearchFocused = false
                        } else {
                            viewModel.searchQuery = ""
                        }
                    }
                if !viewModel.searchQuery.isEmpty {
                    Button {
                        viewModel.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.pzPressable)
                    .accessibilityLabel(L10n.s("清除"))
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSearchFocused ? Color(nsColor: .textBackgroundColor) : Color.primary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(isSearchFocused ? 0.55 : 0), lineWidth: 1)
            )
            .shadow(color: Color.accentColor.opacity(isSearchFocused ? 0.18 : 0), radius: 4)
            .animation(PZMotion.snappy, value: isSearchFocused)
            .animation(PZMotion.snappy, value: viewModel.searchQuery.isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
    }

    private var breadcrumbPath: some View {
        let layers = viewModel.nestedStack
        let segments = viewModel.selectedDirectoryPath.split(separator: "/").map(String.init)

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                ForEach(Array(layers.enumerated()), id: \.element.id) { index, layer in
                    if index > 0 {
                        breadcrumbSeparator(.orange)
                    }
                    if index == layers.count - 1 {
                        currentArchiveBreadcrumb(layer, index: index)
                    } else {
                        Button {
                            viewModel.navigateToNestedFrame(at: index)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "archivebox")
                                    .font(.system(size: 10))
                                    .accessibilityHidden(true)
                                Text(layer.displayName)
                                    .font(.system(size: 11.5))
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                            .pzHoverHighlight(cornerRadius: 999)
                        }
                        .buttonStyle(.pzPressable)
                        .pzHelp(L10n.f("点击返回第 %d 层：%@", index + 1, layer.displayName))
                    }
                }

                ForEach(segments.indices, id: \.self) { index in
                    breadcrumbSeparator(.tertiary)
                    directoryBreadcrumb(
                        name: segments[index],
                        path: segments.prefix(index + 1).joined(separator: "/"),
                        isCurrent: index == segments.count - 1
                    )
                }
            }
            .fixedSize(horizontal: true, vertical: false)

            HStack(spacing: 4) {
                if layers.count > 1 || !segments.isEmpty {
                    Menu {
                        ForEach(Array(layers.enumerated()), id: \.element.id) { index, layer in
                            if index < layers.count - 1 {
                                Button(layer.displayName) {
                                    viewModel.navigateToNestedFrame(at: index)
                                }
                            } else if !segments.isEmpty {
                                Menu(layer.displayName) {
                                    currentArchiveBreadcrumbActions(index: index)
                                }
                            }
                        }
                        ForEach(segments.indices.dropLast(), id: \.self) { index in
                            Button(segments[index]) {
                                viewModel.navigateToDirectory(segments.prefix(index + 1).joined(separator: "/"))
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel(L10n.s("更多"))
                }

                if let name = segments.last {
                    directoryBreadcrumb(name: name, path: viewModel.selectedDirectoryPath, isCurrent: true)
                } else if let layer = layers.last {
                    currentArchiveBreadcrumb(layer, index: layers.count - 1, showLayerBadge: false)
                }
            }
        }
    }

    private func breadcrumbSeparator<S: ShapeStyle>(_ style: S) -> some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(style)
            .accessibilityHidden(true)
    }

    private func directoryBreadcrumb(name: String, path: String, isCurrent: Bool) -> some View {
        Button {
            viewModel.navigateToDirectory(path)
        } label: {
            Text(name)
                .font(.system(size: 12, weight: isCurrent ? .semibold : .regular))
                .foregroundStyle(isCurrent ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .pzHoverHighlight(cornerRadius: 5)
        }
        .buttonStyle(.pzPressable)
        .accessibilityLabel(name)
        .pzHelp(path)
    }

    private func currentArchiveBreadcrumb(
        _ layer: NestedArchiveFrame,
        index: Int,
        showLayerBadge: Bool = true
    ) -> some View {
        let capsuleColor = layer.isDisguised ? Color.orange : Color.accentColor
        return Menu {
            currentArchiveBreadcrumbActions(index: index)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: layer.isDisguised ? "film.stack" : "archivebox.fill")
                    .font(.system(size: 10.5))
                    .accessibilityHidden(true)
                Text(layer.displayName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if showLayerBadge && viewModel.isInsideNestedArchive {
                    Text(L10n.f("第 %d 层", index + 1))
                        .font(.system(size: 9.5, weight: .bold))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.22), in: Capsule())
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(capsuleColor.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(capsuleColor.opacity(0.22), lineWidth: 0.5))
        }
        .menuStyle(.borderlessButton)
        .accessibilityLabel(layer.displayName)
        .pzHelp(layer.displayName)
    }

    @ViewBuilder
    private func currentArchiveBreadcrumbActions(index: Int) -> some View {
        Button(L10n.s("返回此层根目录")) {
            viewModel.navigateToDirectory("")
        }
        if viewModel.isInsideNestedArchive {
            Divider()
            Button(L10n.s("将此层导出到原目录…")) {
                viewModel.exportCurrentNestedLayer()
            }
            Button(L10n.s("移除前置数据并另存到原目录…")) {
                viewModel.openRepairSheetForCurrentArchive()
            }
            Button(L10n.s("返回上一层（并释放临时缓存）")) {
                viewModel.navigateToNestedFrame(at: index - 1)
            }
        } else if let rootURL = viewModel.archiveURL {
            Divider()
            Button(L10n.s("在访达中显示原文件")) {
                NSWorkspace.shared.activateFileViewerSelecting([rootURL])
            }
            Button(L10n.s("修复此压缩包…")) {
                viewModel.openRepairSheetForCurrentArchive()
            }
        }
    }

    private func singleNestedBanner(for candidate: ArchiveEntry) -> some View {
        let titleText = L10n.f("此压缩包内含另一个压缩包：%@（%@）", candidate.name, candidate.formattedSize)
        let subtitleText = L10n.s("可以打开内层压缩包浏览，或将所有层级逐层解压到原目录。")

        let actionButtons = HStack(spacing: 8) {
            Button(L10n.s("打开内层压缩包")) {
                Task { await viewModel.drillIntoNestedArchive(candidate) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .fixedSize()

            Button(L10n.s("逐层解压全部内容")) {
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
                Text(L10n.f("共 %d 个文件 · %@", viewModel.totalFileCount, viewModel.totalUncompressedSize.map(formatByteCount) ?? "—"))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.numericText())
                    .animation(PZMotion.snappy, value: viewModel.totalFileCount)
            }

            if !viewModel.isLoadingArchive, viewModel.archiveComment != nil || viewModel.canEditArchiveComment {
                Button {
                    viewModel.openCommentSheet()
                } label: {
                    Label(viewModel.archiveComment != nil ? L10n.s("注释") : L10n.s("添加注释"),
                          systemImage: viewModel.archiveComment != nil ? "text.bubble.fill" : "text.bubble")
                        .font(.system(size: 11, weight: viewModel.archiveComment != nil ? .semibold : .regular))
                        .lineLimit(1)
                }
                .buttonStyle(.link)
                .fixedSize()
                .pzHelp(viewModel.archiveComment != nil ? L10n.s("查看压缩包注释") : L10n.s("为当前 ZIP 添加注释"))
            }

            if !viewModel.selectedEntryIDs.isEmpty {
                let selectedCount = viewModel.selectedEntryIDs.count
                HStack(spacing: 12) {
                    Divider().frame(height: 12)
                    Text(L10n.f("已选 %d 项（%@）", selectedCount, viewModel.selectedTotalSize.map(formatByteCount) ?? "—"))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .contentTransition(.numericText())
                    Button(L10n.f("提取所选（%d）", selectedCount)) {
                        viewModel.extractToChosenFolder(selectedOnly: true)
                    }.buttonStyle(.link).lineLimit(1).fixedSize()
                }
                .transition(PZMotion.reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .leading)))
            }

            Spacer()
            Button { showTasks.toggle() } label: {
                Label(L10n.s("任务中心"), systemImage: "list.bullet.rectangle")
                    .lineLimit(1)
            }.buttonStyle(.link).fixedSize()
            .popover(isPresented: $showTasks) { BrowserTasksPanel(model: viewModel) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
        .animation(PZMotion.snappy, value: viewModel.selectedEntryIDs.count)
        .animation(PZMotion.smooth, value: viewModel.isLoadingArchive)
    }

    // MARK: - Welcome Drop View

    private var welcomeDropView: some View {
        VStack(spacing: 22) {
            Spacer(minLength: 0)

            if showSplitWelcome {
                welcomeSplitCard
            } else {
                VStack(spacing: 18) {
                    welcomeEmblem(size: 104)
                        .pzEntrance(delay: 0.02)

                    VStack(spacing: 7) {
                        Text(L10n.s("欢迎使用 ParcelZip"))
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                            .tracking(-0.3)
                        Text(L10n.s("原生 macOS 压缩管理器，可直接打开嵌在视频或图片中的压缩包"))
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .pzEntrance(delay: 0.08)

                    welcomeStatusBlock

                    HStack(spacing: 10) {
                        Button {
                            viewModel.openArchiveViaPanel()
                        } label: {
                            Label(L10n.s("打开压缩包…"), systemImage: "folder.badge.plus")
                                .frame(minWidth: 130)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .pzWelcomeButtonHover(prominent: true)

                        Button {
                            viewModel.openCreateArchiveSheet()
                        } label: {
                            Label(L10n.s("新建压缩包…"), systemImage: "plus.rectangle.on.folder")
                                .frame(minWidth: 130)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .pzWelcomeButtonHover()

                        Button {
                            viewModel.openRepairSheetViaPanel()
                        } label: {
                            Label(L10n.s("修复压缩包"), systemImage: "wrench.and.screwdriver")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .pzWelcomeButtonHover()
                    }
                    .padding(.top, 4)
                    .pzEntrance(delay: 0.14)
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 34)
                .frame(maxWidth: 600)
                .background(
                    RoundedRectangle(cornerRadius: PZRadius.hero, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(welcomeCardBorder)
                .shadow(color: .black.opacity(0.05), radius: 1, x: 0, y: 1)
                .shadow(color: (isDropTargeted ? Color.accentColor : Color.black).opacity(isDropTargeted ? 0.22 : 0.08),
                        radius: isDropTargeted ? 30 : 24, x: 0, y: isDropTargeted ? 8 : 12)
                .scaleEffect(isDropTargeted && !PZMotion.reduceMotion ? 1.015 : 1)
                .pzEntrance(delay: 0, offset: 14)

                HStack(spacing: 12) {
                    featureChip(icon: "film.stack", tint: .orange, title: L10n.s("识别伪装压缩包"), detail: L10n.s("拖入 .mp4、.jpg 等文件即可识别"))
                        .pzEntrance(delay: 0.2)
                    featureChip(icon: "eye", tint: .accentColor, title: L10n.s("包内图片预览"), detail: L10n.s("大型压缩包内的图片也能即时预览"))
                        .pzEntrance(delay: 0.25)
                    featureChip(icon: "square.stack.3d.down.right", tint: .green, title: L10n.s("嵌套压缩包逐层解压"), detail: L10n.s("多层嵌套一次解压，自动清理临时文件"))
                        .pzEntrance(delay: 0.3)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 820)
            }

            Text(L10n.s("松开鼠标即可打开压缩包或添加到归档"))
                .font(.system(size: 11.5))
                .foregroundStyle(isDropTargeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .opacity(isDropTargeted ? 1 : 0)
                .animation(PZMotion.snappy, value: isDropTargeted)

            Spacer(minLength: 0)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(welcomeBackdrop)
        .animation(PZMotion.smooth, value: showSplitWelcome)
    }

    /// The app icon itself (the brand cube), as in onboarding and on the Windows welcome card; a drop
    /// target lifts it and pins an arrow badge to its corner.
    private func welcomeEmblem(size: CGFloat = 104) -> some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .overlay(alignment: .bottomTrailing) {
                if isDropTargeted {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.accentColor))
                        .overlay(Circle().strokeBorder(Color(nsColor: .controlBackgroundColor), lineWidth: 3))
                        .shadow(color: Color.accentColor.opacity(0.35), radius: 7, y: 3)
                        .offset(x: -6, y: -6)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .scaleEffect(isDropTargeted && !PZMotion.reduceMotion ? 1.06 : 1)
            .animation(PZMotion.snappy, value: isDropTargeted)
    }

    private var welcomeCardBorder: some View {
        let shape = RoundedRectangle(cornerRadius: PZRadius.hero, style: .continuous)
        return ZStack {
            shape.strokeBorder(Color.primary.opacity(isDropTargeted ? 0 : 0.09), lineWidth: 1)
            if isDropTargeted {
                MarchingAntsBorder(cornerRadius: PZRadius.hero)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
    }

    private var welcomeBackdrop: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            RadialGradient(
                colors: [Color.accentColor.opacity(isDropTargeted ? 0.16 : 0.09), .clear],
                center: UnitPoint(x: 0.5, y: 0.3),
                startRadius: 0,
                endRadius: 520
            )
            RadialGradient(
                colors: [Color.teal.opacity(0.07), .clear],
                center: UnitPoint(x: 0.85, y: 0.9),
                startRadius: 0,
                endRadius: 420
            )
        }
        .ignoresSafeArea()
    }

    private func featureChip(icon: String, tint: Color, title: String, detail: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .pzHoverLift(cornerRadius: PZRadius.large)
    }

    private var dropOverlayHighlight: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.accentColor.opacity(0.07))
            MarchingAntsBorder(cornerRadius: 16)
            VStack(spacing: 10) {
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(Color.accentColor.gradient)
                    .symbolEffect(.bounce, options: .repeat(2), value: isDropTargeted)
                Text(L10n.s("松开鼠标即可打开压缩包或添加到归档"))
                    .font(.system(size: 14.5, weight: .semibold))
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 20)
            .pzFloatingSurface(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .padding(12)
        .allowsHitTesting(false)
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var mainToolbar: some ToolbarContent {
        // Icon-only items in native grouped capsules; titles stay available to
        // VoiceOver, tooltips and "Icon and Text" toolbar customization.
        ToolbarItemGroup(placement: .navigation) {
            if viewModel.isArchiveOpen {
                Button {
                    withAnimation(PZMotion.smooth) {
                        isSidebarVisible.toggle()
                    }
                } label: {
                    Label(L10n.s("侧边栏"), systemImage: "sidebar.left")
                }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .help(L10n.s("显示或隐藏左侧目录树 (⌥⌘S)"))
            }

            Button {
                viewModel.openArchiveViaPanel()
            } label: {
                Label(L10n.s("打开"), systemImage: "folder")
            }
            .help(L10n.s("打开压缩包或伪装包 (⌘O)"))

            Button {
                viewModel.openCreateArchiveSheet()
            } label: {
                Label(L10n.s("新建"), systemImage: "plus.rectangle.on.folder")
            }
            .help(L10n.s("创建新压缩包 (⌘N)"))

            recentToolbarMenu
        }

        if viewModel.isArchiveOpen {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if let parent = viewModel.outermostArchiveParentDirectory {
                        Text(parent.path)
                    }
                    if viewModel.singleNestedCandidate != nil {
                        Text(L10n.s("仅含一个内层包时会逐层展开，最终大小未知"))
                    }
                    Button(viewModel.smartExtractMenuTitle) { viewModel.smartExtractCurrentArchive() }
                    Button(L10n.s("解压到原目录")) { viewModel.extractHereCurrentArchive() }
                    Button(L10n.s("解压到同名文件夹（自动展开单一内层包）")) { viewModel.extractToNamedFolderCurrentArchive() }
                    if viewModel.singleNestedCandidate != nil {
                        Divider()
                        Button(L10n.s("逐层解压全部内容（不保留中间压缩包）")) { viewModel.recursiveExtractCurrentArchive() }
                    }
                    Divider()
                    Button(L10n.s("解压到指定目录…")) { viewModel.extractToChosenFolder(selectedOnly: false) }
                    if !viewModel.selectedEntryIDs.isEmpty {
                        Button(L10n.s("仅提取选中项到…")) { viewModel.extractToChosenFolder(selectedOnly: true) }
                    }
                } label: {
                    Label(L10n.s("全部解压"), systemImage: "arrow.down.circle")
                        .labelStyle(.titleAndIcon)
                } primaryAction: {
                    viewModel.smartExtractCurrentArchive()
                }
                // AppKit caches the split button's menu after its first opening; invalidate on every dynamic input.
                .id("\(viewModel.selectedEntryIDs.isEmpty)-\(viewModel.archiveListingID)-\(viewModel.singleNestedCandidate?.id ?? "")-\(viewModel.smartExtractMenuTitle)-\(settings.appLanguage.rawValue)")
                .help(L10n.s("智能解压（下拉查看精确目标路径与更多模式）"))
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    viewModel.testCurrentArchiveIntegrity()
                } label: {
                    Label(L10n.s("测试"), systemImage: "checkmark.shield")
                }
                .help(L10n.s("测试压缩包完整性"))

                Button {
                    viewModel.openRepairSheetForCurrentArchive()
                } label: {
                    Label(L10n.s("修复"), systemImage: "wrench.and.screwdriver")
                }
                .help(L10n.s("修复压缩包"))
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    viewModel.addFilesViaPanel()
                } label: {
                    Label(L10n.s("添加"), systemImage: "doc.badge.plus")
                }
                .disabled(!viewModel.isEditableArchive)
                .help(viewModel.isEditableArchive ? L10n.s("添加文件到当前压缩包") : L10n.s("此格式、嵌套层或伪装包为只读"))

                Button {
                    viewModel.deleteSelectedEntries()
                } label: {
                    Label(L10n.s("删除"), systemImage: "trash")
                }
                .disabled(!viewModel.isEditableArchive || viewModel.selectedEntryIDs.isEmpty)
                .help(L10n.s("删除选中条目"))
            }

            ToolbarItemGroup(placement: .primaryAction) {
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
                .help(L10n.s("切换文件名编码以消除乱码"))

                Button {
                    if viewModel.layout == .gallery { viewModel.chooseLayout(.grid); return }
                    withAnimation(PZMotion.smooth) {
                        viewModel.isPreviewVisible.toggle()
                        if viewModel.layout == .grid {
                            UserDefaults.standard.set(viewModel.isPreviewVisible, forKey: "gridPreview")
                        }
                    }
                    if viewModel.isPreviewVisible {
                        viewModel.refreshPreviewForSelection()
                    }
                } label: {
                    Label(L10n.s("预览"), systemImage: "sidebar.right")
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
            provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                let url = data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                continuation.resume(returning: url?.isFileURL == true ? url : nil)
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

// MARK: - Content Tooltips

extension View {
    /// Tooltip for controls inside a main window's content (not toolbar items, which keep `.help`).
    ///
    /// SwiftUI's `.help` in window content breaks the window's toolbar and title on macOS 27:
    /// in every main window after the first one in the process, once content with `.help` is
    /// on screen the window stops applying `.toolbar` / `.navigationTitle` updates, so a second
    /// archive window keeps the welcome toolbar (Open / New) and the "ParcelZip" title.
    /// An AppKit tooltip does not go through that bridge.
    func pzHelp(_ text: String) -> some View {
        overlay(AppKitToolTip(text: text).allowsHitTesting(false))
            .accessibilityHint(text)
    }
}

private struct AppKitToolTip: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> ToolTipView {
        let view = ToolTipView()
        view.toolTip = text
        return view
    }

    func updateNSView(_ nsView: ToolTipView, context: Context) {
        if nsView.toolTip != text { nsView.toolTip = text }
    }

    /// Shows the tooltip for its frame and leaves clicks, hover and scrolling to the SwiftUI control below.
    final class ToolTipView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Animated dashed accent outline used for drag-and-drop targets.
private struct MarchingAntsBorder: View {
    let cornerRadius: CGFloat
    @State private var phase: CGFloat = 0

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(
                Color.accentColor,
                style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [8, 6], dashPhase: phase)
            )
            .onAppear {
                guard !PZMotion.reduceMotion else { return }
                withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) {
                    phase = -14
                }
            }
    }
}

private struct IntegrityReportSheet: View {
    let report: IntegrityTestReport
    let onClose: () -> Void

    @State private var didAppear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: report.passed ? "checkmark.seal.fill" : "xmark.octagon.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(report.passed ? Color.green.gradient : Color.red.gradient)
                    .symbolEffect(.bounce, value: didAppear)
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
        .onAppear { didAppear = true }
        .onExitCommand(perform: onClose)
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
                    if isValidName { onCommit(name.trimmingCharacters(in: .whitespacesAndNewlines)) }
                }
            HStack {
                Spacer()
                Button(L10n.s("取消"), role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(L10n.s("重命名")) { onCommit(name.trimmingCharacters(in: .whitespacesAndNewlines)) }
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
