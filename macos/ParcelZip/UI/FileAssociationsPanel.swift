import SwiftUI

/// Format selector + live default-app state, shared by Settings → File Associations and the onboarding.
struct FileAssociationsPanel: View {
    enum Layout { case compact, full }

    @ObservedObject var model: FileAssociationModel
    var layout: Layout = .full

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if layout == .full { header }
            toolbar
            if model.isLoading && model.items.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.s("正在读取系统默认应用…")).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
            } else if model.formats.isEmpty {
                Text(L10n.s("没有可管理的压缩格式。")).foregroundStyle(.secondary)
            } else if layout == .compact {
                compactGrid
                legend
                Text("\(L10n.f("已选择 %d 项", model.selection.count)) · \(L10n.s("勾选只表示本次要设置的格式，点击按钮后才会生效。"))")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                list
            }
            if let banner = model.banner { bannerView(banner) }
            if layout == .full { footer }
        }
        .animation(PZMotion.snappy, value: model.selection)
    }

    // MARK: Pieces

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.f("已默认关联 %d / %d", model.associatedCount, model.formats.count))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(L10n.s("刷新状态")) { model.refresh() }
                    .controlSize(.small)
                    .disabled(model.isBusy)
            }
            ProgressView(value: Double(model.associatedCount), total: Double(max(model.formats.count, 1)))
                .progressViewStyle(.linear)
                .accessibilityLabel(L10n.f("已默认关联 %d / %d", model.associatedCount, model.formats.count))
        }
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            Button(layout == .compact ? L10n.s("全部格式") : L10n.s("全选")) { model.selectAll() }
            Button(L10n.s("常用格式")) { model.selectCommon() }
            Button(layout == .compact ? L10n.s("清除") : L10n.s("清除选择")) { model.clearSelection() }
            Spacer()
            if layout == .compact {
                Text(L10n.f("已默认关联 %d / %d", model.associatedCount, model.formats.count))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
        .controlSize(.small)
        .disabled(model.isBusy)
    }

    private var compactGrid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 6)], spacing: 6) {
                ForEach(model.items) { item in
                    Toggle(isOn: binding(for: item.id)) {
                        HStack(spacing: 6) {
                            Text(item.format.label)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            stateDot(item)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .toggleStyle(.checkbox)
                    .padding(.horizontal, 9)
                    .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: PZRadius.medium, style: .continuous)
                            .fill(model.selection.contains(item.id) ? Color.accentColor.opacity(0.1) : Color.primary.opacity(0.03)))
                    .overlay(
                        RoundedRectangle(cornerRadius: PZRadius.medium, style: .continuous)
                            .strokeBorder(model.selection.contains(item.id) ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.1)))
                    .contentShape(RoundedRectangle(cornerRadius: PZRadius.medium, style: .continuous))
                    .help("\(item.format.typeDescription) · .\(item.format.extensions.joined(separator: " .")) · \(L10n.f("当前默认：%@", defaultAppText(item)))")
                    .accessibilityValue(stateText(item))
                }
            }
            .padding(1)
        }
        .frame(maxHeight: 200)
        .disabled(model.isBusy)
    }

    private var legend: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { legendItems }
                .fixedSize(horizontal: true, vertical: false)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 144), alignment: .leading)], spacing: 6) {
                legendItems
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var legendItems: some View {
        legendItem(.green, L10n.s("已关联"))
        legendItem(.secondary, L10n.s("其他应用"))
        legendItem(.orange, L10n.s("待系统确认"))
        legendItem(.red, L10n.s("注册异常"))
        legendItem(.secondary, "\(L10n.s("尚未注册")) / \(L10n.s("无默认应用"))", faded: true)
    }

    private func legendItem(_ tint: Color, _ text: String, faded: Bool = false) -> some View {
        HStack(spacing: 5) {
            Circle().fill(tint).frame(width: 7, height: 7).opacity(faded ? 0.45 : 1)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var listHeader: some View {
        HStack(spacing: 10) {
            Color.clear.frame(width: 14, height: 1)
            Text(L10n.s("格式")).frame(maxWidth: .infinity, alignment: .leading)
            Text(L10n.s("当前默认应用")).frame(width: 110, alignment: .leading)
            Text(L10n.s("状态")).frame(width: 150, alignment: .leading)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.03))
        .accessibilityHidden(true)
    }

    private var list: some View {
        VStack(spacing: 0) {
        listHeader
        Divider().opacity(0.5)
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(model.items) { item in
                    HStack(spacing: 10) {
                        Toggle("", isOn: binding(for: item.id))
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                            .accessibilityLabel(item.format.label)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.format.label).font(.system(size: 12.5, weight: .semibold))
                            Text("\(item.format.typeDescription) · .\(item.format.extensions.joined(separator: " ."))")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(defaultAppText(item))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(width: 110, alignment: .leading)
                        HStack(spacing: 4) {
                            PZBadge(text: stateText(item), tint: stateTint(item))
                            if let outcome = model.results[item.id], let text = outcomeText(outcome) {
                                PZBadge(text: text, tint: outcomeTint(outcome))
                            }
                        }
                        .frame(width: 150, alignment: .leading)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                    .onTapGesture { toggle(item.id) }
                    .background(model.selection.contains(item.id) ? Color.accentColor.opacity(0.07) : Color.clear)
                    if item.id != model.items.last?.id {
                        Divider().opacity(0.5)
                    }
                }
            }
        }
        }
        .frame(minHeight: 160, maxHeight: 300)
        .clipShape(RoundedRectangle(cornerRadius: PZRadius.medium, style: .continuous))
        .background(RoundedRectangle(cornerRadius: PZRadius.medium, style: .continuous).fill(Color.primary.opacity(0.02)))
        .overlay(RoundedRectangle(cornerRadius: PZRadius.medium, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        .disabled(model.isBusy)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.f("已选择 %d 种格式", model.selection.count))
                        .font(.system(size: 12, weight: .semibold))
                    Text(L10n.s("勾选只表示本次要设置的格式。同一类型的多个扩展名会一起更改。"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            HStack(spacing: 8) {
                Button(L10n.s("修复注册信息")) { model.repairRegistration() }
                    .help(L10n.s("重新向系统登记 ParcelZip 可以打开的格式，不会更改默认应用"))
                Spacer()
                if model.isBusy { ProgressView().controlSize(.small) }
                Button(L10n.s("设置默认应用")) { Task { await model.applySelection() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isBusy || model.selection.isEmpty)
            }
            .controlSize(.small)
        }
    }

    private func bannerView(_ banner: FileAssociationModel.Banner) -> some View {
        let tint: Color = switch banner.kind {
        case .success: .green
        case .pending: .orange
        case .danger: .red
        }
        return VStack(alignment: .leading, spacing: 6) {
            Text(banner.text)
                .font(.system(size: 11.5))
                .fixedSize(horizontal: false, vertical: true)
            if !model.failureDetails.isEmpty {
                DisclosureGroup(L10n.s("查看失败详情")) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(model.failureDetails.sorted(by: { $0.key < $1.key }), id: \.key) { id, message in
                            Text("\(model.label(for: id)): \(message)").font(.system(size: 11)).textSelection(.enabled)
                        }
                    }
                }
                .font(.system(size: 11.5))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: PZRadius.medium, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: PZRadius.medium, style: .continuous).strokeBorder(tint.opacity(0.25)))
        .transition(PZMotion.bannerTransition)
    }

    // MARK: Helpers

    private func binding(for id: String) -> Binding<Bool> {
        Binding(
            get: { model.selection.contains(id) },
            set: { on in
                if on { model.selection.insert(id) } else { model.selection.remove(id) }
            })
    }

    private func toggle(_ id: String) {
        guard !model.isBusy else { return }
        if model.selection.contains(id) { model.selection.remove(id) } else { model.selection.insert(id) }
    }

    private func defaultAppText(_ item: AssociationStatusItem) -> String {
        if item.state == .associated { return "ParcelZip" }
        if let name = item.defaultAppName { return name }
        return item.state == .noDefault ? L10n.s("无默认应用") : L10n.s("未能识别")
    }

    private func stateText(_ item: AssociationStatusItem) -> String {
        if item.state == .associated && !item.registrationHealthy { return L10n.s("注册异常") }
        switch item.state {
        case .associated: return L10n.s("已关联")
        case .otherApp: return L10n.s("其他应用")
        case .notRegistered: return L10n.s("尚未注册")
        case .noDefault: return L10n.s("无默认应用")
        case .unknown: return L10n.s("未知")
        }
    }

    private func stateTint(_ item: AssociationStatusItem) -> Color {
        if item.state == .associated { return item.registrationHealthy ? .green : .red }
        if item.state == .unknown { return .orange }
        return .secondary
    }

    private func stateDot(_ item: AssociationStatusItem) -> some View {
        let pending = model.results[item.id] == .needsUserAction || model.results[item.id] == .cancelled
        return Circle()
            .fill(pending ? Color.orange : stateTint(item))
            .frame(width: 7, height: 7)
            .opacity(item.state == .notRegistered || item.state == .noDefault ? 0.45 : 1)
            .accessibilityHidden(true)
    }

    private func outcomeText(_ outcome: AssociationOutcome) -> String? {
        switch outcome {
        case .defaultConfirmed: return L10n.s("已设为默认")
        case .needsUserAction: return L10n.s("待系统确认")
        case .cancelled: return L10n.s("已取消")
        case .failed: return L10n.s("失败")
        case .unsupported: return L10n.s("不支持")
        case .unchanged, .registered: return nil
        }
    }

    private func outcomeTint(_ outcome: AssociationOutcome) -> Color {
        switch outcome {
        case .defaultConfirmed: return .green
        case .needsUserAction, .cancelled: return .orange
        default: return .red
        }
    }
}
