import Foundation

/// Highlighting of Markdown, following CommonMark block rules closely enough
/// to know what is code and what is text.
enum MarkdownSyntax {
    /// Longer lines are left without inline highlighting: bracket matching is quadratic.
    static let maxInlineLength = 10_000

    static func highlight(_ text: [UInt16], lines: [Range<Int>], kinds: ArraySlice<LineKind>) -> [Span] {
        var spans: [Span] = []
        for (range, kind) in zip(lines, kinds) {
            switch kind {
            case .blank: continue
            case .code, .fence:
                // With the line feed, so that empty lines do not cut the plate into pieces.
                let end = min(range.upperBound + 1, text.count)
                if range.lowerBound < end {
                    spans.append(Span(range: range.lowerBound..<end, style: .code))
                }
            case .frontMatter:
                if !range.isEmpty { spans.append(Span(range: range, style: .dim)) }
            case .heading, .html, .text:
                guard range.count <= maxInlineLength else { continue }
                var flags = [Style](repeating: [], count: range.count)
                MarkdownInline.scan(Array(text[range]), isHeading: kind == .heading, into: &flags)
                appendRuns(of: flags, at: range.lowerBound, to: &spans)
            }
        }
        return spans
    }

    private static func appendRuns(of flags: [Style], at offset: Int, to spans: inout [Span]) {
        var start = 0
        while start < flags.count {
            var end = start + 1
            while end < flags.count, flags[end] == flags[start] { end += 1 }
            if !flags[start].isEmpty {
                spans.append(Span(range: offset + start..<offset + end, style: flags[start]))
            }
            start = end
        }
    }

}

/// Splits Markdown into lines and tells code, raw HTML and front matter from ordinary text.
struct MarkdownBlocks {
    /// Without the line feed.
    let lines: [Range<Int>]
    var kinds: [LineKind] = []
    /// Index of the line that opens a code block without an end.
    var unclosedFence: Int?

    init(_ text: [UInt16]) {
        var lines: [Range<Int>] = []
        var start = 0
        for i in text.indices where text[i] == .lf {
            lines.append(start..<i)
            start = i + 1
        }
        lines.append(start..<text.count)
        self.init(text, lines: lines)
    }

    init(_ text: [UInt16], lines: [Range<Int>]) {
        self.lines = lines
        kinds.reserveCapacity(lines.count)

        var openFence: (fence: Fence, line: Int)?
        var htmlEnd: HTMLEnd?
        var index = Self.frontMatterLength(text, lines)
        kinds.append(contentsOf: repeatElement(.frontMatter, count: index))

        while index < lines.count {
            let line = text[lines[index]]
            defer { index += 1 }

            if let open = openFence {
                let (rest, quotes) = Self.stripQuotes(line, max: open.fence.quotes)
                if quotes == open.fence.quotes {
                    if open.fence.isClosed(by: rest) {
                        openFence = nil
                        kinds.append(.fence)
                    } else {
                        kinds.append(.code)
                    }
                    continue
                }
                openFence = nil // the end of a quote also ends the code block inside it
            }
            if let end = htmlEnd {
                if case .blankLine = end, line.allSatisfy(\.isSpace) {
                    htmlEnd = nil
                } else {
                    kinds.append(.html)
                    if case .marker(let marker) = end, String(units: line).lowercased().contains(marker) { htmlEnd = nil }
                    continue
                }
            }
            if line.allSatisfy(\.isSpace) {
                kinds.append(.blank)
            } else if let fence = Fence(line) {
                openFence = (fence, index)
                kinds.append(.fence)
            } else if let end = HTMLEnd(line, afterText: kinds.last == .text) {
                kinds.append(.html)
                htmlEnd = end
                if case .marker(let marker) = end, String(units: line).lowercased().contains(marker) { htmlEnd = nil }
            } else {
                kinds.append(Self.isHeading(line) ? .heading : .text)
            }
        }
        unclosedFence = openFence?.line
    }

