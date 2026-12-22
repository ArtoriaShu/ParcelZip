import SwiftUI

/// A per-user file lock also serializes writes from a second ParcelZip process.
/// A descriptor is held only by the writer. Closing it (including on exit) releases the lock.
@MainActor
final class ArchiveWriter: ObservableObject {
    static let shared = ArchiveWriter()
    struct Request: Identifiable {
        let id = UUID()
        let name: String
        let handle: ArchiveTaskHandle
        let document: Bool
    }
    @Published private(set) var pending: [Request] = []
    @Published private(set) var active: Request?
    private var descriptor: Int32 = -1

    func acquire(_ name: String, handle: ArchiveTaskHandle, document: Bool = false) async throws {
        let request = Request(name: name, handle: handle, document: document)
        pending.append(request)
        defer { pending.removeAll { $0.id == request.id } }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ParcelZip.writer.lock")
        while true {
            try handle.checkCancellation()
            try Task.checkCancellation()
            if active == nil, pending.first?.id == request.id {
                let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
                guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                    descriptor = fd
                    active = request
                    return
                }
                let code = errno
                close(fd)
                if code != EWOULDBLOCK { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            }
            try await Task.sleep(for: .milliseconds(80))
        }
    }

    func release(_ handle: ArchiveTaskHandle) {
        guard active?.handle === handle else { return }
        close(descriptor)
        descriptor = -1
        active = nil
    }
}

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
    func removePending(owner: ArchiveDocumentViewModel) {
        for job in waiting where job.owner === owner { cancel(job) }
        if let running, running.owner === owner { cancel(running) }
        history.removeAll { $0.retry?.owner === owner }
    }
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
            let result: Result
            let handle = ArchiveTaskHandle()
            do {
                try await ArchiveWriter.shared.acquire(job.name, handle: handle, document: true)
                defer { ArchiveWriter.shared.release(handle) }
                result = Task.isCancelled ? .cancelled : await job.run()
            } catch {
                result = Task.isCancelled ? .cancelled : .failed(error.localizedDescription)
            }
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
    @ObservedObject private var writer = ArchiveWriter.shared
    @ObservedObject private var coordinator = AppCoordinator.shared
    @State private var available = "—"
    @State private var temporary = "—"
    @State private var destination: URL?
    @State private var capacity: DiskSpaceInfo?
    @State private var scratch: DiskSpaceInfo?

    private var recursive: Bool { model.singleNestedCandidate != nil }
    private var temporaryEstimate: String {
        guard recursive else { return formatByteCount(0) }
        return model.totalUncompressedSize.map { "≥ " + formatByteCount($0) } ?? "—"
    }

    private func insufficient(_ size: UInt64?, on disk: DiskSpaceInfo?) -> Bool {
        guard let disk, let size, size > 0 else { return false }
        return !DiskSpaceInfo(requiredBytes: size, availableBytes: disk.availableBytes,
                              targetVolumePath: disk.targetVolumePath).isSufficient
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.s("任务中心")).font(.headline)
                Spacer()
                Button(L10n.s("清空记录")) { tasks.clear() }.disabled(tasks.history.isEmpty)
            }
            if let parent = destination ?? model.outermostArchiveParentDirectory {
                HStack {
                    Text(parent.path).font(.caption).lineLimit(1).truncationMode(.middle).help(parent.path)
                    Spacer()
                    Button(L10n.s("选择目录…")) {
                        let picker = NSOpenPanel()
                        picker.canChooseFiles = false
                        picker.canChooseDirectories = true
                        picker.canCreateDirectories = true
                        picker.directoryURL = parent
                        if picker.runModal() == .OK { destination = picker.url }
                    }
                }
                Grid(alignment: .leading) {
                    GridRow { Text(L10n.s("本层预计大小")); Text(model.totalUncompressedSize.map(formatByteCount) ?? "—") }
                    if !model.selectedEntryIDs.isEmpty {
                        GridRow { Text(L10n.s("所选预计大小")); Text(model.selectedTotalSize.map(formatByteCount) ?? "—") }
                    }
                    GridRow { Text(L10n.s("目标盘可用")); Text(available) }
                    GridRow { Text(L10n.s("临时空间估算")); Text(temporaryEstimate) }
                    GridRow { Text(L10n.s("临时盘可用")); Text(temporary) }
                }.font(.callout.monospacedDigit())
                .task(id: parent) {
                    let capacities = await Task.detached {
                        let manager = NestedWorkspaceManager.shared
                        return (manager.checkDiskSpace(requiredBytes: 0, at: parent),
                                manager.checkDiskSpace(requiredBytes: 0))
                    }.value
                    guard !Task.isCancelled else { return }
                    capacity = capacities.0
                    scratch = capacities.1
                    available = formatByteCount(capacities.0.availableBytes)
                    temporary = formatByteCount(capacities.1.availableBytes)
                }
                if recursive {
                    Text(L10n.s("仅含一个内层包时会逐层展开，最终大小未知")).font(.caption)
                }
                if insufficient(model.totalUncompressedSize, on: recursive ? scratch : capacity) ||
                   insufficient(model.selectedTotalSize, on: capacity) {
                    Text(L10n.s("空间可能不足")).foregroundStyle(.orange)
                }
                if let destination {
                    HStack {
                        Button(L10n.s("解压到所选目录")) { model.extract(to: destination, selectedOnly: false) }
                        if !model.selectedEntryIDs.isEmpty {
                            Button(L10n.f("提取所选（%d）", model.selectedEntryIDs.count)) {
                                model.extract(to: destination, selectedOnly: true)
                            }
                        }
                    }
                }
            }
            if let job = tasks.running, let owner = job.owner {
                if writer.active?.document == true {
                    RunningExtraction(model: owner, job: job)
                } else {
                    HStack {
                        Text(job.name).lineLimit(1)
                        Spacer()
                        Text(L10n.s("排队中"))
                        Button(L10n.s("取消")) { tasks.cancel(job) }
                    }
                }
            }
            if let request = writer.active, !request.document, coordinator.activeBackgroundTask == nil {
                HStack {
                    Text(request.name).lineLimit(1)
                    Spacer()
                    Text(L10n.s("处理中"))
                    Button(L10n.s("取消")) { request.handle.cancel() }
                }
            }
            if let progress = coordinator.activeBackgroundTask {
                HStack {
                    Text(progress.title + " · " + progress.currentItem).lineLimit(1)
                    Spacer()
                    Button(L10n.s("取消")) { coordinator.cancelActiveBackgroundTask() }
                }
            }
            let hasAnyTask = tasks.running != nil
                || (writer.active != nil && writer.active?.document != true)
                || coordinator.activeBackgroundTask != nil
                || !writer.pending.filter({ !$0.document }).isEmpty
                || !tasks.waiting.isEmpty
                || !tasks.history.isEmpty
            if !hasAnyTask {
                VStack(spacing: 6) {
                    Image(systemName: "tray")
                        .font(.system(size: 20))
                        .foregroundStyle(.tertiary)
                    Text(L10n.s("暂无任务记录"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(writer.pending.filter { !$0.document }) { request in
                        HStack {
                            Text(request.name).lineLimit(1)
                            Spacer()
                            Text(L10n.s("排队中"))
                            Button(L10n.s("取消")) { request.handle.cancel() }
                        }
                    }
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
            }
        }.padding().frame(width: 460, height: 490)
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
                else {
                    HStack(spacing: 6) {
                        ProgressView(value: progress.fractionCompleted).frame(width: 84)
                        Text("\(Int((min(max(progress.fractionCompleted, 0), 1) * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            } else { Text(L10n.s("处理中")) }
            Button(L10n.s("取消")) { BrowserTasks.shared.cancel(job) }
        }
    }
}
