import SwiftUI

/// A single writer lane for extractions requested by document windows.
@MainActor
final class BrowserTasks: ObservableObject {
    static let shared = BrowserTasks()
    enum Result { case completed(URL), failed(String), cancelled }
    struct Job: Identifiable {
        let id = UUID()
        weak var owner: ArchiveDocumentViewModel?
        let name: String
        let run: @MainActor () async -> Result
    }
    struct Record: Identifiable {
        let id = UUID()
        let name: String
        let state: String
        let output: URL?
        let retry: Job?
    }
    @Published private(set) var waiting: [Job] = []
    @Published private(set) var running: Job?
    @Published private(set) var history: [Record] = []

    private var worker: Task<Void, Never>?

    func enqueue(owner: ArchiveDocumentViewModel, name: String, run: @escaping @MainActor () async -> Result) {
        waiting.append(Job(owner: owner, name: name, run: run))
        advance()
    }
    func removePending(owner: ArchiveDocumentViewModel) { waiting.removeAll { $0.owner === owner } }
    func cancel(_ job: Job) {
        if running?.id == job.id {
            worker?.cancel()
            job.owner?.cancelActiveTask()
        }
        else { waiting.removeAll { $0.id == job.id }; record(job.name, state: L10n.s("已取消")) }
    }
    func clear() { history.removeAll() }
    func retry(_ item: Record) {
        guard let job = item.retry, let owner = job.owner else { return }
        history.removeAll { $0.id == item.id }
        enqueue(owner: owner, name: job.name, run: job.run)
    }
    func record(_ name: String, output: URL? = nil, state: String = L10n.s("完成"), retry: Job? = nil) {
        history.insert(Record(name: name, state: state, output: output, retry: retry), at: 0)
        if history.count > 30 { history.removeLast() }
    }
    private func advance() {
        guard running == nil, !waiting.isEmpty else { return }
        let job = waiting.removeFirst()
        running = job
        worker = Task {
            let result = Task.isCancelled ? Result.cancelled : await job.run()
            switch result {
            case .completed(let url): record(job.name, output: url)
            case .failed(let message): record(job.name, state: message, retry: job)
            case .cancelled: record(job.name, state: L10n.s("已取消"))
            }
            worker = nil
            running = nil
            advance()
        }
    }
}

struct BrowserTasksPanel: View {
    @ObservedObject var model: ArchiveDocumentViewModel
    @ObservedObject private var tasks = BrowserTasks.shared
    @ObservedObject private var coordinator = AppCoordinator.shared
    @State private var available = "—"
    @State private var temporary = "—"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.s("任务中心")).font(.headline)
                Spacer()
                Button(L10n.s("清空记录")) { tasks.clear() }.disabled(tasks.history.isEmpty)
            }
            if let parent = model.outermostArchiveParentDirectory {
                Text(parent.path).font(.caption).lineLimit(1).truncationMode(.middle)
                Grid(alignment: .leading) {
                    GridRow { Text(L10n.s("本层预计大小")); Text(model.totalUncompressedSize.map(formatByteCount) ?? "—") }
                    if !model.selectedEntryIDs.isEmpty {
                        GridRow { Text(L10n.s("所选预计大小")); Text(model.selectedTotalSize.map(formatByteCount) ?? "—") }
                    }
                    GridRow { Text(L10n.s("目标盘可用")); Text(available) }
                    GridRow { Text(L10n.s("临时盘可用")); Text(temporary) }
                }.font(.callout.monospacedDigit())
                .task(id: parent) {
                    let capacities = await Task.detached {
                        let manager = NestedWorkspaceManager.shared
                        return (manager.checkDiskSpace(requiredBytes: 0, at: parent).availableBytes,
                                manager.checkDiskSpace(requiredBytes: 0).availableBytes)
                    }.value
                    available = formatByteCount(capacities.0)
                    temporary = formatByteCount(capacities.1)
                }
            }
            if let job = tasks.running, let owner = job.owner { RunningExtraction(model: owner, job: job) }
            if let progress = coordinator.activeBackgroundTask {
                HStack {
                    Text(progress.title + " · " + progress.currentItem).lineLimit(1)
                    Spacer()
                    Button(L10n.s("取消")) { coordinator.cancelActiveBackgroundTask() }
                }
            }
            List {
                ForEach(tasks.waiting) { job in
                    HStack {
                        Text(job.name).lineLimit(1)
                        Spacer()
                        Text(L10n.s("排队中"))
                        Button(L10n.s("取消")) { tasks.cancel(job) }
                    }
                }
                ForEach(tasks.history) { item in
                    HStack {
                        Text(item.name).lineLimit(1)
                        Spacer()
                        Text(item.state).foregroundStyle(.secondary).lineLimit(2).help(item.state)
                        if let url = item.output {
                            Button(L10n.s("定位")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        }
                        if item.retry?.owner != nil { Button(L10n.s("重试")) { tasks.retry(item) } }
                    }
                }
            }.listStyle(.plain)
        }.padding().frame(width: 430, height: 380)
    }
}

private struct RunningExtraction: View {
    @ObservedObject var model: ArchiveDocumentViewModel
    let job: BrowserTasks.Job
    var body: some View {
        HStack {
            Text(job.name).lineLimit(1)
            Spacer()
            if model.passwordRequest != nil { Text(L10n.s("等待密码")) }
            else if let progress = model.activeTask, progress.fractionCompleted >= 0 {
                if progress.fractionCompleted >= 1 { Text(L10n.s("正在完成写入…")) }
                else { ProgressView(value: progress.fractionCompleted).frame(width: 90) }
            } else { Text(L10n.s("处理中")) }
            Button(L10n.s("取消")) { BrowserTasks.shared.cancel(job) }
        }
    }
}
