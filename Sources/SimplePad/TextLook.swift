import AppKit
import CoreText
import SimplePadCore

/// The only look the text has: JetBrains Mono, with weight, slant, underlines, plates and brightness
/// for meaning. There is no hue, so it is the same for every kind of color blindness.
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

    /// At least 4.5:1 against the page, and 3:1 against ordinary text.
    /// The system's secondary color has less than 4.5:1 in the light appearance.
    static let dim = gray(light: 0.36, dark: 0.58)
    static let plate = gray(light: 0.89, dark: 0.24)

    private static func gray(light: CGFloat, dark: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            let level = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: level, green: level, blue: level, alpha: 1)
        }
    }

    private static var cache: [Bool: [Style: [NSAttributedString.Key: Any]]] = [:]

    /// Ligatures such as “!=” make very long lines several times slower to lay out.
    static func attributes(_ style: Style, ligatures: Bool) -> [NSAttributedString.Key: Any] {
        if let cached = cache[ligatures]?[style] { return cached }
        var result: [NSAttributedString.Key: Any] = [
            .font: font(style, size: size, ligatures: ligatures),
            .foregroundColor: style.contains(.dim) ? dim : NSColor.textColor,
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
