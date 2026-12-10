@preconcurrency import AppKit
import SwiftUI

/// What the user picked inside the onboarding but has not necessarily applied. Saved only so an
/// interrupted onboarding can resume; it never means a setting took effect.
struct OnboardingDraft: Codable, Equatable {
    var associationSelection: [String]?
    var enableFinderExtension: Bool?
    var theme: String?
    var doubleClickArchiveAction: String?
}

/// Owns the lightweight onboarding window. The main window keeps working underneath, so a file
/// opened from Finder while the onboarding is visible is never blocked.
@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    static let shared = OnboardingWindowController()

    private var window: NSWindow?
    private var flow: OnboardingFlow?
    /// Called once the onboarding window is gone (finished, skipped or closed for later).
    var onClosed: (() -> Void)?

    var isVisible: Bool { window?.isVisible == true }

    func show(rerun: Bool) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let flow = OnboardingFlow(rerun: rerun) { [weak self] in self?.dismiss() }
        let host = NSHostingController(rootView: OnboardingView(flow: flow))
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.title = L10n.s("欢迎使用 ParcelZip")
        window.setContentSize(NSSize(width: 660, height: 580))
        window.center()
        window.delegate = self
        self.window = window
        self.flow = flow
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Called after the flow saved its final state.
    private func dismiss() {
        guard let window else { return }
        window.delegate = nil
        // Forget it right away so a rerun during the fade opens a fresh window and flow.
        self.window = nil
        self.flow = nil
        let fade = !PZMotion.reduceMotion
        if fade { window.animator().alphaValue = 0 }
        Task { @MainActor in
            if fade { try? await Task.sleep(for: .milliseconds(200)) }
            window.close()
            self.onClosed?()
        }
    }

    func windowWillClose(_ notification: Notification) {
        // Red close button / ⌘W: keep progress so the next normal launch can resume.
        flow?.closeForLater(fromWindow: true)
        window?.delegate = nil
        window = nil
        flow = nil
        onClosed?()
    }
}

@MainActor
final class OnboardingFlow: ObservableObject {
    struct AssociationOutcomeRecord { var confirmed: [String] = []; var pending: [String] = []; var failed: [String] = [] }
    enum IntegrationOutcome { case enabled(already: Bool), pending, failed(String), skipped }
    enum PreferencesOutcome { case saved, skipped }

    @Published var step: OnboardingStep = .welcome
    @Published var movingForward = true
    @Published var draft: OnboardingDraft
    @Published var isBusy = false
    @Published var associationOutcome: AssociationOutcomeRecord?
    @Published var associationsSkipped = false
    @Published var integrationOutcome: IntegrationOutcome?
    @Published var preferencesOutcome: PreferencesOutcome?
    @Published var integrationError: String?

    let associations = FileAssociationModel()
    let rerun: Bool
    let resumeStep: OnboardingStep?
    private let initialStatus: OnboardingStatus
    private let onDismiss: () -> Void
    private var closed = false
    private var prefsSaved = false

    init(rerun: Bool, onDismiss: @escaping () -> Void) {
        let settings = AppSettings.shared
        self.rerun = rerun
        self.onDismiss = onDismiss
        initialStatus = settings.onboardingStatus
        let stored = rerun ? nil : settings.onboardingDraftData.flatMap { try? JSONDecoder().decode(OnboardingDraft.self, from: $0) }
        draft = stored ?? OnboardingDraft()
        resumeStep = (!rerun && settings.onboardingStatus == .inProgress) ? settings.onboardingLastStep : nil

        associations.refresh()
        if let saved = draft.associationSelection {
            associations.selection = Set(saved).intersection(associations.formats.map(\.id))
        } else if rerun {
            associations.selection = Set(associations.items.filter { $0.state == .associated }.map(\.id))
        } else {
            associations.selection = Set(associations.commonIDs)
        }
        associations.startObservingActivation()
        settings.refreshFinderSyncStatus()
        if !rerun { persist(.inProgress) }
    }

