import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let mainWindows = NSHashTable<NSWindow>.weakObjects()
    private weak var hiddenLaunchWindow: NSWindow?
    private var sceneOpener: ((WindowLaunchPayload) -> Void)?
    private var finishedLaunching = false
    private var needsMainWindow = false
    private let launchedAt = Date()
    private var suppressEmptyLaunchWindow = false
    private var userRequestedMainWindow = false
    /// Set when this launch carries a file, Finder command or URL to serve; onboarding then waits for a normal launch.
    private var launchCarriedRequest = false
    /// Until the onboarding decision is made, any incoming file/command marks this launch as carrying a request.
    private var onboardingDecided = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(receiveFinderCommand(_:)),
            name: SharedConstants.distributedNotificationName, object: nil)
        AppCoordinator.shared.showMainWindow = { [weak self] in self?.presentMainWindow(userInitiated: false) }
        AppCoordinator.shared.prepareMainWindowForWorkspace = { [weak self] in self?.prepareMainWindowForWorkspace() }
        AppCoordinator.shared.enterHeadlessDirectExtractIfEligible = { [weak self] in
            self?.enterHeadlessDirectExtractIfEligible() ?? false
        }
        AppCoordinator.shared.finishHeadlessDirectExtract = { [weak self] in
            self?.finishHeadlessDirectExtract()
        }
        AppCoordinator.shared.onMarkUserInteractive = { [weak self] in
            self?.userRequestedMainWindow = true
            self?.suppressEmptyLaunchWindow = false
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = FinderCommandAuthenticator.ensureSecretExists()
        Task.detached(priority: .utility) {
            NestedWorkspaceManager.shared.sweepAbandonedWorkspacesOnLaunch()
        }
        // Allow the default scene and any cold-launch Finder open-file event to settle before showing the empty welcome window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            self.finishedLaunching = true
            self.connectWindowRouting()
            if !self.suppressEmptyLaunchWindow, let hidden = self.hiddenLaunchWindow, NSApp.windows.contains(hidden) {
                self.hiddenLaunchWindow = nil
                hidden.makeKeyAndOrderFront(nil)
            }
        }
        if !FileManager.default.fileExists(atPath: SharedConstants.sharedPrefsFileURL.path) {
            SharedFinderPreferences.load().save()
        }
        // The Finder extension is only enabled after the user agrees (onboarding step 3 or Settings);
        // installs that already went through the old automatic activation keep their state.
        UserDefaults.standard.set(true, forKey: "didAttemptFinderExtensionActivation")
        AppSettings.shared.refreshFinderSyncStatus()
        scheduleOnboardingIfNeeded()
    }

    /// Shows the first-run onboarding on a normal launch only, after any cold-launch open-file event had time to arrive.
    private func scheduleOnboardingIfNeeded() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            MainActor.assumeIsolated {
                self.onboardingDecided = true
                let status = AppSettings.shared.onboardingStatus
                let carriedRequest = self.launchCarriedRequest || self.suppressEmptyLaunchWindow
                guard OnboardingPolicy.shouldAutoShow(status, launchedWithRequest: carriedRequest) else { return }
                OnboardingWindowController.shared.show(rerun: false)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        DistributedNotificationCenter.default().removeObserver(self)
        NestedWorkspaceManager.shared.releaseAllScratchDirectories()
    }

    func installSceneOpener(_ opener: @escaping (WindowLaunchPayload) -> Void) {
        sceneOpener = opener
        connectWindowRouting()
    }

    private func connectWindowRouting() {
        guard finishedLaunching, sceneOpener != nil, AppCoordinator.shared.openWindowWithPayload == nil else { return }
        AppCoordinator.shared.openWindowWithPayload = { [weak self] payload in self?.sceneOpener?(payload) }
        if needsMainWindow {
            needsMainWindow = false
            presentMainWindow(userInitiated: false)
        }
    }

    func registerMainWindow(_ window: NSWindow) {
        mainWindows.add(window)
        let shouldDeferColdEmptyWindow = !finishedLaunching && !userRequestedMainWindow
            && AppSettings.shared.doubleClickArchiveAction != .openUI
        if (suppressEmptyLaunchWindow || shouldDeferColdEmptyWindow) && !userRequestedMainWindow && hiddenLaunchWindow == nil {
            hiddenLaunchWindow = window
            window.orderOut(nil)
        }
    }

    var hasFocusedMainWindow: Bool {
        guard let key = NSApp.keyWindow else { return false }
        return mainWindows.contains(key)
    }

    private func enterHeadlessDirectExtractIfEligible() -> Bool {
        guard !userRequestedMainWindow else { return false }
        let isColdLaunchWindow = !finishedLaunching || Date().timeIntervalSince(launchedAt) < 3.0
        guard isColdLaunchWindow else { return false }
        let existingWindows = mainWindows.allObjects
        let hasOnlyEmptyOrNoWindow = existingWindows.isEmpty || AppCoordinator.shared.hasClaimableEmptyWindow
        guard hasOnlyEmptyOrNoWindow else { return false }

        suppressEmptyLaunchWindow = true
        for window in existingWindows where window.isVisible {
            if hiddenLaunchWindow == nil { hiddenLaunchWindow = window }
            window.orderOut(nil)
        }
        return true
    }

    private func prepareMainWindowForWorkspace() {
        userRequestedMainWindow = true
        suppressEmptyLaunchWindow = false
        if let hidden = hiddenLaunchWindow, NSApp.windows.contains(hidden) {
            hiddenLaunchWindow = nil
            hidden.makeKeyAndOrderFront(nil)
        }
    }

    private func finishHeadlessDirectExtract() {
        guard !userRequestedMainWindow else { return }
        let hasEmptyOnly = AppCoordinator.shared.hasClaimableEmptyWindow || mainWindows.allObjects.isEmpty
        guard hasEmptyOnly else { return }
        NSApp.terminate(nil)
    }

    private func presentMainWindow(userInitiated: Bool) {
        if userInitiated { userRequestedMainWindow = true }
        suppressEmptyLaunchWindow = false
        if let window = NSApp.orderedWindows.first(where: { mainWindows.contains($0) && ($0.isVisible || $0.isMiniaturized) }) {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        } else if let hidden = hiddenLaunchWindow, NSApp.windows.contains(hidden) {
            hiddenLaunchWindow = nil
            hidden.makeKeyAndOrderFront(nil)
        } else if finishedLaunching, let sceneOpener {
            sceneOpener(WindowLaunchPayload())
        } else {
            needsMainWindow = true
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        userRequestedMainWindow = true
        if !flag {
            presentMainWindow(userInitiated: true)
            return false
        }
        return true
    }

    @objc private func receiveFinderCommand(_ notification: Notification) {
        if !onboardingDecided { launchCarriedRequest = true }
        guard let json = notification.object as? String,
              let payload = FinderCommandPayload.fromJSONString(json) else { return }
        AppCoordinator.shared.handleFinderCommand(payload)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if !onboardingDecided { launchCarriedRequest = true }
        var files: [URL] = []
        for url in urls {
            if url.isFileURL { files.append(url) }
            else if let payload = FinderCommandPayload.fromURL(url) {
                AppCoordinator.shared.handleFinderCommand(payload)
            }
        }
        if !files.isEmpty {
            if AppSettings.shared.doubleClickArchiveAction != .openUI,
               files.allSatisfy({ SharedConstants.isKnownArchiveURL($0) }) {
                _ = enterHeadlessDirectExtractIfEligible()
            }
            AppCoordinator.shared.handleOpenFiles(files)
        }
    }
}
