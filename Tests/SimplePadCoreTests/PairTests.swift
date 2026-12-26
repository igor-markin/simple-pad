import Foundation
import Testing
@testable import SimplePadCore

struct PairTests {
    /// The pair of the mark at `index`, reading the text line by line as the editor does.
    func pair(_ text: String, _ index: Int, _ language: Language) -> Int? {
        let all = Array(text.utf16)
        let lines = LineIndex(text as NSString)
        func part(_ line: Int) -> [UInt16] { Array(all[lines.starts[line]..<(line + 1 < lines.count ? lines.starts[line + 1] : all.count)]) }
        var line = lines.line(at: index)
        switch PairSearch.start(part(line), at: index - lines.starts[line], as: language) {
        case .none: return nil
        case .found(let found): return found + lines.starts[line]
        case .further(var search):
            while true {
                line += search.isForward ? 1 : -1
                guard line >= 0, line < lines.count else { return nil }
                if let found = search.next(part(line)) { return found + lines.starts[line] }
            }
        }
    }

    /// `^` stands before each of the two marks.
    func check(_ marked: String, _ language: Language = .json) {
        var text: [UInt16] = [], places: [Int] = []
        for unit in marked.utf16 { if unit == 94 { places.append(text.count) } else { text.append(unit) } }
        let string = String(units: text)
        #expect(pair(string, places[0], language) == places[1], "\(marked)")
        #expect(pair(string, places[1], language) == places[0], "\(marked)")
    }

    @Test func pairs() {
        check(#"^{"a": [1, {}]^}"#)
        check("{\n  \"a\": ^[\n    [1],\n    \"]\", \"[\"\n  ^]\n}")
        check(#"{^"a^": "b"}"#)
        check(#"{"a": ^"b \" [ \\^"}"#)
        check(#"{"ключ": ^"שלום^"}"#)
        check("(a ^(b\n[c^)] d)", .plain)
        check(#"say ^"hi (^" there"#, .markdown)
        check(#"a \" ^"b \" c^""#, .markdown)
        check("[x]^(a(b)c^)", .markdown)
    }

    @Test func withoutPair() {
        #expect(pair(#"{"a": "b [ c"}"#, 9, .json) == nil)
        #expect(pair(#"{"a": "b [ ] c"}"#, 9, .json) == nil)
        #expect(pair(#"["a \" b"]"#, 5, .json) == nil)
        #expect(pair("[1, 2", 0, .json) == nil)
        #expect(pair("1]", 1, .json) == nil)
        #expect(pair("[\"open\n1]", 1, .json) == nil)
        #expect(pair("[\"open\n1]", 0, .json) == 8)
        #expect(pair("a \" b", 2, .plain) == nil)
    }
}
