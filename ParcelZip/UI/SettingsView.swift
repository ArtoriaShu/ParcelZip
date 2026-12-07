import SwiftUI

public struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var defaultHandlerFeedback: String?
    @State private var cacheClearedFeedback: Bool = false

    public init() {}

    public var body: some View {
        TabView {
            finderMenuSettingsTab
                .tabItem {
                    Label("访达右键", systemImage: "cursorarrow.click.2")
                }

            generalSettingsTab
                .tabItem {
                    Label("常规与解压", systemImage: "gearshape")
                }
        }
        .frame(width: 540, height: 430)
        .onAppear {
            settings.refreshFinderSyncStatus()
        }
    }

    private var finderMenuSettingsTab: some View {
        Form {
            Section("访达右键扩展状态") {
                HStack(spacing: 10) {
                    Circle()
                        .fill(settings.finderSyncEnabled ? Color.green : Color.orange)
                        .frame(width: 10, height: 10)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(settings.finderSyncEnabled ? "访达扩展已启用" : "访达扩展未启用")
                            .font(.system(size: 13, weight: .semibold))
                        Text(settings.finderSyncStatusMessage)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                HStack(spacing: 8) {
                    Button("一键启用访达扩展") {
                        settings.enableFinderSyncExtension()
                    }
                    .buttonStyle(.borderedProminent)

                    Button("打开系统设置…") {
                        settings.openFinderExtensionsSettings()
                    }

                    Button("刷新状态") {
                        settings.refreshFinderSyncStatus()
                    }
                }
            }

            Section("右键菜单风格") {
                Picker("显示模式", selection: $settings.finderMenuStyle) {
                    ForEach(FinderMenuStyle.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.radioGroup)

                Toggle("右键时毫秒级预检视频种 / 图种伪装压缩包", isOn: $settings.detectDisguisedInFinderMenu)
                    .help("对 .mp4 / .jpg / .png 等非压缩包后缀的文件读取尾字节（< 0.5 ms），命中隐藏压缩包时直接展示解压与浏览菜单。")
            }
        }
        .formStyle(.grouped)
    }

    private var generalSettingsTab: some View {
        Form {
            Section("解压与浏览体验") {
                Picker("遇到同名文件或文件夹时", selection: $settings.extractConflictPolicy) {
                    ForEach(ExtractConflictPolicy.allCases) { policy in
                        Text(policy.displayName).tag(policy)
                    }
                }
                Toggle("解压时自动跳过 __MACOSX 和 .DS_Store", isOn: $settings.skipMacJunkOnExtract)
                Toggle("解压完成后自动在访达中定位结果", isOn: $settings.revealInFinderAfterExtract)
                Toggle("打开压缩包时默认显示右侧快速预览面板", isOn: $settings.showPreviewInspectorByDefault)
            }

            Section("默认打开方式与临时缓存") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("关联常见压缩格式")
                            .font(.system(size: 13))
                        Text("将 .zip / .7z / .rar / .tar / .gz / .bz2 / .xz 的默认打开方式设为 ParcelZip")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("设为默认应用") {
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
                        Text("预览与嵌套临时缓存")
                            .font(.system(size: 13))
                        Text("一次性清理包内看图缓存与嵌套压缩包临时解压目录")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(cacheClearedFeedback ? "已全部清理" : "立即清理") {
                        PreviewCacheManager.shared.clearCache()
                        NestedWorkspaceManager.shared.releaseAllScratchDirectories()
                        cacheClearedFeedback = true
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
