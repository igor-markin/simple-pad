import AppKit

/// The standard About panel; the icon, the name, the version and the copyright come from the bundle.
@MainActor
enum About {
    static let link = URL(string: "https://github.com/igor-markin/simple-pad")!

    static var credits: NSAttributedString {
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        let look: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.labelColor, .paragraphStyle: centered,
        ]
        let text = NSMutableAttributedString(string: "Author: Igor Markin\n", attributes: look)
        text.append(NSAttributedString(string: "github.com/igor-markin/simple-pad", attributes: look.merging([
            .link: link, .underlineStyle: NSUnderlineStyle.single.rawValue,
        ]) { $1 }))
        return text
    }

    static func show() { NSApp.orderFrontStandardAboutPanel(options: [.credits: credits]) }
}
