import Foundation

/// How text is stored on disk. A file that was opened and saved without edits keeps every byte.
public struct TextFormat: Codable, Equatable, Sendable {
    public enum LineEnding: String, Codable, Sendable { case lf = "\n", crlf = "\r\n", cr = "\r" }

    public private(set) var encodingValue: UInt = String.Encoding.utf8.rawValue
    public private(set) var mark = Data()
    public private(set) var lineEnding = LineEnding.lf

    public var encoding: String.Encoding { String.Encoding(rawValue: encodingValue) }

    public init() {}

    public enum Failure: LocalizedError {
        case notText, notEncodable(String)

        public var errorDescription: String? {
            switch self {
            case .notText: "The file is not a text file."
            case .notEncodable(let name): "Some characters do not exist in the file’s encoding (\(name))."
            }
        }
    }

    public static func decode(_ data: Data) throws -> (text: String, format: TextFormat) {
        let marks: [([UInt8], String.Encoding)] = [
            ([0xEF, 0xBB, 0xBF], .utf8), ([0xFF, 0xFE, 0, 0], .utf32LittleEndian), ([0, 0, 0xFE, 0xFF], .utf32BigEndian),
            ([0xFF, 0xFE], .utf16LittleEndian), ([0xFE, 0xFF], .utf16BigEndian),
        ]
        for (mark, encoding) in marks where data.starts(with: mark) {
            if let result = attempt(data, encoding, mark: Data(mark)) { return result }
        }
        if let result = attempt(data, .utf8, mark: Data()) { return result }
        guard !data.contains(0) else { throw Failure.notText }
        // Old one-byte files: let the system guess, then insist that the guess is lossless.
        let guess = NSString.stringEncoding(for: data, encodingOptions: [.allowLossyKey: false],
                                            convertedString: nil, usedLossyConversion: nil)
        for encoding in [looksHebrew(data) ? windowsHebrew : String.Encoding(rawValue: guess), .windowsCP1251, .isoLatin1] where encoding.rawValue != 0 {
            if let result = attempt(data, encoding, mark: Data()) { return result }
        }
        throw Failure.notText
    }

    private static let windowsHebrew = String.Encoding(rawValue:
        CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.windowsHebrew.rawValue)))

    /// The system mistakes Hebrew for Russian. Hebrew letters take only the bytes E0…FA, while
    /// Russian text of any length also has capitals, “ы”, “э”, “ю” and “я” outside that range.
    private static func looksHebrew(_ data: Data) -> Bool {
        let high = data.filter { $0 >= 0x80 }
        return high.count >= 40 && high.allSatisfy { (0xE0...0xFA).contains($0) }
    }

    private static func attempt(_ data: Data, _ encoding: String.Encoding, mark: Data) -> (text: String, format: TextFormat)? {
        guard let raw = String(data: mark.isEmpty ? data : Data(data.dropFirst(mark.count)), encoding: encoding) else { return nil }
        var format = TextFormat()
        format.encodingValue = encoding.rawValue
        format.mark = mark
        format.lineEnding = uniformLineEnding(raw)
        let text = format.lineEnding == .lf ? raw : normalize(raw)
        guard isSame(raw, format, data) ?? ((try? format.encode(text)) == data) else { return nil }
        return (text, format)
    }

    /// Whether saving gives the same bytes, found without a second copy of the file; nil if that takes encoding.
    private static func isSame(_ raw: String, _ format: TextFormat, _ data: Data) -> Bool? {
        guard format.encoding == .utf8, format.lineEnding == .lf else { return nil }
        let body = data.dropFirst(format.mark.count)
        return raw.utf8.withContiguousStorageIfAvailable { text in
            text.count == body.count && (text.isEmpty || body.withUnsafeBytes { memcmp($0.baseAddress!, text.baseAddress!, text.count) == 0 })
        }
    }

    public func encode(_ text: String) throws -> Data {
        var text = text
        if lineEnding != .lf {
            text = Self.normalize(text)
            text = (text as NSString).replacingOccurrences(
                of: "\n", with: lineEnding.rawValue, options: .literal, range: NSRange(location: 0, length: text.utf16.count))
        }
        guard let body = text.data(using: encoding, allowLossyConversion: false) else {
            throw Failure.notEncodable(String.localizedName(of: encoding))
        }
        return mark + body
    }

    public mutating func switchToUTF8() {
        encodingValue = String.Encoding.utf8.rawValue
        mark = Data()
    }

    /// Mixed line endings are left in the text as they are.
    private static func uniformLineEnding(_ text: String) -> LineEnding {
        var crlf = 0, lf = 0, cr = 0
        var previous: UInt16 = 0
        for unit in text.utf16 {
            if unit == .lf {
                if previous == .cr {
                    crlf += 1
                    cr -= 1
                } else {
                    lf += 1
                }
            } else if unit == .cr {
                cr += 1
            }
            previous = unit
        }
        if crlf > 0, lf == 0, cr == 0 { return .crlf }
        if cr > 0, lf == 0, crlf == 0 { return .cr }
        return .lf
    }

    /// Turns every line ending into “\n”.
    public static func normalize(_ text: String) -> String {
        guard text.utf16.contains(.cr) else { return text }
        let step = (text as NSString).replacingOccurrences(
            of: "\r\n", with: "\n", options: .literal, range: NSRange(location: 0, length: text.utf16.count))
        return (step as NSString).replacingOccurrences(
            of: "\r", with: "\n", options: .literal, range: NSRange(location: 0, length: step.utf16.count))
    }
}
