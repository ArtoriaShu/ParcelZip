import AppKit
import SwiftUI

/// Lightweight native macOS floating HUD panel (similar to Archive Utility / Keka)
/// used for double-click direct extraction and background Finder tasks so we never
/// pop up the giant 1280×740 main workspace window just to show a progress bar or password box.
@MainActor
public final class CompactExtractHUDController: NSObject, NSWindowDelegate {
    public static let shared = CompactExtractHUDController()

    private var panel: NSPanel?
    private var hostingView: NSHostingView<CompactExtractHUDRootView>?
    private var hasPositionedOnce = false
    /// Bumped on every show/hide so a fade-out that finishes after a newer
    /// show() never orders the panel out from under it.
    private var visibilityGeneration = 0

    private var isFadingOut = false

    /// False as soon as hide() starts, even while the fade-out is still on
    /// screen, so callers that re-show on a fresh task never see a stale panel.
    public var isVisible: Bool { panel?.isVisible == true && !isFadingOut }

    public func show(needsFocus: Bool) {
        let p = ensurePanel()
        visibilityGeneration += 1
        isFadingOut = false
        let wasVisible = p.isVisible && p.alphaValue > 0.99
        updatePanelSizeForCurrentMode(animated: wasVisible)
        if !hasPositionedOnce {
            p.center()
            hasPositionedOnce = true
        }
        if !wasVisible && !PZMotion.reduceMotion {
            p.alphaValue = p.isVisible ? p.alphaValue : 0
        }
        if needsFocus {
            p.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            p.orderFront(nil)
        }
        if p.alphaValue < 1 {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)
                p.animator().alphaValue = 1
            }
        }
    }

    public func updateSizeIfVisible() {
        guard panel?.isVisible == true else { return }
        updatePanelSizeForCurrentMode(animated: true)
    }

    public func hide() {
        guard let p = panel, p.isVisible, !isFadingOut else { return }
        visibilityGeneration += 1
        let generation = visibilityGeneration
        guard !PZMotion.reduceMotion else {
            p.orderOut(nil)
            return
        }
        isFadingOut = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0, 0.8, 0.15)
            p.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.visibilityGeneration == generation else { return }
                self.isFadingOut = false
                self.panel?.orderOut(nil)
                self.panel?.alphaValue = 1
            }
        })
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }

        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 118),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.titlebarAppearsTransparent = true
        p.titleVisibility = .hidden
        p.isMovableByWindowBackground = true
        p.backgroundColor = .textBackgroundColor
        p.isOpaque = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true
        p.delegate = self

        let root = CompactExtractHUDRootView(coordinator: AppCoordinator.shared)
        let host = NSHostingView(rootView: root)
        p.contentView = host
        self.hostingView = host
        self.panel = p
        return p
    }

    private func updatePanelSizeForCurrentMode(animated: Bool = false) {
        guard let panel else { return }
        let coord = AppCoordinator.shared
        let targetSize: NSSize
        if coord.batchResults != nil {
            targetSize = NSSize(width: 480, height: 350)
        } else if coord.batchPasswordPromptState != nil {
            targetSize = NSSize(width: 420, height: 224)
        } else if coord.alertMessage != nil {
            targetSize = NSSize(width: 420, height: 176)
        } else {
            targetSize = NSSize(width: 420, height: 120)
        }
        var frame = panel.frame
        if abs(frame.width - targetSize.width) > 1 || abs(frame.height - targetSize.height) > 1 {
            let centerX = frame.midX
            let topY = frame.maxY
            frame.size = targetSize
            frame.origin.x = centerX - targetSize.width / 2
            frame.origin.y = topY - targetSize.height
            if animated && !PZMotion.reduceMotion {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.22
                    ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)
                    panel.animator().setFrame(frame, display: true)
                }
            } else {
                panel.setFrame(frame, display: true, animate: false)
            }
        }
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        let coord = AppCoordinator.shared
        if coord.batchPasswordPromptState != nil {
            coord.cancelBatchPassword()
        } else if coord.activeBackgroundTask != nil {
            coord.cancelActiveBackgroundTask()
        } else if coord.batchResults != nil {
            coord.dismissBatchResults()
        } else if coord.alertMessage != nil {
            coord.alertMessage = nil
            coord.alertTitle = nil
            coord.dismissCompactHUDIfIdle()
        }
        hide()
        return false
    }
}

