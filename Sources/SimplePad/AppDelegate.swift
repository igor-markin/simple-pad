import AppKit
import SimplePadCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    /// Runs before the system opens files, so a file with a draft opens as that draft.
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        restoreSession()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // Another window, such as the list of shortcuts, does not count.
        if MainWindow.shared.window?.isVisible == true || MainWindow.shared.documents.isEmpty { return true }
        MainWindow.shared.show()
        return false
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        NSDocumentController.shared.documents.isEmpty
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// AppKit reviews documents only when some are edited, so a quit without edits is handled here.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !MainWindow.shared.isQuitting {
            for document in MainWindow.shared.documents { _ = document.saveDraftNow() }
            MainWindow.shared.saveSessionAndQuit()
        }
        return .terminateNow
    }

    /// Brings back the files in their order, with unsaved text where there was any.
    func restoreSession() {
        var (drafts, unreadable) = Document.drafts.load()
        let session = Document.drafts.loadSession()
        MainWindow.shared.restoring {
            for file in session.files {
                if let index = drafts.firstIndex(where: { $0.id == file.id }), Document.restore(drafts.remove(at: index)) { continue }
                if let path = file.path { Document.reopen(path, id: file.id) }
            }
            // A crash may come between the draft and the session, so no draft depends on the session.
            for draft in drafts { _ = Document.restore(draft) }
            let documents = MainWindow.shared.documents
            (documents.first { $0.draftID == session.selected } ?? documents.last)?.showWindows()
        }
        if !unreadable.isEmpty {
            Alerts.show("Some drafts could not be read",
                        "They were left in place:\n" + unreadable.map { $0.path(percentEncoded: false) }.joined(separator: "\n"))
        }
    }

    @objc func showAbout(_ sender: Any?) { About.show() }
    @objc func showShortcuts(_ sender: Any?) { Shortcuts.show() }
    @objc func reopenClosedFile(_ sender: Any?) { MainWindow.shared.reopenClosedFile() }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action != #selector(reopenClosedFile(_:)) || MainWindow.shared.canReopenClosedFile
    }
    @objc func selectNextFile(_ sender: Any?) { MainWindow.shared.step(1) }
    @objc func selectPreviousFile(_ sender: Any?) { MainWindow.shared.step(-1) }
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
        MainWindow.shared.saveSessionAndQuit()
        guard let delegate = delegate as? NSObject, let didReviewAllSelector else { return }
        typealias Reply = @convention(c) (NSObject, Selector, NSDocumentController, Bool, UnsafeMutableRawPointer?) -> Void
        let reply = unsafeBitCast(delegate.method(for: didReviewAllSelector), to: Reply.self)
        reply(delegate, didReviewAllSelector, self, true, contextInfo)
    }
}
