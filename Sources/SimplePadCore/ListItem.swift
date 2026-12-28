/// What Return and Tab do in a Markdown list.
public enum ListItem {
    public enum Return: Equatable, Sendable {
        /// The next item: a line feed, the indentation, the marker and an empty checkbox if there is one.
        case next([UInt16])
        /// The item is empty: the line is cleared and the list ends.
        case end
    }

    /// `line` has no line feed. Nil outside of a list and before the text of the item.
    public static func onReturn(_ line: [UInt16], caret: Int) -> Return? {
        guard let item = Item(line[...]) else { return nil }
        var content = line[item.gap.endIndex...]
        var box: [UInt16] = []
        if content.count >= 3, content.first == .openBracket, content.dropFirst(2).first == .closeBracket,
           [.space, 120, 88].contains(content.dropFirst().first!), content.dropFirst(3).first?.isSpace ?? true { // “[ ]”, “[x]”, “[X]”
            box = [.openBracket, .space, .closeBracket, .space]
            content = content.dropFirst(3)
            if !content.isEmpty { content = content.dropFirst() }
        }
        guard caret >= content.startIndex else { return nil }
        if content.allSatisfy(\.isSpace) { return .end }
        guard let next = following(item.marker) else { return nil }
        return .next([.lf] + item.indent + next + (item.gap.count <= 4 ? Array(item.gap) : [.space]) + box)
    }

    /// Whether the line looks like an item; in code it is not one.
    public static func isItem(_ line: ArraySlice<UInt16>) -> Bool { Item(withoutBreak(line)) != nil }

    private static func withoutBreak(_ line: ArraySlice<UInt16>) -> ArraySlice<UInt16> { line.last == .lf ? line.dropLast() : line }

    /// A new beginning for one line: its first `length` units become `text`.
    public struct Change: Equatable, Sendable {
        public let line: Int
        public let length: Int
        public let text: [UInt16]
    }

    /// Tab (`deeper`) and Shift-Tab for some neighboring lines, with or without line feeds. The first item among them goes under
    /// the item above it or out of its parent, and the rest moves by the same distance.
    /// `above` gives the lines before them, 0 is the nearest one. Code is never an item.
    /// Nil where there is no item; empty when it cannot move.
    public static func shift(_ lines: [(units: ArraySlice<UInt16>, isCode: Bool)], deeper: Bool,
                             above: (Int) -> (units: ArraySlice<UInt16>, isCode: Bool)?) -> [Change]? {
        let lines = lines.map { (units: withoutBreak($0.units), isCode: $0.isCode) }
        let items = lines.map { $0.isCode ? nil : Item($0.units) }
        guard let first = items.firstIndex(where: { $0 != nil }), let item = items[first] else { return nil }
        let place = Place(of: item) { above($0).map { (withoutBreak($0.units), $0.isCode) } }
        let column: Int
        if deeper {
            guard let parent = place.parent else { return [] }
            // Next to the items that are already there, or right under the text of the parent.
            column = place.child?.column ?? parent.contentColumn(usesTabs: item.usesTabs || parent.usesTabs)
        } else {
            column = place.outer?.column ?? 0
        }
        let distance = column - item.column
        guard deeper ? distance > 0 : distance < 0 else { return [] }
        let usesTabs = item.usesTabs || place.parent?.usesTabs == true || place.child?.usesTabs == true

        // The numbers go on after the item that is now above on the same level.
        var previous = deeper ? place.child : place.outer
        let isAlone = previous == nil && !deeper
        return lines.indices.dropFirst(first).compactMap { index in
            let line = lines[index].units
            let indent = line.prefix { $0 == .space || $0 == .tab }
            if line.allSatisfy(\.isSpace) || (items[index] == nil && indent.isEmpty) { return nil }
            let moved = max(0, width(indent) + distance)
            var length = indent.count, text = spaces(moved, usesTabs: usesTabs || indent.contains(.tab))
            if let same = items[index], same.column == item.column, same.marker.first!.isDigit, !isAlone {
                var marker: [UInt16]? = [49, same.marker.last!]
                if let previous, previous.marker.first!.isDigit { marker = following(previous.marker).map { $0.dropLast() + same.marker.suffix(1) } }
                let new = marker ?? Array(same.marker)
                length += same.marker.count
                text += new
                previous = Item((new + [.space])[...])
            }
            return Change(line: index, length: length, text: text)
        }
    }

