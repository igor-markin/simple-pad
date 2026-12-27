import Foundation

/// Changes only trailing spaces, blank lines and table widths. Code, raw HTML, front matter
/// and lines indented by four or more columns stay exactly as they are.
enum MarkdownFormatter {
    static func format(_ text: [UInt16]) -> [UInt16] {
        let document = MarkdownBlocks(text)
        // An unclosed code block runs to the end of the file, blank lines included.
        if document.unclosedFence != nil { return text }
        var lines = document.lines.map { text[$0] }
        var kinds = document.kinds
        if lines.last?.isEmpty == true { // not a line, just the end of the previous one
            lines.removeLast()
            kinds.removeLast()
        }
        let raw = rawLines(lines, kinds)
        var out: [ArraySlice<UInt16>] = []
        var pendingBlanks: [ArraySlice<UInt16>] = []

        var i = 0
        while i < lines.count {
            if kinds[i] == .blank {
                pendingBlanks.append(lines[i])
                i += 1
                continue
            }
            // Blank lines before indented text may be a part of an indented code block.
            if raw[i] {
                out += pendingBlanks
            } else if !out.isEmpty {
                let needsBlank = !pendingBlanks.isEmpty
                    || !raw[i - 1] && (isTopHeading(lines[i], kinds[i]) || isTopHeading(lines[i - 1], kinds[i - 1]))
                if needsBlank { out.append([]) }
            }
            pendingBlanks = []

            if raw[i] {
                out.append(lines[i])
                i += 1
            } else if let table = MarkdownTable(lines: lines, kinds: kinds, at: i) {
                out += table.formatted()
                i += table.rowCount
            } else {
                let isLast = kinds[i] == .heading || i + 1 >= lines.count || kinds[i + 1] != .text
                out.append(kinds[i] == .fence ? lines[i] : trimEnd(lines[i], keepsBreak: !isLast))
                i += 1
            }
        }
        if out.isEmpty { return [] }
        var result = Array(out.joined(separator: [.lf]))
        result.append(.lf)
        return result
    }

    /// Lines whose spaces may matter.
    private static func rawLines(_ lines: [ArraySlice<UInt16>], _ kinds: [LineKind]) -> [Bool] {
        var raw = kinds.map { $0 == .code || $0 == .html || $0 == .frontMatter }
        var start = 0
        while start < lines.count {
            guard kinds[start] == .text else {
                if kinds[start] == .heading { raw[start] = isIndented(lines[start]) }
                start += 1
                continue
            }
            var end = kinds[start...].firstIndex { $0 != .text } ?? lines.count
            // Inline code may span several lines of a paragraph, and parsers disagree
            // about tags inside a list item.
            var isUncertain = false
            for i in start..<end {
                if lines[i].first(where: { $0 != .space }) == .less || MarkdownInline.hasOpenCode(lines[i]) { isUncertain = true }
            }
            if isUncertain { end = kinds[end...].firstIndex(of: .blank) ?? lines.count }
            for i in start..<end { raw[i] = isUncertain || isIndented(lines[i]) }
            start = end
        }
        return raw
    }

    private static func isTopHeading(_ line: ArraySlice<UInt16>, _ kind: LineKind) -> Bool {
        kind == .heading && line.first == .hash
    }

    static func isIndented(_ line: ArraySlice<UInt16>) -> Bool {
        var column = 0
        for unit in line {
            if unit == .tab { return true }
            if unit != .space { break }
            column += 1
        }
        return column >= 4
    }

    /// Two trailing spaces are a line break in Markdown, so they are kept where they work.
    static func trimEnd(_ line: ArraySlice<UInt16>, keepsBreak: Bool) -> ArraySlice<UInt16> {
        var end = line.endIndex
        while end > line.startIndex, line[end - 1] == .cr { end -= 1 }
        var content = end
        while content > line.startIndex, line[content - 1].isSpace { content -= 1 }
        let trailing = line[content..<end]
        // “text\ ” would become “text\”, which is a line break.
        if content > line.startIndex, line[content - 1] == .backslash { return line[..<end] }
        let isBreak = trailing.count >= 2 && trailing.suffix(2).allSatisfy { $0 == .space }
        return line[..<content] + (keepsBreak && isBreak ? [.space, .space] : [])
    }
}

struct MarkdownTable {
    struct Row {
        var indent: ArraySlice<UInt16>
        var opens: Bool
        var closes: Bool
        var cells: [ArraySlice<UInt16>]

