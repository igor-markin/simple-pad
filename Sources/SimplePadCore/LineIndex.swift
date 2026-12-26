import Foundation

/// Start offsets of all lines, updated in place on every edit.
public struct LineIndex: Sendable, Equatable {
    public private(set) var starts: [Int] = [0]
    public var count: Int { starts.count }

    static let part = 65_536

    public init() {}
    public init(_ text: NSString) {
        update(text, edited: NSRange(location: 0, length: text.length), delta: text.length)
    }

    /// Zero-based line that contains the UTF-16 offset.
    public func line(at offset: Int) -> Int { firstStart(after: offset) - 1 }

    public func longestLine(in length: Int) -> Int {
        zip(starts, starts.dropFirst() + [length]).reduce(0) { max($0, $1.1 - $1.0) }
    }

    /// `edited` is the changed range in the new text and `delta` the change of length,
    /// exactly as `NSTextStorage` reports them.
    public mutating func update(_ text: NSString, edited: NSRange, delta: Int) {
        // One extra unit on both sides: “\r” and “\r\n” break lines differently.
        let low = max(0, edited.location - 1)
        let high = min(text.length, edited.upperBound + 1)
        var found: [Int] = []
        if high > low {
            // In parts, so that a large file is never copied whole. A part also sees one unit after it.
            var units = [unichar](repeating: 0, count: min(Self.part, high - low) + 1)
            for start in stride(from: low, to: high, by: Self.part) {
                let size = min(Self.part, high - start), count = min(size + 1, text.length - start)
                text.getCharacters(&units, range: NSRange(location: start, length: count))
                for i in 0..<size {
                    let isBreak = units[i] == 10 || (units[i] == 13 && !(i + 1 < count && units[i + 1] == 10))
                    if isBreak { found.append(start + i + 1) }
                }
            }
        }
        // A line that starts at s is caused by the unit at s - 1.
        let first = firstStart(after: low)
        let last = max(first, firstStart(after: high - delta))
        if delta != 0 {
            for i in last..<starts.count { starts[i] += delta }
        }
        starts.replaceSubrange(first..<last, with: found)
    }

    private func firstStart(after offset: Int) -> Int {
        var low = 0, high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] <= offset { low = middle + 1 } else { high = middle }
        }
        return low
    }
}
