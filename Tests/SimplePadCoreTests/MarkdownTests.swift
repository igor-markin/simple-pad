import Foundation
import Testing
@testable import SimplePadCore

struct MarkdownTests {
    func kinds(_ text: String) -> [LineKind] { Syntax.lineKinds(units(text), starts: LineIndex(text as NSString).starts) }

    @Test func codeBlocks() {
        #expect(kinds("a\n```swift\nx") == [.text, .fence, .code])
        #expect(kinds("```\r\nx\r\n```\r\n") == [.fence, .code, .fence, .blank])
        #expect(kinds("````\n```\n````") == [.fence, .code, .fence])
        #expect(kinds("~~~\n```\n~~~\na") == [.fence, .code, .fence, .text])
        #expect(kinds("- a\n\n    ```\n    x\n    ```\nb") == [.text, .blank, .fence, .code, .fence, .text])
        #expect(kinds("1. ```\n   x\n   ```\n# b") == [.fence, .code, .fence, .heading])
        #expect(kinds("> ```\n> x\n\ntext") == [.fence, .code, .blank, .text])
        #expect(kinds("```\nx\n``` y\n# z") == [.fence, .code, .code, .code])
        #expect(kinds("``` a`b\nx") == [.text, .text])
        #expect(kinds("<pre>\n```\n</pre>\nx") == [.html, .html, .html, .text])
        #expect(kinds("<!-- \n```\n-->\nx") == [.html, .html, .html, .text])
        #expect(kinds("---\na: 1\n---\n# b") == [.frontMatter, .frontMatter, .frontMatter, .heading])
    }

    @Test func styles() {
        func styled(_ text: String) -> [String: UInt8] {
            let all = units(text), starts = LineIndex(text as NSString).starts
            return Dictionary(Syntax.highlight(all, as: .markdown, starts: starts, kinds: kinds(text)[...]).map { (String(units: all[$0.range]), $0.style.rawValue) }) { $1 }
        }
        #expect(styled("# Заголовок") == ["#": 37, " Заголовок": 33])
        #expect(styled("a **b** _c_ ***d***") == ["**b**": 1, "_c_": 2, "***d***": 3])
        #expect(styled("snake_case_name 2 * 3 * 4") == [:])
        #expect(styled("`a_b_c`") == ["`a_b_c`": 8])
        #expect(styled("[t](a_b_.md \"T\") x") == ["t": 16, "(a_b_.md \"T\")": 4])
        #expect(styled("[![i](i.png)](a.md)") == ["![i]": 16, "(i.png)": 20, "(a.md)": 4])
        #expect(styled("[ref]: a.md 'T'") == ["[ref]: a.md 'T'": 4])
        #expect(styled("[ref]: not a link, [^1]: x") == [:])
        #expect(styled("```\n**a**\n```") == ["```\n": 8, "**a**\n": 8, "```": 8])
        #expect(styled("<https://a.b> <br>") == ["<": 4, "https://a.b": 16, ">": 4, "<br>": 4])
        #expect(styled("**שלום**") == ["**שלום**": 1])
        #expect(styled("**Цель**, сделать **быстро**") == ["**Цель**": 1, "**быстро**": 1])
        #expect(styled("x *a*, c *d*") == ["*a*": 2, "*d*": 2])
        #expect(styled("**a *b* c** d") == ["**a ": 1, "*b*": 3, " c**": 1])
    }

