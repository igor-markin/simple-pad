/// Finds the other quote or bracket of a pair: straight double quotes on one line, and (), [], {} anywhere.
public struct PairSearch: Sendable {
    public let isForward: Bool
    private let own: UInt16, other: UInt16
    private let language: Language
    private var depth = 1

    public enum Start: Sendable { case found(Int), further(PairSearch), none }

    public static func isMark(_ unit: UInt16) -> Bool { unit == .quote || partner(unit) != nil }

    /// `line` is a whole line and `index` is the place of the quote or bracket in it.
    public static func start(_ line: [UInt16], at index: Int, as language: Language) -> Start {
        let unit = line[index]
        if unit == .quote {
            var quotes: [Int] = []
            scan(line, language) { if $1 == .quote { quotes.append($0) } }
            guard let place = quotes.firstIndex(of: index) else { return .none } // an escaped one
            let pair = place ^ 1
            return pair < quotes.count ? .found(quotes[pair]) : .none
        }
        guard let (other, isForward) = partner(unit) else { return .none }
        var search = PairSearch(isForward: isForward, own: unit, other: other, language: language)
        let marks = search.marks(line)
        guard let place = marks.firstIndex(of: index) else { return .none } // inside a JSON string
        let rest = isForward ? Array(marks[(place + 1)...]) : marks[..<place].reversed()
        if let found = search.match(rest, line) { return .found(found) }
        return .further(search)
    }

    /// Goes on through the next whole lines in the direction of the search; returns an index in `lines`.
    public mutating func next(_ lines: [UInt16]) -> Int? {
        let marks = marks(lines)
        return match(isForward ? marks : marks.reversed(), lines)
    }

    private mutating func match(_ marks: [Int], _ text: [UInt16]) -> Int? {
        for index in marks {
            depth += text[index] == own ? 1 : -1
            if depth == 0 { return index }
        }
        return nil
    }

    private func marks(_ text: [UInt16]) -> [Int] {
        var result: [Int] = []
        Self.scan(text, language) { if $1 == own || $1 == other { result.append($0) } }
        return result
    }

    private static func partner(_ unit: UInt16) -> (UInt16, isForward: Bool)? {
        switch unit {
        case .openParen: (.closeParen, true)
        case .openBracket: (.closeBracket, true)
        case .openBrace: (.closeBrace, true)
        case .closeParen: (.openParen, false)
        case .closeBracket: (.openBracket, false)
        case .closeBrace: (.openBrace, false)
        default: nil
        }
    }

    /// Visits quotes and brackets that count: not escaped quotes, and not brackets inside JSON strings.
    /// A string never goes past its line, so any whole lines can be read on their own.
    private static func scan(_ text: [UInt16], _ language: Language, _ visit: (Int, UInt16) -> Void) {
        let isJSON = language == .json
        text.withUnsafeBufferPointer { text in
            var isString = false
            var i = 0
            while i < text.count {
                let unit = text[i]
                switch unit {
                case .lf, .cr: isString = false
                case .backslash:
                    if isJSON ? isString : i + 1 < text.count && text[i + 1] == .quote {
                        if i + 1 < text.count, text[i + 1] != .lf, text[i + 1] != .cr { i += 1 }
                    }
                case .quote:
                    visit(i, unit)
                    isString.toggle()
                case .openParen, .closeParen, .openBracket, .closeBracket, .openBrace, .closeBrace:
                    if !(isJSON && isString) { visit(i, unit) }
                default: break
                }
                i += 1
            }
        }
    }
}
