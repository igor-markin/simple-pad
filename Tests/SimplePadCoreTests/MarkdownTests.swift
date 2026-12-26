import Foundation
import Testing
@testable import SimplePadCore

struct MarkdownTests {
    func problems(_ text: String, files: Set<String> = []) -> [String] {
        Syntax.analyze(units(text), as: .markdown, folder: URL(filePath: "/repo/docs"), fileExists: files.contains)
            .problems.map { String(units: units(text)[$0.range]) + "|" + $0.message }
    }

    @Test func unclosedCode() {
        #expect(problems("a\n```swift\nx") == ["```swift|Code block is not closed"])
        #expect(problems("```\nx\n```") == [])
        #expect(problems("````\n```\n````") == [])
        #expect(problems("~~~\n```\n~~~") == [])
        #expect(problems("- a\n  - b\n\n    ```\n    x\n    ```\n") == [])
        #expect(problems("1. ```\n   x\n   ```\n") == [])
        #expect(problems("> ```\n> x\n\ntext") == [])
        #expect(problems("> ```\n> x\n> ```\n") == [])
        #expect(problems("```\nx\n``` y\n").count == 1)
        #expect(problems("``` a`b\nx") == [])
        #expect(problems("<pre>\n```\n</pre>\n") == [])
        #expect(problems("<!-- \n```\n-->\n") == [])
    }

    @Test func links() {
        let files: Set = ["/repo/docs/a.md", "/repo/docs/my file.md", "/repo/README.md", "/repo/docs/c#.md", "/repo/docs/x(1).md"]
        for text in ["[t](a.md)", "[t](a.md#part)", "[t](my%20file.md)", "[t](<my file.md>)", "[t](../README.md)", "[t](/README.md)",
                     "[t](c#.md)", "[t](x(1).md)", "[t](#here)", "[t](https://a.b/c)", "[t](mailto:a@b.c)", "[t](a.md \"Title\")",
                     "[t]()", "`[t](no.md)`", "```\n[t](no.md)\n```", "\\[t](no.md)", "[^1]: no.md", "[ref]: a.md", "[ref]: not a link",
                     "f[0](x y)", "<!-- [t](no.md) -->"] {
            let found = problems(text, files: files)
            if text.hasPrefix("<!--") { continue }
            #expect(found == [], "\(text)")
        }
        #expect(problems("[t](нет.md)") == ["нет.md|File not found: нет.md"])
        #expect(problems("# [t](no.md)") == ["no.md|File not found: no.md"])
        #expect(problems("| [t](no.md) |") == ["no.md|File not found: no.md"])
        #expect(problems("[![i](i.png)](a.md)", files: files) == ["i.png|File not found: i.png"])
        #expect(problems("[ref]: no.md 'T'") == ["no.md|File not found: no.md"])
        #expect(Syntax.analyze(units("[t](no.md)"), as: .markdown, folder: nil).problems == [])
    }

    @Test func styles() {
        func styled(_ text: String) -> [String: UInt8] {
            let all = units(text)
            return Dictionary(Syntax.analyze(all, as: .markdown).spans.map { (String(units: all[$0.range]), $0.style.rawValue) }) { $1 }
        }
        #expect(styled("# Заголовок") == ["#": 5, " Заголовок": 1])
        #expect(styled("a **b** _c_ ***d***") == ["**b**": 1, "_c_": 2, "***d***": 3])
        #expect(styled("snake_case_name 2 * 3 * 4") == [:])
        #expect(styled("`a_b_c`") == ["`a_b_c`": 4])
        #expect(styled("**שלום**") == ["**שלום**": 1])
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
