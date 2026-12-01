import AppKit
import QuickLookUI

/// Drives the shared Quick Look panel for the grid selection.
///
/// The panel asks the responder chain for a controller, so this object inserts itself
/// right after the key window and accepts control there.
@MainActor
final class QuickLookController: NSResponder, @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    static let shared = QuickLookController()

    private var urls: [URL] = []

    var isVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && (QLPreviewPanel.shared()?.isVisible ?? false)
    }

    /// Opens the panel for `url`, or closes it when it is already open.
    func toggle(_ url: URL) {
        if isVisible {
            close()
            return
        }
        guard let panel = QLPreviewPanel.shared() else { return }
        urls = [url]
        installInResponderChain()
        panel.updateController()
        panel.makeKeyAndOrderFront(nil)
        panel.reloadData()
    }

    /// Follows the selection while the panel is open.
    func show(_ url: URL) {
        guard isVisible, urls != [url], let panel = QLPreviewPanel.shared() else { return }
        urls = [url]
        panel.reloadData()
    }

    func close() {
        guard isVisible else { return }
        QLPreviewPanel.shared()?.orderOut(nil)
    }

    private func installInResponderChain() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow, window.nextResponder !== self else { return }
        nextResponder = window.nextResponder
        window.nextResponder = self
    }

    // MARK: Panel control

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    // AppKit declares these on NSObject without actor isolation; the panel calls them on main.
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.delegate = self
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }

    // MARK: QLPreviewPanelDelegate

    /// Space closes the panel again while it has focus, as in Finder.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown, event.charactersIgnoringModifiers == " " else { return false }
        close()
        return true
    }

    // MARK: QLPreviewPanelDataSource

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        urls.indices.contains(index) ? urls[index] as NSURL : nil
    }
}
