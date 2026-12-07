import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let mainWindows = NSHashTable<NSWindow>.weakObjects()
    private var sceneOpener: ((WindowLaunchPayload) -> Void)?
    private var finishedLaunching = false
    private var needsMainWindow = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(receiveFinderCommand(_:)),
            name: SharedConstants.distributedNotificationName, object: nil)
        AppCoordinator.shared.showMainWindow = { [weak self] in self?.presentMainWindow() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task.detached(priority: .utility) {
            NestedWorkspaceManager.shared.sweepAbandonedWorkspacesOnLaunch()
        }
        // Allow the default scene to register its welcome window before routing cold-launch requests.
        DispatchQueue.main.async {
            self.finishedLaunching = true
            self.connectWindowRouting()
        }
        if !FileManager.default.fileExists(atPath: SharedConstants.sharedPrefsFileURL.path) {
            SharedFinderPreferences.load().save()
        }
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: "didAttemptFinderExtensionActivation") {
            defaults.set(true, forKey: "didAttemptFinderExtensionActivation")
            AppSettings.shared.enableFinderSyncExtension()
        } else {
            AppSettings.shared.refreshFinderSyncStatus()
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
            presentMainWindow()
        }
    }

    func registerMainWindow(_ window: NSWindow) { mainWindows.add(window) }

    var hasFocusedMainWindow: Bool {
        guard let key = NSApp.keyWindow else { return false }
        return mainWindows.contains(key)
    }

    private func presentMainWindow() {
        if let window = NSApp.orderedWindows.first(where: { mainWindows.contains($0) && ($0.isVisible || $0.isMiniaturized) }) {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        } else if finishedLaunching, let sceneOpener {
            sceneOpener(WindowLaunchPayload())
        } else {
            needsMainWindow = true
        }
    }

    @objc private func receiveFinderCommand(_ notification: Notification) {
        guard let json = notification.object as? String,
              let payload = FinderCommandPayload.fromJSONString(json) else { return }
        AppCoordinator.shared.handleFinderCommand(payload)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        var files: [URL] = []
        for url in urls {
            if url.isFileURL { files.append(url) }
            else if let payload = FinderCommandPayload.fromURL(url) {
                AppCoordinator.shared.handleFinderCommand(payload)
            }
        }
        if !files.isEmpty { AppCoordinator.shared.handleOpenFiles(files) }
    }
}
