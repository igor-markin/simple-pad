import Foundation

public enum Language: Sendable {
    case plain, json, markdown

    public init(fileName: String?) {
        switch (fileName as NSString?)?.pathExtension.lowercased() {
        case "json": self = .json
        case "md", "markdown": self = .markdown
        default: self = .plain
        }
    }
}

/// How a piece of text looks. Meaning is carried by weight, slant and brightness, never by hue.
public struct Style: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let strong = Style(rawValue: 1)
    public static let emphasis = Style(rawValue: 2)
    public static let dim = Style(rawValue: 4)
}

/// All ranges are in UTF-16 units, like `NSRange`.
public struct Span: Sendable, Equatable {
    public var range: Range<Int>
    public var style: Style
}

public struct Problem: Sendable, Equatable {
    public var range: Range<Int>
    public var message: String
    public init(range: Range<Int>, message: String) {
        self.range = range
        self.message = message
    }
}

public struct Analysis: Sendable {
    /// Sorted, never overlapping. Text outside the spans has the base style.
    public var spans: [Span] = []
    /// Sorted by position.
    public var problems: [Problem] = []
    public init() {}
}

public enum Syntax {
    /// `folder` is where relative Markdown links start; nil for a file that was never saved.
    public static func analyze(
        _ text: [UInt16], as language: Language, folder: URL? = nil,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> Analysis {
        switch language {
        case .plain: Analysis()
        case .json: JSONSyntax.analyze(text)
        case .markdown: MarkdownSyntax.analyze(text, folder: folder, fileExists: fileExists)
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
