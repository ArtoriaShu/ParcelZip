import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct MainWindowView: View {
    public let launchPayload: WindowLaunchPayload

    @StateObject private var viewModel = ArchiveDocumentViewModel()
    @StateObject private var windowBox = WeakWindowBox()
    @ObservedObject private var coordinator = AppCoordinator.shared
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var browserTasks = BrowserTasks.shared

    @State private var windowID = UUID()
    @State private var isDropTargeted: Bool = false
    @State private var didApplyLaunchPayload: Bool = false
    @State private var isSidebarVisible: Bool = AppSettings.shared.showSidebarByDefault
    @State private var splitProportionRequest: SplitProportionRequest?
    @State private var showDisplayPopover: Bool = false
    @State private var showDisguisePopover: Bool = false
    @State private var isSearchExpanded: Bool = false
    @FocusState private var isSearchFocused: Bool
    @FocusState private var isGalleryFocused: Bool

    @AppStorage("showColExt") private var showColExt: Bool = true
    @AppStorage("showColSize") private var showColSize: Bool = true
    @AppStorage("showColRatio") private var showColRatio: Bool = true
    @AppStorage("showColModified") private var showColModified: Bool = true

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
            VStack(spacing: 0) {
                appTopBar

                Group {
                    if viewModel.isArchiveOpen {
                        archiveWorkspace
                            .transition(.opacity)
                    } else {
                        welcomeDropView
                            .transition(.opacity.combined(with: .scale(scale: 0.99)))
                    }
                }
                .animation(PZMotion.smooth, value: viewModel.isArchiveOpen)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(PZPalette.chrome.ignoresSafeArea())
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDropProviders(providers)
            }

            // Each overlay animates inside its own layer so lists, sidebar and breadcrumbs never inherit the bounce.
            ZStack {
                if isDropTargeted && viewModel.isArchiveOpen {
                    dropOverlayHighlight
                        .transition(.opacity.combined(with: .scale(scale: 1.02)))
                }
            }
            .animation(PZMotion.snappy, value: isDropTargeted)
            .zIndex(40)

            ZStack {
                if viewModel.isLightboxPresented {
                    PreviewLightboxOverlay(viewModel: viewModel, windowBox: windowBox)
                        .transition(.opacity)
                }
            }
            .animation(PZMotion.smooth, value: viewModel.isLightboxPresented)
            .zIndex(50)

            if !viewModel.isArchiveOpen || viewModel.isLightboxPresented {
                floatingStack
                    .padding(.bottom, 32)
                    .zIndex(65)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .sheet(isPresented: $searching) { ArchiveSearchView(model: viewModel) }
        .background(WindowHostObserver(windowBox: windowBox))
        .navigationTitle(windowTitle)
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
            if isKeyWindow && !viewModel.isLightboxPresented && viewModel.isArchiveOpen {
                withPZAnimation(PZMotion.snappy) { isSearchExpanded = true }
                isSearchFocused = true
            }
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
        // Scoped to the floating toast/progress stack only (M13).
        .animation(PZMotion.bouncy, value: viewModel.activeTask != nil)
        .animation(PZMotion.bouncy, value: coordinator.activeBackgroundTask != nil)
        .animation(PZMotion.bouncy, value: viewModel.toastBanner)
        .animation(PZMotion.bouncy, value: coordinator.toastMessage)
    }

    // MARK: - Unified Chrome Topbar

    private var effectiveIsDark: Bool {
        switch settings.appTheme {
        case .dark: return true
        case .light: return false
        case .system:
            return NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
    }

    private var hasActiveTasks: Bool {
        browserTasks.running != nil || !browserTasks.waiting.isEmpty || viewModel.activeTask != nil
    }

    private var appTopBar: some View {
        ZStack {
            PZWindowDragArea()

            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    PZBrandLogoView(size: 16)
                    Text("ParcelZip")
                        .font(.system(size: 13.5, weight: .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(PZPalette.t1)
                }
                .allowsHitTesting(false)
                .padding(.leading, 78)

                if viewModel.isArchiveOpen {
                    PZPalette.line
                        .frame(width: 1, height: 14)
                        .padding(.horizontal, 10)

                    HStack(spacing: 2) {
                        PZQuietIconButton(help: L10n.s("显示或隐藏左侧目录树 (⌥⌘S)")) {
                            withAnimation(PZMotion.smooth) {
                                isSidebarVisible.toggle()
                            }
                        } content: {
                            PZPanelToggleIcon(side: .left, isOpen: isSidebarVisible)
                                .foregroundStyle(PZPalette.t2)
                        }
                        .keyboardShortcut("s", modifiers: [.command, .option])

                        PZQuietIconButton(help: L10n.s("打开压缩包或伪装包 (⌘O)")) {
                            viewModel.openArchiveViaPanel()
                        } content: {
                            Image(systemName: "folder")
                                .font(.system(size: 13.5, weight: .regular))
                                .foregroundStyle(PZPalette.t2)
                        }

                        PZQuietIconButton(help: L10n.s("创建新压缩包 (⌘N)")) {
                            viewModel.openCreateArchiveSheet()
                        } content: {
                            Image(systemName: "plus.rectangle.on.folder")
                                .font(.system(size: 13.5, weight: .regular))
                                .foregroundStyle(PZPalette.t2)
                        }
                    }
                }

                Spacer(minLength: 12)

                HStack(spacing: 2) {
                    PZQuietIconButton(help: L10n.s("任务中心")) {
                        showTasks.toggle()
                    } content: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "list.bullet.rectangle")
                                .font(.system(size: 13.5, weight: .regular))
                                .foregroundStyle(PZPalette.t2)
                            if hasActiveTasks {
                                Circle()
                                    .fill(PZPalette.brand)
                                    .frame(width: 6, height: 6)
                                    .offset(x: 2, y: -2)
                            }
                        }
                    }
                    .popover(isPresented: $showTasks, arrowEdge: .bottom) {
                        BrowserTasksPanel(model: viewModel)
                    }

                    PZQuietIconButton(help: L10n.s("切换深浅主题")) {
                        settings.appTheme = effectiveIsDark ? .light : .dark
                    } content: {
                        Image(systemName: effectiveIsDark ? "sun.max" : "moon")
                            .font(.system(size: 13.5, weight: .regular))
                            .foregroundStyle(PZPalette.t2)
                    }

                    SettingsLink {
                        Image(systemName: "gearshape")
                            .font(.system(size: 13.5, weight: .regular))
                            .foregroundStyle(PZPalette.t2)
                            .frame(width: 28, height: 26)
                            .contentShape(Rectangle())
                            .pzHoverHighlight(cornerRadius: 6)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.s("设置"))
                    .pzHelp(L10n.s("设置"))
                    .accessibilityLabel(Text(L10n.s("设置")))
                }
                .padding(.trailing, 12)
            }
        }
        .frame(height: 40)
        .background(PZPalette.chrome)
    }

    // MARK: - Mist-White Inset Workspace

    private var archiveWorkspace: some View {
        let isGallery = viewModel.layout == .gallery
        return ParcelInsetWorkspaceSplitView(
            showSidebar: isSidebarVisible,
            showPreview: viewModel.isPreviewVisible && !isGallery,
            initialRightFraction: CGFloat(settings.defaultPreviewWidthFraction),
            proportionRequest: splitProportionRequest
        ) {
            SidebarTreeView(viewModel: viewModel)
        } panelTop: {
            VStack(spacing: 0) {
                if let err = viewModel.workspaceErrorMessage {
                    inlineErrorBanner(err)
                    PZPalette.line.frame(height: 1)
                }

                panelHeaderBar
                PZPalette.line.frame(height: 1)
                panelSubBar
                PZPalette.line.frame(height: 1)

                if let nestedCandidate = viewModel.singleNestedCandidate {
                    singleNestedBanner(for: nestedCandidate)
                    PZPalette.line.frame(height: 1)
                }
            }
            .animation(PZMotion.smooth, value: viewModel.workspaceErrorMessage)
            .animation(PZMotion.smooth, value: viewModel.singleNestedCandidate?.id)
        } center: {
            ZStack(alignment: .bottom) {
                if viewModel.layout == .grid {
                    ArchiveGrid(viewModel: viewModel, side: iconSide)
                        .background(PZPalette.panel)
                        .transition(.opacity)
                } else if viewModel.layout == .gallery {
                    PreviewInspectorView(viewModel: viewModel, isActive: viewModel.layout == .gallery)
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
                        .transition(.opacity)
                } else {
                    ArchiveFileListView(viewModel: viewModel)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(PZPalette.panel)
                        .transition(.opacity)
                }

                VStack(spacing: 8) {
                    if !viewModel.isLightboxPresented {
                        floatingStack
                    }
                    if viewModel.selectedEntryIDs.count > 1 && viewModel.layout != .gallery {
                        floatingSelectionBar
                            .transition(PZMotion.floatingTransition)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 14)
                .zIndex(20)
                .animation(PZMotion.snappy, value: viewModel.selectedEntryIDs.count > 1)
            }
            // List, grid and gallery cross-fade instead of swapping in one frame.
            .animation(PZMotion.smooth, value: viewModel.layout)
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
                },
                isActive: viewModel.isPreviewVisible && viewModel.layout != .gallery
            )
        }
        .task(id: viewModel.singleNestedProbeID) { [listingID = viewModel.singleNestedProbeID] in
            if let listingID { await viewModel.confirmSingleNestedCandidate(for: listingID) }
        }
    }

    private var floatingSelectionBar: some View {
        let count = viewModel.selectedEntryIDs.count
        return HStack(spacing: 10) {
            Text(L10n.f("已选 %d 项（%@）", count, viewModel.selectedTotalSize.map(formatByteCount) ?? "—"))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(PZPalette.t1)

            PZPalette.line.frame(width: 1, height: 14)

            Button(L10n.s("提取到…")) {
                viewModel.extractToChosenFolder(selectedOnly: true)
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(PZPalette.t1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(PZPalette.hover, in: RoundedRectangle(cornerRadius: 6, style: .continuous))

            if viewModel.isEditableArchive {
                Button(L10n.s("删除")) {
                    viewModel.deleteSelectedEntries()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.red)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
            }

            Button {
                viewModel.updateSelection([])
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(PZPalette.t3)
                    .frame(width: 20, height: 20)
                    .pzHoverHighlight(cornerRadius: 10)
            }
            .buttonStyle(.plain)
            .pzHelp(L10n.s("清除"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(PZPalette.pop, in: Capsule())
        .overlay(Capsule().strokeBorder(PZPalette.line2, lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
    }

    // MARK: - Panel Header (46pt)

    private var panelHeaderBar: some View {
        HStack(spacing: 8) {
            PZQuietIconButton(width: 26, height: 26, help: L10n.s("返回上一级目录或上一层压缩包 (⌘↑)")) {
                viewModel.navigateUpDirectoryOrLayer()
            } content: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(PZPalette.t2)
            }
            .disabled(viewModel.selectedDirectoryPath.isEmpty && !viewModel.isInsideNestedArchive)
            .opacity(viewModel.selectedDirectoryPath.isEmpty && !viewModel.isInsideNestedArchive ? 0.35 : 1)

            breadcrumbPath

            if let det = viewModel.metadata?.polyglotDetection, det.isDisguised {
                Button {
                    showDisguisePopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "film.stack")
                            .font(.system(size: 10, weight: .semibold))
                        Text(L10n.s("伪装"))
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(PZPalette.brandText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(PZPalette.brand.opacity(0.12), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(PZPalette.brand.opacity(0.28), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showDisguisePopover, arrowEdge: .bottom) {
                    disguisePopoverContent(det)
                }
                .pzHelp(det.statusBadgeText ?? L10n.s("伪装"))
            }

            if let meta = viewModel.metadata {
                HStack(spacing: 6) {
                    Text(meta.archiveType.uppercased())
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(PZPalette.t2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(PZPalette.sub, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(PZPalette.line, lineWidth: 0.75)
                        )

                    if meta.isZip64 {
                        Text("ZIP64")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(PZPalette.t3)
                    }

                    if viewModel.isLoadingArchive {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text(L10n.s("正在解析目录…"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(PZPalette.t3)
                        }
                    } else {
                        let unpacked = viewModel.totalUncompressedSize.map(formatByteCount) ?? "—"
                        let packed = formatByteCount(meta.physicalSize)
                        Text(L10n.f("共 %d 个文件 · %@", viewModel.totalFileCount, unpacked) + " · " + L10n.f("包体积 %@", packed))
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(PZPalette.t3)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    if !viewModel.isLoadingArchive, viewModel.archiveComment != nil || viewModel.canEditArchiveComment {
                        PZQuietIconButton(
                            width: 24,
                            height: 24,
                            help: viewModel.archiveComment != nil ? L10n.s("查看压缩包注释") : L10n.s("为当前 ZIP 添加注释")
                        ) {
                            viewModel.openCommentSheet()
                        } content: {
                            Image(systemName: viewModel.archiveComment != nil ? "text.bubble.fill" : "text.bubble")
                                .font(.system(size: 11.5))
                                .foregroundStyle(viewModel.archiveComment != nil ? PZPalette.brand : PZPalette.t3)
                        }
                    }
                }
                .layoutPriority(-1)
            }

            Spacer(minLength: 8)

            // Secondary Ghost button: Extract To...
            Button {
                viewModel.extractToChosenFolder(selectedOnly: false)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "folder")
                        .font(.system(size: 11.5, weight: .medium))
                    Text(L10n.s("解压到…"))
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(PZPalette.t1)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(PZPalette.ghost, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(PZPalette.ghostRing, lineWidth: 1)
                )
            }
            .buttonStyle(.pzPressable)
            .fixedSize()
            .pzHelp(L10n.s("解压到指定目录…"))

            // Primary Ink split button: Extract All + dropdown chevron
            HStack(spacing: 0) {
                Button {
                    viewModel.smartExtractCurrentArchive()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.down.to.line")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(L10n.s("全部解压"))
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(PZPalette.inkText)
                    .padding(.leading, 11)
                    .padding(.trailing, 8)
                    .frame(height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Rectangle()
                    .fill(PZPalette.inkText.opacity(0.22))
                    .frame(width: 1, height: 14)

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
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(PZPalette.inkText)
                        .frame(width: 22, height: 28)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .tint(PZPalette.inkText)
                .fixedSize()
                .id("\(viewModel.selectedEntryIDs.isEmpty)-\(viewModel.archiveListingID)-\(viewModel.singleNestedCandidate?.id ?? "")-\(viewModel.smartExtractMenuTitle)-\(settings.appLanguage.rawValue)")
            }
            .background(
                LinearGradient(colors: [PZPalette.inkA, PZPalette.inkB], startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
            .fixedSize()
            .pzHelp(L10n.s("智能解压（下拉查看精确目标路径与更多模式）"))
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .background(PZPalette.panel)
    }

    private func disguisePopoverContent(_ det: PolyglotDetectionResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "film.stack")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PZPalette.brand)
                Text(det.statusBadgeText ?? L10n.s("识别伪装压缩包"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PZPalette.t1)
                    .lineLimit(1)
            }

            Text(L10n.s("ParcelZip 可以直接浏览和解压，不需要任何处理。"))
                .font(.system(size: 12.5))
                .foregroundStyle(PZPalette.t2)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            HStack(spacing: 12) {
                if let container = det.disguiseContainer {
                    HStack(spacing: 4) {
                        Text(L10n.s("格式"))
                            .foregroundStyle(PZPalette.t3)
                        Text(container)
                            .foregroundStyle(PZPalette.t1)
                    }
                }
                HStack(spacing: 4) {
                    Text(L10n.s("内嵌格式"))
                        .foregroundStyle(PZPalette.t3)
                    Text(det.archiveType.displayName)
                        .foregroundStyle(PZPalette.t1)
                }
                if det.payloadOffset > 0 {
                    HStack(spacing: 4) {
                        Text(L10n.s("偏移"))
                            .foregroundStyle(PZPalette.t3)
                        Text(det.formattedOffset)
                            .monospacedDigit()
                            .foregroundStyle(PZPalette.t1)
                    }
                }
            }
            .font(.system(size: 11.5))

            HStack {
                Spacer()
                Button {
                    showDisguisePopover = false
                    viewModel.openRepairSheetForCurrentArchive()
                } label: {
                    Text(L10n.s("另存为标准压缩包…"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(PZPalette.t1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(PZPalette.ghost, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(PZPalette.ghostRing, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 2)
        }
        .padding(16)
        .frame(minWidth: 420)
        .background(PZPalette.pop)
    }

    // MARK: - Panel Sub-bar (42pt)

    private var panelSubBar: some View {
        let counts = viewModel.typeGroupCounts
        let total = viewModel.unfilteredDirectoryEntryCount
        let availableGroups = ArchiveEntryTypeGroup.allCases.filter { (counts[$0] ?? 0) > 0 }

        return HStack(spacing: 8) {
            // Always-visible Type Filter Tabs (even if only 1 type exists)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    typeTabPill(id: "all", title: L10n.s("全部"), count: total)
                    ForEach(availableGroups) { group in
                        typeTabPill(id: group.rawValue, title: group.localizedTitle, count: counts[group] ?? 0)
                    }
                    if viewModel.imageScope > 0 {
                        Button {
                            viewModel.imageScope = 0
                        } label: {
                            HStack(spacing: 4) {
                                Text(viewModel.imageScope == 2 ? L10n.s("含子目录的图片") : L10n.s("仅图片"))
                                    .font(.system(size: 11.5, weight: .medium))
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            .foregroundStyle(PZPalette.brandText)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(PZPalette.brand.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Icon-only archive tools
            HStack(spacing: 2) {
                PZQuietIconButton(width: 26, height: 26, help: L10n.s("测试压缩包完整性")) {
                    viewModel.testCurrentArchiveIntegrity()
                } content: {
                    Image(systemName: "checkmark.shield")
                        .font(.system(size: 13))
                        .foregroundStyle(PZPalette.t2)
                }

                PZQuietIconButton(width: 26, height: 26, help: L10n.s("修复压缩包")) {
                    viewModel.openRepairSheetForCurrentArchive()
                } content: {
                    Image(systemName: "wrench.and.screwdriver")
                        .font(.system(size: 12.5))
                        .foregroundStyle(PZPalette.t2)
                }

                PZQuietIconButton(
                    width: 26,
                    height: 26,
                    help: viewModel.isEditableArchive ? L10n.s("添加文件到当前压缩包") : L10n.s("此格式、嵌套层或伪装包为只读")
                ) {
                    viewModel.addFilesViaPanel()
                } content: {
                    Image(systemName: "doc.badge.plus")
                        .font(.system(size: 13))
                        .foregroundStyle(PZPalette.t2)
                }
                .disabled(!viewModel.isEditableArchive)
                .opacity(viewModel.isEditableArchive ? 1 : 0.35)

                PZQuietIconButton(width: 26, height: 26, help: L10n.s("删除选中条目")) {
                    viewModel.deleteSelectedEntries()
                } content: {
                    Image(systemName: "trash")
                        .font(.system(size: 13))
                        .foregroundStyle(PZPalette.t2)
                }
                .disabled(!viewModel.isEditableArchive || viewModel.selectedEntryIDs.isEmpty)
                .opacity((!viewModel.isEditableArchive || viewModel.selectedEntryIDs.isEmpty) ? 0.35 : 1)
            }

            PZPalette.line.frame(width: 1, height: 15)

            // 3-way View Switcher (List / Grid / Gallery)
            HStack(spacing: 2) {
                viewSegmentButton(layout: .list, symbol: "list.bullet", help: L10n.s("详细列表"))
                viewSegmentButton(layout: .grid, symbol: "square.grid.2x2", help: L10n.s("大图标"))
                viewSegmentButton(layout: .gallery, symbol: "rectangle.stack", help: L10n.s("画廊"))
            }
            .padding(2)
            .background(PZPalette.sub, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(PZPalette.line, lineWidth: 0.75))

            // Display Popover button ("显示")
            Button {
                showDisplayPopover.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11.5, weight: .medium))
                    Text(L10n.s("显示"))
                        .font(.system(size: 12, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(PZPalette.t3)
                }
                .foregroundStyle(PZPalette.t1)
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(showDisplayPopover ? PZPalette.hover : PZPalette.ghost, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(PZPalette.ghostRing, lineWidth: 0.85))
            }
            .buttonStyle(.plain)
            .fixedSize()
            .popover(isPresented: $showDisplayPopover, arrowEdge: .bottom) {
                displayPopoverContent
            }
            .pzHelp(L10n.s("显示"))

            // Expandable Search
            if isSearchExpanded || isSearchFocused || !viewModel.searchQuery.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(isSearchFocused ? PZPalette.t1 : PZPalette.t3)
                    TextField(L10n.s("筛选文件名… (⌘F)"), text: $viewModel.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .frame(width: 136)
                        .focused($isSearchFocused)
                        .onExitCommand {
                            if viewModel.searchQuery.isEmpty {
                                isSearchFocused = false
                                withPZAnimation(PZMotion.snappy) { isSearchExpanded = false }
                            } else {
                                viewModel.searchQuery = ""
                            }
                        }
                    Button {
                        if !viewModel.searchQuery.isEmpty {
                            viewModel.searchQuery = ""
                        } else {
                            isSearchFocused = false
                            withPZAnimation(PZMotion.snappy) { isSearchExpanded = false }
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(PZPalette.t3)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.s("清除"))
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(PZPalette.panel, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isSearchFocused ? PZPalette.t2 : PZPalette.line2, lineWidth: 1)
                )
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .trailing)))
            } else {
                PZQuietIconButton(width: 26, height: 26, help: L10n.s("筛选文件名… (⌘F)")) {
                    withPZAnimation(PZMotion.snappy) { isSearchExpanded = true }
                    DispatchQueue.main.async { isSearchFocused = true }
                } content: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundStyle(PZPalette.t2)
                }
            }

            // Two-state Preview Toggle (zero active grey fill!)
            PZQuietIconButton(width: 26, height: 26, help: L10n.s("开关右侧内置预览面板 (⌥⌘P)")) {
                if viewModel.layout == .gallery {
                    viewModel.chooseLayout(.grid)
                    return
                }
                withAnimation(PZMotion.smooth) {
                    viewModel.isPreviewVisible.toggle()
                    if viewModel.layout == .grid {
                        UserDefaults.standard.set(viewModel.isPreviewVisible, forKey: "gridPreview")
                    }
                }
                if viewModel.isPreviewVisible {
                    viewModel.refreshPreviewForSelection()
                }
            } content: {
                PZPanelToggleIcon(side: .right, isOpen: viewModel.isPreviewVisible && viewModel.layout != .gallery)
                    .foregroundStyle(PZPalette.t2)
            }
            .keyboardShortcut("p", modifiers: [.command, .option])
        }
        .padding(.horizontal, 12)
        .frame(height: 42)
        .background(PZPalette.panel)
        .onChange(of: layoutPolicy) { _, _ in
            viewModel.restoreLayout(reset: true)
            viewModel.refreshPreviewForSelection()
        }
        .onChange(of: isSearchFocused) { _, focused in
            if !focused && viewModel.searchQuery.isEmpty {
                withPZAnimation(PZMotion.snappy) { isSearchExpanded = false }
            }
        }
    }

    private func typeTabPill(id: String, title: String, count: Int) -> some View {
        let active = viewModel.activeTypeTab == id
        return Button {
            withPZAnimation(PZMotion.snappy) {
                viewModel.activeTypeTab = id
            }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 12, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? PZPalette.t1 : PZPalette.t2)
                Text("\(count)")
                    .font(.system(size: 11, weight: .regular).monospacedDigit())
                    .foregroundStyle(active ? PZPalette.t2 : PZPalette.t3)
            }
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(active ? PZPalette.selection : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(active ? PZPalette.line2 : Color.clear, lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private func viewSegmentButton(layout: ArchiveDocumentViewModel.Layout, symbol: String, help: String) -> some View {
        let active = viewModel.layout == layout
        return Button {
            viewModel.chooseLayout(layout)
            viewModel.refreshPreviewForSelection()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? PZPalette.t1 : PZPalette.t3)
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(active ? PZPalette.panel : Color.clear)
                )
                .shadow(color: active ? .black.opacity(0.06) : .clear, radius: 1, y: 0.5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pzHelp(help)
    }

    private var displayPopoverContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Grouping
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.s("分组"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(PZPalette.t3)
                HStack(spacing: 3) {
                    popoverSegButton(title: L10n.s("不分组"), active: !viewModel.groupByType) {
                        viewModel.groupByType = false
                    }
                    popoverSegButton(title: L10n.s("按类型"), active: viewModel.groupByType) {
                        viewModel.groupByType = true
                    }
                }
                .padding(2)
                .background(PZPalette.sub, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(PZPalette.line, lineWidth: 0.75))
            }

            // Column Visibility
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.s("显示列"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(PZPalette.t3)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    columnTogglePill(title: L10n.s("扩展名"), isOn: $showColExt)
                    columnTogglePill(title: L10n.s("原始大小"), isOn: $showColSize)
                    columnTogglePill(title: L10n.s("压缩率"), isOn: $showColRatio)
                    columnTogglePill(title: L10n.s("修改时间"), isOn: $showColModified)
                }
            }

            PZPalette.line.frame(height: 1)

            // Default View Policy
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.s("默认视图"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(PZPalette.t3)
                HStack(spacing: 3) {
                    popoverSegButton(title: L10n.s("智能选择"), active: layoutPolicy == "auto") { layoutPolicy = "auto" }
                    popoverSegButton(title: L10n.s("详细列表"), active: layoutPolicy == "list") { layoutPolicy = "list" }
                    popoverSegButton(title: L10n.s("大图标"), active: layoutPolicy == "grid") { layoutPolicy = "grid" }
                    popoverSegButton(title: L10n.s("记住上次视图"), active: layoutPolicy == "last") { layoutPolicy = "last" }
                }
                .padding(2)
                .background(PZPalette.sub, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(PZPalette.line, lineWidth: 0.75))
            }

            // Codepage
            HStack {
                Text(L10n.s("文件名编码"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(PZPalette.t2)
                Spacer()
                Picker("", selection: Binding(
                    get: { viewModel.codePage },
                    set: { viewModel.setCodePage($0) }
                )) {
                    ForEach(CodePageOption.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 145)
            }

            // Image Scope
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.s("显示范围"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(PZPalette.t3)
                HStack(spacing: 3) {
                    popoverSegButton(title: L10n.s("全部文件"), active: viewModel.imageScope == 0) { viewModel.imageScope = 0 }
                    popoverSegButton(title: L10n.s("仅图片"), active: viewModel.imageScope == 1) { viewModel.imageScope = 1 }
                    popoverSegButton(title: L10n.s("含子目录的图片"), active: viewModel.imageScope == 2) { viewModel.imageScope = 2 }
                }
                .padding(2)
                .background(PZPalette.sub, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(PZPalette.line, lineWidth: 0.75))
            }

            // Icon Size
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.s("图标大小"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PZPalette.t3)
                    Spacer()
                    Text("\(Int(iconSide.rounded())) px")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(PZPalette.t3)
                }
                Slider(value: $iconSide, in: 64...256)
                    .controlSize(.small)
                    .tint(PZPalette.brand)
                HStack(spacing: 3) {
                    let presets: [(String, Double)] = [
                        (L10n.s("小"), 64),
                        (L10n.s("中"), 128),
                        (L10n.s("大"), 192),
                        (L10n.s("超大"), 256)
                    ]
                    ForEach(presets, id: \.1) { title, val in
                        popoverSegButton(title: title, active: abs(iconSide - val) < 12) {
                            withPZAnimation(PZMotion.smooth) { iconSide = val }
                            if viewModel.layout != .grid {
                                viewModel.chooseLayout(.grid)
                            }
                        }
                    }
                }
                .padding(2)
                .background(PZPalette.sub, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(PZPalette.line, lineWidth: 0.75))
            }

            if viewModel.metadata?.isSolid == true {
                Toggle(L10n.s("固实压缩包缩略图（可能较慢）"), isOn: $viewModel.allowSolidThumbnails)
                    .font(.system(size: 11.5))
                    .toggleStyle(.checkbox)
            }

            PZPalette.line.frame(height: 1)

            Button {
                showDisplayPopover = false
                searching = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                    Text(L10n.s("高级搜索"))
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                }
                .foregroundStyle(PZPalette.t1)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .pzHoverHighlight(cornerRadius: 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(width: 280)
        .background(PZPalette.pop)
    }

    private func popoverSegButton(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? PZPalette.t1 : PZPalette.t2)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(active ? PZPalette.panel : Color.clear)
                )
                .shadow(color: active ? .black.opacity(0.06) : .clear, radius: 1, y: 0.5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func columnTogglePill(title: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isOn.wrappedValue ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 11))
                    .foregroundStyle(isOn.wrappedValue ? PZPalette.t1 : PZPalette.t3)
                Text(title)
                    .font(.system(size: 11.5, weight: isOn.wrappedValue ? .medium : .regular))
                    .foregroundStyle(isOn.wrappedValue ? PZPalette.t1 : PZPalette.t2)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isOn.wrappedValue ? PZPalette.selection : PZPalette.sub)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(isOn.wrappedValue ? PZPalette.line2 : PZPalette.line, lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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

    @State private var showTasks = false
    @State private var searching = false
    @AppStorage("recordRecent") private var recordRecent = true
    @AppStorage("showRecentOnWelcome") private var showRecentOnWelcome = true
    @AppStorage("recentArchives") private var recentData = Data()
    private var recent: [String] { (try? JSONDecoder().decode([String].self, from: recentData)) ?? [] }
    private var showSplitWelcome: Bool { recordRecent && showRecentOnWelcome && !recent.isEmpty }
    @State private var hoveredRecentPath: String?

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
                PZBrandLogoView(size: 48)
                    .scaleEffect(isDropTargeted && !PZMotion.reduceMotion ? 1.06 : 1)
                    .animation(PZMotion.snappy, value: isDropTargeted)

                VStack(spacing: 5) {
                    Text("ParcelZip")
                        .font(.system(size: 21, weight: .bold))
                        .tracking(-0.4)
                        .foregroundStyle(PZPalette.t1)
                    Text(L10n.s("拖入 .mp4、.jpg 等文件即可识别"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(PZPalette.t2)
                        .multilineTextAlignment(.center)
                }

                welcomeStatusBlock

                VStack(spacing: 8) {
                    Button {
                        viewModel.openArchiveViaPanel()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "folder")
                                .font(.system(size: 12, weight: .semibold))
                            Text(L10n.s("打开压缩包…"))
                                .font(.system(size: 12.5, weight: .semibold))
                            Spacer(minLength: 4)
                            welcomeKeycap("⌘O", inverted: true)
                        }
                        .foregroundStyle(PZPalette.inkText)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(
                            LinearGradient(colors: [PZPalette.inkA, PZPalette.inkB], startPoint: .top, endPoint: .bottom),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                    }
                    .buttonStyle(.pzPressable)

                    Button {
                        viewModel.openCreateArchiveSheet()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus.rectangle.on.folder")
                                .font(.system(size: 12, weight: .medium))
                            Text(L10n.s("新建压缩包…"))
                                .font(.system(size: 12.5, weight: .medium))
                            Spacer(minLength: 4)
                            welcomeKeycap("⌘N", inverted: false)
                        }
                        .foregroundStyle(PZPalette.t1)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(PZPalette.ghost, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(PZPalette.ghostRing, lineWidth: 1))
                    }
                    .buttonStyle(.pzPressable)

                    Button {
                        viewModel.openRepairSheetViaPanel()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "wrench.and.screwdriver")
                                .font(.system(size: 11.5))
                            Text(L10n.s("修复压缩包"))
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(PZPalette.t2)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .pzHoverHighlight(cornerRadius: 6)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 30)
            .frame(width: 280)

            PZPalette.line.frame(width: 1)

            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Text(L10n.s("最近打开"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PZPalette.t2)
                    Text("\(min(recent.count, 8))")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(PZPalette.t3)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(PZPalette.sub, in: Capsule())
                    Spacer()
                    Button(L10n.s("清空记录")) {
                        withAnimation(PZMotion.smooth) {
                            recentData = Data()
                            UserDefaults.standard.removeObject(forKey: "recentArchiveTimes")
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(PZPalette.t3)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .pzHoverHighlight(cornerRadius: 6)
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)

                PZPalette.line.frame(height: 1)

                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(recent.prefix(8)), id: \.self) { path in
                            let name = URL(fileURLWithPath: path).lastPathComponent
                            let ext = URL(fileURLWithPath: path).pathExtension.uppercased()
                            let parent = abbreviatedParentDirectory(for: path)
                            let isMedia = isDisguisedMediaExtension(path)
                            let isHovered = hoveredRecentPath == path
                            HStack(spacing: 10) {
                                PZBrandLogoView(size: 16)
                                    .frame(width: 24, height: 24)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(name)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(PZPalette.t1)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        if isMedia {
                                            Text(L10n.s("伪装"))
                                                .font(.system(size: 9.5, weight: .semibold))
                                                .foregroundStyle(PZPalette.brandText)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(PZPalette.brand.opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                        }
                                    }
                                    Text(parent)
                                        .font(.system(size: 11))
                                        .foregroundStyle(PZPalette.t3)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                if !ext.isEmpty && !isHovered {
                                    Text(String(ext.prefix(5)))
                                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                                        .foregroundStyle(PZPalette.t3)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(PZPalette.sub, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                }

                                Button {
                                    withAnimation(PZMotion.snappy) {
                                        recentData = (try? JSONEncoder().encode(recent.filter { $0 != path })) ?? Data()
                                    }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(PZPalette.t3)
                                        .frame(width: 22, height: 22)
                                        .background(PZPalette.hover, in: Circle())
                                }
                                .buttonStyle(.plain)
                                .opacity(isHovered ? 1 : 0)
                                .pzHelp(L10n.s("移除记录"))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(isHovered ? PZPalette.hover : Color.clear)
                            )
                            .contentShape(Rectangle())
                            .onHover { over in hoveredRecentPath = over ? path : (hoveredRecentPath == path ? nil : hoveredRecentPath) }
                            .onTapGesture {
                                Task { await viewModel.openArchive(url: URL(fileURLWithPath: path)) }
                            }
                            .pzHelp(path)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(PZPalette.sub.opacity(0.45))
        }
        .frame(maxWidth: 740)
        .frame(minHeight: 348, maxHeight: 410)
        .background(PZPalette.panel)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isDropTargeted ? PZPalette.brand : PZPalette.line2, lineWidth: isDropTargeted ? 1.5 : 1)
        )
        .shadow(color: .black.opacity(0.055), radius: 14, x: 0, y: 6)
        .scaleEffect(isDropTargeted && !PZMotion.reduceMotion ? 1.01 : 1)
    }

    private func welcomeKeycap(_ text: String, inverted: Bool) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            .foregroundStyle(inverted ? PZPalette.inkText.opacity(0.75) : PZPalette.t3)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(inverted ? PZPalette.inkText.opacity(0.14) : PZPalette.sub)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(inverted ? PZPalette.inkText.opacity(0.18) : PZPalette.line, lineWidth: 0.75)
            )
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
        return Menu {
            currentArchiveBreadcrumbActions(index: index)
        } label: {
            HStack(spacing: 6) {
                PZBrandLogoView(size: 14)
                    .accessibilityHidden(true)
                Text(layer.displayName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(PZPalette.t1)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if showLayerBadge && viewModel.isInsideNestedArchive {
                    Text(L10n.f("第 %d 层", index + 1))
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(PZPalette.brandText)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(PZPalette.brand.opacity(0.14), in: Capsule())
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .pzHoverHighlight(cornerRadius: 6)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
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

    // MARK: - Welcome Drop View (Linear Mist-White Inset)

    private var welcomeDropView: some View {
        ZStack {
            PZPalette.panel
            RadialGradient(
                colors: [PZPalette.brand.opacity(isDropTargeted ? 0.11 : 0.045), .clear],
                center: UnitPoint(x: 0.5, y: 0.0),
                startRadius: 0,
                endRadius: 460
            )

            VStack(spacing: 24) {
                Spacer(minLength: 0)

                if showSplitWelcome {
                    welcomeSplitCard
                } else {
                    VStack(spacing: 18) {
                        PZBrandLogoView(size: 56)
                            .scaleEffect(isDropTargeted && !PZMotion.reduceMotion ? 1.08 : 1)
                            .animation(PZMotion.snappy, value: isDropTargeted)

                        VStack(spacing: 6) {
                            Text("ParcelZip")
                                .font(.system(size: 25, weight: .bold))
                                .tracking(-0.5)
                                .foregroundStyle(PZPalette.t1)
                            Text(L10n.s("原生 macOS 压缩管理器，可直接打开嵌在视频或图片中的压缩包"))
                                .font(.system(size: 13))
                                .foregroundStyle(PZPalette.t2)
                                .multilineTextAlignment(.center)
                        }

                        welcomeStatusBlock

                        HStack(spacing: 8) {
                            Button {
                                viewModel.openArchiveViaPanel()
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: "folder")
                                        .font(.system(size: 12, weight: .semibold))
                                    Text(L10n.s("打开压缩包…"))
                                        .font(.system(size: 12.5, weight: .semibold))
                                    welcomeKeycap("⌘O", inverted: true)
                                }
                                .foregroundStyle(PZPalette.inkText)
                                .padding(.horizontal, 14)
                                .frame(height: 36)
                                .background(
                                    LinearGradient(colors: [PZPalette.inkA, PZPalette.inkB], startPoint: .top, endPoint: .bottom),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                )
                                .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
                            }
                            .buttonStyle(.pzPressable)

                            Button {
                                viewModel.openCreateArchiveSheet()
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: "plus.rectangle.on.folder")
                                        .font(.system(size: 12, weight: .medium))
                                    Text(L10n.s("新建压缩包…"))
                                        .font(.system(size: 12.5, weight: .medium))
                                    welcomeKeycap("⌘N", inverted: false)
                                }
                                .foregroundStyle(PZPalette.t1)
                                .padding(.horizontal, 14)
                                .frame(height: 36)
                                .background(PZPalette.ghost, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(PZPalette.ghostRing, lineWidth: 1))
                            }
                            .buttonStyle(.pzPressable)

                            Button {
                                viewModel.openRepairSheetViaPanel()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "wrench.and.screwdriver")
                                        .font(.system(size: 11.5))
                                    Text(L10n.s("修复压缩包"))
                                        .font(.system(size: 12.5, weight: .medium))
                                }
                                .foregroundStyle(PZPalette.t2)
                                .padding(.horizontal, 10)
                                .frame(height: 36)
                                .pzHoverHighlight(cornerRadius: 7)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.top, 2)

                        // Minimal Dashed Dropwell
                        VStack(spacing: 10) {
                            HStack(spacing: 6) {
                                Image(systemName: isDropTargeted ? "arrow.down.circle.fill" : "arrow.down.doc")
                                    .font(.system(size: 13))
                                    .foregroundStyle(isDropTargeted ? PZPalette.brand : PZPalette.t3)
                                Text(isDropTargeted ? L10n.s("松开鼠标即可打开压缩包或添加到归档") : L10n.s("拖入压缩包或伪装文件"))
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(isDropTargeted ? PZPalette.brandText : PZPalette.t2)
                            }

                            HStack(spacing: 5) {
                                ForEach(["ZIP", "7Z", "RAR", "TAR", "GZ", "MP4 / JPG"], id: \.self) { fmt in
                                    Text(fmt)
                                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                                        .foregroundStyle(PZPalette.t3)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2.5)
                                        .background(PZPalette.sub, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(PZPalette.line, lineWidth: 0.75))
                                }
                            }
                        }
                        .frame(maxWidth: 460)
                        .padding(.vertical, 18)
                        .padding(.horizontal, 20)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(isDropTargeted ? PZPalette.brand.opacity(0.06) : PZPalette.sub.opacity(0.5))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(
                                    isDropTargeted ? PZPalette.brand : PZPalette.line2,
                                    style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                                )
                        )
                        .padding(.top, 4)
                    }

                    // Minimal 3-column hairline capabilities row
                    HStack(spacing: 0) {
                        welcomeCapabilityColumn(icon: "film.stack", title: L10n.s("识别伪装压缩包"), detail: L10n.s("拖入 .mp4、.jpg 等文件即可识别"))
                        PZPalette.line.frame(width: 1, height: 34)
                        welcomeCapabilityColumn(icon: "eye", title: L10n.s("包内图片预览"), detail: L10n.s("大型压缩包内的图片也能即时预览"))
                        PZPalette.line.frame(width: 1, height: 34)
                        welcomeCapabilityColumn(icon: "square.stack.3d.down.right", title: L10n.s("嵌套压缩包逐层解压"), detail: L10n.s("多层嵌套一次解压，自动清理临时文件"))
                    }
                    .frame(maxWidth: 740)
                    .padding(.top, 8)
                }

                Spacer(minLength: 0)
            }
            .padding(32)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(PZPalette.line, lineWidth: 1)
                .allowsHitTesting(false)
        )
        .shadow(color: .black.opacity(0.045), radius: 2, x: 0, y: 1)
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
        .animation(PZMotion.smooth, value: showSplitWelcome)
    }

    private func welcomeCapabilityColumn(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(PZPalette.t3)
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PZPalette.t1)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(PZPalette.t3)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var dropOverlayHighlight: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(PZPalette.brand.opacity(0.06))
            MarchingAntsBorder(cornerRadius: 12)
            VStack(spacing: 10) {
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(PZPalette.brand)
                Text(L10n.s("松开鼠标即可打开压缩包或添加到归档"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(PZPalette.t1)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .background(PZPalette.pop, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(PZPalette.line2, lineWidth: 1))
            .shadow(color: .black.opacity(0.14), radius: 14, y: 4)
        }
        .padding(14)
        .allowsHitTesting(false)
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
        /// Height of the custom top bar drawn by `appTopBar`; the traffic lights sit on its centre line.
        static let topBarHeight: CGFloat = 40
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            windowBox?.window = window
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
            guard let window else { return }
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.backgroundColor = PZPalette.nsChrome
            window.styleMask.insert(.fullSizeContentView)
            // AppKit re-lays out the title bar on resize, key changes and full-screen transitions; re-centre each time.
            let names: [Notification.Name] = [
                NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
                NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                NSWindow.didExitFullScreenNotification, NSWindow.didEnterFullScreenNotification
            ]
            for name in names {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.centerTrafficLights() }
                })
            }
            DispatchQueue.main.async { [weak self] in self?.centerTrafficLights() }
        }

        override func viewDidEndLiveResize() {
            super.viewDidEndLiveResize()
            centerTrafficLights()
        }

        private func centerTrafficLights() {
            guard let window, !window.styleMask.contains(.fullScreen),
                  let close = window.standardWindowButton(.closeButton),
                  let titlebarView = close.superview,
                  let container = titlebarView.superview else { return }
            let height = Self.topBarHeight
            var containerFrame = container.frame
            let targetY = window.frame.height - height
            if containerFrame.height != height || containerFrame.origin.y != targetY {
                containerFrame.size.height = height
                containerFrame.origin.y = targetY
                container.frame = containerFrame
            }
            for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                guard let button = window.standardWindowButton(type), let superview = button.superview else { continue }
                let y = ((superview.bounds.height - button.frame.height) / 2).rounded()
                if button.frame.origin.y != y { button.setFrameOrigin(NSPoint(x: button.frame.origin.x, y: y)) }
            }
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
