import AppKit
import Testing
@testable import SimplePad
@testable import SimplePadCore

/// Real documents and windows, a temporary folder instead of the person's files.
@MainActor @Suite(.serialized)
final class DocumentTests {
    let folder: URL
    let type = "public.plain-text"

    init() async throws {
        _ = NSApplication.shared
        await ScreenGuard.install()
        Alerts.show = { alert, _, answer in
            Issue.record("Unexpected alert: \(alert.messageText)\n\(alert.informativeText)")
            answer(-1)
        }
        folder = FileManager.default.temporaryDirectory.appending(path: "SimplePadTests-\(UUID().uuidString)").resolvingSymlinksInPath()
        // Files of the last test may still wait to write a draft. They write it now, into the folder of that test.
        newWindow()
        for document in Self.leftovers { _ = document.saveDraftNow() }
        Self.leftovers = []
        if let last = Self.lastFolder { // before the first test the store is the real one
            _ = Document.drafts.loadSession() // the last write is over
            try? FileManager.default.removeItem(at: last)
        }
        Self.lastFolder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Document.drafts = DraftStore(folder: folder.appending(path: "drafts"))
        for document in NSDocumentController.shared.documents { NSDocumentController.shared.removeDocument(document) }
        Document.reveal = { _ in Issue.record("Unexpected visit to Finder") }
        Document.pasteboard = .withUniqueName()
        Document.askVersion = { _, _ in Issue.record("Unexpected question about versions") }
        let fonts = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Resources/Fonts").standardizedFileURL
        for face in ["Regular", "Bold", "Italic", "BoldItalic"] {
            CTFontManagerRegisterFontsForURL(fonts.appending(path: "JetBrainsMono-\(face).ttf") as CFURL, .process, nil)
        }
    }

    private static var leftovers: [Document] = []
    private static var lastFolder: URL?

    /// Fully transparent: tests must not show anything on the screen of the person at the Mac.
    func newWindow() {
        Self.leftovers += MainWindow.shared.documents
        MainWindow.shared = MainWindow()
        MainWindow.shared.window?.alphaValue = 0
        MainWindow.shared.window?.ignoresMouseEvents = true
    }

    func open(_ name: String, _ content: String) throws -> Document {
        let url = folder.appending(path: name)
        try Data(content.utf8).write(to: url)
        return try open(url)
    }

    func open(_ url: URL) throws -> Document {
        let document = try Document(contentsOf: url, ofType: type)
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        return document
    }

    func type(_ text: String, into document: Document) {
        let view = document.editor!.textView
        view.insertText(text, replacementRange: view.selectedRange())
        endEvent()
    }

