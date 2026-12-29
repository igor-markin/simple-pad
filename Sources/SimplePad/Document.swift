import AppKit
import SimplePadCore

@objc(Document)
final class Document: NSDocument {
    nonisolated(unsafe) static var drafts = DraftStore(
        folder: .applicationSupportDirectory.appending(path: "SimplePad/Drafts"))

    /// Asks which version to keep; tests replace it. The answer is true for the text in the window.
    static var askVersion: (Document, @escaping (Bool) -> Void) -> Void = { document, answer in
        guard let window = document.windowForSheet else { return }
        Alerts.show("“\(document.displayName ?? "")” was changed by another program", "Which version do you want to keep?",
                    buttons: ["Keep Text in Window", "Load File from Disk"], on: window) { answer($0 == 0) }
    }

    /// Asks whether to change the encoding when the file’s own one lacks some characters.
    static var askUTF8: (any Error) -> Bool = { error in
        var agrees = false // an alert without a window answers before it returns
        Alerts.show("Save the file as UTF-8?", error.localizedDescription, buttons: ["Save as UTF-8", "Cancel"]) { agrees = $0 == 0 }
        return agrees
    }

    /// Tests replace these two to leave Finder and the clipboard alone.
    static var reveal: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    static var pasteboard = NSPasteboard.general

    var draftID = UUID()
    private(set) var editor: Editor?
    private var format = TextFormat()
    /// Digest of the file as it was last read or saved.
    private var diskDigest: Data?
    private var initialText = ""
    private var draftTimer: Timer?
    private var hasDraft = false
    /// Drafts cannot be written now, and the person already knows it.
    private static var draftsFail = false
    private var isAskingVersion = false
    private var restoredName: String?

    var language: Language { Language(fileName: fileURL?.lastPathComponent ?? restoredName) }
    var text: String { editor?.text ?? initialText }

    // SimplePad keeps its own drafts and never touches a file without Cmd+S.
    override class var autosavesInPlace: Bool { false }
    override class var preservesVersions: Bool { false }

    /// All documents share one window; only the selected one owns its controller.
    override func makeWindowControllers() {
        if editor == nil {
            editor = Editor(document: self, text: initialText)
            initialText = ""
        }
        MainWindow.shared.add(self)
    }

    override func showWindows() {
        MainWindow.shared.select(self)
        MainWindow.shared.show()
    }

    /// Only answers: AppKit asks after showing any file, so switching files here never ends.
    override var windowForSheet: NSWindow? {
        MainWindow.shared.documents.contains(self) ? MainWindow.shared.window : nil
    }

    override func updateChangeCount(_ change: NSDocument.ChangeType) {
        let wasEdited = isDocumentEdited
        super.updateChangeCount(change)
        if isDocumentEdited != wasEdited { MainWindow.shared.reload() }
    }

    func didShow() {
        checkDisk()
        editor?.didShow()
    }

