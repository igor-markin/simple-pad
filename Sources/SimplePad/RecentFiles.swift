import AppKit

/// Fills File → Open Recent. The system keeps the list, also after the app quits.
@MainActor
final class RecentFiles: NSObject, NSMenuDelegate {
    /// Tests replace it.
    static var urls: () -> [URL] = { NSDocumentController.shared.recentDocumentURLs }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.items = Self.urls().map { url in
            let item = NSMenuItem(title: url.lastPathComponent, action: #selector(open(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            // Files with the same name differ by the folder.
            item.subtitle = (url.deletingLastPathComponent().path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
            return item
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: "Clear Menu", action: #selector(NSDocumentController.clearRecentDocuments(_:)), keyEquivalent: "")
    }

    /// The list is read only when it is about to appear, not on every key.
    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                              action: UnsafeMutablePointer<Selector?>) -> Bool { false }

    @objc func open(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL else { return }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            guard let error else { return }
            Alerts.show("“\(url.lastPathComponent)” could not be opened", error.localizedDescription)
        }
    }
}
