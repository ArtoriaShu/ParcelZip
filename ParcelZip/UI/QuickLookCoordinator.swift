import AppKit
import Foundation
@preconcurrency import Quartz

private final class PreviewFileItem: NSObject, QLPreviewItem, @unchecked Sendable {
    let url: URL
    init(url: URL) { self.url = url }
    var previewItemURL: URL? { url }
    var previewItemTitle: String? { url.lastPathComponent }
}

@MainActor
public final class QuickLookCoordinator: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    public static let shared = QuickLookCoordinator()

    private var previewItems: [PreviewFileItem] = []

    public var isVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && (QLPreviewPanel.shared()?.isVisible ?? false)
    }

    public func showPreview(url: URL) {
        showPreview(urls: [url])
    }

    public func showPreview(urls: [URL]) {
        guard !urls.isEmpty else { return }
        previewItems = urls.map { PreviewFileItem(url: $0) }
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.currentPreviewItemIndex = 0
        if !panel.isVisible {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.refreshCurrentPreviewItem()
        }
    }

    public func close() {
        if QLPreviewPanel.sharedPreviewPanelExists() {
            QLPreviewPanel.shared()?.orderOut(nil)
        }
    }

    public func togglePreview(for url: URL) {
        if isVisible {
            close()
        } else {
            showPreview(url: url)
        }
    }

    // MARK: - QLPreviewPanelDataSource

    public nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { previewItems.count }
    }

    public nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let item: PreviewFileItem? = MainActor.assumeIsolated {
            guard index >= 0 && index < previewItems.count else { return nil }
            return previewItems[index]
        }
        return item
    }

    // MARK: - QLPreviewPanelDelegate

    public nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        if event.type == .keyDown, event.keyCode == 49 { // Spacebar closes panel
            Task { @MainActor in
                QuickLookCoordinator.shared.close()
            }
            return true
        }
        return false
    }
}
