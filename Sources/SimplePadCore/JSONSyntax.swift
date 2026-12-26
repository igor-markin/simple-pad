/// Strict JSON (RFC 8259): highlighting, the first syntax error, and whitespace-only formatting.
enum JSONSyntax {
    enum Kind: Equatable { case punctuation, string, number, word, invalid }

    struct Token {
        var kind: Kind
        var range: Range<Int>
        var error: String?
    }

    static let maxDepth = 512

    static func analyze(_ text: [UInt16]) -> Analysis {
        let tokens = tokenize(text)
        var result = Analysis()
        result.spans.reserveCapacity(tokens.count)
        for (index, token) in tokens.enumerated() {
            let style: Style
            switch token.kind {
            case .punctuation: style = .dim
            case .number, .word: style = .emphasis
            case .string:
                let isKey = index + 1 < tokens.count && text[tokens[index + 1].range.lowerBound] == .colon
                if !isKey { continue }
                style = .strong
            case .invalid: continue
            }
            result.spans.append(Span(range: token.range, style: style))
        }
        if let problem = firstProblem(tokens, text) { result.problems = [problem] }
        return result
    }

    static func format(_ text: [UInt16]) -> [UInt16]? {
        let tokens = tokenize(text)
        guard !tokens.isEmpty, firstProblem(tokens, text) == nil else { return nil }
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
                let error = scanString(text, &i)
                tokens.append(Token(kind: .string, range: start..<i, error: error))
            default:
                if unit == .dash || unit.isDigit {
                    while i < end, text[i].isDigit || text[i].isASCIILetter || [43, 45, 46].contains(text[i]) { i += 1 }
                    let valid = isNumber(text[start..<i])
                    tokens.append(Token(kind: .number, range: start..<i, error: valid ? nil : "Invalid number"))
                } else if unit.isWord || unit == .underscore {
                    while i < end, text[i].isWord || text[i] == .underscore { i += 1 }
                    let word = String(units: text[start..<i])
                    let valid = word == "true" || word == "false" || word == "null"
                    tokens.append(Token(kind: valid ? .word : .invalid, range: start..<i,
                                        error: valid ? nil : "Unexpected “\(word.prefix(20))”"))
                } else {
                    i += 1
                    if UTF16.isLeadSurrogate(unit), i < end, UTF16.isTrailSurrogate(text[i]) { i += 1 }
                    let isComment = unit == 47 && i < end && (text[i] == 47 || text[i] == .star)
                    let message = isComment ? "Comments are not allowed in JSON"
                        : unit == 39 ? "Use double quotes" : "Unexpected “\(String(units: text[start..<i]))”"
                    tokens.append(Token(kind: .invalid, range: start..<i, error: message))
                }
            }
        }
        return tokens
    }

    private static func scanString(_ text: [UInt16], _ i: inout Int) -> String? {
        var error: String?
        i += 1
        while i < text.count {
            let unit = text[i]
            if unit == .quote {
                i += 1
                return error
            }
            if unit == .lf || unit == .cr { return "Missing closing quote" }
            if unit < 0x20 { error = error ?? "Control character in string: use an escape such as \\t" }
            guard unit == .backslash else {
                i += 1
                continue
            }
            i += 1
            guard i < text.count, text[i] != .lf, text[i] != .cr else { return "Missing closing quote" }
            switch text[i] {
            case .quote, .backslash, 47, 98, 102, 110, 114, 116:
                i += 1
            case 117:
                i += 1
                var digits = 0
                while digits < 4, i < text.count, isHex(text[i]) {
                    i += 1
                    digits += 1
                }
                if digits < 4 { error = error ?? "\\u needs four hex digits" }
            default:
                error = error ?? "Unknown escape in string"
                i += 1
            }
        }
        return "Missing closing quote"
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

    /// Only the first error is reported: everything after it is guesswork.
    static func firstProblem(_ tokens: [Token], _ text: [UInt16]) -> Problem? {
        guard let last = tokens.last else { return nil }
        var closers: [UInt16] = []
        var expect = Expect.value
        for token in tokens {
            func fail(_ message: String) -> Problem { Problem(range: token.range, message: message) }
            if let error = token.error { return fail(error) }
            let unit = token.kind == .punctuation ? text[token.range.lowerBound] : 0
            if expect == .nothing { return fail("Unexpected text after the end of JSON") }

            if unit == .closeBrace || unit == .closeBracket {
                guard let closer = closers.last else { return fail("Unexpected “\(String(units: [unit]))”") }
                guard unit == closer else { return fail("Expected “\(String(units: [closer]))”") }
                switch expect {
                case .valueOrEnd, .keyOrEnd, .commaOrEnd: break
                case .key: return fail("Extra comma before this bracket")
                case .value where closer == .closeBracket: return fail("Extra comma before this bracket")
                case .colon: return fail("Expected “:” after the key")
                default: return fail("Expected a value")
                }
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
                default: return fail("Expected a value")
                }
            case .key, .keyOrEnd:
                guard token.kind == .string else { return fail("Expected a key in double quotes") }
                expect = .colon
            case .colon:
                guard unit == .colon else { return fail("Expected “:” after the key") }
                expect = .value
            case .commaOrEnd:
                guard unit == .comma else { return fail("Missing comma before this") }
                expect = closers.last == .closeBrace ? .key : .value
            case .nothing: break
            }
        }
        if let closer = closers.last {
            return Problem(range: last.range, message: "Missing “\(String(units: [closer]))” at the end")
        }
        return nil
    }
}
