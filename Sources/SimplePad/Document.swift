import AppKit
import SimplePadCore

@objc(Document)
final class Document: NSDocument {
    nonisolated(unsafe) static var drafts = DraftStore(
        folder: .applicationSupportDirectory.appending(path: "SimplePad/Drafts"))

    /// Asks which version to keep; tests replace it. The answer is true for the text in the window.
    static var askVersion: (Document, @escaping (Bool) -> Void) -> Void = { document, answer in
        let alert = NSAlert()
        alert.messageText = "“\(document.displayName ?? "")” was changed by another program"
        alert.informativeText = "Which version do you want to keep?"
        alert.addButton(withTitle: "Keep Text in Window")
        alert.addButton(withTitle: "Load File from Disk")
        guard let window = document.windowForSheet else { return answer(true) }
        alert.beginSheetModal(for: window) { answer($0 == .alertFirstButtonReturn) }
    }

    /// Asks whether to change the encoding when the file’s own one lacks some characters.
    static var askUTF8: (any Error) -> Bool = { error in
        let alert = NSAlert()
        alert.messageText = "Save the file as UTF-8?"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "Save as UTF-8")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    var draftID = UUID()
    var keepsDraftOnClose = false
    private(set) var editor: Editor?
    private var format = TextFormat()
    /// Digest of the file as it was last read or saved.
    private var diskDigest: Data?
    private var initialText = ""
    private var draftTimer: Timer?
    private var hasDraft = false
    private var isAskingVersion = false
    private var restoredName: String?

    var language: Language { Language(fileName: fileURL?.lastPathComponent ?? restoredName) }
    var text: String { editor?.text ?? initialText }

    // SimplePad keeps its own drafts and never touches a file without Cmd+S.
    override class var autosavesInPlace: Bool { false }
    override class var preservesVersions: Bool { false }

    override func makeWindowControllers() {
        let editor = Editor(document: self, text: initialText)
        initialText = ""
        self.editor = editor
        addWindowController(editor)
    }

    override var fileURL: URL? {
        didSet {
            if fileURL != oldValue { DispatchQueue.main.async { MainActor.assumeIsolated { self.editor?.languageMayHaveChanged() } } }
        }
    }

    // MARK: - Reading and writing

    override func read(from data: Data, ofType typeName: String) throws {
        let (text, format) = try TextFormat.decode(data)
        MainActor.assumeIsolated {
            self.format = format
            diskDigest = Draft.digest(data)
            if let editor { editor.replaceAll(with: text) } else { initialText = text }
        }
    }

    override func data(ofType typeName: String) throws -> Data {
        try MainActor.assumeIsolated {
            do {
                return try format.encode(text)
            } catch let error as TextFormat.Failure {
                guard Self.askUTF8(error) else { throw CocoaError(.userCancelled) }
                format.switchToUTF8()
                return try format.encode(text)
            }
        }
    }

    override func save(to url: URL, ofType typeName: String, for operation: NSDocument.SaveOperationType,
                       completionHandler: @escaping ((any Error)?) -> Void) {
        // Without this, typing right after a save could join the saved edit and look saved too.
        editor?.textView.breakUndoCoalescing()
        super.save(to: url, ofType: typeName, for: operation) { error in
            MainActor.assumeIsolated {
                if error == nil {
                    self.diskDigest = (try? self.format.encode(self.text)).map(Draft.digest)
                    self.restoredName = nil
                    self.removeDraft()
                }
                completionHandler(error)
            }
        }
    }

    override func prepareSavePanel(_ savePanel: NSSavePanel) -> Bool {
        // Any name is fine: the type of a text file is up to the person.
        savePanel.allowedContentTypes = []
        savePanel.isExtensionHidden = false
        savePanel.nameFieldStringValue = fileURL?.lastPathComponent ?? restoredName ?? "Untitled.txt"
        return true
    }

    override var shouldRunSavePanelWithAccessoryView: Bool { false }

    override func fileNameExtension(forType typeName: String, saveOperation: NSDocument.SaveOperationType) -> String? {
        fileURL?.pathExtension
    }

    // MARK: - Drafts

