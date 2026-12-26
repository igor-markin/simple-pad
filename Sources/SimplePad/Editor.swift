import AppKit
import SimplePadCore

/// One window: text, line numbers and the line with problems.
final class Editor: NSWindowController, NSWindowDelegate, NSTextViewDelegate, NSTextStorageDelegate {
    /// Above this size a JSON or Markdown file is shown as plain text.
    static let maxAnalyzedLength = 5_000_000

    static let longLine = 5_000

    let textView: TextView
    private let storage = NSTextStorage()
    private let layout = SquiggleLayoutManager()
    private let scrollView = NSScrollView()
    private let status = NSTextField(labelWithString: "")
    private let statusBar = NSStackView()
    private(set) var lineIndex = LineIndex()
    private var ruler: LineNumberView!
    private var language: Language
    private var analysis = Analysis()
    private var isAnalysisFresh = false
    private var generation = 0
    private var analysisTask: Task<Void, Never>?
    private var hasLongLine = false
    private static var cascade = NSPoint.zero

    private var textDocument: Document? { document as? Document }
    var text: String { storage.string }
    var units: [UInt16] {
        let string = storage.mutableString
        return [UInt16](unsafeUninitializedCapacity: string.length) { buffer, count in
            if string.length > 0 { string.getCharacters(buffer.baseAddress!, range: NSRange(location: 0, length: string.length)) }
            count = string.length
        }
    }

    init(document: Document, text: String) {
        language = document.language
        layout.allowsNonContiguousLayout = true
        layout.usesFontLeading = false
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 6
        layout.addTextContainer(container)
        textView = TextView(frame: .zero, textContainer: container)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 620),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.tabbingIdentifier = "SimplePad"
        window.isRestorable = false
        window.contentMinSize = NSSize(width: 320, height: 200)
        super.init(window: window)
        window.delegate = self
        configureViews(window)
        window.center()
        Self.cascade = window.cascadeTopLeft(from: Self.cascade)