    /// A file without unsaved text closes at once, without coming to the screen.
    @objc func closeFile(_ sender: Any?) {
        // A question about a file is asked with that file on the screen.
        if needsDraft() || isDocumentEdited {
            MainWindow.shared.select(self)
            checkDisk()
            if isAskingVersion { return } // first which version to keep, then whether to save it
        }
        canClose(withDelegate: self, shouldClose: #selector(document(_:shouldClose:contextInfo:)), contextInfo: nil)
    }

    @objc private func document(_ document: NSDocument, shouldClose: Bool, contextInfo: UnsafeMutableRawPointer?) {
        if shouldClose { close() }
    }

    /// Saves a file that may be not on the screen.
    @objc func saveFile(_ sender: Any?) {
        // Such a file is not watched for changes by other programs. Selecting it asks which version to keep.
        if MainWindow.shared.current !== self, isChangedOnDisk { return MainWindow.shared.select(self) }
        save(sender)
    }

    /// Whether the file holds something else than this document last read or wrote.
    private var isChangedOnDisk: Bool {
        guard let fileURL, let diskDigest, let data = try? Data(contentsOf: fileURL) else { return false }
        return Draft.digest(data) != diskDigest
    }

    @objc func revealInFinder(_ sender: Any?) {
        if let fileURL { Self.reveal(fileURL) }
    }

    @objc func copyPath(_ sender: Any?) {
        guard let path = fileURL?.path(percentEncoded: false) else { return }
        Self.pasteboard.clearContents()
        Self.pasteboard.setString(path, forType: .string)
    }

    /// Where the file is, or was if it is gone.
    var path: String? { fileURL?.path(percentEncoded: false) ?? restoredName }

    /// The folder of the file, from the home folder: ~/Dev/app.
    var folder: String? {
        path.map { (($0 as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath }
    }

    override var fileURL: URL? {
        didSet {
            guard fileURL != oldValue else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.editor?.languageMayHaveChanged()
                    MainWindow.shared.reload()
                    MainWindow.shared.saveSession()
                }
            }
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
        // Every way to save comes through here, so none can write over the work of another program.
        if operation == .saveOperation, url == fileURL, isChangedOnDisk {
            MainWindow.shared.select(self)
            checkDisk()
            return completionHandler(CocoaError(.userCancelled))
        }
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
        savePanel.nameFieldStringValue = path.map { ($0 as NSString).lastPathComponent } ?? "Untitled.txt"
        return true
    }

    override var shouldRunSavePanelWithAccessoryView: Bool { false }

    override func fileNameExtension(forType typeName: String, saveOperation: NSDocument.SaveOperationType) -> String? {
        fileURL?.pathExtension
    }

    // MARK: - Drafts

    /// Every draft holds the whole text, so a large one is written less often: half a second up to
    /// a million characters, then longer, but never more than five seconds.
    static func draftDelay(length: Int) -> TimeInterval { min(5, max(0.5, Double(length) / 2_000_000)) }

    func textDidChange() {
        guard draftTimer == nil else { return }
        draftTimer = .scheduledTimer(withTimeInterval: Self.draftDelay(length: editor?.content.length ?? 0), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveDraftSoon() }
        }
    }

    private func saveDraftSoon() {
        draftTimer = nil
        guard needsDraft() else { return removeDraft() }
        hasDraft = true
        Self.drafts.save(makeDraft()) { [weak self] error in
            guard let error else { return Self.draftsFail = false }
            guard let self, self.isDocumentEdited else { return }
            if !Self.draftsFail {
                Self.draftsFail = true
                Alerts.show("Unsaved text is not protected now", "Its draft could not be written: \(error.localizedDescription)\nSave your files. SimplePad keeps trying.",
                            on: self.windowForSheet.flatMap { $0.isVisible ? $0 : nil })
            }
            // Keep trying: the disk may be full only for a while.
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                // A file closed in the meantime must not come back as a draft.
                if MainWindow.shared.documents.contains(self) { self.textDidChange() }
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
        // The file is gone, so its text is only here.
        if isFileGone {
            updateChangeCount(.changeDone)
            return true
        }
        // The edited mark comes from undo; compare the text itself so that a missed mark loses nothing.
        if let data = try? format.encode(text), Draft.digest(data) == diskDigest { return false }
        updateChangeCount(.changeDone)
        return true
    }

    private var isFileGone: Bool {
        fileURL.map { !FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) } ?? false
    }

    private func makeDraft() -> Draft {
        Draft(id: draftID, path: path, baseDigest: diskDigest,
              format: format, text: editor?.content ?? initialText as NSString)
    }

    private func removeDraft() {
        draftTimer?.invalidate()
        draftTimer = nil
        guard hasDraft else { return }
        hasDraft = false
        Self.drafts.remove(draftID)
    }

    override func close() {
        if !MainWindow.shared.isQuitting { removeDraft() }
        MainWindow.shared.remove(self) // before super, which would close the shared window
        super.close()
    }

    /// Opens a file of the last session that had no unsaved text.
    static func reopen(_ path: String, id: UUID) {
        let url = URL(filePath: path)
        guard NSDocumentController.shared.document(for: url) == nil else { return }
        _ = try? open(url, id: id)
    }

    /// Reads a file and adds it to the list.
    static func open(_ url: URL, id: UUID = UUID()) throws -> Document {
        let document = try Document(contentsOf: url, ofType: "public.plain-text")
        document.draftID = id
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        return document
    }

    /// Returns false if the draft had already been saved to its file.
    static func restore(_ draft: Draft) -> Bool {
        let document = Document()
        document.draftID = draft.id
        document.hasDraft = true
        document.format = draft.format
        document.diskDigest = draft.baseDigest
        document.initialText = draft.text
        document.fileType = "public.plain-text"
        if let path = draft.path {
            let url = URL(filePath: path)
            if path.hasPrefix("/"), let data = try? Data(contentsOf: url) {
                if (try? draft.format.encode(draft.text)) == data { // saved, but the draft was not removed in time
                    drafts.remove(draft.id)
                    return false
                }
                document.fileURL = url
                // Nobody knows what the text was based on: empty data differs from any digest, so the question comes.
                if draft.baseDigest == nil { document.diskDigest = Data() }
                document.fileModificationDate = modificationDate(url)
            } else {
                // The file is gone: the text stays under the same name until it is saved again.
                document.restoredName = path
                document.displayName = url.lastPathComponent
            }
        }
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.updateChangeCount(.changeDone)
        return true
    }

    // MARK: - Changes by other programs

    override func presentedItemDidChange() {
        super.presentedItemDidChange()
        DispatchQueue.main.async { MainActor.assumeIsolated { self.fileMayHaveChanged() } }
    }

    /// AppKit would close the document together with its unsaved text.
    override func accommodatePresentedItemDeletion(completionHandler: @escaping @Sendable ((any Error)?) -> Void) {
        completionHandler(nil)
        DispatchQueue.main.async { MainActor.assumeIsolated { self.fileMayHaveChanged() } }
    }

    /// AppKit calls it when another program writes the file; unsaved text must not go without a question.
    override func revert(toContentsOf url: URL, ofType typeName: String) throws {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.fileMayHaveChanged() } }
    }

    private func fileMayHaveChanged() {
        guard MainWindow.shared.documents.contains(self) else { return }
        // Some programs replace a file in two steps, so a missing one is looked at again with the next draft.
        if isFileGone { textDidChange() } else { checkDisk() }
    }

    private static func modificationDate(_ url: URL) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.modificationDate] as? Date
    }

    /// A file that is not on the screen is checked when it is selected.
    func checkDisk() {
        guard MainWindow.shared.current === self, let url = fileURL, let known = diskDigest, !isAskingVersion, let data = try? Data(contentsOf: url) else { return }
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

    @objc func goToLine(_ sender: Any?) {
        guard let editor, let window = windowForSheet else { return }
        let field = NSTextField(string: String(editor.currentLine))
        field.frame.size = NSSize(width: 230, height: 24)
        field.setAccessibilityLabel("Line number")
        Alerts.show("Go to Line", "", buttons: ["Go", "Cancel"], field: field, on: window) { answer in
            guard answer == 0 else { return }
            guard let line = Int(field.stringValue.trimmingCharacters(in: .whitespaces)) else { return NSSound.beep() }
            editor.goToLine(line)
        }
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(formatText(_:)) { return language != .plain }
        return super.validateUserInterfaceItem(item)
    }
}
