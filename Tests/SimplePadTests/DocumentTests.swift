import AppKit
import Testing
@testable import SimplePad
@testable import SimplePadCore

/// Real documents and windows, a temporary folder instead of the person's files.
@MainActor @Suite(.serialized)
final class DocumentTests {
    let folder: URL
    let type = "public.plain-text"

    init() throws {
        _ = NSApplication.shared
        folder = FileManager.default.temporaryDirectory.appending(path: "SimplePadTests-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Document.drafts = DraftStore(folder: folder.appending(path: "drafts"))
        Document.askVersion = { _, _ in Issue.record("Unexpected question about versions") }
        let fonts = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Resources/Fonts").standardizedFileURL
        for face in ["Regular", "Bold", "Italic", "BoldItalic"] {
            CTFontManagerRegisterFontsForURL(fonts.appending(path: "JetBrainsMono-\(face).ttf") as CFURL, .process, nil)
        }
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func open(_ name: String, _ content: String) throws -> Document {
        let url = folder.appending(path: name)
        try Data(content.utf8).write(to: url)
        let document = try Document(contentsOf: url, ofType: type)
        document.makeWindowControllers()
        return document
    }

    func type(_ text: String, into document: Document) {
        let view = document.editor!.textView
        view.insertText(text, replacementRange: view.selectedRange())
        endEvent()
    }

    /// Undo groups close at the end of an event.
    func endEvent() { RunLoop.main.run(until: Date() + 0.02) }

    func disk(_ name: String) -> String? { try? String(contentsOf: folder.appending(path: name), encoding: .utf8) }
    func save(_ document: Document) async throws { try await document.save(to: document.fileURL!, ofType: type, for: .saveOperation) }
    func drafts() -> [Draft] { Document.drafts.load().drafts }

    /// What the next launch would show.
    func relaunch() -> [Document] {
        let old = Set(NSDocumentController.shared.documents.map(ObjectIdentifier.init))
        AppDelegate().restoreDrafts()
        return NSDocumentController.shared.documents.filter { !old.contains(ObjectIdentifier($0)) } as! [Document]
    }

    @Test func savesOnlyOnCommand() async throws {
        let document = try open("a.txt", "старый")
        type("שלום new ", into: document)
        try await Task.sleep(for: .seconds(1))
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
        try await Task.sleep(for: .seconds(1))
        #expect(drafts().map(\.text) == ["ab"])
        document.close()
    }

    @Test func crashKeepsText() async throws {
        let named = try open("a.md", "one")
        type("two ", into: named)
        let untitled = Document()
        untitled.makeWindowControllers()
        type("без имени", into: untitled)
        try await Task.sleep(for: .seconds(1))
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
        let document = try open("a.txt", "x")
        type("only a moment ago ", into: document)
        let controller = DocumentController()
        NSDocumentController.shared.addDocument(document)
        let reply = Reply()
        // `shared` may be another controller in tests, so the documents are flushed directly too.
        #expect(document.saveDraftNow())
        controller.reviewUnsavedDocuments(withAlertTitle: nil, cancellable: true, delegate: reply,
                                          didReviewAllSelector: #selector(Reply.controller(_:didReviewAll:contextInfo:)), contextInfo: nil)
        #expect(reply.value == true)
        #expect(drafts().map(\.text) == ["only a moment ago x"])
        document.keepsDraftOnClose = true
        document.close()
        #expect(drafts().count == 1)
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
        try await Task.sleep(for: .milliseconds(200))
        #expect(asked == 1)
        #expect(restored.map(\.text) == ["mine x"])
        document.close()
        restored[0].close()
    }

    @Test func encodingAndLineEndingsSurvive() async throws {
        let url = folder.appending(path: "win.txt")
        let data = "Привет, это старый файл.\r\nВторая строка, ещё.\r\n".data(using: .windowsCP1251)!
        try data.write(to: url)
        let document = try Document(contentsOf: url, ofType: type)
        document.makeWindowControllers()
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

    @Test func problemsFollowTyping() async throws {
        let document = try open("a.md", "[t](no.md)\n\n```\ncode\n")
        try await Task.sleep(for: .milliseconds(400))
        #expect(document.editor!.problems.map(\.message) == ["File not found: no.md", "Code block is not closed"])
        #expect(document.editor!.statusText == "⚠︎ Line 1: File not found: no.md (1 of 2)")
        document.editor!.textView.setSelectedRange(NSRange(location: 12, length: 0))
        #expect(document.editor!.statusText == "⚠︎ Line 3: Code block is not closed (2 of 2)")
        document.editor!.textView.setSelectedRange(NSRange(location: (document.text as NSString).length, length: 0))
        type("```\n", into: document)
        try await Task.sleep(for: .milliseconds(400))
        #expect(document.editor!.problems.count == 1)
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

    @Test func tabsHoldSeparateDocuments() throws {
        let first = try open("a.txt", "one"), second = try open("b.txt", "two")
        first.showWindows()
        first.editor!.window!.addTabbedWindow(second.editor!.window!, ordered: .above)
        #expect(first.editor!.window!.tabbedWindows?.count == 2)
        type("x", into: second)
        #expect(first.text == "one" && second.text == "xtwo")
        #expect(!first.isDocumentEdited && second.isDocumentEdited)
        first.close()
        second.close()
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

    /// Run with: SIMPLEPAD_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter bench
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SIMPLEPAD_BENCH"] != nil)) func bench() async throws {
        let clock = ContinuousClock()
        let row = "{\"id\": 12345, \"name\": \"Имя שם name\", \"tags\": [1, 2.5, true]}"
        let samples = [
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
                document.editor!.window!.displayIfNeeded()
            }
            let view = document.editor!.textView
            try await Task.sleep(for: .seconds(2))
            var typing: [Duration] = []
            fputs("BENCH \(name): open \(opening)\n", stderr)
            for location in [0, view.string.utf16.count / 2] {
                let jump = clock.now
                defer { fputs("BENCH \(name): at \(location) \(clock.now - jump)\n", stderr) }
                view.setSelectedRange(NSRange(location: location, length: 0))
                view.scrollRangeToVisible(view.selectedRange())
                for _ in 0..<10 {
                    typing.append(clock.measure {
                        view.insertText(" ", replacementRange: view.selectedRange())
                        document.editor!.window!.displayIfNeeded()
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

    /// Pictures for a person to look at: SIMPLEPAD_SNAPSHOTS=folder swift test --filter snapshots
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SIMPLEPAD_SNAPSHOTS"] != nil)) func snapshots() async throws {
        let out = URL(filePath: ProcessInfo.processInfo.environment["SIMPLEPAD_SNAPSHOTS"]!)
        try Data().write(to: folder.appending(path: "есть.md"))
        let samples = [
            ("sample.md", "# Заголовок и Title\n\nТекст **жирный**, *курсив*, `код` и [ссылка](есть.md).\nСломанная [ссылка](нет.md) здесь.\n\nשלום עולם, זה טקסט **מודגש** בעברית with English inside.\n\n- пункт\n- פריט\n\n| Имя | שם |\n| --- | --- |\n| Кот | חתול |\n\n> цитата\n\n```swift\nlet a = 1 // != ->\n"),
            ("sample.json", "{\n  \"name\": \"SimplePad\",\n  \"שם\": \"שלום\",\n  \"ключ\": [1, -2.5, true, null],\n  \"bad\": [1 2]\n}\n"),
            ("sample.txt", (1...120).map { "Строка \($0): plain text" }.joined(separator: "\n") + "\n"),
        ]
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for (name, text) in samples {
                let document = try open(name, text)
                let window = document.editor!.window!
                window.appearance = NSAppearance(named: appearance)
                document.showWindows()
                try await Task.sleep(for: .milliseconds(400))
                let view = window.contentView!.superview!
                let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                view.cacheDisplay(in: view.bounds, to: image)
                try image.representation(using: .png, properties: [:])!.write(to: out.appending(path: "\(name)-\(appearance == .aqua ? "light" : "dark").png"))
                document.close()
            }
        }
    }
}
