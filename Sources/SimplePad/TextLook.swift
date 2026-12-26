import AppKit
import CoreText
import SimplePadCore

/// The only look the text has: JetBrains Mono, with weight, slant, underlines, plates and brightness
/// for meaning. Color only repeats it, so the text reads the same without color.
@MainActor
enum TextLook {
    static let sizeChanged = Notification.Name("SimplePadTextSizeChanged")
    static let styleKey = NSAttributedString.Key("SimplePadStyle")
    private static let sizeKey = "TextSize"

    static var size: CGFloat {
        get {
            let saved = UserDefaults.standard.double(forKey: sizeKey)
            return saved == 0 ? 13 : min(max(saved, 8), 48)
        }
        set {
            UserDefaults.standard.set(Double(min(max(newValue, 8), 48)), forKey: sizeKey)
            cache = [:]
            NotificationCenter.default.post(name: sizeChanged, object: nil)
        }
    }

    // Blue, amber and gray stay apart in red-green color blindness, and their brightness
    // differs too. Nothing is pure white. Contrast is checked in the tests.
    static let text = color(light: 0x303030, dark: 0xC4C4C4)
    static let dim = color(light: 0x737373, dark: 0x8A8A8A)
    static let blue = color(light: 0x0A4A8F, dark: 0x6CAEE8)
    static let amber = color(light: 0x8A5700, dark: 0xD9B670)
    static let value = color(light: 0x000000, dark: 0xE2E2E2)
    static let plate = color(light: 0xEEEEEE, dark: 0x333333)

    static let pairPlate = color(light: 0x999999, dark: 0x666666)
    static let pair: [NSAttributedString.Key: Any] = [.foregroundColor: color(light: 0x000000, dark: 0xFFFFFF), .backgroundColor: pairPlate]

    private static func color(light: Int, dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            func part(_ shift: Int) -> CGFloat { CGFloat(hex >> shift & 255) / 255 }
            return NSColor(srgbRed: part(16), green: part(8), blue: part(0), alpha: 1)
        }
    }

    private static func color(_ style: Style) -> NSColor {
        if style.contains(.dim) { return dim }
        if style.contains(.link) { return blue }
        if !style.isDisjoint(with: [.code, .string]) { return amber }
        return style.contains(.name) ? blue : style.contains(.value) ? value : text
    }

    private static var cache: [Bool: [Style: [NSAttributedString.Key: Any]]] = [:]

    /// Ligatures such as “!=” make very long lines several times slower to lay out.
    static func attributes(_ style: Style, ligatures: Bool) -> [NSAttributedString.Key: Any] {
        if let cached = cache[ligatures]?[style] { return cached }
        var result: [NSAttributedString.Key: Any] = [
            .font: font(style, size: size, ligatures: ligatures),
            .foregroundColor: color(style),
            styleKey: Int(style.rawValue),
        ]
        if style.contains(.code) { result[.backgroundColor] = plate }
        if style.contains(.link) { result[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        cache[ligatures, default: [:]][style] = result
        return result
    }

    static func font(_ style: Style, size: CGFloat, ligatures: Bool = true) -> NSFont {
        let isBold = style.contains(.strong), isItalic = style.contains(.emphasis)
        let face = isBold && isItalic ? "BoldItalic" : isBold ? "Bold" : isItalic ? "Italic" : "Regular"
        guard let font = NSFont(name: "JetBrainsMono-\(face)", size: size) else {
            return .monospacedSystemFont(ofSize: size, weight: isBold ? .bold : .regular)
        }
        if ligatures { return font }
        let off: [NSFontDescriptor.FeatureKey: Int] = [.typeIdentifier: kContextualAlternatesType,
                                                       .selectorIdentifier: kContextualAlternatesOffSelector]
        return NSFont(descriptor: font.fontDescriptor.addingAttributes([.featureSettings: [off]]), size: size) ?? font
    }

    /// JSON always runs left to right; in other files each paragraph follows its first letter.
    static func paragraph(_ language: Language, _ direction: NSWritingDirection = .natural) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.baseWritingDirection = language == .json ? .leftToRight : direction
        style.tabStops = []
        style.defaultTabInterval = font([], size: size).maximumAdvancement.width * 4
        return style
    }
}
