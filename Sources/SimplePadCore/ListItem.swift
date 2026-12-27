/// What Return does in a Markdown list.
public enum ListItem {
    public enum Return: Equatable, Sendable {
        /// The next item: a line feed, the indentation, the marker and an empty checkbox if there is one.
        case next([UInt16])
        /// The item is empty: the line is cleared and the list ends.
        case end
    }

    /// `line` has no line feed. Nil outside of a list and before the text of the item.
    public static func onReturn(_ line: [UInt16], caret: Int) -> Return? {
        let indent = line.prefix { $0 == .space || $0 == .tab }
        let rest = line[indent.endIndex...]
        guard let length = MarkdownBlocks.listMarker(rest), !isRule(rest) else { return nil }
        let gap = rest.dropFirst(length).prefix { $0 == .space || $0 == .tab }
        let marker = rest.prefix(length)
        var content = rest[gap.endIndex...]
        var box: [UInt16] = []
        if content.count >= 3, content.first == .openBracket, content.dropFirst(2).first == .closeBracket,
           [.space, 120, 88].contains(content.dropFirst().first!), content.dropFirst(3).first?.isSpace ?? true { // “[ ]”, “[x]”, “[X]”
            box = [.openBracket, .space, .closeBracket, .space]
            content = content.dropFirst(3)
            if !content.isEmpty { content = content.dropFirst() }
        }
        guard caret >= content.startIndex else { return nil }
        if content.allSatisfy(\.isSpace) { return .end }
        guard let next = following(marker) else { return nil }
        return .next([.lf] + indent + next + (gap.count <= 4 ? Array(gap) : [.space]) + box)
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