        lineIndex = LineIndex(text as NSString)
        hasLongLine = lineIndex.longestLine(in: text.utf16.count) > Self.longLine
        storage.setAttributedString(NSAttributedString(string: text, attributes: baseAttributes))
        textView.typingAttributes = baseAttributes
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        storage.delegate = self
        ruler.updateWidth()
        updateStatus()
        analyze(after: .zero)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sizeChanged), name: TextLook.sizeChanged, object: nil)
        center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func configureViews(_ window: NSWindow) {
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.inlinePredictionType = .no
        textView.writingToolsBehavior = .none
        textView.usesFontPanel = false
        textView.smartInsertDeleteEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = .width
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: 0, height: 6)
        textView.delegate = self

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.contentView.postsBoundsChangedNotifications = true
        ruler = LineNumberView(editor: self, scrollView: scrollView)
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true

        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusBar.addArrangedSubview(status)
        statusBar.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 5, right: 10)
        statusBar.setHuggingPriority(.required, for: .vertical)

        let stack = NSStackView(views: [scrollView, statusBar])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        window.contentView = stack
        scrollView.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        statusBar.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        window.initialFirstResponder = textView
    }

    // MARK: - Look

    private var baseAttributes: [NSAttributedString.Key: Any] {
        TextLook.attributes([], ligatures: !hasLongLine).merging([.paragraphStyle: TextLook.paragraph(language)]) { $1 }
    }

    private func resetLook() {
        storage.setAttributes(baseAttributes, range: NSRange(location: 0, length: storage.length))
        textView.typingAttributes = baseAttributes
        ruler.updateWidth()
        styleVisibleText()
    }

    @objc private func sizeChanged() { resetLook() }

    func languageMayHaveChanged() {
        guard let new = textDocument?.language else { return }
        if new != language {
            language = new
            analysis = Analysis()
            layout.problems = []
            resetLook()
        }
        analyze(after: .zero)
    }

    @objc private func scrolled() {
        styleVisibleText()
        ruler.needsDisplay = true
    }

    /// Only the text on the screen gets styles, so the size of the file does not matter.
    private func styleVisibleText() {
        guard storage.length > 0, let container = textView.textContainer else { return }
        let area = textView.visibleRect.insetBy(dx: 0, dy: -textView.visibleRect.height / 2)
        let glyphs = layout.glyphRange(forBoundingRectWithoutAdditionalLayout: area, in: container)
        let visible = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var position = visible.location
        let end = visible.upperBound
        guard position < end else { return }

        storage.beginEditing()
        defer { storage.endEditing() }
        if language != .json { alignParagraphs(from: position, to: end) }
        guard isAnalysisFresh, language != .plain else { return }
        let spans = analysis.spans
        var low = 0, high = spans.count
        while low < high {
            let middle = (low + high) / 2
            if spans[middle].range.upperBound <= position { low = middle + 1 } else { high = middle }
        }
        while position < end {
            var next = end
            var style = Style()
            if low < spans.count {
                if spans[low].range.lowerBound > position {
                    next = min(end, spans[low].range.lowerBound)
                } else {
                    next = min(end, spans[low].range.upperBound)
                    style = spans[low].style
                    low += 1
                }
            }
            setStyle(style, NSRange(location: position, length: next - position))
            position = next
        }
    }

    /// The system orders the words of a Hebrew line correctly but leaves it at the left edge
    /// unless its direction is explicit.
    private func alignParagraphs(from start: Int, to end: Int) {
        var line = lineIndex.line(at: start)
        while line < lineIndex.count, lineIndex.starts[line] < end {
            let first = lineIndex.starts[line]
            let next = line + 1 < lineIndex.count ? lineIndex.starts[line + 1] : storage.length
            line += 1
            guard first < next else { continue }
            var units = [unichar](repeating: 0, count: min(next - first, 500))
            storage.mutableString.getCharacters(&units, range: NSRange(location: first, length: units.count))
            let direction: NSWritingDirection = TextDirection.isRightToLeft(units) ? .rightToLeft : .natural
            let style = storage.attribute(.paragraphStyle, at: first, effectiveRange: nil) as? NSParagraphStyle
            if style?.baseWritingDirection != direction {
                storage.addAttribute(.paragraphStyle, value: TextLook.paragraph(language, direction),
                                     range: NSRange(location: first, length: next - first))
            }
        }
    }

    /// Touches only text whose style really differs: every change costs a new layout.
    private func setStyle(_ style: Style, _ range: NSRange) {
        var stale: [NSRange] = []
        storage.enumerateAttribute(TextLook.styleKey, in: range) { value, part, _ in
            if value as? Int != Int(style.rawValue) { stale.append(part) }
        }
        for part in stale { storage.addAttributes(TextLook.attributes(style, ligatures: !hasLongLine), range: part) }
    }

    // MARK: - Analysis

    private func analyze(after delay: Duration) {
        generation += 1
        isAnalysisFresh = false
        analysisTask?.cancel()
        guard language != .plain, storage.length <= Self.maxAnalyzedLength else {
            analysis = Analysis()
            layout.problems = []
            updateStatus()
            return
        }
        let generation = generation
        analysisTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard let self, !Task.isCancelled else { return }
            let units = self.units, language = self.language
            let folder = self.textDocument?.fileURL?.deletingLastPathComponent()
            let result = await Task.detached(priority: .userInitiated) {
                Syntax.analyze(units, as: language, folder: folder)
            }.value
            guard generation == self.generation else { return }
            self.analysis = result
            self.isAnalysisFresh = true
            self.layout.problems = result.problems.map(\.range)
            self.styleVisibleText()
            self.textView.needsDisplay = true
            self.updateStatus()
        }
    }

    var problems: [Problem] { analysis.problems }
    var statusText: String { status.stringValue }

    private func updateStatus() {
        statusBar.isHidden = language == .plain
        guard language != .plain else { return }
        if storage.length > Self.maxAnalyzedLength {
            status.stringValue = "Large file: highlighting and checks are off"
            return
        }
        guard !analysis.problems.isEmpty else {
            status.stringValue = "✓ No problems"
            return
        }
        // The problem on the line of the cursor, or the first one.
        let current = lineIndex.line(at: textView.selectedRange().location)
        let index = analysis.problems.firstIndex { lineIndex.line(at: $0.range.lowerBound) == current } ?? 0
        let problem = analysis.problems[index]
        let count = analysis.problems.count > 1 ? " (\(index + 1) of \(analysis.problems.count))" : ""
        status.stringValue = "⚠︎ Line \(lineIndex.line(at: problem.range.lowerBound) + 1): \(problem.message)\(count)"
        status.toolTip = status.stringValue
    }

    // MARK: - Edits

    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions,
                                 range: NSRange, changeInLength delta: Int) {
        guard mask.contains(.editedCharacters) else { return }
        MainActor.assumeIsolated {
            lineIndex.update(storage.mutableString, edited: range, delta: delta)
            layout.shiftProblems(edited: range, delta: delta)
            isAnalysisFresh = false
            generation += 1
        }
    }

    func textDidChange(_ notification: Notification) {
        ruler.updateWidth()
        ruler.needsDisplay = true
        styleVisibleText()
        analyze(after: .milliseconds(80))
        textDocument?.textDidChange()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if isAnalysisFresh { updateStatus() }
    }

    func undoManager(for view: NSTextView) -> UndoManager? { document?.undoManager }
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { document?.undoManager }

    /// Replaces only the part that differs, as one step of undo.
    func replaceAll(with text: String) { replace(with: Array(text.utf16), caret: nil) }

    func applyFormatted(_ new: [UInt16]) {
        // Formatting moves only spaces, so the cursor stays after the same visible character.
        let before = units.prefix(textView.selectedRange().location).count { $0 > 32 }
        var seen = 0, caret = 0
        while caret < new.count, seen < before {
            if new[caret] > 32 { seen += 1 }
            caret += 1
        }
        replace(with: new, caret: caret)
        let isLong = lineIndex.longestLine(in: storage.length) > Self.longLine
        if isLong != hasLongLine {
            hasLongLine = isLong
            resetLook()
        }
    }

    private func replace(with new: [UInt16], caret: Int?) {
        let old = units
        var start = 0
        while start < min(old.count, new.count), old[start] == new[start] { start += 1 }
        var tail = 0
        while tail < min(old.count, new.count) - start, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        // Never cut a surrogate pair or “\r\n” in half.
        if start > 0, UTF16.isLeadSurrogate(old[start - 1]) { start -= 1 }
        if tail > 0, UTF16.isTrailSurrogate(old[old.count - tail]) { tail -= 1 }
        let range = NSRange(location: start, length: old.count - tail - start)
        let part = String(decoding: new[start..<new.count - tail], as: UTF16.self)
        guard range.length > 0 || !part.isEmpty else { return }
        textView.breakUndoCoalescing()
        guard textView.shouldChangeText(in: range, replacementString: part) else { return }
        storage.replaceCharacters(in: range, with: NSAttributedString(string: part, attributes: baseAttributes))
        textView.didChangeText()
        textView.breakUndoCoalescing()
        if let caret {
            textView.setSelectedRange(NSRange(location: caret, length: 0))
            textView.scrollRangeToVisible(textView.selectedRange())
        }
    }

    func windowDidResize(_ notification: Notification) { styleVisibleText() }

    func windowDidBecomeKey(_ notification: Notification) {
        textDocument?.checkDisk()
        if language == .markdown { analyze(after: .zero) } // linked files may have appeared or gone
    }
}

