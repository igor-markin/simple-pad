import Foundation
import Testing
@testable import SimplePadCore

struct JSONTests {
    func problem(_ text: String) -> (String, String)? {
        let list = Syntax.analyze(units(text), as: .json).problems
        return list.first.map { (String(units: units(text)[$0.range]), $0.message) }
    }

    @Test(arguments: [
        "", "  \n", "1", "-0.5e+3", "\"\"", "null", "[]", "{}", "[1, 2]", #"{"a": {"b": [true, false, null]}}"#,
        #"["\u05d0\n\"\\\/"]"#, #"{"שלום": "привет 👋"}"#,
    ])
    func valid(_ text: String) { #expect(problem(text) == nil) }

    @Test(arguments: [
        ("[1,]", "]", "Extra comma"), ("{\"a\":1,}", "}", "Extra comma"), ("[1 2]", "2", "Missing comma"),
        ("{\"a\" 1}", "1", "Expected “:”"), ("{a: 1}", "a", "Unexpected “a”"), ("{1: 1}", "1", "Expected a key"),
        ("[1", "1", "Missing “]”"), ("{\"a\":", ":", "Missing “}”"), ("[1}", "}", "Expected “]”"),
        ("{\"a\":}", "}", "Expected a value"), ("1 2", "2", "Unexpected text after"), ("]", "]", "Unexpected “]”"),
        ("[01]", "01", "Invalid number"), ("[1.]", "1.", "Invalid number"), ("[-]", "-", "Invalid number"),
        ("[\"a\n]", "\"a", "Missing closing quote"), ("[\"\\x\"]", "\"\\x\"", "Unknown escape"),
        ("[\"\\u12\"]", "\"\\u12\"", "four hex"), ("[\"a\tb\"]", "\"a\tb\"", "Control character"),
        ("// c\n1", "/", "Comments"), ("['a']", "'", "double quotes"), ("[👋]", "👋", "Unexpected “👋”"), ("[,1]", ",", "Expected a value"),
    ])
    func invalid(_ text: String, _ place: String, _ message: String) throws {
        let found = try #require(problem(text))
        #expect(found.0 == place)
        #expect(found.1.contains(message))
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
        #expect(format("", .json) == nil)
        #expect(format(String(repeating: "[", count: 600) + String(repeating: "]", count: 600), .json) == nil)
    }

    @Test func styles() {
        let text = units(#"{"k": "v", "n": 1}"#)
        let spans = Syntax.analyze(text, as: .json).spans
        #expect(spans.filter { $0.style == .strong }.map { String(units: text[$0.range]) } == ["\"k\"", "\"n\""])
        #expect(spans.filter { $0.style == .emphasis }.map { String(units: text[$0.range]) } == ["1"])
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
            #expect((problem(text) == nil) == valid, "\(text)")
        }
    }
}
