/// Strict JSON (RFC 8259): highlighting and whitespace-only formatting.
enum JSONSyntax {
    enum Kind: Equatable { case punctuation, string, number, word, invalid }

    struct Token {
        var kind: Kind
        var range: Range<Int>
        var isValid = true
    }

    static let maxDepth = 512

    static func highlight(_ text: [UInt16]) -> [Span] {
        let tokens = tokenize(text)
        return tokens.indices.compactMap { index in
            let token = tokens[index]
            switch token.kind {
            case .punctuation: return Span(range: token.range, style: .dim)
            case .number, .word: return Span(range: token.range, style: [.emphasis, .value])
            case .invalid: return nil
            case .string:
                let isKey = index + 1 < tokens.count && text[tokens[index + 1].range.lowerBound] == .colon
                return Span(range: token.range, style: isKey ? [.strong, .name] : .string)
            }
        }
    }

    static func format(_ text: [UInt16]) -> [UInt16]? {
        let tokens = tokenize(text)
        guard isValid(tokens, text) else { return nil }
        var out: [UInt16] = []
        out.reserveCapacity(text.count * 2)
        var depth = 0
        func newLine() {
            out.append(.lf)
            out.append(contentsOf: repeatElement(.space, count: depth * 2))
        }
        for (index, token) in tokens.enumerated() {
            let unit = text[token.range.lowerBound]
            guard token.kind == .punctuation else {
                out.append(contentsOf: text[token.range])
                continue
            }
            switch unit {
            case .openBrace, .openBracket:
                out.append(unit)
                depth += 1
                if depth > maxDepth { return nil }
                let next = text[tokens[index + 1].range.lowerBound]
                if next != .closeBrace && next != .closeBracket { newLine() }
            case .closeBrace, .closeBracket:
                depth -= 1
                let previous = text[tokens[index - 1].range.lowerBound]
                if previous != .openBrace && previous != .openBracket { newLine() }
                out.append(unit)
            case .comma:
                out.append(unit)
                newLine()
            default:
                out.append(unit)
                out.append(.space)
            }
        }
        out.append(.lf)
        return out
    }

    // MARK: - Lexer

    static func tokenize(_ text: [UInt16]) -> [Token] {
        var tokens: [Token] = []
        var i = 0
        let end = text.count
        while i < end {
            let start = i
            let unit = text[i]
            switch unit {
            case .space, .tab, .cr, .lf:
                i += 1
                continue
            case .openBrace, .closeBrace, .openBracket, .closeBracket, .comma, .colon:
                i += 1
                tokens.append(Token(kind: .punctuation, range: start..<i))
            case .quote:
                let isValid = scanString(text, &i)
                tokens.append(Token(kind: .string, range: start..<i, isValid: isValid))
            default:
                if unit == .dash || unit.isDigit {
                    while i < end, text[i].isDigit || text[i].isASCIILetter || [43, 45, 46].contains(text[i]) { i += 1 }
                    tokens.append(Token(kind: .number, range: start..<i, isValid: isNumber(text[start..<i])))
                } else if unit.isWord || unit == .underscore {
                    while i < end, text[i].isWord || text[i] == .underscore { i += 1 }
                    let word = String(units: text[start..<i])
                    let isKnown = word == "true" || word == "false" || word == "null"
                    tokens.append(Token(kind: isKnown ? .word : .invalid, range: start..<i, isValid: isKnown))
                } else {
                    i += 1
                    tokens.append(Token(kind: .invalid, range: start..<i, isValid: false))
                }
            }
        }
        return tokens
    }

    /// Returns false for a string that breaks the rules. An unclosed one ends with its line.
    private static func scanString(_ text: [UInt16], _ i: inout Int) -> Bool {
        var isValid = true
        i += 1
        while i < text.count, text[i] != .lf, text[i] != .cr {
            let unit = text[i]
            i += 1
            if unit == .quote { return isValid }
            if unit < 0x20 { isValid = false }
            guard unit == .backslash, i < text.count, text[i] != .lf, text[i] != .cr else { continue }
            switch text[i] {
            case .quote, .backslash, 47, 98, 102, 110, 114, 116: break
            case 117: if text[(i + 1)...].prefix(4).filter(isHex).count < 4 { isValid = false }
            default: isValid = false
            }
            i += 1
        }
        return false
    }

    private static func isHex(_ unit: UInt16) -> Bool {
        unit.isDigit || (65...70).contains(unit) || (97...102).contains(unit)
    }

    private static func isNumber(_ units: ArraySlice<UInt16>) -> Bool {
        var rest = units
        func digits() -> Int {
            let count = rest.prefix { $0.isDigit }.count
            rest = rest.dropFirst(count)
            return count
        }
        if rest.first == .dash { rest = rest.dropFirst() }
        let leadingZero = rest.first == 48
        let whole = digits()
        if whole == 0 || (leadingZero && whole > 1) { return false }
        if rest.first == 46 {
            rest = rest.dropFirst()
            if digits() == 0 { return false }
        }
        if rest.first == 101 || rest.first == 69 {
            rest = rest.dropFirst()
            if rest.first == 43 || rest.first == .dash { rest = rest.dropFirst() }
            if digits() == 0 { return false }
        }
        return rest.isEmpty
    }

    // MARK: - Grammar

    private enum Expect { case value, valueOrEnd, key, keyOrEnd, colon, commaOrEnd, nothing }

    static func isValid(_ tokens: [Token], _ text: [UInt16]) -> Bool {
        var closers: [UInt16] = []
        var expect = Expect.value
        for token in tokens {
            guard token.isValid else { return false }
            let unit = token.kind == .punctuation ? text[token.range.lowerBound] : 0
            if unit == .closeBrace || unit == .closeBracket {
                guard unit == closers.last, [.valueOrEnd, .keyOrEnd, .commaOrEnd].contains(expect) else { return false }
                closers.removeLast()
                expect = closers.isEmpty ? .nothing : .commaOrEnd
                continue
            }
            switch expect {
            case .value, .valueOrEnd:
                switch unit {
                case .openBrace:
                    closers.append(.closeBrace)
                    expect = .keyOrEnd
                case .openBracket:
                    closers.append(.closeBracket)
                    expect = .valueOrEnd
                case 0: expect = closers.isEmpty ? .nothing : .commaOrEnd
                default: return false
                }
            case .key, .keyOrEnd:
                guard token.kind == .string else { return false }
                expect = .colon
            case .colon:
                guard unit == .colon else { return false }
                expect = .value
            case .commaOrEnd:
                guard unit == .comma else { return false }
                expect = closers.last == .closeBrace ? .key : .value
            case .nothing: return false
            }
        }
        return expect == .nothing
    }
}