    /// Waits for work in the background. A busy machine needs much more time than a fast one.
    func wait(until isDone: () -> Bool) async throws {
        let start = ContinuousClock.now
        while !isDone(), ContinuousClock.now - start < .seconds(20) { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// Undo groups close at the end of an event.
    func endEvent() { RunLoop.main.run(until: Date() + 0.02) }

    func disk(_ name: String) -> String? { try? String(contentsOf: folder.appending(path: name), encoding: .utf8) }
    func save(_ document: Document) async throws { try await document.save(to: document.fileURL!, ofType: type, for: .saveOperation) }
    func drafts() -> [Draft] { Document.drafts.load().drafts }

    /// Forgets everything in memory without closing anything, as a crash does, and starts again.
    func relaunch() -> [Document] {
        for document in NSDocumentController.shared.documents { NSDocumentController.shared.removeDocument(document) }
        newWindow()
        AppDelegate().restoreSession()
        return MainWindow.shared.documents
    }

    var names: [String] { MainWindow.shared.documents.map(\.displayName) }

    /// AppKit closes the files one by one on the way out, even when nothing is unsaved.
    @Test(arguments: [false, true]) func quittingKeepsTheList(edited: Bool) throws {
        let files = [try open("a.md", "a"), try open("b.json", "{}"), try open("c.txt", "c")]
        MainWindow.shared.select(files[1])
        if edited { type("new ", into: files[1]) }
        #expect(AppDelegate().applicationShouldTerminate(NSApp) == .terminateNow)
        for file in files { file.close() }
        let back = relaunch()
        #expect(names == ["a.md", "b.json", "c.txt"])
        #expect(MainWindow.shared.current === back[1])
        #expect(back[1].text == (edited ? "new {}" : "{}"))
    }

    /// Nothing but the transparent main window may reach the screen, whoever asks for it.
    @Test func nothingReachesTheScreen() throws {
        try #require(ScreenGuard.isInstalled)
        let sheet = NSWindow(), panel = NSPanel()
        for attempt in [
            { _ = NSAlert().runModal() },
            { NSAlert().beginSheetModal(for: MainWindow.shared.window!) },
            { _ = NSApp.runModal(for: panel) },
            { MainWindow.shared.window!.beginSheet(sheet) },
            { panel.makeKeyAndOrderFront(nil) },
            { panel.orderFrontRegardless() },
            { NSApp.presentError(CocoaError(.fileNoSuchFile)) },
            { About.show() },
            { Shortcuts.show() },
        ] as [@MainActor () -> Void] {
            let before = ScreenGuard.attempts.count
            withKnownIssue { attempt() }
            #expect(ScreenGuard.attempts.count > before)
        }
        #expect(NSApp.windows.allSatisfy { !$0.isVisible || $0.alphaValue == 0 })
    }

    @Test func unreadableDraftIsReportedAndKept() throws {
        let store = folder.appending(path: "drafts"), broken = store.appending(path: "\(UUID().uuidString).draft")
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        try Data("broken".utf8).write(to: broken)
        var alerts: [String] = []
        Alerts.show = { alert, _, answer in
            alerts.append(alert.messageText + alert.informativeText)
            answer(0)
        }
        #expect(relaunch().isEmpty)
        #expect(alerts.count == 1 && alerts[0].contains(broken.lastPathComponent))
        #expect(FileManager.default.fileExists(atPath: broken.path(percentEncoded: false)))
    }

    @Test func largeDraftsAreRarer() {
        #expect(Document.draftDelay(length: 0) == 0.5 && Document.draftDelay(length: 1_000_000) == 0.5)
        #expect(Document.draftDelay(length: 4_000_000) == 2 && Document.draftDelay(length: 50_000_000) == 5)
    }

    @Test func aboutNamesTheAuthorAndLinks() {
        let credits = About.credits
        #expect(credits.string.contains("Igor Markin"))
        let place = (credits.string as NSString).range(of: "github.com")
        #expect(credits.attribute(.link, at: place.location, effectiveRange: nil) as? URL == About.link)
    }

    @Test func savesOnlyOnCommand() async throws {
        let document = try open("a.txt", "старый")
        type("שלום new ", into: document)
        try await wait { !drafts().isEmpty }
        #expect(disk("a.txt") == "старый")
        #expect(drafts().map(\.text) == ["שלום new старый"])
        try await save(document)
        #expect(disk("a.txt") == "שלום new старый")
        #expect(drafts().isEmpty)
        #expect(!document.isDocumentEdited)
        document.close()
    }

    @Test func typingAfterSaveIsNotLost() async throws {
        let document = try open("a.txt", "")
        type("a", into: document)
        try await save(document)
        type("b", into: document)
        #expect(document.isDocumentEdited)
        try await wait { drafts().map(\.text) == ["ab"] }
        #expect(drafts().map(\.text) == ["ab"])
        document.close()
    }

    @Test func crashKeepsText() async throws {
        let named = try open("a.md", "one")
        type("two ", into: named)
        let untitled = Document()
        untitled.makeWindowControllers()
        untitled.showWindows()
        type("без имени", into: untitled)
        try await wait { drafts().count == 2 }
        // Nothing is closed or flushed here: only the files on disk are left, as after a crash.
        let restored = relaunch()
        #expect(Set(restored.map(\.text)) == ["two one", "без имени"])
        let again = try #require(restored.first { $0.fileURL != nil })
        #expect(again.fileURL?.lastPathComponent == "a.md")
        #expect(again.isDocumentEdited)
        #expect(disk("a.md") == "one")
        try await save(again)
        #expect(disk("a.md") == "two one")
        #expect(drafts().map(\.text) == ["без имени"])
        restored.forEach { $0.close() }
        #expect(drafts().isEmpty)
    }

    @Test func quitKeepsTextWithoutQuestions() throws {
        final class Reply: NSObject {
            var value: Bool?
            @objc func controller(_ c: NSDocumentController, didReviewAll ok: Bool, contextInfo: UnsafeMutableRawPointer?) { value = ok }
        }
        let clean = try open("clean.txt", "c")
        let document = try open("a.txt", "x")
        type("only a moment ago ", into: document)
        // `shared` is another controller in tests, so this one gets the documents by hand.
        let controller = DocumentController()
        controller.addDocument(clean)
        controller.addDocument(document)
        let reply = Reply()
        controller.reviewUnsavedDocuments(withAlertTitle: nil, cancellable: true, delegate: reply,
                                          didReviewAllSelector: #selector(Reply.controller(_:didReviewAll:contextInfo:)), contextInfo: nil)
        #expect(reply.value == true)
        // The system closes every document before the app exits.
        document.close()
        clean.close()
        #expect(drafts().map(\.text) == ["only a moment ago x"])
        #expect(relaunch().map(\.text) == ["c", "only a moment ago x"])
    }

    @Test func fullDiskIsReported() throws {
        let document = try open("a.txt", "x")
        type("y", into: document)
        let blocked = folder.appending(path: "file")
        try Data().write(to: blocked)
        Document.drafts = DraftStore(folder: blocked.appending(path: "drafts"))
        #expect(!document.saveDraftNow())
        document.close()
    }

    @Test func missingFileComesBackWithoutPath() throws {
        let document = try open("gone.json", "{}")
        type(" ", into: document)
        #expect(document.saveDraftNow())
        try FileManager.default.removeItem(at: folder.appending(path: "gone.json"))
        let restored = relaunch()
        #expect(restored.map(\.text) == [" {}"])
        #expect(restored[0].fileURL == nil)
        #expect(restored[0].displayName == "gone.json")
        #expect(restored[0].language == .json)
        #expect(restored[0].saveDraftNow() && drafts().count == 1)
        document.close()
        restored[0].close()
    }

    @Test(arguments: [true, false]) func otherProgramChangesFile(_ keepsWindow: Bool) async throws {
        let document = try open("a.txt", "x")
        type("mine ", into: document)
        try Data("theirs".utf8).write(to: folder.appending(path: "a.txt"))
        var questions = 0
        Document.askVersion = { _, answer in
            questions += 1
            answer(keepsWindow)
        }
        document.checkDisk()
        document.checkDisk()
        #expect(questions == 1)
        #expect(document.text == (keepsWindow ? "mine x" : "theirs"))
        #expect(document.isDocumentEdited == keepsWindow)
        if !keepsWindow {
            document.undoManager?.undo()
            #expect(document.text == "mine x")
        }
        try await save(document)
        #expect(disk("a.txt") == "mine x")
        document.close()
    }

    @Test func draftOfChangedFileAsks() async throws {
        let document = try open("a.txt", "x")
        type("mine ", into: document)
        #expect(document.saveDraftNow())
        try Data("theirs".utf8).write(to: folder.appending(path: "a.txt"))
        var asked = 0
        Document.askVersion = { _, answer in
            asked += 1
            answer(true)
        }
        let restored = relaunch()
        try await wait { asked > 0 }
        #expect(asked == 1)
        #expect(restored.map(\.text) == ["mine x"])
        document.close()
        restored[0].close()
    }

    @Test func encodingAndLineEndingsSurvive() async throws {
        let url = folder.appending(path: "win.txt")
        let data = "Привет, это старый файл.\r\nВторая строка, ещё.\r\n".data(using: .windowsCP1251)!
        try data.write(to: url)
        let document = try open(url)
        try await save(document)
        #expect(try Data(contentsOf: url) == data)
        Document.askUTF8 = { _ in false }
        type("👋", into: document)
        await #expect(throws: (any Error).self) { try await save(document) }
        #expect(try Data(contentsOf: url) == data)
        #expect(document.isDocumentEdited)
        Document.askUTF8 = { _ in true }
        try await save(document)
        #expect(disk("win.txt") == "👋Привет, это старый файл.\r\nВторая строка, ещё.\r\n")
        document.close()
    }

    @Test func keepsPermissions() async throws {
        let document = try open("run.sh", "x")
        let path = folder.appending(path: "run.sh").path
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        type("y", into: document)
        try await save(document)
        #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o755)
        document.close()
    }

    @Test func formatIsOneUndoStep() async throws {
        let document = try open("a.json", #"{"а":[1,2]}"#)
        let view = document.editor!.textView
        view.setSelectedRange(NSRange(location: 8, length: 0)) // before “2”
        document.formatText(nil)
        endEvent()
        #expect(document.text == "{\n  \"а\": [\n    1,\n    2\n  ]\n}\n")
        #expect((document.text as NSString).substring(from: view.selectedRange().location).hasPrefix("\n    2"))
        document.undoManager?.undo()
        #expect(document.text == #"{"а":[1,2]}"#)
        document.close()
    }

    @Test func wrongJSONStaysUntouched() throws {
        let document = try open("a.json", #"{"a":[1,2}"#)
        document.formatText(nil)
        endEvent()
        #expect(document.text == #"{"a":[1,2}"#)
        #expect(!document.isDocumentEdited)
        document.close()
    }

    /// Plain text files and new files count as Markdown; the name given at the first save decides anew.
    @Test func textAndNewFilesAreMarkdown() async throws {
        let text = "# Title\n\n- `code`   \n\n\n\nend\n"
        func headingStyle(_ document: Document, _ expected: Int = 0) async throws -> Int {
            func style() -> Int { document.editor!.textView.textStorage!.attribute(TextLook.styleKey, at: 2, effectiveRange: nil) as? Int ?? -1 }
            if expected == 0 { try await Task.sleep(for: .milliseconds(300)) } // it must not come later either
            try await wait { max(style(), 0) == expected }
            return style()
        }
        let heading = Int(Style([.strong, .name]).rawValue)
        let format = NSMenuItem(title: "", action: #selector(Document.formatText(_:)), keyEquivalent: "")
        for name in ["a.txt", "B.TXT"] {
            let document = try open(name, text)
            #expect(try await headingStyle(document, heading) == heading && document.validateUserInterfaceItem(format))
            #expect(!document.isDocumentEdited && disk(name) == text, "highlighting must not touch the file")
            document.formatText(nil)
            endEvent()
            #expect(document.text == "# Title\n\n- `code`\n\nend\n")
            document.close()
        }
        for name in ["a.log", "a.conf", "Makefile"] {
            let document = try open(name, text)
            #expect(try await headingStyle(document) <= 0 && !document.validateUserInterfaceItem(format))
            document.close()
        }
        let new = newDocument(text)
        #expect(try await headingStyle(new, heading) == heading && new.validateUserInterfaceItem(format))
        try await new.save(to: folder.appending(path: "new.txt"), ofType: type, for: .saveAsOperation)
        #expect(try await headingStyle(new, heading) == heading && disk("new.txt") == text)
        try await new.save(to: folder.appending(path: "new.log"), ofType: type, for: .saveAsOperation)
        #expect(try await headingStyle(new) <= 0 && disk("new.log") == text)
        new.close()
    }

    /// Presses the real key, through the key bindings of the system.
    func pressReturn(_ document: Document, shift: Bool = false) { press("\r", 36, document, shift: shift) }
    func pressTab(_ document: Document, shift: Bool = false) { press(shift ? "\u{19}" : "\t", 48, document, shift: shift) }

    func press(_ key: String, _ code: UInt16, _ document: Document, shift: Bool) {
        let window = MainWindow.shared.window!
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [], timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: key,
                                     charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!
        document.editor!.textView.keyDown(with: event)
        endEvent()
    }

    @Test func returnContinuesList() throws {
        for document in [try open("a.md", ""), try open("a.txt", ""), newDocument("")] {
            MainWindow.shared.select(document) // keys go to the file on the screen
            type("тест\n- один", into: document)
            pressReturn(document)
            type("два", into: document)
            pressReturn(document)
            #expect(document.text == "тест\n- один\n- два\n- ")
            pressReturn(document) // an empty item ends the list
            #expect(document.text == "тест\n- один\n- два\n")
            #expect(document.editor!.textView.selectedRange().location == document.text.utf16.count)
            pressReturn(document)
            #expect(document.text == "тест\n- один\n- два\n\n")
            type("1. a", into: document)
            pressReturn(document, shift: true)
            #expect(document.text.hasSuffix("\n1. a\n"))
            document.close()
        }
    }

    @Test func returnInListCanBeUndone() async throws {
        let document = try open("a.md", "")
        let view = document.editor!.textView
        type("- [x] один", into: document)
        pressReturn(document)
        type("два", into: document)
        #expect(document.text == "- [x] один\n- [ ] два")
        document.undoManager?.undo()
        #expect(document.text == "- [x] один\n- [ ] ")
        document.undoManager?.undo()
        #expect(document.text == "- [x] один")
        document.undoManager?.redo()
        pressReturn(document)
        #expect(document.text == "- [x] один\n")
        document.undoManager?.undo()
        #expect(document.text == "- [x] один\n- [ ] ")
        // In the middle the rest moves to the new item, and a selection is replaced.
        view.setSelectedRange(NSRange(location: 8, length: 1))
        pressReturn(document)
        #expect(document.text == "- [x] од\n- [ ] н\n- [ ] ")
        #expect(view.selectedRange() == NSRange(location: 15, length: 0))
        #expect(document.saveDraftNow() && drafts().map(\.text) == [document.text])
        document.close()
    }

    @Test func returnIsOrdinaryElsewhere() async throws {
        for (name, text) in [("a.json", "- a"), ("a.log", "- a"), ("a.md", "```\n- a"), ("b.md", "- x\n\n~~~\n1. a"), ("c.md", "text")] {
            let document = try open(name, text)
            let view = document.editor!.textView
            for waits in [false, true] { // before and after the kinds of lines are known
                if waits { try await Task.sleep(for: .milliseconds(250)) }
                let before = document.text
                view.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
                pressReturn(document)
                #expect(document.text == text + "\n" + before.dropFirst(text.count), "\(name)")
            }
            document.close()
        }
        let document = try open("d.md", "```\ncode\n```\n- a") // after a block a list is a list again
        document.editor!.textView.setSelectedRange(NSRange(location: 16, length: 0))
        pressReturn(document)
        #expect(document.text.hasSuffix("- a\n- "))
        document.close()
    }

    @Test func tabMovesListItems() async throws {
        for document in [try open("a.md", ""), try open("a.txt", ""), newDocument("")] {
            MainWindow.shared.select(document)
            let view = document.editor!.textView
            type("1. один\n2. שתיים", into: document)
            pressTab(document)
            #expect(document.text == "1. один\n   1. שתיים")
            #expect(view.selectedRange() == NSRange(location: 19, length: 0))
            pressTab(document) // there is nothing to go under
            #expect(document.text == "1. один\n   1. שתיים")
            pressReturn(document)
            type("three", into: document)
            pressTab(document, shift: true)
            #expect(document.text == "1. один\n   1. שתיים\n2. three")
            #expect(view.selectedRange().location == document.text.utf16.count)
            document.undoManager?.undo()
            #expect(document.text == "1. один\n   1. שתיים\n   2. three")
            document.undoManager?.redo()
            #expect(document.text == "1. один\n   1. שתיים\n2. three")
            // The selection stays on the same text.
            view.setSelectedRange((document.text as NSString).range(of: "שתיים\n2. thr"))
            pressTab(document, shift: true)
            #expect(document.text == "1. один\n2. שתיים\n2. three")
            #expect((document.text as NSString).substring(with: view.selectedRange()) == "שתיים\n2. thr")
            #expect(document.saveDraftNow() && drafts().contains { $0.text == document.text })
            document.close()
        }
    }

    @Test func tabKeepsTheLook() async throws {
        let document = try open("a.md", "- a\n- **bold**\n- c")
        let view = document.editor!.textView
        try await wait { view.textStorage!.attribute(TextLook.styleKey, at: 8, effectiveRange: nil) as? Int == Int(Style.strong.rawValue) }
        view.setSelectedRange(NSRange(location: 4, length: 11)) // ends at the start of a line
        pressTab(document)
        #expect(document.text == "- a\n  - **bold**\n- c")
        let place = (document.text as NSString).range(of: "bold").location
        #expect(view.textStorage!.attribute(TextLook.styleKey, at: place, effectiveRange: nil) as? Int == Int(Style.strong.rawValue))
        #expect(view.selectedRange() == NSRange(location: 4, length: 13))
        document.close()
    }

    @Test func tabIsOrdinaryElsewhere() async throws {
        for (name, text) in [("a.json", "- a"), ("a.log", "- a\n- b"), ("a.md", "```\n- a\n- b"), ("c.md", "text"), ("d.md", "- a\n\n~~~\n- b")] {
            let document = try open(name, text)
            for (count, waits) in [false, true].enumerated() { // before and after the kinds of lines are known
                if waits { try await Task.sleep(for: .milliseconds(250)) }
                document.editor!.textView.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
                pressTab(document)
                #expect(document.text == text + String(repeating: "\t", count: count + 1), "\(name)")
            }
            document.close()
        }
    }

    @Test func goesToLine() throws {
        let document = try open("a.log", (1...3000).map { "line \($0)" }.joined(separator: "\n"))
        let view = document.editor!.textView
        MainWindow.shared.window!.contentView!.layoutSubtreeIfNeeded()
        func go(_ answer: String, button: Int = 0) -> String {
            var shown = ""
            Alerts.show = { alert, window, reply in
                #expect(window === MainWindow.shared.window && alert.buttons.map(\.title) == ["Go", "Cancel"])
                let field = alert.accessoryView as! NSTextField
                #expect(alert.window.initialFirstResponder === field)
                shown = field.stringValue
                field.stringValue = answer
                reply(button)
            }
            #expect(NSApp.sendAction(#selector(Document.goToLine(_:)), to: document, from: nil))
            return shown
        }
        func line() -> String { (document.text as NSString).substring(with: (document.text as NSString).lineRange(for: view.selectedRange())).trimmingCharacters(in: .newlines) }
        #expect(go("2000") == "1" && line() == "line 2000")
        let caret = view.layoutManager!.boundingRect(forGlyphRange: NSRange(location: view.selectedRange().location, length: 1), in: view.textContainer!)
        #expect(abs(caret.midY - view.visibleRect.midY) < 40)
        #expect(go("5", button: 1) == "2000" && line() == "line 2000")
        #expect(go("abc") == "2000" && line() == "line 2000")
        #expect(go("99999") == "2000" && line() == "line 3000")
        #expect(go("0") == "3000" && line() == "line 1")
        document.close()
        let empty = newDocument("")
        MainWindow.shared.select(empty)
        empty.editor!.goToLine(7)
        #expect(empty.editor!.currentLine == 1)
        empty.close()
    }

    @Test func recentFilesInTheMenu() throws {
        let recent = RecentFiles(), menu = NSMenu()
        let old = RecentFiles.urls
        defer { RecentFiles.urls = old }
        RecentFiles.urls = { [] }
        recent.menuNeedsUpdate(menu)
        #expect(menu.items.map(\.title) == ["Clear Menu"])
        let home = FileManager.default.homeDirectoryForCurrentUser
        RecentFiles.urls = { [home.appending(path: "Dev/a b.md"), URL(filePath: "/tmp/א.txt")] }
        recent.menuNeedsUpdate(menu)
        recent.menuNeedsUpdate(menu)
        #expect(menu.items.map(\.title) == ["a b.md", "א.txt", "", "Clear Menu"])
        #expect(menu.items.map(\.subtitle) == ["~/Dev", "/tmp", nil, nil])
        #expect(menu.items[0].target === recent && menu.items[3].action == #selector(NSDocumentController.clearRecentDocuments(_:)))
        let file = MainMenu.make().item(withTitle: "File")!.submenu!
        #expect(file.item(withTitle: "Open Recent")?.submenu?.delegate is RecentFiles)
    }

    @Test func shortcutsAreComplete() {
        let sections = Shortcuts.sections
        #expect(sections.map(\.title) == ["SimplePad", "File", "Edit", "View", "Window", "Help", "Markdown Lists"])
        let keys = sections.flatMap(\.rows).map(\.keys)
        #expect(Set(keys).count == keys.count) // no key does two things
        for key in ["⌘N", "⇧⌘T", "⇧⌘S", "⌥⌘F", "⌘L", "⇧⌘F", "⌘+", "⌘-", "⌃⇥", "⌃⇧⇥", "⌘/", "⌥⌘H", "↩", "⇧↩", "⇥", "⇧⇥"] {
            #expect(keys.contains(key), "\(key)")
        }
        // Everything is in the window, and nothing is cut.
        let panel = Shortcuts.makePanel()
        panel.contentView!.layoutSubtreeIfNeeded()
        func labels(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(labels) }
        let shown = labels(panel.contentView!)
        #expect(Set(shown.map(\.stringValue)) == Set(sections.flatMap { [$0.title] + $0.rows.flatMap { [$0.keys, $0.action] } }))
        #expect(shown.allSatisfy { $0.frame.width >= $0.intrinsicContentSize.width && panel.contentView!.bounds.contains($0.convert($0.bounds, to: nil)) })
        // Rows stand evenly in both columns.
        let left = shown.map { $0.convert($0.bounds, to: nil) }.filter { $0.minX < 60 }.map(\.midY).sorted()
        #expect(zip(left, left.dropFirst()).allSatisfy { $1 - $0 < 45 })
        #expect(shown.map { $0.convert($0.bounds, to: nil).minY }.min()! >= 20)
        #expect(!panel.isVisible)
    }

    /// A list of 20,000 items moves at once and comes back in one step.
    @Test func tabInLongList() throws {
        let text = (1...20_000).map { "- item \($0)" }.joined(separator: "\n")
        let document = try open("a.md", text)
        document.editor!.textView.setSelectedRange(NSRange(location: 9, length: text.utf16.count - 9))
        let before = clock() // processor time: other programs on a busy machine do not count
        pressTab(document)
        let time = Double(clock() - before) / Double(CLOCKS_PER_SEC)
        #expect(document.text == text.replacingOccurrences(of: "\n- ", with: "\n  - "))
        #expect(time < 2, "\(time) s")
        document.undoManager?.undo()
        #expect(document.text == text)
        document.close()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SIMPLEPAD_SNAPSHOTS"] != nil)) func shortcutsSnapshot() throws {
        let out = URL(filePath: ProcessInfo.processInfo.environment["SIMPLEPAD_SNAPSHOTS"]!)
        for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            let panel = Shortcuts.makePanel()
            panel.appearance = NSAppearance(named: appearance)
            let view = panel.contentView!.superview!
            view.layoutSubtreeIfNeeded()
            let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: out.appending(path: "shortcuts-\(name).png"))
        }
    }

    @Test func highlightFollowsTyping() async throws {
        let document = try open("a.md", "**bold**\n\n```\n**code**\n```\n")
        let storage = document.editor!.textView.textStorage!
        func style(_ text: String) -> Int {
            storage.attribute(TextLook.styleKey, at: (storage.string as NSString).range(of: text).location, effectiveRange: nil) as? Int ?? -1
        }
        try await wait { style("bold") == Int(Style.strong.rawValue) && style("code") == Int(Style.code.rawValue) }
        #expect(style("bold") == Int(Style.strong.rawValue))
        #expect(style("code") == Int(Style.code.rawValue))
        // Closing the block earlier turns the code into text.
        document.editor!.textView.setSelectedRange((storage.string as NSString).range(of: "**code"))
        type("```\n**code", into: document)
        try await wait { style("code") == Int(Style.strong.rawValue) }
        #expect(style("code") == Int(Style.strong.rawValue))
        document.close()
    }

    @Test func pasteIsPlainAndNormalized() throws {
        let document = try open("a.txt", "")
        let board = NSPasteboard.withUniqueName()
        board.setString("a\r\nb “q” -- c", forType: .string)
        #expect(document.editor!.textView.readSelection(from: board, type: .string))
        #expect(document.text == "a\nb “q” -- c")
        document.close()
    }

    @Test func findAndReplace() throws {
        let board = NSPasteboard(name: .find)
        let old = board.string(forType: .string)
        defer {
            board.clearContents()
            if let old { board.setString(old, forType: .string) }
        }
        let document = try open("a.txt", "кот שלום кот cat שלום")
        document.showWindows()
        let view = document.editor!.textView
        func perform(_ action: NSTextFinder.Action) {
            let item = NSMenuItem()
            item.tag = action.rawValue
            view.performTextFinderAction(item)
            endEvent()
        }
        view.setSelectedRange(NSRange(location: 4, length: 4))
        perform(.setSearchString)
        perform(.nextMatch)
        #expect(view.selectedRange() == NSRange(location: 17, length: 4))

        perform(.showReplaceInterface)
        let scrollView = view.enclosingScrollView!
        #expect(scrollView.isFindBarVisible)
        func fields(_ view: NSView) -> [NSTextField] {
            view.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? fields($0) }
        }
        let field = try #require(fields(scrollView.findBarView!).last { $0.isEditable && !($0 is NSSearchField) })
        field.stringValue = "мир"
        perform(.replaceAll)
        #expect(document.text == "кот мир кот cat мир")
        document.undoManager?.undo()
        #expect(document.text == "кот שלום кот cat שלום")
        document.close()
    }

    @Test func fontsPerScript() throws {
        let document = try open("a.txt", "Latin Кириллица עברית")
        document.showWindows()
        let storage = document.editor!.textView.textStorage!
        func font(_ i: Int) -> String { (storage.attribute(.font, at: i, effectiveRange: nil) as! NSFont).fontName }
        #expect(font(0) == "JetBrainsMono-Regular")
        #expect(font(8) == "JetBrainsMono-Regular")
        #expect(!font(17).hasPrefix("JetBrains"))
        document.close()
    }

    @Test func hebrewLinesStartAtTheRight() throws {
        let document = try open("a.txt", "abc\nשלום\nпривет\n")
        document.showWindows()
        let view = document.editor!.textView
        func direction(_ i: Int) -> NSWritingDirection {
            (view.textStorage!.attribute(.paragraphStyle, at: i, effectiveRange: nil) as! NSParagraphStyle).baseWritingDirection
        }
        #expect(direction(0) == .natural && direction(5) == .rightToLeft && direction(10) == .natural)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        type("עברית ", into: document)
        #expect(direction(2) == .rightToLeft)
        #expect(document.text == "עברית abc\nשלום\nпривет\n")
        document.close()
    }

    @Test func filesShareOneWindow() async throws {
        let first = try open("a.txt", "one"), second = try open("b.txt", "two")
        let window = MainWindow.shared
        #expect(names == ["a.txt", "b.txt"])
        #expect(window.current === second && window.window?.title == "b.txt")
        type("x", into: second)
        #expect(first.text == "one" && second.text == "xtwo")
        #expect(!first.isDocumentEdited && second.isDocumentEdited)
        #expect(window.window!.isDocumentEdited)
        window.step(1)
        #expect(window.current === first && first.windowControllers == [window] && second.windowControllers.isEmpty)
        #expect(!window.window!.isDocumentEdited)
        #expect(window.window!.firstResponder === first.editor!.textView)
        // Saving, undo and drafts work for a file that is not on the screen.
        #expect(second.saveDraftNow() && drafts().map(\.text) == ["xtwo"])
        try await save(second)
        #expect(disk("b.txt") == "xtwo")

        try FileManager.default.createDirectory(at: folder.appending(path: "sub"), withIntermediateDirectories: true)
        let same = try open("sub/a.txt", "three")
        #expect(names == ["a.txt", "b.txt", "a.txt"])
        let home = (folder.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
        #expect((0..<3).map { cell($0).folder.stringValue } == [home, home, home + "/sub"])
        first.close()
        #expect(names == ["b.txt", "a.txt"] && window.current === same)
        same.close()
        #expect(window.current === second)
        window.hideWindow(nil)
        #expect(names == ["b.txt"] && !window.window!.isVisible)
        second.close()
        #expect(names.isEmpty)
    }

    @Test func closingFileWithoutEditsAsksNothing() throws {
        _ = try open("a.txt", "one")
        let second = try open("b.txt", "two")
        MainWindow.shared.window!.performClose(nil)
        endEvent()
        #expect(names == ["a.txt"])
        #expect(!NSDocumentController.shared.documents.contains(second))
    }

    /// The cell of a row, laid out as on the screen.
    func cell(_ row: Int) -> FileCell {
        MainWindow.shared.window!.contentView!.layoutSubtreeIfNeeded()
        return MainWindow.shared.list.view(atColumn: 0, row: row, makeIfNecessary: true) as! FileCell
    }

    func newDocument(_ text: String) -> Document {
        let document = Document()
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        if !text.isEmpty { type(text, into: document) }
        return document
    }

    @Test func crossClosesFileWithoutShowingIt() throws {
        let first = try open("a.txt", "one"), second = try open("b.txt", "two")
        let window = MainWindow.shared
        #expect(cell(0).closeButton.isHidden && cell(1).closeButton.isHidden)
        let row = window.list.rowView(atRow: 0, makeIfNecessary: true) as! FileRow
        row.isHovered = true
        #expect(!cell(0).closeButton.isHidden && cell(1).closeButton.isHidden)
        let button = cell(0).closeButton, content = window.window!.contentView!
        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        #expect(content.hitTest(content.superview!.convert(center, from: nil)) === button, "a click must reach the cross")
        nonisolated(unsafe) var switches = 0
        let watch = window.observe(\.document) { _, _ in switches += 1 }
        cell(0).closeButton.performClick(nil)
        endEvent()
        watch.invalidate()
        #expect(names == ["b.txt"] && window.current === second && switches == 0)
        #expect(!NSDocumentController.shared.documents.contains(first))
        #expect(disk("a.txt") == "one")
    }

    /// The question of the system about unsaved text, with each of its answers.
    @Test(arguments: ["Save", "Don’t Save", "Cancel"]) func crossAsksAboutUnsavedText(answer: String) async throws {
        let first = try open("a.txt", "one")
        type("new ", into: first)
        let second = try open("b.txt", "two")
        #expect(cell(0).mark.stringValue == "●" && cell(1).mark.stringValue == "")
        ScreenGuard.answer = answer
        defer { ScreenGuard.answer = nil }
        cell(0).closeButton.performClick(nil)
        let isShown = MainWindow.shared.current === first
        #expect(isShown && names.count == 2, "the question comes with its file on the screen")
        try await wait { ScreenGuard.answer == nil && (answer == "Cancel" || names.count == 1) }
        #expect(ScreenGuard.answer == nil, "nobody asked")
        #expect(names == (answer == "Cancel" ? ["a.txt", "b.txt"] : ["b.txt"]))
        #expect(disk("a.txt") == (answer == "Save" ? "new one" : "one"))
        #expect(first.text == "new one" && second.text == "two")
        if answer == "Cancel" { #expect(first.isDocumentEdited && first.saveDraftNow() && drafts().map(\.text) == ["new one"]) }
        for document in MainWindow.shared.documents { document.close() }
    }

    @Test func closedFilesReopenFromTheLast() throws {
        let window = MainWindow.shared
        #expect(!window.canReopenClosedFile)
        for name in ["a.txt", "b.txt", "c.txt", "d.txt"] { _ = try open(name, name) }
        newDocument("").close() // it never was a file, so there is nothing to bring back
        for document in window.documents { document.close() }
        #expect(names.isEmpty && window.canReopenClosedFile)
        try FileManager.default.removeItem(at: folder.appending(path: "c.txt"))
        var alerts: [String] = []
        Alerts.show = { alert, _, answer in
            alerts.append(alert.messageText)
            answer(0)
        }
        window.reopenClosedFile()
        #expect(names == ["d.txt"] && window.current?.text == "d.txt" && window.window!.isVisible)
        window.reopenClosedFile()
        #expect(names == ["d.txt"] && alerts == ["“c.txt” could not be opened"])
        _ = try open("b.txt", "b.txt") // already open, so the next one comes back
        window.reopenClosedFile()
        #expect(names == ["d.txt", "b.txt", "a.txt"] && window.current?.displayName == "a.txt")
        #expect(!window.canReopenClosedFile)
        // Quitting closes the files too, but not on purpose.
        #expect(AppDelegate().applicationShouldTerminate(NSApp) == .terminateNow)
        for document in window.documents { document.close() }
        #expect(!window.canReopenClosedFile)
    }

    @Test func menuActsOnItsFileOnly() async throws {
        let first = try open("a b.txt", "one"), second = try open("b.txt", "two")
        type("new ", into: second)
        MainWindow.shared.select(first)
        type("x", into: first)
        let untitled = newDocument("text")
        func press(_ title: String, _ document: Document) {
            let item = MainWindow.shared.fileMenu(document).first { $0.title == title }!
            #expect(NSApp.sendAction(item.action!, to: item.target, from: item))
        }
        func enabled(_ document: Document) -> [String] {
            MainWindow.shared.fileMenu(document).filter { $0.isEnabled && !$0.isSeparatorItem }.map(\.title)
        }
        #expect(enabled(first) == ["Close", "Save", "Reveal in Finder", "Copy Path"])
        #expect(enabled(untitled) == ["Close", "Save"])
        #expect(cell(2).folder.stringValue == "Not saved yet")

        press("Save", second)
        try await wait { disk("b.txt") == "new two" && !second.isDocumentEdited }
        #expect(disk("b.txt") == "new two" && !second.isDocumentEdited)
        #expect(disk("a b.txt") == "one" && first.isDocumentEdited)
        press("Copy Path", first)
        #expect(Document.pasteboard.string(forType: .string) == folder.path(percentEncoded: false) + "/a b.txt")
        var revealed: [URL] = []
        Document.reveal = { revealed.append($0) }
        press("Reveal in Finder", first)
        #expect(revealed == [first.fileURL])
        press("Close", second)
        endEvent()
        #expect(MainWindow.shared.documents == [first, untitled] && MainWindow.shared.current === untitled)
        for document in [first, untitled] { document.close() }
    }

    @Test func pathsBeginAtTheHomeFolder() throws {
        let document = try open("a.txt", "one")
        for (path, folder) in [("/Dev/app/config/a.txt", "~/Dev/app/config"), ("/a.txt", "~")] {
            document.fileURL = URL(filePath: NSHomeDirectory() + path) // nothing is written there
            #expect(document.folder == folder)
        }
        document.fileURL = URL(filePath: "/etc/hosts")
        #expect(document.folder == "/etc")
        document.close()
    }

    @Test func rightClickFindsTheFileUnderThePointer() throws {
        let first = try open("a.txt", "one"), second = try open("b.txt", "two")
        let list = MainWindow.shared.list
        MainWindow.shared.window!.contentView!.layoutSubtreeIfNeeded()
        func targets(at point: NSPoint) -> [Document?] {
            let event = NSEvent.mouseEvent(with: .rightMouseDown, location: list.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                           windowNumber: list.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            guard let menu = list.menu(for: event) else { return [] }
            MainWindow.shared.menuNeedsUpdate(menu)
            return menu.items.filter { !$0.isSeparatorItem }.map { $0.target as? Document }
        }
        let row = list.rect(ofRow: 0)
        #expect(targets(at: NSPoint(x: row.midX, y: row.midY)) == [first, first, first, first])
        #expect(targets(at: NSPoint(x: row.midX, y: list.rect(ofRow: 1).maxY + 40)).isEmpty)
        #expect(MainWindow.shared.current === second)
    }

    /// Another program changed a file that is not on the screen: Save must not write over it.
    @Test func menuSaveKeepsChangesOfOthers() async throws {
        let first = try open("a.txt", "one")
        type("mine ", into: first)
        _ = try open("b.txt", "two")
        try Data("theirs".utf8).write(to: folder.appending(path: "a.txt"))
        var asked: [Document] = []
        Document.askVersion = { document, _ in asked.append(document) }
        first.saveFile(nil)
        try await wait { !asked.isEmpty }
        #expect(asked == [first] && MainWindow.shared.current === first)
        #expect(disk("a.txt") == "theirs" && first.text == "mine one")
        first.close()
    }

    /// Puts “theirs” into the file of a document that has a draft, while the app is closed, and starts the app with another file.
    func relaunchAfterChange() throws -> Document {
        let first = try open("a.txt", "one")
        type("mine ", into: first)
        _ = try open("b.txt", "two")
        #expect(first.saveDraftNow())
        try Data("theirs".utf8).write(to: folder.appending(path: "a.txt"))
        let restored = relaunch()
        #expect(MainWindow.shared.current === restored[1])
        return restored[0]
    }

    @Test func crossKeepsChangesOfOthers() async throws {
        let document = try relaunchAfterChange()
        var answers: [(Bool) -> Void] = []
        Document.askVersion = { answers.append($1) }
        cell(0).closeButton.performClick(nil) // a question about unsaved text would fail the test
        try await Task.sleep(for: .milliseconds(300))
        #expect(answers.count == 1 && MainWindow.shared.current === document)
        #expect(disk("a.txt") == "theirs" && document.text == "mine one" && names.count == 2)
        answers[0](true)
        try await save(document)
        #expect(disk("a.txt") == "mine one")
    }

    /// Whatever asks for it, a save never goes over a version that nobody has seen.
    @Test func saveKeepsChangesOfOthers() async throws {
        let document = try relaunchAfterChange()
        var asked = 0
        Document.askVersion = { _, _ in asked += 1 }
        await #expect(throws: CocoaError.self) { try await save(document) }
        #expect(asked == 1 && disk("a.txt") == "theirs" && document.isDocumentEdited)
    }

    /// The file is away at one launch and comes back changed at the next one.
    @Test(arguments: [false, true]) func returnedFileIsCompared(oldDraft: Bool) async throws {
        let url = folder.appending(path: "a.txt")
        type("mine ", into: try open("a.txt", "one"))
        #expect(MainWindow.shared.current!.saveDraftNow())
        try FileManager.default.removeItem(at: url)
        #expect(relaunch()[0].saveDraftNow())
        if oldDraft { // earlier builds forgot what the text was based on
            var draft = drafts()[0]
            draft.baseDigest = nil
            try Document.drafts.saveNow(draft)
        }
        try Data("theirs".utf8).write(to: url)
        var asked = 0
        Document.askVersion = { _, _ in asked += 1 }
        let document = relaunch()[0]
        await #expect(throws: CocoaError.self) { try await save(document) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(asked == 1 && disk("a.txt") == "theirs" && document.text == "mine one")
    }

    @Test func textOfDeletedFileStays() async throws {
        let document = try open("a.txt", "one")
        #expect(document.saveDraftNow() && drafts().isEmpty)
        try FileManager.default.removeItem(at: folder.appending(path: "a.txt"))
        document.presentedItemDidChange()
        try await wait { document.isDocumentEdited && !drafts().isEmpty }
        #expect(document.isDocumentEdited && drafts().map(\.text) == ["one"])
        #expect(relaunch().map(\.text) == ["one"])
    }

    /// Writes or deletes as well-behaved programs do, which tells AppKit about it first.
    func coordinate(_ options: NSFileCoordinator.WritingOptions, _ url: URL, _ work: @escaping @Sendable (URL) -> Void) async {
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: nil, byAccessor: work)
                done.resume()
            }
        }
        try? await Task.sleep(for: .seconds(1))
        try? await wait { MainWindow.shared.documents.allSatisfy { !$0.isDocumentEdited } || !drafts().isEmpty }
    }

    @Test(arguments: [false, true]) func coordinatedWriteAsks(edited: Bool) async throws {
        let document = try open("a.txt", "one")
        if edited { type("mine ", into: document) }
        let text = document.text
        var asked = 0
        Document.askVersion = { _, _ in asked += 1 }
        await coordinate(.forReplacing, document.fileURL!) { try? Data("theirs".utf8).write(to: $0) }
        #expect(asked == 1 && document.text == text && disk("a.txt") == "theirs")
        #expect(drafts().map(\.text) == (edited ? [text] : []))
    }

    @Test func coordinatedDeletionKeepsText() async throws {
        let document = try open("a.txt", "one")
        type("mine ", into: document)
        await coordinate(.forDeleting, document.fileURL!) { try? FileManager.default.removeItem(at: $0) }
        #expect(MainWindow.shared.documents == [document] && document.text == "mine one" && document.isDocumentEdited)
        #expect(drafts().map(\.text) == ["mine one"])
    }

    @Test func draftsDoNotNeedTheList() throws {
        type("mine ", into: try open("a.txt", "one"))
        #expect(MainWindow.shared.current!.saveDraftNow())
        try Data("broken".utf8).write(to: folder.appending(path: "drafts/session.plist"))
        #expect(relaunch().map(\.text) == ["mine one"])
    }

    @Test func newDraftSparesTheUnreadableOne() throws {
        let document = try open("a.txt", "one")
        let broken = folder.appending(path: "drafts/\(document.draftID.uuidString).draft")
        _ = Document.drafts.loadSession() // waits until the list is written
        try Data("broken".utf8).write(to: broken)
        Alerts.show = { _, _, answer in answer(0) }
        let restored = relaunch()
        #expect(restored.map(\.text) == ["one"])
        type("new ", into: restored[0])
        #expect(restored[0].saveDraftNow() && drafts().map(\.text) == ["new one"])
        #expect(try Data(contentsOf: broken) == Data("broken".utf8))
    }

    @Test func failingDraftsAreReportedOnce() async throws {
        let first = try open("a.txt", "one"), second = try open("b.txt", "two")
        let store = Document.drafts, blocked = folder.appending(path: "file")
        try Data().write(to: blocked)
        Document.drafts = DraftStore(folder: blocked.appending(path: "drafts"))
        var alerts: [String] = []
        Alerts.show = { alert, _, answer in
            alerts.append(alert.messageText)
            answer(0)
        }
        type("x", into: second)
        MainWindow.shared.select(first)
        type("y", into: first)
        try await wait { !alerts.isEmpty }
        try await Task.sleep(for: .seconds(1)) // the other file fails too
        #expect(alerts == ["Unsaved text is not protected now"])
        Document.drafts = store
        type("z", into: first) // the next success ends the trouble
        try await wait { drafts().count == 1 }
        #expect(drafts().count == 1)
    }

    @Test func spacesStayAsTyped() throws {
        // Events made in a test do not start the replacement, so the setting itself is checked too.
        UserDefaults.standard.set(true, forKey: "NSAutomaticPeriodSubstitutionEnabled")
        AppDelegate.keepTypedSpaces()
        #expect(!UserDefaults.standard.bool(forKey: "NSAutomaticPeriodSubstitutionEnabled"))
        let document = newDocument("word")
        press(" ", 49, document, shift: false)
        press(" ", 49, document, shift: false)
        type("next", into: document)
        #expect(document.text == "word  next")
        document.close() // or its delayed draft would land in the folder of the next test
    }

    @Test func fileListComesBack() async throws {
        _ = try open("a.txt", "one")
        let second = try open("b.md", "two")
        _ = try open("gone.txt", "x")
        let untitled = Document()
        NSDocumentController.shared.addDocument(untitled)
        untitled.makeWindowControllers()
        untitled.showWindows()
        type("новый", into: untitled)
        _ = try open("c.txt", "three")
        second.showWindows()
        type("edited ", into: second)
        try await wait { drafts().count == 2 }
        try FileManager.default.removeItem(at: folder.appending(path: "gone.txt"))

        for _ in 0..<2 { // the second time checks that restoring keeps the session
            let restored = relaunch()
            #expect(restored.map(\.text) == ["one", "edited two", "новый", "three"])
            #expect(restored.map(\.isDocumentEdited) == [false, true, true, false])
            #expect(MainWindow.shared.current === restored[1])
        }
        // A file that was closed on purpose stays closed.
        MainWindow.shared.documents[0].close()
        #expect(relaunch().map(\.text) == ["edited two", "новый", "three"])
    }

    @Test func otherFileIsCheckedWhenSelected() async throws {
        let first = try open("a.txt", "one"), second = try open("b.txt", "two")
        try Data("theirs".utf8).write(to: folder.appending(path: "a.txt"))
        first.checkDisk() // not on the screen: no question yet
        var asked: [Document] = []
        Document.askVersion = { document, answer in
            asked.append(document)
            answer(false)
        }
        first.showWindows()
        try await wait { !asked.isEmpty }
        #expect(asked == [first] && first.text == "theirs" && second.text == "two")
    }

    @Test func textColumnIsCentered() throws {
        let document = try open("a.txt", "abc\n")
        let view = document.editor!.textView, scroll = view.enclosingScrollView!
        let window = MainWindow.shared.window!
        for width in [600.0, 1000, 1280, 1900] {
            window.setContentSize(NSSize(width: width, height: 500))
            window.contentView!.layoutSubtreeIfNeeded()
            let column = view.textContainer!.size.width
            let left = view.convert(view.textContainerOrigin, to: scroll).x
            let right = scroll.bounds.width - left - column
            #expect(column <= Editor.columnWidth && left >= 30 && right >= -1, "\(width): \(left) \(column) \(right)")
            if width == 1900 {
                #expect(column == Editor.columnWidth)
                #expect(abs(left - right) <= 20, "\(left) \(right)")
            }
        }
        document.close()
    }

    @Test func textSizeChangesEverywhere() throws {
        let old = TextLook.size
        defer { TextLook.size = old }
        let document = try open("a.txt", "one")
        TextLook.size = 13
        AppDelegate().makeTextBigger(nil)
        let font = document.editor!.textView.textStorage!.attribute(.font, at: 0, effectiveRange: nil) as! NSFont
        #expect(font.pointSize == 14)
        #expect(!document.isDocumentEdited)
        document.close()
    }

    func footprint(peak: Bool = false) -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return (peak ? info.ledger_phys_footprint_peak : Int64(info.phys_footprint)) / 1_000_000
    }

    /// Run with: SIMPLEPAD_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter bench
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SIMPLEPAD_BENCH"] != nil)) func bench() async throws {
        let clock = ContinuousClock()
        let row = "{\"id\": 12345, \"name\": \"Имя שם name\", \"tags\": [1, 2.5, true]}"
        let samples = [
            ("lines-50MB.json", "[\n" + String(repeating: row + ",\n", count: 750_000) + "0]\n"),
            ("book-50MB.md", String(repeating: "# Title\n\nText **bold** and `code` [x](#a) текст.\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n", count: 580_000)),
            ("asbook-50MB.log", String(repeating: "# Title\n\nText **bold** and `code` [x](#a) текст.\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n", count: 580_000)),
            ("plain-50MB.log", "[\n" + String(repeating: row + ",\n", count: 750_000) + "0]\n"),
            ("text-50MB.txt", String(repeating: "Строка plain text שלום 1234567890\n", count: 1_150_000)),
            ("lines-5MB.json", "[\n" + String(repeating: row + ",\n", count: 64_000) + "0]\n"),
            ("latin-50MB.txt", String(repeating: "Строка plain text 1234567890 and more\n", count: 1_150_000)),
            ("hebrew-5MB.txt", String(repeating: "Строка plain text שלום 1234567890\n", count: 115_000)),
            ("one-line-100KB.json", "[" + String(repeating: row + ",", count: 1_300) + "0]"),
            ("one-latin-100KB.json", "[" + String(repeating: row.replacingOccurrences(of: "שם", with: "ab") + ",", count: 1_300) + "0]"),
            ("one-line-1MB.json", "[" + String(repeating: row + ",", count: 13_000) + "0]"),
            ("book-3MB.md", String(repeating: "# Title\n\nText **bold** and `code` [x](#a) текст.\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n", count: 33_000)),
        ]
        let only = ProcessInfo.processInfo.environment["SIMPLEPAD_BENCH"]!
        for (name, text) in samples where only == "1" || name.hasPrefix(only) {
            var document: Document!
            let opening = try clock.measure {
                document = try open(name, text)
                document.showWindows()
                MainWindow.shared.window!.displayIfNeeded()
            }
            let view = document.editor!.textView
            try await Task.sleep(for: .seconds(2))
            var typing: [Duration] = []
            fputs("BENCH \(name): memory \(footprint()) MB, peak \(footprint(peak: true)) MB\n", stderr)
            fputs("BENCH \(name): open \(opening)\n", stderr)
            for location in [0, view.string.utf16.count / 2] {
                let jump = clock.now
                defer { fputs("BENCH \(name): at \(location) \(clock.now - jump)\n", stderr) }
                view.setSelectedRange(NSRange(location: location, length: 0))
                view.scrollRangeToVisible(view.selectedRange())
                for _ in 0..<10 {
                    typing.append(clock.measure {
                        view.insertText(" ", replacementRange: view.selectedRange())
                        MainWindow.shared.window!.displayIfNeeded()
                    })
                    endEvent()
                    if location == 0, typing.count == 1 { fputs("BENCH \(name): first key \(typing[0])\n", stderr) }
                }
            }
            let draft = clock.measure { _ = document.saveDraftNow() }
            let formatting = clock.measure { document.formatText(nil) }
            let mb = Double(text.utf8.count) / 1_000_000
            fputs("BENCH \(name) \(mb) MB: open \(opening), key median \(typing.sorted()[10]) max \(typing.max()!), draft \(draft), format \(formatting)\n", stderr)
            document.close()
        }
    }

    /// Files opened together once kept taking the window from each other, forever.
    @Test func filesOpenedTogetherSettle() async throws {
        let first = try open("a.json", "[1]"), second = try open("b.txt", "b"), third = try open("c.md", "c")
        try await Task.sleep(for: .milliseconds(300))
        var switches = 0, last = MainWindow.shared.current
        let before = clock()
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(5))
            if MainWindow.shared.current !== last { switches += 1; last = MainWindow.shared.current }
        }
        let busy = Double(clock() - before) / Double(CLOCKS_PER_SEC)
        fputs("IDLE: \(switches) switches, \(busy) s of processor time\n", stderr)
        #expect(switches == 0 && busy < 0.3)
        #expect(MainWindow.shared.current === third)
        #expect(first.windowForSheet != nil && MainWindow.shared.current === third, "asking for the window must not switch files")
        for document in [first, second, third] { document.close() }
    }

    // MARK: - Color blindness

    @Test func leftoversOfOldStyles() async throws {
        let document = try open("a.md", "`code` [link](x)\n")
        try await wait { document.editor!.textView.textStorage!.attribute(.underlineStyle, at: 8, effectiveRange: nil) != nil }
        let editor = document.editor!, storage = editor.textView.textStorage!
        func has(_ key: NSAttributedString.Key, _ index: Int) -> Bool { storage.attribute(key, at: index, effectiveRange: nil) != nil }
        #expect(has(.backgroundColor, 1) && has(.underlineStyle, 8))
        editor.textView.insertText("", replacementRange: NSRange(location: 0, length: 1)) // opens the code span
        editor.textView.insertText("", replacementRange: NSRange(location: 6, length: 1)) // and the link
        try await wait { !has(.backgroundColor, 1) && !has(.underlineStyle, 7) }
        #expect(!has(.backgroundColor, 1) && !has(.underlineStyle, 7))
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua]) func contrast(_ name: NSAppearance.Name) {
        NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
            func color(_ color: NSColor) -> [Double] {
                let c = color.usingColorSpace(.sRGB)!
                return [c.redComponent, c.greenComponent, c.blueComponent].map(Double.init)
            }
            func ratio(_ a: NSColor, _ b: NSColor) -> Double {
                let l = [a, b].map { ColorVision.luminance(color($0)) + 0.05 }
                return l.max()! / l.min()!
            }
            let page = NSColor.textBackgroundColor
            let look = [("text", TextLook.text), ("dim", TextLook.dim), ("blue", TextLook.blue), ("amber", TextLook.amber), ("value", TextLook.value)]
            for (label, one) in look {
                let onPage = ratio(one, page), onPlate = ratio(one, TextLook.plate)
                fputs("CONTRAST \(name.rawValue) \(label): page \(onPage), plate \(onPlate)\n", stderr)
                #expect(onPage >= 4.5)
                if label == "amber" { #expect(onPlate >= 4.5) }
            }
            let pair = TextLook.pair[.foregroundColor] as! NSColor
            fputs("CONTRAST \(name.rawValue) pair: plate on page \(ratio(TextLook.pairPlate, page)), mark on plate \(ratio(pair, TextLook.pairPlate))\n", stderr)
            #expect(ratio(TextLook.pairPlate, page) >= 2.8 && ratio(pair, TextLook.pairPlate) >= 4.5)
            // The parts of a JSON file differ in brightness alone.
            let parts = [TextLook.dim, TextLook.blue, TextLook.amber, TextLook.value]
            for i in parts.indices { for j in 0..<i { #expect(ratio(parts[i], parts[j]) >= 1.2, "\(name.rawValue) \(i) \(j)") } }
        }
    }

    /// The same colors as people with red-green color blindness see them.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua]) func simulatedContrast(_ name: NSAppearance.Name) {
        var colors: [String: [Double]] = [:]
        NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
            let all: [(String, NSColor)] = MainActor.assumeIsolated {
                [("page", .textBackgroundColor), ("plate", TextLook.plate), ("text", TextLook.text), ("dim", TextLook.dim),
                 ("blue", TextLook.blue), ("amber", TextLook.amber), ("value", TextLook.value)]
            }
            for (key, color) in all {
                let c = color.usingColorSpace(.sRGB)!
                colors[key] = [c.redComponent, c.greenComponent, c.blueComponent].map(Double.init)
            }
        }
        for kind in ColorVision.kinds where kind.name != "No color at all" {
            let light = colors.mapValues { ColorVision.luminance(ColorVision.seen($0, kind.matrix)) + 0.05 }
            func ratio(_ a: String, _ b: String) -> Double { max(light[a]!, light[b]!) / min(light[a]!, light[b]!) }
            let line = ["text", "dim", "blue", "amber", "value"].map { "\($0) \(String(format: "%.2f", ratio($0, "page")))" }.joined(separator: ", ")
            fputs("SEEN \(name.rawValue) \(kind.name): \(line); amber on plate \(ratio("amber", "plate")), amber to dim \(ratio("amber", "dim")), amber to blue \(ratio("amber", "blue"))\n", stderr)
            for key in ["text", "dim", "blue", "amber", "value"] { #expect(ratio(key, "page") >= 4.5, "\(kind.name) \(key)") }
            #expect(ratio("amber", "plate") >= 4.5 && ratio("amber", "dim") >= 1.2, "\(kind.name)")
            // Keys and strings: one stays clearly bluish, the other clearly yellowish (keys are also bold).
            func blueness(_ key: String) -> Double {
                let seen = ColorVision.seen(colors[key]!, kind.matrix)
                return seen[2] - (seen[0] + seen[1]) / 2
            }
            fputs("SEEN blueness: blue \(blueness("blue")), amber \(blueness("amber"))\n", stderr)
            #expect(blueness("blue") >= 0.2 && blueness("amber") <= -0.2, "\(kind.name)")
        }
    }

    // MARK: - Pairs

    @Test func marksPairs() async throws {
        let document = try open("a.json", "{\n  \"a\": [1, \"]\"]\n}\n")
        let view = document.editor!.textView
        func at(_ caret: Int) -> [Int] {
            view.setSelectedRange(NSRange(location: caret, length: 0))
            return view.pair
        }
        #expect(at(0) == [0, 18])
        #expect(at(1) == [0, 18]) // after the bracket works too
        #expect(at(4) == [4, 6])
        #expect(at(9) == [9, 16])
        #expect(at(12) == [])
        #expect(at(19) == [18, 0])
        view.setSelectedRange(NSRange(location: 0, length: 1))
        #expect(view.pair == [])
        _ = at(0)
        view.insertText("[", replacementRange: NSRange(location: 0, length: 0))
        #expect(view.pair == [1, 19])
        let marked = (0..<view.string.utf16.count).filter { view.layoutManager!.temporaryAttribute(.backgroundColor, atCharacterIndex: $0, effectiveRange: nil) != nil }
        #expect(marked == [1, 19]) // nothing is left at the old places
        document.close()
    }

    @Test func farPairDoesNotBlock() async throws {
        let count = 400_000
        let document = try open("a.json", "[\n" + String(repeating: "{\"a\": \"]\"},\n", count: count) + "0]\n")
        let view = document.editor!.textView, last = view.string.utf16.count - 2
        for (caret, pair) in [(0, [0, last]), (last, [last, 0])] {
            view.setSelectedRange(NSRange(location: 5, length: 1))
            let clock = ContinuousClock(), start = clock.now
            let blocked = clock.measure { view.setSelectedRange(NSRange(location: caret, length: 0)) }
            while view.pair.isEmpty, clock.now - start < .seconds(20) { try await Task.sleep(for: .milliseconds(5)) }
            fputs("PAIR \(last) characters: blocked \(blocked), found after \(clock.now - start)\n", stderr)
            #expect(view.pair == pair)
            #expect(blocked < .milliseconds(100))
        }
        // An edit stops a search that is still running.
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.insertText("x", replacementRange: NSRange(location: 1, length: 0))
        view.setSelectedRange(NSRange(location: 5, length: 1))
        try await Task.sleep(for: .milliseconds(300))
        #expect(view.pair == [])
        document.close()
    }

    /// Pictures for a person to look at: SIMPLEPAD_SNAPSHOTS=folder swift test --filter snapshots
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SIMPLEPAD_SNAPSHOTS"] != nil)) func snapshots() async throws {
        let out = URL(filePath: ProcessInfo.processInfo.environment["SIMPLEPAD_SNAPSHOTS"]!)
        let long = "Длинный абзац показывает ширину колонки: текст переносится у её края, а не у края окна. "
        _ = try open("sample.json", "{\n  \"name\": \"SimplePad\",\n  \"שם\": \"שלום\",\n  \"ключ\": [1, -2.5, true, null]\n}\n")
        _ = try open("notes.txt", (1...120).map { "Строка \($0): plain text" }.joined(separator: "\n") + "\n")
        let edited = try open("sample.md", "# Заголовок и Title\n\nТекст **жирный**, *курсив*, `код` и [ссылка](a.md).\n" + String(repeating: long, count: 4)
            + "\n\nשלום עולם, זה טקסט **מודגש** בעברית with English inside.\n\n- пункт\n- פריט\n\n| Имя | שם |\n| --- | --- |\n| Кот | חתול |\n\n```swift\nlet a = 1 // != ->\n```\n")
        type(" ", into: edited)
        edited.editor!.textView.setSelectedRange((edited.text as NSString).range(of: "(a.md"))
        edited.editor!.textView.setSelectedRange(NSRange(location: (edited.text as NSString).range(of: "(a.md").location, length: 0))
        let settings = try open("settings.json", """
        {
          "appearance": "dark",
          "fontSize": 13,
          "lineNumbers": true,
          "folders": [
            "~/Documents/Notes",
            "~/Projects/**/README.md",
            "~/Desktop/Список покупок.md"
          ],
          "reminder": {
            "enabled": false,
            "text": "Проверить \\"черновики\\" [раз в неделю] и сохранить всё, что нужно, пока длинная строка переносится на следующую",
            "hebrew": "שלום עולם",
            "delays": [0.5, 10, -1, null]
          },
          "version": "1"
        }

        """)
        settings.editor!.textView.setSelectedRange(NSRange(location: (settings.text as NSString).range(of: "[\n").location, length: 0))
        let window = MainWindow.shared.window!
        for (name, width, appearance) in [("dark", 1470.0, NSAppearance.Name.darkAqua), ("light", 1470, .aqua), ("narrow", 700, .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            window.setContentSize(NSSize(width: width, height: 800))
            try await Task.sleep(for: .milliseconds(500))
            let view = window.contentView!.superview!
            let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: out.appending(path: "window-\(name).png"))
        }

        // One sheet per appearance: a row for each kind of color vision, JSON and Markdown side by side.
        window.setContentSize(NSSize(width: 760, height: 470))
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            var pictures: [NSBitmapImageRep] = []
            for document in [settings, edited] {
                MainWindow.shared.select(document)
                try await Task.sleep(for: .milliseconds(500))
                let view = window.contentView!.superview!
                let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                view.cacheDisplay(in: view.bounds, to: image)
                pictures.append(image)
            }
            let sheet = ColorVision.sheet(pictures)
            fputs("SHEET \(appearance.rawValue): largest change of a pixel \(sheet.changes)\n", stderr)
            try sheet.png.write(to: out.appending(path: appearance == .aqua ? "vision-light.png" : "vision-dark.png"))
        }

        // The sidebar: files with one name, unsaved ones, one under the pointer.
        // The files are in the temporary folder, only the shown paths are changed.
        for document in MainWindow.shared.documents where document !== settings { document.close() }
        settings.fileURL = URL(filePath: NSHomeDirectory() + "/Dev/app/settings.json")
        for (name, path) in [("1", "Dev/simple-pad/README.md"), ("2", "Documents/Работа/Проекты/2026/Отчёты/README.md"),
                             ("3", "Library/Application Support/app/settings.json")] {
            try open(name, "").fileURL = URL(filePath: NSHomeDirectory() + "/" + path)
        }
        let note = newDocument("new")
        window.setContentSize(NSSize(width: 760, height: 470))
        for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            window.appearance = NSAppearance(named: appearance)
            MainWindow.shared.select(settings)
            try await Task.sleep(for: .milliseconds(500))
            (MainWindow.shared.list.rowView(atRow: 2, makeIfNecessary: true) as! FileRow).isHovered = true
            let view = window.contentView!.superview!
            let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: out.appending(path: "sidebar-\(name).png"))
        }
        note.close()
    }
}
