import SwiftUI

public struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var selectedTab: Int = 0
    @State private var defaultHandlerFeedback: String?
    @State private var cacheClearedFeedback: Bool = false

    public init() {}

    public var body: some View {
        TabView(selection: $selectedTab) {
            finderMenuSettingsTab
                .tabItem {
                    Label(L10n.s("访达右键"), systemImage: "cursorarrow.click.2")
                }
                .tag(0)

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
            defaultHandlerFeedback = nil
            cacheClearedFeedback = false
        }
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
                    Button(L10n.s("一键启用访达扩展")) {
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

                Toggle(L10n.s("右键时毫秒级预检视频种 / 图种伪装压缩包"), isOn: $settings.detectDisguisedInFinderMenu)
                    .help(L10n.s("对 .mp4 / .jpg / .png 等非压缩包后缀的文件读取尾字节（< 0.5 ms），命中隐藏压缩包时直接展示解压与浏览菜单。"))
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
                Toggle(L10n.s("按空格键时使用全窗灯箱（关闭则使用系统快速查看）"), isOn: $settings.useLightboxOnSpacebar)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L10n.s("默认右侧预览宽度"))
                        Spacer()
                        Text("\(Int((settings.defaultPreviewWidthFraction * 100).rounded()))%")
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $settings.defaultPreviewWidthFraction, in: 0.20...0.72, step: 0.02)
                        .labelsHidden()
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

            Section(L10n.s("默认打开方式与临时缓存")) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.s("关联常见压缩格式"))
                            .font(.system(size: 13))
                        Text(L10n.s("将 .zip / .7z / .rar / .tar / .gz / .bz2 / .xz 的默认打开方式设为 ParcelZip"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L10n.s("设为默认应用")) {
                        defaultHandlerFeedback = settings.registerAsDefaultArchiveHandler()
                    }
                }
                if let fb = defaultHandlerFeedback {
                    Text(fb)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.green)
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.s("预览与嵌套临时缓存"))
                            .font(.system(size: 13))
                        Text(L10n.s("一次性清理包内看图缓存与嵌套压缩包临时解压目录"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(cacheClearedFeedback ? L10n.s("已全部清理") : L10n.s("立即清理")) {
                        PreviewCacheManager.shared.clearCache()
                        FilmstripThumbnailCache.shared.clear()
                        PreviewDisplayImageCache.shared.clear()
                        NestedWorkspaceManager.shared.clearInactiveScratchDirectories()
                        cacheClearedFeedback = true
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
