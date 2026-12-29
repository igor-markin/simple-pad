import Foundation

public enum Language: Sendable {
    case plain, json, markdown

    /// Notes are often Markdown whatever the name, so plain text files and new files without a name are too.
    public init(fileName: String?) {
        switch (fileName as NSString?)?.pathExtension.lowercased() {
        case "json": self = .json
        case "md", "markdown", "txt", nil: self = .markdown
        default: self = .plain
        }
    }
}

/// How a piece of text looks. Shape and brightness carry the meaning; hue only repeats it.
public struct Style: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let strong = Style(rawValue: 1)
    public static let emphasis = Style(rawValue: 2)
    public static let dim = Style(rawValue: 4)
    /// On a plate.
    public static let code = Style(rawValue: 8)
    /// Underlined.
    public static let link = Style(rawValue: 16)
    /// These three set only the color: JSON keys and headings, JSON strings, other JSON values.
    public static let name = Style(rawValue: 32)
    public static let string = Style(rawValue: 64)
    public static let value = Style(rawValue: 128)
}

/// All ranges are in UTF-16 units, like `NSRange`.
public struct Span: Sendable, Equatable {
    public var range: Range<Int>
    public var style: Style
}

/// What a Markdown line is. It depends on all the lines before it.
public enum LineKind: UInt8, Sendable { case blank, text, heading, fence, code, html, frontMatter }

public enum Syntax {
    /// Styles for whole consecutive lines of a file, so only the text on the screen needs work.
    /// `starts` are the line starts inside `text`; `kinds`, one per line, are needed for Markdown.
    /// The result is sorted, never overlaps, and leaves out text in the base style.
    public static func highlight(_ text: [UInt16], as language: Language, starts: [Int],
                                 kinds: ArraySlice<LineKind> = []) -> [Span] {
        switch language {
        case .plain: []
        case .json: JSONSyntax.highlight(text)
        case .markdown: MarkdownSyntax.highlight(text, lines: lines(text, starts), kinds: kinds)
        }
    }

    /// Kinds of all Markdown lines of a file.
    public static func lineKinds(_ text: [UInt16], starts: [Int]) -> [LineKind] {
        MarkdownBlocks(text, lines: lines(text, starts)).kinds
    }

    private static func lines(_ text: [UInt16], _ starts: [Int]) -> [Range<Int>] {
        starts.indices.map { index in
            var end = index + 1 < starts.count ? starts[index + 1] : text.count
            if end > starts[index], text[end - 1] == .lf || text[end - 1] == .cr { end -= 1 }
            return starts[index]..<end
        }
    }

    /// Returns nil when the text cannot be formatted without a risk of changing its data.
    public static func format(_ text: [UInt16], as language: Language) -> [UInt16]? {
        let result: [UInt16]? = switch language {
        case .plain: nil
        case .json: JSONSyntax.format(text)
        case .markdown: MarkdownFormatter.format(text)
        }
        guard let result, fingerprint(text, language) == fingerprint(result, language) else { return nil }
        return result
    }

    /// Everything the formatter must never touch: all characters except whitespace and,
    /// in Markdown, the length of dash runs (the width of table rulers).
    static func fingerprint(_ text: [UInt16], _ language: Language) -> [UInt16] {
        var out: [UInt16] = []
        out.reserveCapacity(text.count)
        for unit in text where !unit.isSpace && unit != .lf {
            if language == .markdown, unit == .dash, out.last == .dash { continue }
            out.append(unit)
        }
        return out
    }

    /// The place in the formatted text for a cursor at `old` in the text before it: after the same
    /// character, or on the same line if there is nothing before the cursor on it.
    public static func caret(_ old: Int, from text: [UInt16], to result: [UInt16], as language: Language) -> Int {
        let before = Array(text[..<old])
        // The width of table rulers changes, so a run of dashes counts as one, as in `fingerprint`.
        var left = fingerprint(before, language).count, caret = 0, previous: UInt16 = 0
        while caret < result.count, left > 0 {
            let unit = result[caret]
            caret += 1
            if unit.isSpace || unit == .lf || (language == .markdown && unit == .dash && previous == .dash) { continue }
            previous = unit
            left -= 1
        }
        if language == .markdown, before.last == .dash {
            var dashes = before.reversed().prefix { $0 == .dash }.count - 1
            while dashes > 0, caret < result.count, result[caret] == .dash {
                caret += 1
                dashes -= 1
            }
        }
        let lineStart = (before.lastIndex(of: .lf) ?? -1) + 1
        guard lineStart > 0, before[lineStart...].allSatisfy(\.isSpace) else {
            var spaces = before.reversed().prefix(while: \.isSpace).count
            while spaces > 0, caret < result.count, result[caret].isSpace {
                caret += 1
                spaces -= 1
            }
            return caret
        }
        let next = text[old...].first { !$0.isSpace }
        if next == nil || next == .lf { // a blank line
            var end = caret
            while end < result.count, result[end].isSpace { end += 1 }
            return end < result.count && result[end] == .lf ? end + 1 : caret
        }
        var visible = caret
        while visible < result.count, result[visible].isSpace || result[visible] == .lf { visible += 1 }
        let start = (result[..<visible].lastIndex(of: .lf) ?? -1) + 1
        return start < caret ? caret : min(start + old - lineStart, visible)
    }
}

extension UInt16 {
    static let lf: UInt16 = 10, cr: UInt16 = 13, tab: UInt16 = 9, space: UInt16 = 32
    static let quote: UInt16 = 34, backslash: UInt16 = 92, backtick: UInt16 = 96
    static let dash: UInt16 = 45, pipe: UInt16 = 124, colon: UInt16 = 58, comma: UInt16 = 44
    static let less: UInt16 = 60, greater: UInt16 = 62, hash: UInt16 = 35
    static let star: UInt16 = 42, underscore: UInt16 = 95, tilde: UInt16 = 126
    static let openBracket: UInt16 = 91, closeBracket: UInt16 = 93
    static let openBrace: UInt16 = 123, closeBrace: UInt16 = 125
    static let openParen: UInt16 = 40, closeParen: UInt16 = 41

    init(_ character: Unicode.Scalar) { self = UInt16(character.value) }

    /// Space, tab or a stray carriage return. Line feeds separate lines and are handled apart.
    var isSpace: Bool { self == .space || self == .tab || self == .cr }
    var isDigit: Bool { self >= 48 && self <= 57 }
    var isASCIILetter: Bool { (self >= 65 && self <= 90) || (self >= 97 && self <= 122) }
    /// Letters and digits of any script; good enough to tell `snake_case` from `_emphasis_`.
    var isWord: Bool { isDigit || isASCIILetter || self >= 0xAA && !(0x2000...0x206F).contains(self) }
}

extension String {
    init(units: some Collection<UInt16>) { self.init(decoding: units, as: UTF16.self) }
}
