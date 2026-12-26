import Foundation
import Testing
@testable import SimplePadCore

struct JSONTests {
    func isValid(_ text: String) -> Bool { JSONSyntax.isValid(JSONSyntax.tokenize(units(text)), units(text)) }

    @Test(arguments: [
        "1", "-0.5e+3", "\"\"", "null", "[]", "{}", "[1, 2]", #"{"a": {"b": [true, false, null]}}"#,
        #"["\u05d0\n\"\\\/"]"#, #"{"שלום": "привет 👋"}"#,
    ])
    func valid(_ text: String) { #expect(isValid(text)) }

    /// Formatting must refuse all of these, so the text stays as it was.
    @Test(arguments: [
        "", " \n", "[1,]", "{\"a\":1,}", "[1 2]", "{\"a\" 1}", "{a: 1}", "{1: 1}", "[1", "{\"a\":", "[1}", "{\"a\":}", "{\"a\"}", "1 2", "]", "[01]",
        "[1.]", "[-]", "[\"a\n]", "[\"a", "[\"a\\", "[\"\\x\"]", "[\"\\u12\"]", "[\"\\u12", "[\"a\tb\"]", "// c\n1", "['a']", "[👋]", "[,1]", "[tru]",
    ])
    func invalid(_ text: String) {
        #expect(!isValid(text))
        #expect(format(text, .json) == nil)
    }

    @Test func formats() {
        #expect(format(#"{"b":[1,2,{}],"a":{"x":[]},"b":1.0e5}"#, .json) == """
        {
          "b": [
            1,
            2,
            {}
          ],
          "a": {
            "x": []
          },
          "b": 1.0e5
        }

        """)
        #expect(format(String(repeating: "[", count: 600) + String(repeating: "]", count: 600), .json) == nil)
    }

    @Test func styles() {
        let text = units(#"{"k": "v", "n": 1}"#)
        let spans = Syntax.highlight(text, as: .json, starts: [0])
        #expect(spans.filter { $0.style == [.strong, .name] }.map { String(units: text[$0.range]) } == ["\"k\"", "\"n\""])
        #expect(spans.filter { $0.style == [.emphasis, .value] }.map { String(units: text[$0.range]) } == ["1"])
        #expect(spans.filter { $0.style == .string }.map { String(units: text[$0.range]) } == ["\"v\""])
    }

    /// The editor highlights only the lines on the screen: the result must not depend on the rest.
    @Test func linesAreIndependent() {
        let lines = ["{\"a\": [1, \"x\",", "\"unclosed , : 1", "true}, \"b\": \"שלום\"", "\"c\\", "null]"]
        let whole = units(lines.joined(separator: "\n"))
        var parts: [Span] = [], offset = 0
        for line in lines {
            parts += Syntax.highlight(units(line), as: .json, starts: [0]).map {
                Span(range: $0.range.lowerBound + offset..<$0.range.upperBound + offset, style: $0.style)
            }
            offset += line.utf16.count + 1
        }
        #expect(parts == Syntax.highlight(whole, as: .json, starts: [0]))
    }

    /// The validator agrees with Foundation, and formatting keeps every token.
    @Test func random() throws {
        var random = Seeded(state: 1)
        let pieces = ["{", "}", "[", "]", ",", ":", "\"a\"", "\"ключ\"", "\"שלום \\\"\"", "1", "-2.50", "1E5", "true", "null", " ", "\n", "\t"]
        func value(_ depth: Int) -> String {
            let gap = [" ", "", "\n", "\r\n\t"].randomElement(using: &random)!
            switch Int.random(in: 0..<(depth > 4 ? 4 : 6), using: &random) {
            case 0: return gap + "\"a b\\u05d0 , : {\""
            case 1: return gap + "12345678901234567890.10"
            case 2: return "true" + gap
            case 3: return "\"שלום, мир  👨‍👩‍👧\""
            case 4: return "[" + gap + (0..<Int.random(in: 0..<4, using: &random)).map { _ in value(depth + 1) }.joined(separator: gap + ",") + "]"
            default: return "{" + gap + (0..<Int.random(in: 0..<4, using: &random)).map { "\"k\($0)\"" + gap + ":" + value(depth + 1) }.joined(separator: ",") + gap + "}"
            }
        }
        for _ in 0..<3000 {
            let text = value(0)
            let result = try #require(format(text, .json), "\(text)")
            #expect(format(result, .json) == result)
            let options: JSONSerialization.ReadingOptions = .fragmentsAllowed
            let before = try JSONSerialization.jsonObject(with: Data(text.utf8), options: options) as! NSObject
            let after = try JSONSerialization.jsonObject(with: Data(result.utf8), options: options) as! NSObject
            #expect(before == after)
            let old = units(text), new = units(result)
            #expect(JSONSyntax.tokenize(old).map { Array(old[$0.range]) } == JSONSyntax.tokenize(new).map { Array(new[$0.range]) })
        }
        for _ in 0..<20000 {
            let text = (0..<Int.random(in: 1..<8, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
            // Foundation also rejects numbers that do not fit in a Double; the syntax is fine.
            if text.allSatisfy(\.isWhitespace) || text.contains(/E\d{3}/) { continue }
            let valid = (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)) != nil
            #expect(isValid(text) == valid, "\(text)")
        }
    }
}
