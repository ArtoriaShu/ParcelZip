import AppKit
import Foundation
@preconcurrency import Quartz

private final class PreviewFileItem: NSObject, QLPreviewItem, @unchecked Sendable {
    let url: URL
    let displayTitle: String
    init(url: URL, title: String) {
        self.url = url
        self.displayTitle = title
    }
    var previewItemURL: URL? { url }
    var previewItemTitle: String? { displayTitle }
}

@MainActor
public final class QuickLookCoordinator: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    public static let shared = QuickLookCoordinator()

    private var previewItems: [PreviewFileItem] = []

    public var isVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && (QLPreviewPanel.shared()?.isVisible ?? false)
    }

    public func showPreview(url: URL, title: String? = nil) {
        showPreview(items: [(url: url, title: title ?? url.lastPathComponent)], initialIndex: 0)
    }

    public func showPreview(items: [(url: URL, title: String)], initialIndex: Int = 0) {
        guard !items.isEmpty else { return }
        previewItems = items.map { PreviewFileItem(url: $0.url, title: $0.title) }
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.currentPreviewItemIndex = min(max(initialIndex, 0), previewItems.count - 1)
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

    public func togglePreview(for url: URL, title: String? = nil) {
        if isVisible {
            close()
        } else {
            showPreview(url: url, title: title)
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
        guard event.type == .keyDown else { return false }
        switch event.keyCode {
        case 49: // Spacebar closes panel
            Task { @MainActor in
                QuickLookCoordinator.shared.close()
            }
            return true
        case 125, 126: // Down / Up arrows step through archive preview items
            let delta = event.keyCode == 125 ? 1 : -1
            return MainActor.assumeIsolated {
                guard previewItems.count > 1, let panel else { return false }
                let next = min(max(panel.currentPreviewItemIndex + delta, 0), previewItems.count - 1)
                if next != panel.currentPreviewItemIndex {
                    panel.currentPreviewItemIndex = next
                }
                return true
            }
        default:
            return false
        }
    }
}
