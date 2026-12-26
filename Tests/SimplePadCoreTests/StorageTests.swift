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
        try store.saveNow(Draft(id: id, path: "/a.md", baseDigest: Data([1]), format: TextFormat(), text: text))
        try Data("garbage".utf8).write(to: folder.appending(path: "broken.draft"))

        let loaded = DraftStore(folder: folder).load()
        #expect(loaded.drafts.count == 1)
        #expect(loaded.unreadable.map(\.lastPathComponent) == ["broken.draft"])
        #expect(loaded.drafts[0].path == "/a.md")
        #expect((loaded.drafts[0].text as NSString).length == text.count)
        #expect(Array(loaded.drafts[0].text.utf16.prefix(14)) == Array(text.prefix(14)))

        // A removal after a background write wins: a saved document must not leave an old draft.
        store.save(Draft(id: id, path: nil, baseDigest: nil, format: TextFormat(), text: [65])) { _ in }
        store.remove(id)
        #expect(store.load().drafts.isEmpty)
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
        for text in ["שלום", "- **שלום** abc", "12. 👋 שלום"] { #expect(TextDirection.isRightToLeft(units(text))) }
        for text in ["", "123", "a שלום", "Привет שלום", "| Имя | שם |"] { #expect(!TextDirection.isRightToLeft(units(text))) }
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