    func textDidChange() {
        guard draftTimer == nil else { return }
        draftTimer = .scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveDraftSoon() }
        }
    }

    private func saveDraftSoon() {
        draftTimer = nil
        guard needsDraft() else { return removeDraft() }
        hasDraft = true
        Self.drafts.save(makeDraft()) { [weak self] error in
            // Keep trying: the disk may be full only for a while.
            if error != nil, let self, self.isDocumentEdited {
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.textDidChange() }
            }
        }
    }

    /// Returns false if unsaved text could not be written.
    func saveDraftNow() -> Bool {
        draftTimer?.invalidate()
        draftTimer = nil
        guard needsDraft() else {
            removeDraft()
            return true
        }
        hasDraft = true
        return (try? Self.drafts.saveNow(makeDraft())) != nil
    }

    private func needsDraft() -> Bool {
        if diskDigest == nil { return !text.isEmpty }
        if isDocumentEdited { return true }
        // The edited mark comes from undo; compare the text itself so that a missed mark loses nothing.
        if let data = try? format.encode(text), Draft.digest(data) == diskDigest { return false }
        updateChangeCount(.changeDone)
        return true
    }

    private func makeDraft() -> Draft {
        Draft(id: draftID, path: fileURL?.path(percentEncoded: false) ?? restoredName, baseDigest: diskDigest,
              format: format, text: editor?.units ?? Array(initialText.utf16))
    }

    private func removeDraft() {
        draftTimer?.invalidate()
        draftTimer = nil
        guard hasDraft else { return }
        hasDraft = false
        Self.drafts.remove(draftID)
    }

    override func close() {
        if !keepsDraftOnClose { removeDraft() }
        super.close()
    }

    static func restore(_ draft: Draft) {
        let document = Document()
        document.draftID = draft.id
        document.hasDraft = true
        document.format = draft.format
        document.diskDigest = draft.baseDigest
        document.initialText = draft.text
        document.fileType = "public.plain-text"
        var askVersion = false
        if let path = draft.path {
            let url = URL(filePath: path)
            if path.hasPrefix("/"), let data = try? Data(contentsOf: url) {
                if (try? draft.format.encode(draft.text)) == data { // saved, but the draft was not removed in time
                    drafts.remove(draft.id)
                    return
                }
                document.fileURL = url
                document.fileModificationDate = modificationDate(url)
                askVersion = Draft.digest(data) != draft.baseDigest
            } else {
                // The file is gone: the text stays under the same name until it is saved again.
                document.restoredName = path
                document.displayName = url.lastPathComponent
                document.diskDigest = nil
            }
        }
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.updateChangeCount(.changeDone)
        document.showWindows()
        if askVersion { DispatchQueue.main.async { document.checkDisk() } }
    }

    // MARK: - Changes by other programs

    override func presentedItemDidChange() {
        super.presentedItemDidChange()
        DispatchQueue.main.async { MainActor.assumeIsolated { self.checkDisk() } }
    }

    private static func modificationDate(_ url: URL) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.modificationDate] as? Date
    }

    func checkDisk() {
        guard let url = fileURL, let known = diskDigest, !isAskingVersion, let data = try? Data(contentsOf: url) else { return }
        let digest = Draft.digest(data)
        guard digest != known else { return }
        if (try? format.encode(text)) == data {
            accept(data, url)
            updateChangeCount(.changeCleared)
            removeDraft()
            return
        }
        isAskingVersion = true
        Self.askVersion(self) { keepsWindowText in
            self.isAskingVersion = false
            // The file may have changed again while the question was open.
            guard let data = try? Data(contentsOf: url) else { return }
            if keepsWindowText {
                self.accept(data, url)
                self.updateChangeCount(.changeDone)
                self.textDidChange()
            } else {
                do {
                    try self.read(from: data, ofType: self.fileType ?? "public.plain-text")
                    self.accept(data, url)
                    self.updateChangeCount(.changeCleared)
                    self.removeDraft()
                } catch {
                    self.presentError(error)
                }
            }
        }
    }

    private func accept(_ data: Data, _ url: URL) {
        diskDigest = Draft.digest(data)
        fileModificationDate = Self.modificationDate(url)
    }

    // MARK: - Formatting

    @objc func formatText(_ sender: Any?) {
        guard let editor, let result = Syntax.format(editor.units, as: language) else { return NSSound.beep() }
        editor.applyFormatted(result)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(formatText(_:)) { return language != .plain }
        return super.validateUserInterfaceItem(item)
    }
}
