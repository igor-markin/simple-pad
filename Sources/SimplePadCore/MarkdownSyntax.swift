import Foundation

/// Highlighting and problems of Markdown, following CommonMark block rules closely enough
/// to know what is code and what is text.
enum MarkdownSyntax {
    /// Longer lines are left without inline highlighting: bracket matching is quadratic.
    static let maxInlineLength = 10_000

    static func analyze(_ text: [UInt16], folder: URL?, fileExists: (String) -> Bool) -> Analysis {
        let document = MarkdownBlocks(text)
        var result = Analysis()
        var flags: [Style] = []
        var known: [String: Bool] = [:]

        for (range, kind) in zip(document.lines, document.kinds) {
            switch kind {
            case .blank: continue
            case .code, .frontMatter, .fence:
                if !range.isEmpty { result.spans.append(Span(range: range, style: .dim)) }
                continue
            case .heading, .html, .text: break
            }
            guard range.count <= maxInlineLength else { continue }
            flags = Array(repeating: [], count: range.count)
            let line = Array(text[range])
            let links = MarkdownInline.scan(line, isHeading: kind == .heading, into: &flags)
            appendRuns(of: flags, at: range.lowerBound, to: &result.spans)
            for link in links {
                let target = String(units: line[link])
                let exists = known[target] ?? linkExists(target, folder: folder, fileExists: fileExists)
                known[target] = exists
                if !exists {
                    let shifted = link.lowerBound + range.lowerBound..<link.upperBound + range.lowerBound
                    result.problems.append(Problem(range: shifted, message: "File not found: \(target)"))
                }
            }
        }
        if let fence = document.unclosedFence {
            result.problems.append(Problem(range: document.lines[fence], message: "Code block is not closed"))
            result.problems.sort { $0.range.lowerBound < $1.range.lowerBound }
        }
        return result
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

    /// Web links, anchors and links that cannot be resolved yet count as existing.
    static func linkExists(_ target: String, folder: URL?, fileExists: (String) -> Bool) -> Bool {
        var path = target
        if path.lowercased().hasPrefix("file://") {
            guard let url = URL(string: path) else { return true }
            return fileExists(url.path(percentEncoded: false))
        }
        if path.hasPrefix("//") || path.firstMatch(of: /^[A-Za-z][A-Za-z0-9+.\-]*:/) != nil { return true }
        // A file name may itself contain “#” or “?”, so the full name is tried first.
        var candidates = [path]
        if let cut = path.firstIndex(where: { $0 == "#" || $0 == "?" }) {
            path = String(path[..<cut])
            candidates.append(path)
        }
        if path.isEmpty { return true }
        guard let folder else { return true }
        candidates += candidates.compactMap(\.removingPercentEncoding)
        return candidates.contains { candidate in
            guard candidate.hasPrefix("/") else {
                return fileExists(folder.appending(path: candidate).standardizedFileURL.path(percentEncoded: false))
            }
            // “/docs/a.md” means the disk root for an editor and the repository root for GitHub.
            var root = folder.standardizedFileURL
            while true {
                let full = root.path(percentEncoded: false)
                if fileExists((full as NSString).appendingPathComponent(candidate)) { return true }
                if root.pathComponents.count <= 1 { return false }
                root.deleteLastPathComponent()
            }
        }
    }
}

/// Splits Markdown into lines and tells code, raw HTML and front matter from ordinary text.
struct MarkdownBlocks {
    enum Kind { case blank, text, heading, fence, code, html, frontMatter }

    /// Without the line feed.
    var lines: [Range<Int>] = []
    var kinds: [Kind] = []
    /// Index of the line that opens a code block without an end.
    var unclosedFence: Int?