    static let steps = OnboardingStep.allCases
    var stepIndex: Int { Self.steps.firstIndex(of: step) ?? 0 }

    // MARK: Navigation

    func go(_ target: OnboardingStep) {
        guard !closed, !isBusy, target != step else { return }
        if step == .preferences && !prefsSaved { revertThemePreview() }
        if step == .associations { draft.associationSelection = Array(associations.selection).sorted() }
        movingForward = (Self.steps.firstIndex(of: target) ?? 0) > stepIndex
        withAnimation(PZMotion.reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.22)) {
            step = target
        }
        if target == .preferences { prepareThemePreview() }
        if target == .done {
            associations.refresh()
            AppSettings.shared.refreshFinderSyncStatus()
        }
        persist(nil)
    }

    func next() {
        let i = stepIndex
        if i + 1 < Self.steps.count { go(Self.steps[i + 1]) }
    }

    func back() {
        let i = stepIndex
        if i > 0 { go(Self.steps[i - 1]) }
    }

    func startFromWelcome() {
        if let resumeStep, resumeStep != .welcome, resumeStep != .done { go(resumeStep) } else { go(.associations) }
    }

    // MARK: Persistence

    private func persist(_ status: OnboardingStatus?) {
        let resolved: OnboardingStatus
        if let status { resolved = status }
        else if rerun && (initialStatus == .completed || initialStatus == .skipped) { resolved = initialStatus }
        else { resolved = .inProgress }
        // Still on Welcome with an unfinished earlier run: keep pointing at where the user stopped.
        let lastStep = (step == .welcome && resumeStep != nil && resumeStep != .done) ? resumeStep! : step
        AppSettings.shared.updateOnboarding(status: resolved, lastStep: lastStep, draft: try? JSONEncoder().encode(draft))
    }

    func closeForLater(fromWindow: Bool = false) {
        guard !closed else { return }
        closed = true
        revertThemePreview()
        if step == .associations { draft.associationSelection = Array(associations.selection).sorted() }
        persist(nil)
        associations.stopObservingActivation()
        if !fromWindow { onDismiss() }
    }

    func finish(_ status: OnboardingStatus) {
        guard !closed else { return }
        closed = true
        revertThemePreview()
        persist(status)
        associations.stopObservingActivation()
        onDismiss()
    }

    // MARK: Step actions

    /// Selected formats not covered by an earlier apply in this session (ticked afterwards).
    private var freshSelection: [String] {
        associations.pendingSelection.filter { associations.results[$0] == nil }
    }

    var associationsPrimaryTitle: String {
        if associations.pendingSelection.isEmpty
            || (associationOutcome != nil && !(associationOutcome?.pending.isEmpty ?? true) && freshSelection.isEmpty) {
            return L10n.s("继续")
        }
        return L10n.s("应用并继续")
    }

    func applyAssociations() {
        draft.associationSelection = Array(associations.selection).sorted()
        let alreadyApplied = associationOutcome != nil
        if associations.pendingSelection.isEmpty
            || (alreadyApplied && !(associationOutcome?.pending.isEmpty ?? true) && freshSelection.isEmpty) {
            if associationOutcome == nil && associations.selection.isEmpty { associationsSkipped = true }
            next()
            return
        }
        isBusy = true
        Task {
            let summary = await associations.applySelection()
            guard !closed else { return }
            var record = associationOutcome ?? AssociationOutcomeRecord()
            // Latest answer per format wins: a later success clears an earlier failure or pending state.
            let confirmed = Set(record.confirmed + summary.confirmed + summary.unchanged)
            let failedNow = Set(summary.failed.map(\.id))
            let pendingNow = Set(summary.pending + summary.cancelled)
            record.confirmed = Array(confirmed)
            record.failed = Array(Set(record.failed).subtracting(pendingNow).union(failedNow).subtracting(confirmed))
            record.pending = Array(Set(record.pending).subtracting(failedNow).union(pendingNow).subtracting(confirmed))
            associationOutcome = record
            associationsSkipped = false
            isBusy = false
            if summary.pending.isEmpty && summary.cancelled.isEmpty && summary.failed.isEmpty { next() }
        }
    }

    func skipAssociations() {
        if associationOutcome == nil { associationsSkipped = true }
        next()
    }

    func applyIntegration() {
        let settings = AppSettings.shared
        // Already registered and waiting for the user in System Settings: "Continue" moves on.
        if case .pending = integrationOutcome {
            settings.refreshFinderSyncStatus()
            next()
            return
        }
        if settings.finderSyncEnabled {
            integrationOutcome = .enabled(already: true)
            next()
            return
        }
        guard draft.enableFinderExtension ?? true else {
            integrationOutcome = .skipped
            next()
            return
        }
        isBusy = true
        integrationError = nil
        Task {
            await settings.enableFinderSyncExtensionNow()
            guard !closed else { return }
            isBusy = false
            if settings.finderSyncEnabled {
                integrationOutcome = .enabled(already: false)
                next()
            } else {
                // Registered but macOS still needs the user to allow it in System Settings.
                integrationOutcome = .pending
                integrationError = settings.finderSyncStatusMessage
            }
        }
    }

    func skipIntegration() {
        if integrationOutcome == nil { integrationOutcome = .skipped }
        next()
    }

    // Theme preview: applied live, restored unless saved.
    private var themeBeforePreview: AppThemeMode?

    private func prepareThemePreview() {
        prefsSaved = false
        themeBeforePreview = AppSettings.shared.appTheme
        if draft.theme == nil { draft.theme = AppSettings.shared.appTheme.rawValue }
        if draft.doubleClickArchiveAction == nil { draft.doubleClickArchiveAction = AppSettings.shared.doubleClickArchiveAction.rawValue }
        previewTheme(draft.theme)
    }

    func previewTheme(_ raw: String?) {
        draft.theme = raw
        let mode = raw.flatMap(AppThemeMode.init(rawValue:)) ?? .system
        NSApp.appearance = switch mode {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    private func revertThemePreview() {
        guard !prefsSaved, themeBeforePreview != nil else { return }
        AppSettings.shared.applyAppearance()
        themeBeforePreview = nil
    }

    func savePreferences() {
        let settings = AppSettings.shared
        if let theme = draft.theme.flatMap(AppThemeMode.init(rawValue:)) { settings.appTheme = theme }
        if let action = draft.doubleClickArchiveAction.flatMap(DoubleClickArchiveAction.init(rawValue:)) {
            settings.doubleClickArchiveAction = action
        }
        prefsSaved = true
        preferencesOutcome = .saved
        next()
    }

    func skipPreferences() {
        revertThemePreview()
        preferencesOutcome = .skipped
        next()
    }
}

// MARK: - View

struct OnboardingView: View {
    @ObservedObject var flow: OnboardingFlow
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        VStack(spacing: 0) {
            header
            progress
            ZStack {
                stepContent
                    .id(flow.step)
                    .transition(stepTransition)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipped()
            Divider()
            footer
        }
        .frame(width: 660, height: 580)
        .background(.background)
        .onExitCommand { if !flow.isBusy { flow.closeForLater() } }
    }

    private var stepTransition: AnyTransition {
        if PZMotion.reduceMotion { return .opacity }
        let dx: CGFloat = flow.movingForward ? 12 : -12
        return .asymmetric(
            insertion: .offset(x: dx).combined(with: .opacity),
            removal: .offset(x: -dx).combined(with: .opacity))
    }

    private var header: some View {
        HStack {
            HStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 22, height: 22)
                Text("ParcelZip").font(.system(size: 13, weight: .semibold))
            }
            Spacer()
            if flow.step != .done {
                Button(L10n.s("跳过引导")) { flow.finish(.skipped) }
                    .buttonStyle(.borderless)
                    .disabled(flow.isBusy)
            }
            Button {
                flow.closeForLater()
            } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .disabled(flow.isBusy)
            .help(L10n.s("稍后继续"))
            .accessibilityLabel(L10n.s("稍后继续"))
        }
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .padding(.top, 4) // the title bar's safe area already keeps this below the traffic lights
        .padding(.bottom, 8)
    }

    private var progress: some View {
        HStack(spacing: 6) {
            ForEach(Array(OnboardingFlow.steps.enumerated()), id: \.offset) { index, _ in
                Capsule()
                    .fill(index <= flow.stepIndex ? Color.accentColor.opacity(index == flow.stepIndex ? 0.6 : 1) : Color.primary.opacity(0.1))
                    .frame(height: 4)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 6)
        .animation(PZMotion.smooth, value: flow.step)
        .accessibilityElement()
        .accessibilityLabel(L10n.f("第 %d / %d 步", flow.stepIndex + 1, OnboardingFlow.steps.count))
    }

    @ViewBuilder private var stepContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                switch flow.step {
                case .welcome: WelcomeStep(flow: flow)
                case .associations: AssociationsStep(flow: flow)
                case .integration: IntegrationStep(flow: flow, settings: settings)
                case .preferences: PreferencesStep(flow: flow)
                case .done: DoneStep(flow: flow, settings: settings)
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var footer: some View {
        // Three columns like the Windows footer (1fr auto 1fr): equal-width sides keep the step
        // label in the true center whether or not "Back" is shown.
        HStack(spacing: 12) {
            HStack {
                if flow.step != .welcome {
                    Button(L10n.s("返回")) { flow.back() }.disabled(flow.isBusy)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(L10n.f("第 %d / %d 步", flow.stepIndex + 1, OnboardingFlow.steps.count))
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .fixedSize()
            footerButtons
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .controlSize(.large)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    @ViewBuilder private var footerButtons: some View {
        HStack(spacing: 8) {
            if flow.isBusy { ProgressView().controlSize(.small) }
            switch flow.step {
            case .welcome:
                Button(L10n.s("跳过全部")) { flow.finish(.skipped) }
                Button {
                    flow.startFromWelcome()
                } label: {
                    PZStableLabel(flow.resumeStep.map { $0 != .welcome && $0 != .done } == true ? L10n.s("继续设置") : L10n.s("开始设置"),
                                  variants: [L10n.s("继续设置"), L10n.s("开始设置")])
                }
                .keyboardShortcut(.defaultAction)
            case .associations:
                Button(L10n.s("稍后设置")) { flow.skipAssociations() }.disabled(flow.isBusy)
                Button { flow.applyAssociations() } label: {
                    PZStableLabel(flow.associationsPrimaryTitle, variants: [L10n.s("应用并继续"), L10n.s("继续")])
                }
                    .keyboardShortcut(.defaultAction)
                    .disabled(flow.isBusy)
            case .integration:
                Button(L10n.s("跳过")) { flow.skipIntegration() }.disabled(flow.isBusy)
                Button { flow.applyIntegration() } label: {
                    PZStableLabel(integrationPrimaryTitle, variants: [L10n.s("启用并继续"), L10n.s("继续")])
                }
                    .keyboardShortcut(.defaultAction)
                    .disabled(flow.isBusy || !settings.finderSyncStatusKnown)
            case .preferences:
                Button(L10n.s("跳过")) { flow.skipPreferences() }
                Button(L10n.s("保存并继续")) { flow.savePreferences() }.keyboardShortcut(.defaultAction)
            case .done:
                Button(L10n.s("返回修改")) { flow.go(.associations) }
                Button(L10n.s("开始使用")) { flow.finish(.completed) }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private var integrationPrimaryTitle: String {
        if settings.finderSyncEnabled { return L10n.s("继续") }
        if case .pending = flow.integrationOutcome { return L10n.s("继续") }
        return (flow.draft.enableFinderExtension ?? true) ? L10n.s("启用并继续") : L10n.s("继续")
    }
}

private struct StepTitle: View {
    let title: String
    let lead: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Text(lead).font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct WelcomeStep: View {
    @ObservedObject var flow: OnboardingFlow
    @State private var appeared = false

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
                .scaleEffect(appeared || PZMotion.reduceMotion ? 1 : 0.94)
                .opacity(appeared ? 1 : 0)
            Text(L10n.s("欢迎使用 ParcelZip")).font(.system(size: 22, weight: .semibold))
            Text(L10n.s("快速浏览、预览和解压各种压缩包。接下来用几步完成常用设置，每一步都可以跳过，之后也能在设置中修改。"))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
                .fixedSize(horizontal: false, vertical: true)
            if let resume = flow.resumeStep, resume != .welcome, resume != .done {
                Text(L10n.s("上次的设置还没有完成，可以从中断的位置继续。"))
                    .font(.system(size: 12))
                    .padding(8)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: PZRadius.medium))
            }
            VStack(alignment: .leading, spacing: 6) {
                bullet(L10n.s("选择用 ParcelZip 打开的压缩格式"))
                bullet(L10n.s("启用访达右键菜单"))
                bullet(L10n.s("选择外观和双击压缩包时的行为"))
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
        .onAppear {
            withAnimation(PZMotion.reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.3)) { appeared = true }
        }
    }

    private func bullet(_ text: String) -> some View {
        Label {
            Text(text).font(.system(size: 12.5)).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.accentColor)
        }
    }
}

private struct AssociationsStep: View {
    @ObservedObject var flow: OnboardingFlow

    var body: some View {
        StepTitle(title: L10n.s("让 ParcelZip 打开压缩文件"),
                  lead: L10n.s("选择希望默认用 ParcelZip 打开的格式。勾选只表示本次要设置的格式，点击「应用并继续」后才会生效。"))
        FileAssociationsPanel(model: flow.associations, layout: .compact)
        Text(L10n.s("同一类型的多个扩展名会一起更改；系统不接受时，可以在访达的「显示简介」中手动设置。"))
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct IntegrationStep: View {
    @ObservedObject var flow: OnboardingFlow
    @ObservedObject var settings: AppSettings

    var body: some View {
        StepTitle(title: L10n.s("在访达中快速压缩和解压"),
                  lead: L10n.s("在文件上点右键即可解压或压缩。勾选并点击「启用并继续」后才会启用，可随时在设置中关闭。"))
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    PZBadge(text: statusText, tint: settings.finderSyncEnabled ? .green : (settings.finderSyncStatusKnown ? .secondary : .orange))
                    if !settings.finderSyncStatusKnown { ProgressView().controlSize(.small) }
                }
                if settings.finderSyncEnabled {
                    Text(L10n.s("访达右键菜单已经启用，无需再次设置。")).font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    Toggle(isOn: Binding(
                        get: { flow.draft.enableFinderExtension ?? true },
                        set: { flow.draft.enableFinderExtension = $0 })) {
                        HStack(spacing: 6) {
                            Text(L10n.s("启用访达右键菜单")).font(.system(size: 13, weight: .semibold))
                            PZBadge(text: L10n.s("推荐"))
                        }
                    }
                    .toggleStyle(.checkbox)
                    .disabled(flow.isBusy)
                }
                Text(L10n.s("macOS 可能要求你在「系统设置 → 通用 → 登录项与扩展 → 访达扩展」中允许 ParcelZip。"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if case .pending = flow.integrationOutcome {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(flow.integrationError ?? L10n.s("访达扩展已注册，请在系统设置中确认已启用。"))
                            .font(.system(size: 11.5))
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button(L10n.s("打开系统设置…")) { settings.openFinderExtensionsSettings() }
                            Button(L10n.s("刷新状态")) { settings.refreshFinderSyncStatus() }
                        }
                        .controlSize(.small)
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: PZRadius.medium))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            menuPreview
        }
    }

    private var statusText: String {
        if !settings.finderSyncStatusKnown { return L10n.s("正在检查…") }
        return settings.finderSyncEnabled ? L10n.s("已启用") : L10n.s("未启用")
    }

    /// Mirrors the items FinderSync actually adds (see ParcelZipFinderSync/FinderSync.swift).
    private var menuPreview: some View {
        VStack(alignment: .leading, spacing: 1) {
            group(L10n.s("选中压缩包时"))
            item(L10n.s("用 ParcelZip 打开"), highlighted: true)
            item(L10n.s("智能解压到此处"))
            item(L10n.s("解压到同名文件夹"))
            Divider().padding(.vertical, 3)
            group(L10n.s("选中文件或文件夹时"))
            item(L10n.s("压缩为 .zip"))
            item(L10n.s("压缩为 .7z"))
            item(L10n.s("添加到压缩包…"))
        }
        .padding(5)
        .frame(width: 200)
        .pzFloatingSurface(RoundedRectangle(cornerRadius: PZRadius.medium, style: .continuous))
        .accessibilityHidden(true)
    }

    private func group(_ text: String) -> some View {
        Text(text).font(.system(size: 10)).foregroundStyle(.tertiary).padding(.horizontal, 7).padding(.top, 3)
    }

    private func item(_ text: String, highlighted: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 12))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(highlighted ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 4))
    }
}

private struct PreferencesStep: View {
    @ObservedObject var flow: OnboardingFlow

    var body: some View {
        StepTitle(title: L10n.s("使用偏好"),
                  lead: L10n.s("选择外观和双击压缩包时的行为，点击「保存并继续」后生效。"))
        Text(L10n.s("主题模式")).font(.system(size: 12, weight: .semibold))
        HStack(spacing: 10) {
            ForEach(AppThemeMode.allCases) { mode in
                themeCard(mode)
            }
        }
        Text(L10n.s("双击压缩包时")).font(.system(size: 12, weight: .semibold)).padding(.top, 4)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(DoubleClickArchiveAction.allCases) { action in
                doubleClickRow(action)
            }
        }
        Text(L10n.s("工具栏的「智能解压」和右键菜单中明确选择的解压位置不受此设置影响；同名文件的处理沿用「遇到同名文件或文件夹时」设置。"))
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func themeCard(_ mode: AppThemeMode) -> some View {
        let selected = (flow.draft.theme ?? "system") == mode.rawValue
        return Button {
            flow.previewTheme(mode.rawValue)
        } label: {
            VStack(spacing: 6) {
                ThemeThumbnail(mode: mode)
                Text(mode.displayName).font(.system(size: 12, weight: .semibold))
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .background(selected ? Color.accentColor.opacity(0.1) : Color.clear, in: RoundedRectangle(cornerRadius: PZRadius.large))
            .overlay(RoundedRectangle(cornerRadius: PZRadius.large).strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .animation(PZMotion.hover, value: selected)
    }

    private func doubleClickRow(_ action: DoubleClickArchiveAction) -> some View {
        let selected = (flow.draft.doubleClickArchiveAction ?? DoubleClickArchiveAction.openUI.rawValue) == action.rawValue
        let detail: String = switch action {
        case .openUI: L10n.s("先查看内容，再决定解压哪些文件（推荐）")
        case .smartExtract: L10n.s("自动解压到独立文件夹；压缩包里只有一个顶层文件夹时不会再多套一层")
        case .extractToFolder: L10n.s("总是解压到与压缩包同名的新文件夹")
        }
        return Button {
            flow.draft.doubleClickArchiveAction = action.rawValue
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(action.displayName).font(.system(size: 12.5, weight: .semibold))
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            .padding(9)
            .background(selected ? Color.accentColor.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: PZRadius.medium))
            .overlay(RoundedRectangle(cornerRadius: PZRadius.medium).strokeBorder(selected ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.1)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

private struct ThemeThumbnail: View {
    let mode: AppThemeMode

    var body: some View {
        let light = (bg: Color.white, bar: Color(white: 0.96), line: Color(white: 0.88))
        let dark = (bg: Color(white: 0.11), bar: Color(white: 0.15), line: Color(white: 0.24))
        ZStack {
            switch mode {
            case .light: pane(light)
            case .dark: pane(dark)
            case .system:
                HStack(spacing: 0) { pane(light); pane(dark) }
            }
        }
        .frame(height: 62)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15)))
    }

    private func pane(_ c: (bg: Color, bar: Color, line: Color)) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            c.bar.frame(height: 10)
            VStack(alignment: .leading, spacing: 4) {
                Capsule().fill(Color.accentColor.opacity(0.5)).frame(width: 40, height: 4)
                Capsule().fill(c.line).frame(width: 30, height: 4)
                Capsule().fill(c.line).frame(width: 22, height: 4)
            }
            .padding(.horizontal, 6)
            Spacer(minLength: 0)
        }
        .background(c.bg)
    }
}

private struct DoneStep: View {
    @ObservedObject var flow: OnboardingFlow
    @ObservedObject var settings: AppSettings
    @State private var drawn = false

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 50))
                .foregroundStyle(.green)
                .scaleEffect(drawn || PZMotion.reduceMotion ? 1 : 0.8)
                .opacity(drawn ? 1 : 0)
            Text(L10n.s("准备就绪")).font(.system(size: 20, weight: .semibold))
            Text(L10n.s("以下是系统中实际生效的结果。未完成的项目可以随时在设置中继续。"))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .onAppear {
            withAnimation(PZMotion.reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.3, bounce: 0.2)) { drawn = true }
        }
        // Coming back from System Settings: show the Finder extension state as it is now.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            settings.refreshFinderSyncStatus()
        }
        let groups = summaryGroups
        VStack(alignment: .leading, spacing: 8) {
            group(L10n.s("已完成"), groups.done, .green)
            group(L10n.s("待系统确认"), groups.pending, .orange)
            group(L10n.s("未启用 / 已跳过"), groups.skipped, .secondary)
            group(L10n.s("失败"), groups.failed, .red)
        }
    }

    @ViewBuilder
    private func group(_ title: String, _ lines: [String], _ tint: Color) -> some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(tint)
                ForEach(lines, id: \.self) { line in
                    Text("• " + line).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: PZRadius.medium).strokeBorder(Color.primary.opacity(0.1)))
        }
    }

    /// Built from a fresh Launch Services read-back, not from what was requested.
    private var summaryGroups: (done: [String], pending: [String], skipped: [String], failed: [String]) {
        var done: [String] = [], pending: [String] = [], skipped: [String] = [], failed: [String] = []
        let model = flow.associations
        let associatedNow = Set(model.items.filter { $0.state == .associated }.map(\.id))
        let names: ([String]) -> String = { ids in ids.sorted().map(model.label(for:)).joined(separator: " · ") }
        if let record = flow.associationOutcome {
            let confirmed = record.confirmed.filter(associatedNow.contains)
            let waiting = Set(record.pending + record.confirmed).subtracting(associatedNow)
            if !confirmed.isEmpty { done.append(L10n.f("默认用 ParcelZip 打开：%@", names(confirmed))) }
            if !waiting.isEmpty { pending.append(L10n.f("尚未成为默认：%@（可在访达「显示简介」中设置）", names(Array(waiting)))) }
            if !record.failed.isEmpty { failed.append(L10n.f("文件关联失败：%@", names(record.failed))) }
        } else {
            skipped.append(L10n.f("文件关联（当前已默认关联 %d / %d）", model.associatedCount, model.formats.count))
        }

        switch flow.integrationOutcome {
        case .enabled(let already)?:
            done.append(already ? L10n.s("访达右键菜单（之前已启用）") : L10n.s("已启用访达右键菜单"))
        case .pending?:
            if settings.finderSyncEnabled { done.append(L10n.s("已启用访达右键菜单")) }
            else { pending.append(L10n.s("访达右键菜单：等待在系统设置中允许")) }
        case .failed(let message)?:
            failed.append(L10n.f("访达右键菜单：%@", message))
        case .skipped?, nil:
            if settings.finderSyncEnabled { done.append(L10n.s("访达右键菜单（之前已启用）")) }
            else { skipped.append(L10n.s("访达右键菜单未启用")) }
        }

        switch flow.preferencesOutcome {
        case .saved?: done.append(L10n.s("已保存外观与双击行为"))
        default: skipped.append(L10n.s("使用偏好保持不变"))
        }
        return (done, pending, skipped, failed)
    }
}
