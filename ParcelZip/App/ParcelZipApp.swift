import SwiftUI

@main
struct ParcelZipApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        let _ = appDelegate.openMainScene = { openWindow(id: "parcelzip-main") }
        WindowGroup("ParcelZip", id: "parcelzip-main") {
            MainWindowView()
                .environmentObject(AppCoordinator.shared)
                .environmentObject(AppSettings.shared)
                .frame(minWidth: 900, minHeight: 580)
                .background(WindowReference(delegate: appDelegate))
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1120, height: 700)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开压缩包…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = false
                    panel.allowsMultipleSelection = false
                    panel.begin { result in
                        if result == .OK, let url = panel.url {
                            appDelegate.presentMainWindow()
                            AppCoordinator.shared.pendingOpenURL = url
                        }
                    }
                }.keyboardShortcut("o")
                Button("新建压缩包…") {
                    let panel = NSOpenPanel()
                    panel.prompt = "选择要压缩的项目"
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = true
                    panel.begin { result in
                        if result == .OK {
                            appDelegate.presentMainWindow()
                            AppCoordinator.shared.pendingCreateArchiveSources = panel.urls
                        }
                    }
                }.keyboardShortcut("n")
            }
        }
        Settings {
            SettingsView().environmentObject(AppSettings.shared)
        }
    }
}

private struct WindowReference: NSViewRepresentable {
    let delegate: AppDelegate
    final class ReferenceView: NSView {
        weak var appDelegate: AppDelegate?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { appDelegate?.mainWindow = window }
        }
    }
    func makeNSView(context: Context) -> ReferenceView {
        let view = ReferenceView()
        view.appDelegate = delegate
        return view
    }
    func updateNSView(_ nsView: ReferenceView, context: Context) {}
}