    @Test func formats() {
        #expect(format("\n\n# A\ntext \n\n\n\nmore  \nbreak  \n\n", .markdown) == "# A\n\ntext\n\nmore  \nbreak\n")
        #expect(format("|a|b|\n|-|:-:|\n|привет|שלום|\n", .markdown) == """
        | a      | b    |
        | ------ | :--: |
        | привет | שלום |

        """)
        #expect(format("a | b\n--|--\nlong | c", .markdown) == "a    | b\n---- | ---\nlong | c\n")
        #expect(format("|a|b|\n|-|-|\n|1|\n|1|2|3|\n", .markdown) == "| a   | b   |\n| --- | --- |\n| 1   |\n| 1   | 2   | 3 |\n")
        for same in ["```\na  \n\n\n\nb \n```\n", "    code  \n\n\n    code\n", "<pre>\n\n\n x \n</pre>\n", "---\na:  \n\n\nb: 1\n---\n",
                     "text\\ \nnext\n", "#tag\ntext\n", "- a\n- b\n", "#|b\n-|-\n", "text `a \n b` \nc\n", "| a \\\\| b |\n|--|--|\n", "```\nopen  \n\n\n"] {
            #expect(format(same, .markdown) == same)
        }
        #expect(format("", .markdown) == "")
    }

    /// “⎮” is the cursor. It must stay with its text whatever formatting does above it.
    @Test(arguments: [
        ("| a | b |\n|-|-|\n| привет | שלום |\n\nТекст ⎮здесь", "\n\nТекст ⎮здесь\n"),
        ("| a | b |\n|-|-|\n| при⎮вет | שלום |", "| при⎮вет | שלום |\n"),
        ("a  \n\n\n\n⎮b", "a\n\n⎮b\n"), ("a\n\n⎮\n\nb", "a\n⎮\nb\n"), ("a\n\n\n⎮", "a\n⎮"),
        ("a -⎮- b", "a -⎮- b\n"), ("a --⎮ b", "a --⎮ b\n"), ("⎮a", "⎮a\n"), ("a⎮", "a⎮\n"),
    ]) func cursorStaysInFormattedText(_ before: String, _ after: String) throws {
        let old = units(before.replacingOccurrences(of: "⎮", with: "")), place = units(before).firstIndex(of: units("⎮")[0])!
        var new = try #require(Syntax.format(old, as: .markdown))
        new.insert(contentsOf: units("⎮"), at: Syntax.caret(place, from: old, to: new, as: .markdown))
        #expect(String(units: new).hasSuffix(after), "\(String(units: new))")
    }

    /// Each such line once took a hundred times longer than an ordinary one.
    @Test(.timeLimit(.minutes(1))) func manyTags() {
        let text = String(repeating: "<item>text</item>\n", count: 100_000)
        #expect(kinds(text).dropLast().allSatisfy { $0 == .text })
    }

    @Test func returnInList() {
        func next(_ line: String, at caret: Int? = nil) -> String? {
            switch ListItem.onReturn(Array(line.utf16), caret: caret ?? line.utf16.count) {
            case .next(let units): String(decoding: units, as: UTF16.self)
            case .end: "end"
            case nil: nil
            }
        }
        for (line, expected) in [("- a", "\n- "), ("* שלום", "\n* "), ("+ a", "\n+ "), ("  - пункт", "\n  - "), ("\t-  a", "\n\t-  "),
                                 ("1. a", "\n2. "), ("9) a", "\n10) "), ("09. a", "\n10. "), ("01. a", "\n02. "), ("0. a", "\n1. "),
                                 ("- [ ] a", "\n- [ ] "), ("- [x] a", "\n- [ ] "), ("3. [X] a", "\n4. [ ] "), ("- [x](y)", "\n- "), ("- [a] b", "\n- "),
                                 ("- **a**", "\n- "), ("-      a", "\n- "), ("- - a", "\n- "),
                                 ("- ", "end"), ("  *   ", "end"), ("1. ", "end"), ("- [ ] ", "end"), ("- [x]", "end")] {
            #expect(next(line) == expected, "\(line)")
        }
        for line in ["", "a", "-", "-a", "1.a", "1", "27.12 a", "--- ", "- - -", "* * *", "> - a", "# a", "999999999. a", "1234567890. a", "**a** b"] {
            #expect(next(line) == nil, "\(line)")
        }
        #expect(next("- abc", at: 3) == "\n- " && next("- abc", at: 2) == "\n- ")
        #expect(next("- abc", at: 1) == nil && next("- abc", at: 0) == nil && next("- [ ] a", at: 4) == nil)
    }

    @Test func tabInList() {
        /// `lines` selects lines of the text; without it, the last one.
        func shift(_ text: String, _ lines: Range<Int>? = nil, back: Bool = false) -> String? {
            let all = text.components(separatedBy: "\n"), lines = lines ?? all.count - 1..<all.count
            let kinds = Syntax.lineKinds(units(text), starts: all.indices.map { all[..<$0].reduce(0) { $0 + $1.utf16.count + 1 } })
            func line(_ index: Int) -> (units: ArraySlice<UInt16>, isCode: Bool) { (units(all[index] + "\n")[...], kinds[index] == .code) }
            guard let changes = ListItem.shift(lines.map(line), deeper: !back, above: { $0 < lines.lowerBound ? line(lines.lowerBound - 1 - $0) : nil })
            else { return nil }
            var result = all.map { units($0) }
            for change in changes { result[lines.lowerBound + change.line].replaceSubrange(0..<change.length, with: change.text) }
            return result.map { String(units: $0) }.joined(separator: "\n")
        }
        for (text, deeper) in [("- a\n- b", "- a\n  - b"), ("- a\n- ", "- a\n  - "), ("* א\n* ב", "* א\n  * ב"), ("- [ ] a\n- [x] b", "- [ ] a\n  - [x] b"),
                               ("1. a\n2. b", "1. a\n   1. b"), ("9. a\n10. b", "9. a\n   1. b"), ("10) a\n11) b", "10) a\n    1) b"),
                               ("1. a\n   1. b\n2. c", "1. a\n   1. b\n   2. c"), ("- a\n    - b\n- c", "- a\n    - b\n    - c"),
                               ("- a\n  - b\n    - c\n- d", "- a\n  - b\n    - c\n  - d"), ("- a\n\t- b\n- c", "- a\n\t- b\n\t- c"),
                               ("\t- a\n\t- b", "\t- a\n\t\t- b"), ("- a\n\n- b", "- a\n\n  - b"), ("- a\ntext\n- b", "- a\ntext\n  - b"),
                               ("- a\n  ```\n  - x\n  ```\n- b", "- a\n  ```\n  - x\n  ```\n  - b"), ("1. a\n   - x\n2. b", "1. a\n   - x\n   1. b")] {
            #expect(shift(text) == deeper, "\(text.debugDescription)")
        }
        for (text, back) in [("- a\n  - b", "- a\n- b"), ("1. a\n   1. b", "1. a\n2. b"), ("- a\n\t- b", "- a\n- b"), ("  - a", "- a"), ("   3. a", "3. a"),
                             ("- a\n  - b\n    - c", "- a\n  - b\n  - c"), ("1. a\n2. b\n   - x\n   - y", "1. a\n2. b\n   - x\n- y")] {
            #expect(shift(text, back: true) == back, "\(text.debugDescription)")
        }
        // Nothing to go under, or nowhere to go back.
        for text in ["- a", "- a\n  - b", "text\n- a", "- a\n\ntext\n- b", "- a\n\n# H\n- b", "- a\n\n---\n- b", "```\n- a\n```\n- b"] {
            #expect(shift(text) == text, "\(text.debugDescription)")
        }
        #expect(shift("- a", back: true) == "- a")
        for text in ["", "text", "- a\ntext", "---", "> - a", "```\n- a", "-a"] { #expect(shift(text) == nil && shift(text, back: true) == nil, "\(text)") }

        // Several lines move together; blank lines and text at the edge stay.
        #expect(shift("- a\n- b\n  - c\n\n  text\n- d", 1..<6) == "- a\n  - b\n    - c\n\n    text\n  - d")
        #expect(shift("1. a\n2. b\n3. c\n4. d", 1..<4) == "1. a\n   1. b\n   2. c\n   3. d")
        #expect(shift("1. a\n   1. b\n   2. c", 1..<3, back: true) == "1. a\n2. b\n3. c")
        #expect(shift("- a\n  - b\n- c", 1..<3, back: true) == "- a\n- b\n- c")
        #expect(shift("- a\n- b\ntext", 1..<3) == "- a\n  - b\ntext")
    }

    /// A text file without blank lines is a single paragraph; formatting it once took minutes.
    @Test(.timeLimit(.minutes(1))) func longParagraph() {
        let text = String(repeating: "one | two \nthree\n", count: 50_000)
        #expect(format(text, .markdown) == String(repeating: "one | two\nthree\n", count: 50_000))
    }

    /// The system Markdown parser must see the same document before and after formatting.
    @Test(arguments: 0..<8) func random(_ seed: UInt64) throws {
        var random = Seeded(state: seed)
        let pieces = ["# Title", "text", "more text", "text  ", "text ", "hard\\ ", "", "", "", "   ", "\t", "- item", "- ", "  - nested", "1. one",
                      "    code  ", "    code", "```", "```", "~~~", "> quote ", "> ```", ">", "|a|b|", "| :-- | -: |", "|-|-|", "|x|`y`|", "a|b", "-|-", "#|b", "1.|b",
                      "|1|", "|1|2|3|", "|a \\| b|c|", "<div>", "</div>", "<!-- c", "-->", "<pre>", "</pre>", "---", "===", "***", "*em* **st**",
                      "[a]: b.md", "[a]", "[x](y.md)  ", "## H ##  ", "  # H", "#no", "שלום  ", "\\", "<b>x</b>", "<b>", "+ ", "* a", "text `co", "de` x"]
        func parse(_ text: String) throws -> AttributedString {
            var options = AttributedString.MarkdownParsingOptions()
            options.interpretedSyntax = .full
            return try AttributedString(markdown: text, options: options)
        }
        for _ in 0..<1500 {
            let text = (0..<Int.random(in: 1..<9, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined(separator: "\n")
            let result = try #require(format(text, .markdown), "refused: \(text.debugDescription)")
            #expect(format(result, .markdown) == result, "not stable: \(text.debugDescription)")
            let (before, after) = (try parse(text), try parse(result))
            #expect(before == after, "\(text.debugDescription) → \(result.debugDescription)")
        }
    }
}