        init?(_ line: ArraySlice<UInt16>) {
            indent = line.prefix { $0 == .space }
            var body = line.dropFirst(indent.count)
            while let last = body.last, last.isSpace { body = body.dropLast() }
            guard !MarkdownFormatter.isIndented(line), body.contains(.pipe), body.first != .greater else { return nil }

            var bars: [Int] = []
            var i = body.startIndex
            while i < body.endIndex {
                if body[i] == .backslash {
                    // Renderers disagree about “\\|”, so such a table is left alone.
                    if i + 2 < body.endIndex, body[i + 1] == .backslash, body[i + 2] == .pipe { return nil }
                    i += 2
                    continue
                }
                if body[i] == .pipe { bars.append(i) }
                i += 1
            }
            guard !bars.isEmpty else { return nil }
            opens = bars.first == body.startIndex
            if opens { bars.removeFirst() }
            closes = bars.last == body.endIndex - 1
            if closes { bars.removeLast() }
            cells = []
            var start = opens ? body.startIndex + 1 : body.startIndex
            for bar in bars + [closes ? body.endIndex - 1 : body.endIndex] {
                guard bar >= start else { return nil }
                var cell = body[start..<bar].drop(while: \.isSpace)
                while let last = cell.last, last.isSpace { cell = cell.dropLast() }
                cells.append(cell)
                start = bar + 1
            }
            // “#|a” and “-|a” would turn into a heading and a list item: “# | a”, “- | a”.
            if !opens, MarkdownBlocks.isHeading(cells[0]) || MarkdownBlocks.listMarker(cells[0] + [.space]) != nil { return nil }
        }

        var isRuler: Bool {
            cells.allSatisfy { cell in
                var rest = cell
                if rest.first == .colon { rest = rest.dropFirst() }
                if rest.last == .colon { rest = rest.dropLast() }
                return !rest.isEmpty && rest.allSatisfy { $0 == .dash }
            }
        }
    }

    private var rows: [Row] = []
    var rowCount: Int { rows.count }

    init?(lines: [ArraySlice<UInt16>], kinds: [LineKind], at start: Int) {
        guard start + 1 < lines.count, kinds[start] == .text, kinds[start + 1] == .text,
              let header = Row(lines[start]), !header.isRuler,
              let ruler = Row(lines[start + 1]), ruler.isRuler, header.cells.count == ruler.cells.count,
              // Last, because it looks back over the whole paragraph, and a text file may be a single one.
              !Self.continuesBlock(lines, kinds, start) else { return nil }
        rows = [header, ruler]
        var i = start + 2
        while i < lines.count, kinds[i] == .text, let row = Row(lines[i]),
              MarkdownBlocks.listMarker(lines[i].drop(while: \.isSpace)) == nil {
            rows.append(row)
            i += 1
        }
    }

    /// A line right after a list item, a quote or another row belongs to it and cannot start a table.
    private static func continuesBlock(_ lines: [ArraySlice<UInt16>], _ kinds: [LineKind], _ start: Int) -> Bool {
        var i = start
        while i >= 0, kinds[i] == .text {
            let rest = lines[i].drop(while: \.isSpace)
            if i < start, lines[i].contains(.pipe) { return true }
            if rest.first == .greater || MarkdownBlocks.listMarker(rest + [.space]) != nil { return true }
            i -= 1
        }
        return false
    }

    func formatted() -> [ArraySlice<UInt16>] {
        var widths = Array(repeating: 3, count: rows[0].cells.count)
        for (index, row) in rows.enumerated() where index != 1 {
            for (column, cell) in row.cells.enumerated() where column < widths.count {
                widths[column] = max(widths[column], Self.width(cell))
            }
        }
        return rows.enumerated().map { index, row in
            var line = Array(row.indent)
            if row.opens { line += [.pipe, .space] }
            for (column, cell) in row.cells.enumerated() {
                let width = column < widths.count ? widths[column] : 0
                if index == 1 {
                    let left = cell.first == .colon, right = cell.last == .colon
                    if left { line.append(.colon) }
                    line += Array(repeating: .dash, count: width - (left ? 1 : 0) - (right ? 1 : 0))
                    if right { line.append(.colon) }
                } else {
                    line += cell
                    // Without a closing bar, padding of the last cell would be trailing spaces.
                    if column < row.cells.count - 1 || row.closes {
                        line += Array(repeating: .space, count: max(0, width - Self.width(cell)))
                    }
                }
                if column < row.cells.count - 1 { line += [.space, .pipe, .space] }
            }
            if row.closes { line += [.space, .pipe] }
            return line[...]
        }
    }

    /// Columns in a monospaced font: combining marks take none, CJK and emoji take two.
    static func width(_ cell: ArraySlice<UInt16>) -> Int {
        String(units: cell).reduce(0) { sum, character in
            let scalar = character.unicodeScalars.first!
            let isWide = scalar.properties.isEmojiPresentation
                || character.unicodeScalars.contains { $0.value == 0xFE0F }
                || (0x1100...0x115F).contains(scalar.value) || (0x2E80...0xA4CF).contains(scalar.value)
                || (0xAC00...0xD7A3).contains(scalar.value) || (0xF900...0xFAFF).contains(scalar.value)
                || (0xFE30...0xFE6F).contains(scalar.value) || (0xFF00...0xFF60).contains(scalar.value)
                || (0x20000...0x3FFFD).contains(scalar.value)
            return sum + (isWide ? 2 : 1)
        }
    }
}
