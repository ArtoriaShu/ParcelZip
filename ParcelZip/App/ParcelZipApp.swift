import SwiftUI

@main
struct ParcelZipApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        let _ = settings.appLanguage
        let open = openWindow
        let _ = appDelegate.installSceneOpener { payload in open(id: "parcelzip-main", value: payload) }
        WindowGroup("ParcelZip", id: "parcelzip-main", for: WindowLaunchPayload.self) { $payload in
            MainWindowView(launchPayload: payload)
                .environmentObject(AppCoordinator.shared)
                .environmentObject(AppSettings.shared)
                .frame(minWidth: 900, minHeight: 580)
                .background(WindowReference(delegate: appDelegate))
        } defaultValue: {
            WindowLaunchPayload()
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1280, height: 740)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(L10n.s("打开压缩包…")) {
                    if appDelegate.hasFocusedMainWindow {
                        NotificationCenter.default.post(name: .parcelZipOpenInFocusedWindow, object: nil)
                    } else {
                        openArchivePanel()
                    }
                }.keyboardShortcut("o")
                Button(L10n.s("在新窗口中打开…")) { openArchivePanel() }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Button(L10n.s("新建压缩包…")) {
                    if appDelegate.hasFocusedMainWindow {
                        NotificationCenter.default.post(name: .parcelZipCreateInFocusedWindow, object: nil)
                    } else {
                        let panel = NSOpenPanel()
                        panel.prompt = L10n.s("选择要压缩的项目")
                        panel.canChooseDirectories = true
                        panel.allowsMultipleSelection = true
                        panel.begin { result in
                            if result == .OK { AppCoordinator.shared.openCreateSheetInNewWindow(panel.urls) }
                        }
                    }
                }.keyboardShortcut("n")
            }
            CommandGroup(after: .textEditing) {
                Button(L10n.s("查找文件名")) {
                    NotificationCenter.default.post(name: .parcelZipFocusSearch, object: nil)
                }.keyboardShortcut("f")
                Button(L10n.s("返回上级 / 上一层")) {
                    NotificationCenter.default.post(name: .parcelZipNavigateUp, object: nil)
                }.keyboardShortcut(.upArrow, modifiers: .command)
            }
        }
        Settings {
            SettingsView().environmentObject(AppSettings.shared)
        }
    }

    private func openArchivePanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { result in
            if result == .OK, let url = panel.url { AppCoordinator.shared.openArchiveInNewWindow(url) }
        }
    }
}

private struct WindowReference: NSViewRepresentable {
    let delegate: AppDelegate
    final class ReferenceView: NSView {
        weak var appDelegate: AppDelegate?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { appDelegate?.registerMainWindow(window) }
        }
    }
    func makeNSView(context: Context) -> ReferenceView {
        let view = ReferenceView()
        view.appDelegate = delegate
        return view
    }
    func updateNSView(_ nsView: ReferenceView, context: Context) {}
}