    init(_ text: [UInt16]) {
        var start = 0
        for i in text.indices where text[i] == .lf {
            lines.append(start..<i)
            start = i + 1
        }
        lines.append(start..<text.count)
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
            if let tag = text.firstMatch(of: /^<(pre|script|style|textarea)(?:[\s>]|$)/) {
                self = .marker("</\(tag.1)>")
            } else if text.hasPrefix("<!--") {
                self = .marker("-->")
            } else if text.hasPrefix("<?") {
                self = .marker("?>")
            } else if text.hasPrefix("<![cdata[") {
                self = .marker("]]>")
            } else if text.firstMatch(of: /^<![a-z]/) != nil {
                self = .marker(">")
            } else if let tag = text.firstMatch(of: /^<\/?([a-z][a-z0-9]*)(?:[\s>]|\/>|$)/), Self.blockTags.contains(String(tag.1)) {
                self = .blankLine
            } else if !afterText, text.wholeMatch(of: /<\/?[a-z][a-z0-9\-]*(?:\s[^<>]*)?\/?>\s*/) != nil {
                self = .blankLine
            } else {
                return nil
            }
        }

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
    /// Fills `flags` (one per unit) and returns the ranges of link targets.
    static func scan(_ line: [UInt16], isHeading: Bool, into flags: inout [Style]) -> [Range<Int>] {
        var links: [Range<Int>] = []
        func mark(_ range: Range<Int>, _ style: Style, _ flags: inout [Style]) {
            for i in range { flags[i].formUnion(style) }
        }
        var i = 0
        if isHeading {
            mark(line.indices, .strong, &flags)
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
            if let target = definitionTarget(line, from: i) {
                mark(i..<line.count, .dim, &flags)
                return [target]
            }
        }

        let isTable = i < line.count && line[i] == .pipe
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
                if let end { mark(i..<end, .dim, &flags) }
                i = end ?? i + run(line, i)
            case .star, .underscore:
                let count = run(line, i)
                if count <= 3, let end = emphasisEnd(line, i, count) {
                    mark(i..<end, [.emphasis, .strong, [.emphasis, .strong]][count - 1], &flags)
                }
                i += count
            case .less:
                // <https://…> and HTML tags: no emphasis inside.
                if i + 1 < line.count, line[i + 1].isASCIILetter || line[i + 1] == 47,
                   let end = line[i...].firstIndex(of: .greater) {
                    mark(i..<end + 1, .dim, &flags)
                    i = end + 1
                } else {
                    i += 1
                }
            case .openBracket:
                if let close = closingBracket(line, i), close + 1 < line.count, line[close + 1] == .openParen,
                   let link = destination(line, close + 1) {
                    if !link.target.isEmpty { links.append(link.target) }
                    mark(close + 1..<link.end, .dim, &flags)
                    jumps[close] = link.end
                }
                i += 1
            case .closeBracket:
                i = jumps[i] ?? i + 1
            default:
                i += 1
            }
        }
        return links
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
    private static func destination(_ line: [UInt16], _ open: Int) -> (target: Range<Int>, end: Int)? {
        var i = open + 1
        while i < line.count, line[i].isSpace { i += 1 }
        guard let (target, next) = target(line, i, stopsAtParen: true) else { return nil }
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
        return (target, i + 1)
    }

    private static func target(_ line: [UInt16], _ start: Int, stopsAtParen: Bool) -> (Range<Int>, Int)? {
        var i = start
        if i < line.count, line[i] == .less {
            guard let end = line[i...].firstIndex(of: .greater) else { return nil }
            return (i + 1..<end, end + 1)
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
        return (start..<i, i)
    }

    /// “[label]: target”, but not a footnote “[^1]: text”.
    private static func definitionTarget(_ line: [UInt16], from start: Int) -> Range<Int>? {
        guard start < line.count, line[start] == .openBracket, let close = closingBracket(line, start),
              close > start + 1, line[start + 1] != 94, close + 1 < line.count, line[close + 1] == .colon else { return nil }
        var i = close + 2
        while i < line.count, line[i].isSpace { i += 1 }
        guard let (range, next) = target(line, i, stopsAtParen: false), !range.isEmpty else { return nil }
        // Anything but a title after the target makes it an ordinary sentence.
        let rest = line[next...].drop(while: \.isSpace)
        guard rest.isEmpty || [.quote, 39, .openParen].contains(rest.first!) else { return nil }
        return range
    }
}
