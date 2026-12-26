import AppKit
import SimplePadCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Runs before the system opens files, so a file with a draft opens as that draft.
    func applicationWillFinishLaunching(_ notification: Notification) {
        restoreDrafts()
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        NSDocumentController.shared.documents.isEmpty
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func restoreDrafts() {
        let (drafts, unreadable) = Document.drafts.load()
        for draft in drafts { Document.restore(draft) }
        if !unreadable.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Some drafts could not be read"
            alert.informativeText = "They were left in place:\n" + unreadable.map { $0.path(percentEncoded: false) }.joined(separator: "\n")
            alert.runModal()
        }
    }

    @objc func newWindowForTab(_ sender: Any?) {
        let current = NSApp.keyWindow
        guard let document = try? NSDocumentController.shared.openUntitledDocumentAndDisplay(false) else { return }
        document.makeWindowControllers()
        if let window = document.windowControllers.first?.window { current?.addTabbedWindow(window, ordered: .above) }
        document.showWindows()
    }

    @objc func makeTextBigger(_ sender: Any?) { TextLook.size += 1 }
    @objc func makeTextSmaller(_ sender: Any?) { TextLook.size -= 1 }
}

final class DocumentController: NSDocumentController {
    /// Quitting never asks about unsaved text: it goes to drafts. The usual questions appear
    /// only if a draft could not be written.
    override func reviewUnsavedDocuments(withAlertTitle title: String?, cancellable: Bool, delegate: Any?,
                                         didReviewAllSelector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        var failed = false
        for case let document as Document in documents where !document.saveDraftNow() { failed = true }
        if failed {
            super.reviewUnsavedDocuments(withAlertTitle: title, cancellable: cancellable, delegate: delegate,
                                         didReviewAllSelector: didReviewAllSelector, contextInfo: contextInfo)
            return
        }
        for case let document as Document in documents { document.keepsDraftOnClose = true }
        guard let delegate = delegate as? NSObject, let didReviewAllSelector else { return }
        typealias Reply = @convention(c) (NSObject, Selector, NSDocumentController, Bool, UnsafeMutableRawPointer?) -> Void
        let reply = unsafeBitCast(delegate.method(for: didReviewAllSelector), to: Reply.self)
        reply(delegate, didReviewAllSelector, self, true, contextInfo)
    }
}
