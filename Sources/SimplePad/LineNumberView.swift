import AppKit

final class LineNumberView: NSRulerView {
    private unowned let editor: Editor

    init(editor: Editor, scrollView: NSScrollView) {
        self.editor = editor
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = editor.textView
        clipsToBounds = true
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    private var font: NSFont { TextLook.font([], size: (TextLook.size * 0.85).rounded()) }

    /// The view itself also covers the margin to the left of the numbers.
    private(set) var numbersWidth: CGFloat = 0

    func updateWidth() {
        let digits = max(3, String(editor.lineIndex.count).count)
        numbersWidth = ceil(CGFloat(digits) * font.maximumAdvancement.width) + 16
        editor.updateColumn()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()
        drawHashMarksAndLabels(in: dirtyRect)
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        let textView = editor.textView
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return }
        let index = editor.lineIndex
        let length = textView.textStorage?.length ?? 0
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: TextLook.dim]
        let top = convert(NSPoint.zero, from: textView).y + textView.textContainerOrigin.y
        let baseline = TextLook.font([], size: TextLook.size).ascender - font.ascender

        func drawNumber(_ line: Int, _ fragment: NSRect) {
            let label = NSAttributedString(string: String(line + 1), attributes: attributes)
            label.draw(at: NSPoint(x: ruleThickness - 8 - label.size().width, y: top + fragment.minY + baseline))
        }

        let visible = layout.glyphRange(forBoundingRect: textView.visibleRect, in: container)
        let characters = layout.characterRange(forGlyphRange: visible, actualGlyphRange: nil)
        var line = index.line(at: characters.location)
        while line < index.count, index.starts[line] < length, index.starts[line] <= characters.upperBound {
            let glyph = layout.glyphIndexForCharacter(at: index.starts[line])
            drawNumber(line, layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil))
            line += 1
        }
        // The empty last line has no characters of its own.
        if line == index.count - 1, index.starts[line] == length {
            drawNumber(line, length == 0 && layout.extraLineFragmentRect.isEmpty ? .zero : layout.extraLineFragmentRect)
        }
    }
}