    private static func frontMatterLength(_ text: [UInt16], _ lines: [Range<Int>]) -> Int {
        func trimmed(_ range: Range<Int>) -> String {
            guard range.count < 10 else { return "" }
            return String(units: text[range]).trimmingCharacters(in: .whitespaces.union(.newlines))
        }
        guard text.first == .dash, trimmed(lines[0]) == "---" else { return 0 }
        guard let end = lines.dropFirst().firstIndex(where: { ["---", "..."].contains(trimmed($0)) }) else { return 0 }
        return end + 1
    }

    static func isHeading(_ line: ArraySlice<UInt16>) -> Bool {
        let rest = line.drop { $0 == .space }
        guard rest.startIndex - line.startIndex <= 3 else { return false }
        let level = rest.prefix { $0 == .hash }.count
        guard (1...6).contains(level) else { return false }
        let after = rest.dropFirst(level)
        return after.isEmpty || after.first!.isSpace
    }

    static func stripQuotes(_ line: ArraySlice<UInt16>, max: Int) -> (rest: ArraySlice<UInt16>, quotes: Int) {
        var rest = line
        var quotes = 0
        while quotes < max {
            let trimmed = rest.drop(while: \.isSpace)
            guard trimmed.first == .greater else { break }
            rest = trimmed.dropFirst()
            quotes += 1
        }
        return (rest, quotes)
    }

    /// Length of “- ”, “* ”, “+ ”, “1. ” or “1) ” at the start of the slice, or nil.
    static func listMarker(_ rest: ArraySlice<UInt16>) -> Int? {
        guard let first = rest.first else { return nil }
        var length = 1
        if first.isDigit {
            length = rest.prefix { $0.isDigit }.count
            guard length <= 9, let mark = rest.dropFirst(length).first, mark == 46 || mark == .closeParen else { return nil }
            length += 1
        } else if first != .dash && first != .star && first != 43 {
            return nil
        }
        guard rest.dropFirst(length).first?.isSpace == true else { return nil }
        return length
    }

    struct Fence {
        var mark: UInt16
        var length: Int
        var indent: Int
        var quotes = 0

        /// Any indentation is accepted: code blocks inside nested lists are far more common
        /// than indented code that shows a fence.
        init?(_ line: ArraySlice<UInt16>) {
            var rest = line
            var origin = line.startIndex
            while true {
                rest = rest.drop(while: \.isSpace)
                if rest.first == .greater {
                    rest = rest.dropFirst()
                    quotes += 1
                    origin = rest.startIndex
                } else if let marker = MarkdownBlocks.listMarker(rest) {
                    rest = rest.dropFirst(marker)
                } else {
                    break
                }
            }
            guard let first = rest.first, first == .backtick || first == .tilde else { return nil }
            mark = first
            length = rest.prefix { $0 == first }.count
            indent = rest.startIndex - origin
            guard length >= 3 else { return nil }
            if mark == .backtick, rest.dropFirst(length).contains(.backtick) { return nil }
        }

        func isClosed(by line: ArraySlice<UInt16>) -> Bool {
            let rest = line.drop(while: \.isSpace)
            guard rest.startIndex - line.startIndex <= indent + 3 else { return false }
            let count = rest.prefix { $0 == mark }.count
            return count >= length && rest.dropFirst(count).allSatisfy(\.isSpace)
        }
    }

    enum HTMLEnd {
        case marker(String), blankLine

        /// The seven HTML block starts of CommonMark.
        init?(_ line: ArraySlice<UInt16>, afterText: Bool) {
            let trimmed = line.drop { $0 == .space }
            guard trimmed.first == .less, trimmed.startIndex - line.startIndex <= 3 else { return nil }
            let text = String(units: trimmed).lowercased()
            if let tag = text.firstMatch(of: Self.rawTag) {
                self = .marker("</\(tag.1)>")
            } else if text.hasPrefix("<!--") {
                self = .marker("-->")
            } else if text.hasPrefix("<?") {
                self = .marker("?>")
            } else if text.hasPrefix("<![cdata[") {
                self = .marker("]]>")
            } else if text.firstMatch(of: Self.declaration) != nil {
                self = .marker(">")
            } else if let tag = text.firstMatch(of: Self.tag), Self.blockTags.contains(String(tag.1)) {
                self = .blankLine
            } else if !afterText, text.wholeMatch(of: Self.loneTag) != nil {
                self = .blankLine
            } else {
                return nil
            }
        }

