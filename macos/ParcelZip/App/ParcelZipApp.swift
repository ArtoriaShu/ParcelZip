import SwiftUI

@main
struct ParcelZipApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.openWindow) private var openWindow
    @AppStorage("recordRecent") private var recordRecent = true
    @AppStorage("showRecentOnWelcome") private var showRecentOnWelcome = true
    @AppStorage("recentArchives") private var recentData = Data()
    private var recentPaths: [String] { (try? JSONDecoder().decode([String].self, from: recentData)) ?? [] }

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
                // AppDelegate routes incoming URLs. Let an existing scene receive the
                // event so SwiftUI doesn't also create an empty window for it.
                .handlesExternalEvents(preferring: [], allowing: ["*"])
        } defaultValue: {
            WindowLaunchPayload()
        }
        .windowStyle(.hiddenTitleBar)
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
                Divider()
                Menu(L10n.s("最近打开")) {
                    Toggle(L10n.s("记录最近打开"), isOn: Binding(
                        get: { recordRecent },
                        set: { enabled in
                            recordRecent = enabled
                            if !enabled {
                                recentData = Data()
                                UserDefaults.standard.removeObject(forKey: "recentArchiveTimes")
                            }
                        }
                    ))
                    if recordRecent {
                        Toggle(L10n.s("在欢迎页显示最近打开"), isOn: $showRecentOnWelcome)
                        if !recentPaths.isEmpty {
                            Divider()
                            ForEach(recentPaths, id: \.self) { path in
                                Button(URL(fileURLWithPath: path).lastPathComponent) {
                                    AppCoordinator.shared.openArchiveInNewWindow(URL(fileURLWithPath: path))
                                }
                            }
                        }
                        Divider()
                        Button(L10n.s("清空记录")) {
                            recentData = Data()
                            UserDefaults.standard.removeObject(forKey: "recentArchiveTimes")
                        }
                            .disabled(recentPaths.isEmpty)
                    }
                }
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