private struct CompactExtractHUDRootView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let _ = settings.appLanguage
        Group {
            if let results = coordinator.batchResults {
                CompactBatchResultsBody(
                    title: coordinator.batchResultsTitle ?? L10n.s("解压结果"),
                    items: results,
                    onRetry: { coordinator.retryBatchItem($0) },
                    onDismiss: { coordinator.dismissBatchResults() }
                )
            } else if let pw = coordinator.batchPasswordPromptState {
                CompactPasswordPromptBody(state: pw, coordinator: coordinator)
            } else if let errMsg = coordinator.alertMessage {
                CompactAlertBody(
                    title: coordinator.alertTitle ?? L10n.s("操作失败"),
                    message: errMsg,
                    onDismiss: {
                        coordinator.alertMessage = nil
                        coordinator.alertTitle = nil
                        coordinator.dismissCompactHUDIfIdle()
                    }
                )
            } else if let progress = coordinator.activeBackgroundTask {
                CompactProgressBody(progress: progress) {
                    coordinator.cancelActiveBackgroundTask()
                }
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .onChange(of: coordinator.batchResults != nil) { _, _ in
            CompactExtractHUDController.shared.updateSizeIfVisible()
        }
        .onChange(of: coordinator.batchPasswordPromptState?.id) { _, _ in
            CompactExtractHUDController.shared.updateSizeIfVisible()
        }
        .onChange(of: coordinator.alertMessage != nil) { _, _ in
            CompactExtractHUDController.shared.updateSizeIfVisible()
        }
    }
}

private struct CompactProgressBody: View {
    let progress: ArchiveTaskProgress
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(progress.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if progress.fractionCompleted >= 0 {
                        Text("\(Int((min(max(progress.fractionCompleted, 0), 1) * 100).rounded()))%")
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                if progress.fractionCompleted >= 0 {
                    ProgressView(value: min(max(progress.fractionCompleted, 0), 1))
                        .progressViewStyle(.linear)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }

                HStack(spacing: 8) {
                    Text(progress.currentItem)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if let speed = progress.bytesPerSecond, speed.isFinite, speed > 0 {
                        let bytesPerSecond = speed >= Double(UInt64.max) ? UInt64.max : UInt64(speed)
                        Text("\(formatByteCount(bytesPerSecond))/s")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    Button(L10n.s("取消")) {
                        onCancel()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 24)
        .padding(.bottom, 14)
    }
}

private struct CompactPasswordPromptBody: View {
    let state: BatchPasswordPromptState
    @ObservedObject var coordinator: AppCoordinator

    @State private var password: String = ""
    @State private var rememberForSession: Bool = false
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.orange.opacity(0.14))
                        .frame(width: 34, height: 34)
                    Image(systemName: "lock.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.orange)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.isRetry ? L10n.s("密码错误，请重试") : L10n.s("输入加密压缩包密码"))
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(
                        state.remainingCount > 1
                            ? L10n.f("正在处理「%@」（本批还剩 %d 个）", state.archiveURL.lastPathComponent, state.remainingCount)
                            : L10n.f("正在处理「%@」", state.archiveURL.lastPathComponent)
                    )
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                }
            }

            SecureField(L10n.s("请输入密码"), text: $password)
                .textFieldStyle(.roundedBorder)
                .focused($isFieldFocused)
                .onSubmit {
                    guard !password.isEmpty else { return }
                    coordinator.submitBatchPassword(password, rememberForSession: rememberForSession)
                }

            if state.remainingCount > 1 {
                Toggle(L10n.s("本次批量任务会话内复用此密码（不持久化保存）"), isOn: $rememberForSession)
                    .font(.system(size: 11.5))
            }

            HStack(spacing: 8) {
                if state.remainingCount > 1 {
                    Button(L10n.s("跳过此包")) {
                        coordinator.skipCurrentBatchArchive()
                    }
                    .controlSize(.regular)
                }
                Spacer()
                Button(L10n.s("取消")) {
                    coordinator.cancelBatchPassword()
                }
                .keyboardShortcut(.cancelAction)

                Button(L10n.s("确定")) {
                    coordinator.submitBatchPassword(password, rememberForSession: rememberForSession)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(password.isEmpty)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 26)
        .padding(.bottom, 16)
        .onAppear {
            password = ""
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                isFieldFocused = true
            }
        }
        .onChange(of: state.id) { _, _ in
            password = ""
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                isFieldFocused = true
            }
        }
    }
}

private struct CompactAlertBody: View {
    let title: String
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.orange)
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
            }
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(4)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Spacer()
                Button(L10n.s("好")) {
                    onDismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 26)
        .padding(.bottom, 16)
    }
}

private struct CompactBatchResultsBody: View {
    let title: String
    let items: [BatchItemResult]
    let onRetry: (BatchItemResult) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(items) { item in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: item.succeeded ? "checkmark.circle.fill" : (item.skipped ? "minus.circle.fill" : "xmark.circle.fill"))
                                .foregroundStyle(item.succeeded ? .green : (item.skipped ? .secondary : .red))
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.archiveURL.lastPathComponent)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(item.errorMessage ?? item.summary)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 4)
                            if let out = item.outputURL {
                                Button(L10n.s("在访达中显示")) {
                                    NSWorkspace.shared.activateFileViewerSelecting([out])
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            } else if !item.succeeded {
                                Button(L10n.s("重试")) {
                                    onRetry(item)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                        .padding(8)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
            .frame(maxHeight: .infinity)

            HStack {
                Spacer()
                Button(L10n.s("完成")) {
                    onDismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 26)
        .padding(.bottom, 14)
    }
}