/// Plain text only, with one kind of line ending.
final class TextView: NSTextView {
    override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let string = pasteboard.string(forType: .string), string.utf16.contains(13) else {
            return super.readSelection(from: pasteboard, type: type)
        }
        insertText(TextFormat.normalize(string), replacementRange: selectedRange())
        return true
    }
}

/// Draws a wavy line under problems. The shape carries the meaning, so no hue is needed.
final class SquiggleLayoutManager: NSLayoutManager {
    var problems: [Range<Int>] = []

    func shiftProblems(edited: NSRange, delta: Int) {
        let oldEnd = edited.upperBound - delta
        problems = problems.compactMap { range in
            if range.upperBound <= edited.location { return range }
            if range.lowerBound >= oldEnd { return range.lowerBound + delta..<range.upperBound + delta }
            return nil
        }
    }

    override func drawGlyphs(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: glyphs, at: origin)
        guard !problems.isEmpty, let container = textContainers.first, let length = textStorage?.length else { return }
        let shown = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let path = NSBezierPath()
        for problem in problems where problem.upperBound <= length {
            let range = NSIntersectionRange(shown, NSRange(problem))
            guard range.length > 0 else { continue }
            enumerateEnclosingRects(forGlyphRange: glyphRange(forCharacterRange: range, actualCharacterRange: nil),
                                    withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
                let y = rect.maxY + origin.y - 2.5
                var x = rect.minX + origin.x
                let end = max(rect.maxX + origin.x, x + 6)
                path.move(to: NSPoint(x: x, y: y))
                var up = true
                while x < end {
                    path.curve(to: NSPoint(x: x + 3, y: y), controlPoint1: NSPoint(x: x + 1, y: y + (up ? -2.5 : 2.5)),
                               controlPoint2: NSPoint(x: x + 2, y: y + (up ? -2.5 : 2.5)))
                    x += 3
                    up.toggle()
                }
            }
        }
        NSColor.textColor.setStroke()
        path.lineWidth = 1.2
        path.stroke()
    }
}
