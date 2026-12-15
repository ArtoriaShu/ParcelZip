import SwiftUI

public struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @StateObject private var associations = FileAssociationModel()
    @State private var selectedTab: Int = 0
    @State private var cacheClearedFeedback: Bool = false
    @State private var cacheFeedbackTask: Task<Void, Never>?

    public init() {}

    public var body: some View {
        TabView(selection: $selectedTab) {
            finderMenuSettingsTab
                .tabItem {
                    Label(L10n.s("访达右键"), systemImage: "cursorarrow.click.2")
                }
                .tag(0)

            fileAssociationsTab
                .tabItem {
                    Label(L10n.s("文件关联"), systemImage: "doc.zipper")
                }
                .tag(2)

            generalSettingsTab
                .tabItem {
                    Label(L10n.s("常规与解压"), systemImage: "gearshape")
                }
                .tag(1)
        }
        .id(settings.appLanguage)
        .frame(width: 540, height: 620)
        .onAppear {
            settings.refreshFinderSyncStatus()
        }
        .onChange(of: settings.appLanguage) { _, _ in
            cacheClearedFeedback = false
        }
        .onChange(of: selectedTab) { _, tab in
            if tab == 2 { associations.refresh() }
        }
    }

    private var fileAssociationsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.s("管理压缩文件的默认打开方式"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                FileAssociationsPanel(model: associations, layout: .full)
            }
            .padding(20)
        }
        .onAppear {
            associations.refresh()
            if associations.selection.isEmpty {
                associations.selection = Set(associations.items.filter { $0.state == .associated }.map(\.id))
            }
            associations.startObservingActivation()
        }
        .onDisappear { associations.stopObservingActivation() }
    }

    private var finderMenuSettingsTab: some View {
        Form {
            Section(L10n.s("访达右键扩展状态")) {
                HStack(spacing: 10) {
                    Circle()
                        .fill(settings.finderSyncEnabled ? Color.green : Color.orange)
                        .frame(width: 10, height: 10)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(settings.finderSyncEnabled ? L10n.s("访达扩展已启用") : L10n.s("访达扩展未启用"))
                            .font(.system(size: 13, weight: .semibold))
                        Text(settings.finderSyncStatusMessage)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                HStack(spacing: 8) {
                    Button(L10n.s("启用访达扩展")) {
                        settings.enableFinderSyncExtension()
                    }
                    .buttonStyle(.borderedProminent)

                    Button(L10n.s("打开系统设置…")) {
                        settings.openFinderExtensionsSettings()
                    }

                    Button(L10n.s("刷新状态")) {
                        settings.refreshFinderSyncStatus()
                    }
                }
            }

            Section(L10n.s("右键菜单风格")) {
                Picker(L10n.s("显示模式"), selection: $settings.finderMenuStyle) {
                    ForEach(FinderMenuStyle.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.radioGroup)

                Toggle(L10n.s("在右键菜单中识别伪装成视频或图片的压缩包"), isOn: $settings.detectDisguisedInFinderMenu)
                    .help(L10n.s("检查 .mp4、.jpg、.png 等文件末尾的数据，发现隐藏的压缩包时在右键菜单中显示解压和浏览选项。"))
                Text(L10n.s("默认关闭，避免访达在「下载」「桌面」「文稿」中触发系统访问提示。关闭时仍可通过右键「ParcelZip → 用 ParcelZip 打开」或拖入窗口打开伪装压缩包。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var generalSettingsTab: some View {
        Form {
            Section(L10n.s("外观与语言")) {
                Picker(L10n.s("主题模式"), selection: $settings.appTheme) {
                    ForEach(AppThemeMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Picker(L10n.s("界面语言"), selection: $settings.appLanguage) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
            }

            Section(L10n.s("解压与浏览体验")) {
                Picker(L10n.s("双击压缩包时"), selection: $settings.doubleClickArchiveAction) {
                    ForEach(DoubleClickArchiveAction.allCases) { action in
                        Text(action.displayName).tag(action)
                    }
                }
                .help(L10n.s("控制从访达双击压缩包时的默认行为；右键菜单中的「浏览与预览」始终会打开软件界面。"))

                Picker(L10n.s("遇到同名文件或文件夹时"), selection: $settings.extractConflictPolicy) {
                    ForEach(ExtractConflictPolicy.allCases) { policy in
                        Text(policy.displayName).tag(policy)
                    }
                }
                Toggle(L10n.s("解压时自动跳过 __MACOSX 和 .DS_Store"), isOn: $settings.skipMacJunkOnExtract)
                Toggle(L10n.s("解压完成后自动在访达中定位结果"), isOn: $settings.revealInFinderAfterExtract)
                Toggle(L10n.s("打开压缩包时默认显示左侧目录树"), isOn: $settings.showSidebarByDefault)
                Toggle(L10n.s("打开压缩包时默认显示右侧快速预览面板"), isOn: $settings.showPreviewInspectorByDefault)
                Toggle(L10n.s("按空格键时使用全窗口预览（关闭则使用系统快速查看）"), isOn: $settings.useLightboxOnSpacebar)
                Picker(L10n.s("缩略图栏显示"), selection: $settings.filmstripContent) {
                    Text(L10n.s("仅图片")).tag(FilmstripContent.images)
                    Text(L10n.s("所有文件")).tag(FilmstripContent.allFiles)
                }
                .help(L10n.s("所有文件：图片、PDF、视频显示画面，文本和代码显示开头几行，每个缩略图都标出文件格式。"))

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L10n.s("默认右侧预览宽度"))
                        Spacer()
                        Text("\(Int((settings.defaultPreviewWidthFraction * 100).rounded()))%")
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $settings.defaultPreviewWidthFraction, in: AppSettings.previewFractionRange, step: 0.02)
                        .labelsHidden()
                        .accessibilityLabel(L10n.s("默认右侧预览宽度"))
                    HStack {
                        Text(L10n.s("列表更宽"))
                        Spacer()
                        Text(L10n.s("预览更宽"))
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 2)
            }

            Section("ParcelZip") { ReleaseCheckView() }

            Section(L10n.s("首次启动引导")) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.s("重新运行首次启动引导"))
                            .font(.system(size: 13))
                        Text(L10n.s("重新查看文件关联、右键菜单和使用偏好。只读取当前状态，确认前不会更改任何设置。"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L10n.s("开始")) {
                        OnboardingWindowController.shared.show(rerun: true)
                    }
                }
            }

            Section(L10n.s("预览与嵌套临时缓存")) {
                HStack {
                    Text(L10n.s("一次性清理包内看图缓存与嵌套压缩包临时解压目录"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        PreviewCacheManager.shared.clearCache()
                        FilmstripThumbnailCache.shared.clear()
                        PreviewDisplayImageCache.shared.clear()
                        NestedWorkspaceManager.shared.clearInactiveScratchDirectories()
                        cacheClearedFeedback = true
                        cacheFeedbackTask?.cancel()
                        cacheFeedbackTask = Task {
                            try? await Task.sleep(for: .seconds(2.5))
                            guard !Task.isCancelled else { return }
                            cacheClearedFeedback = false
                        }
                    } label: {
                        PZStableLabel(cacheClearedFeedback ? L10n.s("已全部清理") : L10n.s("立即清理"),
                                      variants: [L10n.s("已全部清理"), L10n.s("立即清理")])
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onDisappear {
            cacheFeedbackTask?.cancel()
            cacheFeedbackTask = nil
        }
    }
}

struct StableRelease: Decodable, Sendable {
    let tag_name: String
    let draft: Bool
    let prerelease: Bool
    struct Asset: Decodable, Sendable { let name: String }
    let assets: [Asset]

    struct Match {
        let newer: Bool
        let notes: URL
        let package: URL?
    }

    func match(current: String) throws -> Match {
        let version = String(tag_name.dropFirst())
        guard !draft, !prerelease, tag_name.first == "v",
              let latest = Self.components(version),
              latest.map(String.init).joined(separator: ".") == version,
              let installed = Self.components(current) else { throw URLError(.badServerResponse) }
        let newer = installed.lexicographicallyPrecedes(latest)
        let root = "https://github.com/ArtoriaShu/ParcelZip/releases/"
        let file = "ParcelZip-" + version + "-arm64.dmg"
        guard let notes = URL(string: root + "tag/" + tag_name) else { throw URLError(.badURL) }
        let package = newer && assets.contains(where: { $0.name == file })
            ? URL(string: root + "download/" + tag_name + "/" + file) : nil
        return Match(newer: newer, notes: notes, package: package)
    }

    static func components(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        let values = parts.compactMap { Int($0) }
        return values.count == 3 ? values : nil
    }
}

private struct ReleaseCheckView: View {
    @State private var checking = false
    @State private var status = ""
    @State private var notes: URL?
    @State private var package: URL?
    private let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("v" + current)
                Spacer()
                if checking { ProgressView().controlSize(.small) }
                Button(L10n.s("检查更新")) { Task { await check() } }.disabled(checking)
            }
            if !status.isEmpty { Text(status).font(.callout) }
            if let notes { Link(L10n.s("发布说明"), destination: notes) }
            if let package { Link("macOS · DMG", destination: package) }
        }
    }

    private func check() async {
        checking = true
        defer { checking = false }
        notes = nil
        package = nil
        status = ""
        do {
            var request = URLRequest(url: URL(string: "https://api.github.com/repos/ArtoriaShu/ParcelZip/releases/latest")!)
            request.timeoutInterval = 12
            request.setValue("ParcelZip", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let release = try JSONDecoder().decode(StableRelease.self, from: data)
            let match = try release.match(current: current)
            status = (match.newer ? L10n.s("发现新版本") : L10n.s("已是最新版本")) + " · " + release.tag_name
            if match.newer && match.package == nil { status += "\n" + L10n.s("此版本暂无适用于本机的下载") }
            notes = match.notes
            package = match.package
        } catch { status = L10n.s("检查更新失败，请稍后重试") }
    }
}
