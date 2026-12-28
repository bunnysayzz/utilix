import AppKit
import Quartz

// MARK: - QuickLook Helper (space-bar style file preview)
// Thin wrapper over QLPreviewPanel for result rows (compressed files, GIFs).
// Single retained data source (the panel holds it weakly); previewing a new
// URL swaps items and brings the shared panel forward. No state, no cache.

final class QuickLookHelper: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookHelper()

    private var urls: [URL] = []

    private override init() { super.init() }

    /// Preview file URLs (missing files filtered; empty = no-op).
    func preview(_ urls: [URL]) {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else { return }
        self.urls = existing
        if let panel = QLPreviewPanel.sharedPreviewPanelExists() ? QLPreviewPanel.shared() : nil {
            panel.dataSource = self
            panel.delegate = self
            panel.reloadData()
            panel.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: QLPreviewPanelDataSource

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        urls.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        urls[index] as QLPreviewItem
    }
}
