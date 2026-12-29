import Foundation
import Testing
@testable import SimplePadCore

struct StorageTests {
    @Test(arguments: ["", "a", "a\n", "a\r\nb\r\n", "a\rb", "a\r\nb\nc\r", "\u{FEFF}x", "e\u{301} é", "שָׁלוֹם привет 👨‍👩‍👧\n", "a\0b", "\r\n", "\n\r"])
    func everyByteSurvives(_ text: String) throws {
        for (mark, encoding) in [([], String.Encoding.utf8), ([0xEF, 0xBB, 0xBF], .utf8), ([0xFF, 0xFE], .utf16LittleEndian), ([0xFE, 0xFF], .utf16BigEndian)] as [([UInt8], String.Encoding)] {
            let data = Data(mark) + text.data(using: encoding)!
            let (decoded, format) = try TextFormat.decode(data)
            #expect(try format.encode(decoded) == data)
        }
    }

    @Test func oldEncodings() throws {
        let russian = "Привет, это обычный русский текст в старой кодировке. Проверка чтения файла."
        let hebrew = "שלום, זהו טקסט רגיל בעברית בקידוד ישן. בדיקה של קריאת קובץ."
        let cp1255 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.windowsHebrew.rawValue)))
        for (text, encoding) in [(russian, String.Encoding.windowsCP1251), (hebrew, cp1255)] {
            let data = text.data(using: encoding)!
            let (decoded, format) = try TextFormat.decode(data)
            #expect(decoded == text)
            #expect(try format.encode(decoded) == data)
            #expect(throws: TextFormat.Failure.self) { try format.encode("👋") }
        }
        #expect(throws: TextFormat.Failure.self) { try TextFormat.decode(Data([0x80, 0, 0xFF, 1])) }
    }

    @Test func randomBytesNeverChange() {
        var random = Seeded(state: 3)
        for _ in 0..<3000 {
            let data = Data((0..<Int.random(in: 1..<40, using: &random)).map { _ in UInt8.random(in: 0...255, using: &random) })
            guard let (text, format) = try? TextFormat.decode(data) else { continue }
            #expect((try? format.encode(text)) == data)
        }
    }

    @Test func windowsLineEndings() throws {
        let (text, format) = try TextFormat.decode(Data("a\r\nb".utf8))
        #expect(text == "a\nb")
        #expect(try format.encode("a\nb\nc\r\nd") == Data("a\r\nb\r\nc\r\nd".utf8))
    }

    @Test func drafts() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DraftStore(folder: folder)
        #expect(store.load().drafts.isEmpty)
        let id = UUID()
        let text = units("שלום\r\nпривет 👋") + [0xD800]
        try store.saveNow(Draft(id: id, path: "/a.md", baseDigest: Data([1]), format: TextFormat(), text: string(text)))
        try Data("garbage".utf8).write(to: folder.appending(path: "broken.draft"))

        let loaded = DraftStore(folder: folder).load()
        #expect(loaded.drafts.count == 1)
        #expect(loaded.unreadable.map(\.lastPathComponent) == ["broken.draft"])
        #expect(loaded.drafts[0].path == "/a.md")
        #expect((loaded.drafts[0].text as NSString).length == text.count)
        #expect(Array(loaded.drafts[0].text.utf16.prefix(14)) == Array(text.prefix(14)))

        // A removal after a background write wins: a saved document must not leave an old draft.
        store.save(Draft(id: id, path: nil, baseDigest: nil, format: TextFormat(), text: "A")) { _ in }
        store.remove(id)
        #expect(store.load().drafts.isEmpty)
    }

    /// Files written by the build of 26 December 2026, before the header.
    @Test func oldDraftsAreRead() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let named = "11111111-2222-3333-4444-555555555555", untitled = "66666666-7777-8888-9999-AAAAAAAAAAAA"
        try Data(base64Encoded: "YnBsaXN0MDDVAQIDBAUGBwgJEFJpZFRwYXRoWmJhc2VEaWdlc3RWZm9ybWF0VXVuaXRzXxAkMTExMTExMTEtMjIyMi0zMzMzLTQ0NDQtNTU1NTU1NTU1NTU1Wy9ub3Rlcy9hLm1kTxAgypeBEsobvcr6wjGzmiPcTaeG7/gUfE5yuYB3ha/uSLvTCgsMDQ4PXWVuY29kaW5nVmFsdWVUbWFya1psaW5lRW5kaW5nFAAAAAAAAAAAAAAAAAAAAARD77u/Ug0KTxA6RQBuAGcAbABpAHMAaAAsACAAQARDBEEEQQQ6BDgEOQQsACAA4gXRBegF2QXqBSAAPdhL3AoAANhBAAAIABMAFgAbACYALQAzAFoAZgCJAJAAngCjAK4AvwDDAMYAAAAAAAACAQAAAAAAAAARAAAAAAAAAAAAAAAAAAABAw==")!
            .write(to: folder.appending(path: "\(named).draft"))
        try Data(base64Encoded: "YnBsaXN0MDDTAQIDBAUMUmlkVmZvcm1hdFV1bml0c18QJDY2NjY2NjY2LTc3NzctODg4OC05OTk5LUFBQUFBQUFBQUFBQdMGBwgJCgtdZW5jb2RpbmdWYWx1ZVRtYXJrWmxpbmVFbmRpbmcUAAAAAAAAAAAAAAAAAAAABEBRCkRoAGkACA8SGR9GTVtga3x9fwAAAAAAAAEBAAAAAAAAAA0AAAAAAAAAAAAAAAAAAACE")!
            .write(to: folder.appending(path: "\(untitled).draft"))

        let store = DraftStore(folder: folder)
        // Read, written again in the new format, and read once more.
        for _ in 0..<2 {
            let (drafts, unreadable) = store.load()
            #expect(unreadable.isEmpty && drafts.count == 2)
            let first = try #require(drafts.first { $0.id.uuidString == named })
            #expect(first.path == "/notes/a.md" && first.baseDigest == Draft.digest(Data("a".utf8)))
            #expect(first.format.mark == Data([0xEF, 0xBB, 0xBF]) && first.format.lineEnding == .crlf)
            #expect(units(first.text).starts(with: units("English, русский, עברית 👋\n")) && (first.text as NSString).length == 29)
            let second = try #require(drafts.first { $0.id.uuidString == untitled })
            #expect(second.path == nil && second.baseDigest == nil && second.text == "hi")
            for draft in drafts { try store.saveNow(draft) }
        }
    }

    @Test func damagedDraftIsNotTakenForText() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DraftStore(folder: folder), id = UUID(), file = folder.appending(path: "\(id.uuidString).draft")
        try store.saveNow(Draft(id: id, path: nil, baseDigest: nil, format: TextFormat(), text: "text of a draft"))
        let whole = try Data(contentsOf: file)
        for size in 0..<whole.count {
            try whole.prefix(size).write(to: file)
            #expect(store.load().drafts.isEmpty && store.load().unreadable.count == 1)
        }
        // A write that never finished does not touch the previous draft.
        try whole.write(to: file)
        let half = file.appendingPathExtension("new")
        try whole.prefix(20).write(to: half)
        #expect(store.load().drafts.map(\.text) == ["text of a draft"])
        #expect(!FileManager.default.fileExists(atPath: half.path(percentEncoded: false)))
    }

    /// The new draft takes the place of the old one only when it is whole.
    @Test func failedWriteKeepsThePreviousDraft() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DraftStore(folder: folder)
        var draft = Draft(id: UUID(), path: nil, baseDigest: nil, format: TextFormat(), text: "first")
        try store.saveNow(draft)
        let new = folder.appending(path: "\(draft.id.uuidString).draft.new")
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        try Data().write(to: new.appending(path: "x"))
        draft = Draft(id: draft.id, path: nil, baseDigest: nil, format: TextFormat(), text: "second")
        #expect(throws: (any Error).self) { try store.saveNow(draft) }
        #expect(store.load().drafts.map(\.text) == ["first"])
    }

    /// A folder that cannot be listed is not the same as no drafts.
    @Test func unreadableFolderIsReported() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        #expect(DraftStore(folder: file).load().unreadable.isEmpty)
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(DraftStore(folder: file).load().unreadable == [file])
    }

    /// Large texts take another way through memory.
    @Test func largeDraft() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DraftStore(folder: folder)
        let text = String(repeating: "Строка text שלום 👋\r\n", count: 60_000)
        let live = NSMutableString(string: text)
        let draft = Draft(id: UUID(), path: nil, baseDigest: nil, format: TextFormat(), text: live)
        live.setString("typed later") // the draft is a snapshot
        try store.saveNow(draft)
        #expect(store.load().drafts.map(\.text) == [text])
        #expect(try TextFormat.decode(Data(text.utf8)).format.lineEnding == .crlf)
        #expect(LineIndex(text as NSString).count == 60_001)
    }

    /// Line breaks on the edges of the parts in which a large text is read.
    @Test(arguments: ["\n", "\r", "\r\n"]) func lineIndexParts(_ ending: String) {
        for shift in -2...2 {
            let text = String(repeating: "a", count: LineIndex.part + shift) + ending + String(repeating: "b", count: LineIndex.part) + ending
            let first = LineIndex.part + shift + ending.utf16.count
            #expect(LineIndex(text as NSString).starts == [0, first, first + LineIndex.part + ending.utf16.count])
        }
    }

    @Test func session() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DraftStore(folder: folder)
        #expect(store.loadSession() == Session())
        let id = UUID()
        let session = Session(files: [.init(id: id, path: "/מסמך.md"), .init(id: UUID(), path: nil)], selected: id)
        store.save(session)
        #expect(store.loadSession() == session)
        #expect(store.load().drafts.isEmpty && store.load().unreadable.isEmpty)
        try Data("garbage".utf8).write(to: folder.appending(path: "session.plist"))
        #expect(store.loadSession() == Session())
    }

    @Test func direction() {
        for text in ["שלום", "- **שלום** abc", "12. 👋 שלום", "- [ ] שלום", "- [x] שלום", "- [X] שלום"] { #expect(TextDirection.isRightToLeft(units(text))) }
        for text in ["", "123", "a שלום", "Привет שלום", "| Имя | שם |", "- [x] done שלום", "x שלום"] { #expect(!TextDirection.isRightToLeft(units(text))) }
    }

    @Test func lineIndexFollowsEdits() {
        var random = Seeded(state: 5)
        let text = NSMutableString()
        var index = LineIndex()
        for _ in 0..<5000 {
            let location = Int.random(in: 0...text.length, using: &random)
            let length = min(Int.random(in: 0..<4, using: &random), text.length - location)
            let new = (0..<Int.random(in: 0..<5, using: &random)).map { _ in ["a", "\n", "\r", "\r\n", "ש"].randomElement(using: &random)! }.joined()
            text.replaceCharacters(in: NSRange(location: location, length: length), with: new)
            let count = new.utf16.count
            index.update(text, edited: NSRange(location: location, length: count), delta: count - length)
            #expect(index == LineIndex(text))
        }
        var expected = [0]
        let all = Array((text as String).utf16)
        for i in all.indices where all[i] == 10 || (all[i] == 13 && (i + 1 == all.count || all[i + 1] != 10)) { expected.append(i + 1) }
        #expect(index.starts == expected)
        #expect(index.line(at: 0) == 0)
    }
}