    private struct Item {
        let indent, marker, gap: ArraySlice<UInt16>
        let column: Int
        var usesTabs: Bool { indent.contains(.tab) }

        init?(_ line: ArraySlice<UInt16>) {
            indent = line.prefix { $0 == .space || $0 == .tab }
            let rest = line[indent.endIndex...]
            guard let length = MarkdownBlocks.listMarker(rest), !ListItem.isRule(rest) else { return nil }
            marker = rest.prefix(length)
            gap = rest.dropFirst(length).prefix { $0 == .space || $0 == .tab }
            column = ListItem.width(indent)
        }

        /// Where the text of the item starts.
        func contentColumn(usesTabs: Bool) -> Int {
            let width = marker.count + (1...4 ~= gap.count && !gap.contains(.tab) ? gap.count : 1)
            return usesTabs ? (column + width + 3) / 4 * 4 : column + width
        }
    }

    /// The items above that matter for an item.
    private struct Place {
        /// The nearest one that is not deeper, so the item can go under it.
        var parent: Item?
        /// The last item directly under `parent`.
        var child: Item?
        /// The one that the item is in now.
        var outer: Item?

        init(of item: Item, above: (Int) -> (units: ArraySlice<UInt16>, isCode: Bool)?) {
            var isParagraph = false // the line below is text without indentation
            for index in 0..<10_000 {
                guard outer == nil, let (line, isCode) = above(index) else { return }
                if line.allSatisfy(\.isSpace) {
                    if isParagraph { return } // the list ended before it
                    continue
                }
                isParagraph = false
                if !isCode, let other = Item(line) {
                    if other.column < item.column { outer = other }
                    if parent == nil {
                        if other.column <= item.column { parent = other } else if other.column < child?.column ?? .max { child = other }
                    }
                    if other.column == 0 { return }
                } else if !line.first!.isSpace {
                    if isCode || MarkdownBlocks.isHeading(line) || ListItem.isRule(line) { return }
                    isParagraph = true
                }
            }
        }
    }

    /// A tab goes to the next multiple of four.
    private static func width(_ indent: ArraySlice<UInt16>) -> Int {
        indent.reduce(0) { $1 == .tab ? $0 / 4 * 4 + 4 : $0 + 1 }
    }

    private static func spaces(_ width: Int, usesTabs: Bool) -> [UInt16] {
        usesTabs ? Array(repeating: .tab, count: width / 4) + Array(repeating: .space, count: width % 4) : Array(repeating: .space, count: width)
    }

    /// “- - -” and “* * *” are a line across the page.
    private static func isRule(_ rest: ArraySlice<UInt16>) -> Bool {
        let marks = rest.filter { !$0.isSpace }
        return marks.count >= 3 && marks.allSatisfy { $0 == marks[0] } && (marks[0] == .dash || marks[0] == .star)
    }

    /// The same marker, or the next number with the zeros in front: “9.” and “10.”, “01)” and “02)”.
    private static func following(_ marker: ArraySlice<UInt16>) -> [UInt16]? {
        guard marker.first!.isDigit else { return Array(marker) }
        let digits = marker.dropLast()
        let next = Array(String(Int(String(units: digits))! + 1).utf16)
        guard next.count <= 9 else { return nil } // a longer number does not make a list
        return Array(repeating: 48, count: max(0, digits.count - next.count)) + next + marker.suffix(1)
    }
}
