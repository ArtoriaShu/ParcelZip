import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var mainWindow: NSWindow?
    var openMainScene: (() -> Void)?

    func applicationWillFinishLaunching(_ notification: Notification) {
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(receiveFinderCommand(_:)),
            name: SharedConstants.distributedNotificationName, object: nil)
        AppCoordinator.shared.showMainWindow = { [weak self] in self?.presentMainWindow() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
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
    }

    func presentMainWindow() {
        if let mainWindow, mainWindow.isVisible || mainWindow.isMiniaturized {
            mainWindow.deminiaturize(nil)
            mainWindow.makeKeyAndOrderFront(nil)
        } else {
            openMainScene?()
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