        // Made once: a new expression for every line takes most of the time. Nothing changes them later.
        private nonisolated(unsafe) static let rawTag = /^<(pre|script|style|textarea)(?:[\s>]|$)/
        private nonisolated(unsafe) static let declaration = /^<![a-z]/
        private nonisolated(unsafe) static let tag = /^<\/?([a-z][a-z0-9]*)(?:[\s>]|\/>|$)/
        private nonisolated(unsafe) static let loneTag = /<\/?[a-z][a-z0-9\-]*(?:\s[^<>]*)?\/?>\s*/

        static let blockTags = Set("""
        address article aside base basefont blockquote body caption center col colgroup dd details dialog dir div dl dt \
        fieldset figcaption figure footer form frame frameset h1 h2 h3 h4 h5 h6 head header hr html iframe legend li link \
        main menu menuitem nav noframes ol optgroup option p param search section summary table tbody td tfoot th thead \
        title tr track ul
        """.split(separator: " ").map(String.init))
    }
}

/// Inline marks of one line.
enum MarkdownInline {
    /// Fills `flags`, one per unit.
    static func scan(_ line: [UInt16], isHeading: Bool, into flags: inout [Style]) {
        func mark(_ range: Range<Int>, _ style: Style, _ flags: inout [Style]) {
            for i in range { flags[i].formUnion(style) }
        }
        var i = 0
        if isHeading {
            mark(line.indices, [.strong, .name], &flags)
            i = line.firstIndex(of: .hash)!
            while i < line.count, line[i] == .hash {
                flags[i].formUnion(.dim)
                i += 1
            }
        } else {
            while i < line.count {
                if line[i].isSpace {
                    i += 1
                } else if line[i] == .greater {
                    flags[i] = .dim
                    i += 1
                } else if let length = MarkdownBlocks.listMarker(line[i...]) {
                    mark(i..<i + length, .strong, &flags)
                    i += length
                } else {
                    break
                }
            }
            if isDefinition(line, from: i) { return mark(i..<line.count, .dim, &flags) }
        }

        let isTable = i < line.count && line[i] == .pipe
        var closers: Set<Int> = [] // ends of emphasis: they do not start another one
        var jumps: [Int: Int] = [:] // “]” of a link → the unit after its “)”
        while i < line.count {
            let unit = line[i]
            switch unit {
            case .backslash:
                i += 2
            case .pipe where isTable:
                flags[i].formUnion(.dim)
                i += 1
            case .backtick:
                let end = codeEnd(line, i)
                if let end { mark(i..<end, .code, &flags) }
                i = end ?? i + run(line, i)
            case .star, .underscore:
                let count = run(line, i)
                if count <= 3, !closers.contains(i), let end = emphasisEnd(line, i, count) {
                    closers.insert(end - count)
                    mark(i..<end, [.emphasis, .strong, [.emphasis, .strong]][count - 1], &flags)
                }
                i += count
            case .less:
                // <https://…> and HTML tags: no emphasis inside.
                if i + 1 < line.count, line[i + 1].isASCIILetter || line[i + 1] == 47,
                   let end = line[i...].firstIndex(of: .greater) {
                    let inside = line[i + 1..<end]
                    let isLink = inside.contains(.colon) && !inside.contains(where: \.isSpace)
                    mark(i..<end + 1, .dim, &flags)
                    if isLink { for j in inside.indices { flags[j] = .link } }
                    i = end + 1
                } else {
                    i += 1
                }
            case .openBracket:
                if let close = closingBracket(line, i), close + 1 < line.count, line[close + 1] == .openParen,
                   let end = destinationEnd(line, close + 1) {
                    mark(i + 1..<close, .link, &flags)
                    mark(close + 1..<end, .dim, &flags)
                    jumps[close] = end
                }
                i += 1
            case .closeBracket:
                i = jumps[i] ?? i + 1
            default:
                i += 1
            }
        }
    }

    private static func run(_ line: [UInt16], _ start: Int) -> Int {
        var end = start
        while end < line.count, line[end] == line[start] { end += 1 }
        return end - start
    }

    private static func codeEnd(_ line: [UInt16], _ start: Int) -> Int? {
        let length = run(line, start)
        var i = start + length
        while i < line.count {
            guard line[i] == .backtick else {
                i += 1
                continue
            }
            let count = run(line, i)
            i += count
            if count == length { return i }
        }
        return nil
    }

    /// True when a code span is not closed on its own line.
    static func hasOpenCode(_ line: ArraySlice<UInt16>) -> Bool {
        guard line.contains(.backtick) else { return false }
        let line = Array(line)
        var i = 0
        while i < line.count {
            if line[i] == .backslash {
                i += 2
            } else if line[i] == .backtick {
                guard let end = codeEnd(line, i) else { return true }
                i = end
            } else {
                i += 1
            }
        }
        return false
    }

    private static func emphasisEnd(_ line: [UInt16], _ start: Int, _ count: Int) -> Int? {
        let unit = line[start]
        var i = start + count
        guard i < line.count, !line[i].isSpace else { return nil }
        if unit == .underscore, start > 0, line[start - 1].isWord { return nil }
        while i < line.count {
            if line[i] == .backslash {
                i += 2
            } else if line[i] == .backtick {
                i = codeEnd(line, i) ?? i + run(line, i)
            } else if line[i] == unit {
                let length = run(line, i)
                let end = i + length
                let closes = !line[i - 1].isSpace && (unit == .star || end == line.count || !line[end].isWord)
                if closes, length == count { return end }
                i = end
            } else {
                i += 1
            }
        }
        return nil
    }

    private static func closingBracket(_ line: [UInt16], _ start: Int) -> Int? {
        var depth = 0
        var i = start
        while i < line.count {
            switch line[i] {
            case .backslash: i += 1
            case .backtick: i = (codeEnd(line, i) ?? i + run(line, i)) - 1
            case .openBracket: depth += 1
            case .closeBracket:
                depth -= 1
                if depth == 0 { return i }
            default: break
            }
            i += 1
        }
        return nil
    }

    /// Parses “(target "title")” that starts at `open`.
    private static func destinationEnd(_ line: [UInt16], _ open: Int) -> Int? {
        var i = open + 1
        while i < line.count, line[i].isSpace { i += 1 }
        guard let next = targetEnd(line, i, stopsAtParen: true) else { return nil }
        i = next
        while i < line.count, line[i].isSpace { i += 1 }
        if i < line.count, line[i] != .closeParen {
            let closer: UInt16 = line[i] == .openParen ? .closeParen : line[i]
            guard i > next, [.quote, 39, .closeParen].contains(closer) else { return nil }
            i += 1
            while i < line.count, line[i] != closer { i += line[i] == .backslash ? 2 : 1 }
            i += 1
            while i < line.count, line[i].isSpace { i += 1 }
        }
        guard i < line.count, line[i] == .closeParen else { return nil }
        return i + 1
    }

    private static func targetEnd(_ line: [UInt16], _ start: Int, stopsAtParen: Bool) -> Int? {
        var i = start
        if i < line.count, line[i] == .less {
            return line[i...].firstIndex(of: .greater).map { $0 + 1 }
        }
        var depth = 0
        while i < line.count, !line[i].isSpace {
            if line[i] == .backslash, i + 1 < line.count { i += 1 }
            else if line[i] == .openParen { depth += 1 }
            else if line[i] == .closeParen {
                if depth == 0, stopsAtParen { break }
                depth -= 1
            }
            i += 1
        }
        return i
    }

    /// “[label]: target”, but not a footnote “[^1]: text”.
    private static func isDefinition(_ line: [UInt16], from start: Int) -> Bool {
        guard start < line.count, line[start] == .openBracket, let close = closingBracket(line, start),
              close > start + 1, line[start + 1] != 94, close + 1 < line.count, line[close + 1] == .colon else { return false }
        var i = close + 2
        while i < line.count, line[i].isSpace { i += 1 }
        guard let next = targetEnd(line, i, stopsAtParen: false), next > i else { return false }
        // Anything but a title after the target makes it an ordinary sentence.
        let rest = line[next...].drop(while: \.isSpace)
        return rest.isEmpty || [.quote, 39, .openParen].contains(rest.first!)
    }
}
