import AppKit
import SimplePadCore

/// One file on the screen: line numbers and a centered column of text.
@MainActor
final class Editor: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
    static let longLine = 5_000
    /// Wide enough for prose and code, narrow enough to read without turning the head.
    static let columnWidth: CGFloat = 1030

    let textView: TextView
    private let storage = NSTextStorage()
    private let layout = NSLayoutManager()
    private let scrollView = NSScrollView()
    private(set) var lineIndex = LineIndex()
    private var ruler: LineNumberView!
    private var language: Language
    /// Markdown only; nil while the text is newer than the last pass over it.
    private var lineKinds: [LineKind]?
    private var kindsTask: Task<Void, Never>?
    private var hasLongLine = false
    private var pairTask: Task<Void, Never>?
    private weak var document: Document?

    var view: NSView { scrollView }
    var text: String { storage.string }
    /// The live text, without a copy.
    var content: NSString { storage.mutableString }
    var units: [UInt16] {
        let string = storage.mutableString
        return [UInt16](unsafeUninitializedCapacity: string.length) { buffer, count in
            if string.length > 0 { string.getCharacters(buffer.baseAddress!, range: NSRange(location: 0, length: string.length)) }
            count = string.length
        }
    }

    init(document: Document, text: String) {
        self.document = document
        language = document.language
        layout.allowsNonContiguousLayout = true
        layout.usesFontLeading = false
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false // see updateColumn
        container.lineFragmentPadding = 6
        layout.addTextContainer(container)
        textView = TextView(frame: .zero, textContainer: container)

        super.init()
        configureViews()

        lineIndex = LineIndex(text as NSString)
        hasLongLine = lineIndex.longestLine(in: text.utf16.count) > Self.longLine
        storage.setAttributedString(NSAttributedString(string: text, attributes: baseAttributes))
        textView.typingAttributes = baseAttributes
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        storage.delegate = self
        ruler.updateWidth()
        updateLineKinds(after: .zero)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sizeChanged), name: TextLook.sizeChanged, object: nil)
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            center.addObserver(self, selector: #selector(scrolled), name: name, object: scrollView.contentView)
        }
    }

    private func configureViews() {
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
        textView.insertionPointColor = .textColor // the accent color may be too weak
        textView.delegate = self
        textView.continuesList = { [weak self] in self?.continueList() ?? false }
        textView.shiftsList = { [weak self] in self?.shiftList(deeper: $0) ?? false }

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        ruler = LineNumberView(editor: self, scrollView: scrollView)
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true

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
        guard let new = document?.language, new != language else { return }
        language = new
        resetLook()
        updatePair()
        updateLineKinds(after: .zero)
    }

    @objc private func scrolled() {
        updateColumn()
        styleVisibleText()
        ruler.needsDisplay = true
    }

    /// Text wider than the column leaves equal margins; line numbers stay right next to it.
    func updateColumn() {
        let scroller = scrollView.scrollerStyle == .legacy ? scrollView.verticalScroller?.frame.width ?? 0 : 0
        let total = scrollView.bounds.width - scroller
        let width = max(100, min(Self.columnWidth, total - ruler.numbersWidth))
        let margin = max(0, ((total - width) / 2).rounded() - ruler.numbersWidth)
        if textView.textContainer!.size.width != width { textView.textContainer!.size.width = width }
        if ruler.ruleThickness != ruler.numbersWidth + margin { ruler.ruleThickness = ruler.numbersWidth + margin }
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
        guard language != .plain else { return }

        let first = lineIndex.line(at: position), last = lineIndex.line(at: end - 1)
        if language == .markdown, lineKinds == nil { return }
        let offset = lineIndex.starts[first]
        let upper = last + 1 < lineIndex.count ? lineIndex.starts[last + 1] : storage.length
        var units = [unichar](repeating: 0, count: upper - offset)
        storage.mutableString.getCharacters(&units, range: NSRange(location: offset, length: units.count))
        let spans = Syntax.highlight(units, as: language, starts: lineIndex.starts[first...last].map { $0 - offset },
                                     kinds: lineKinds?[first...last] ?? [])
        for span in spans {
            let range = (span.range.lowerBound + offset..<span.range.upperBound + offset).clamped(to: position..<end)
            guard !range.isEmpty else { continue }
            setStyle([], NSRange(position..<range.lowerBound))
            setStyle(span.style, NSRange(range))
            position = range.upperBound
        }
        setStyle([], NSRange(position..<end))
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
        for part in stale {
            storage.removeAttribute(.backgroundColor, range: part)
            storage.removeAttribute(.underlineStyle, range: part)
            storage.addAttributes(TextLook.attributes(style, ligatures: !hasLongLine), range: part)
        }
    }

    /// Whether a Markdown line is code depends on everything above it, so this pass covers
    /// the whole file, in the background, and keeps one byte per line.
    private func updateLineKinds(after delay: Duration) {
        lineKinds = nil
        kindsTask?.cancel()
        guard language == .markdown else { return }
        kindsTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard let self, !Task.isCancelled else { return }
            let units = self.units, starts = self.lineIndex.starts
            let result = await Task.detached(priority: .userInitiated) { Syntax.lineKinds(units, starts: starts) }.value
            guard !Task.isCancelled else { return }
            self.lineKinds = result
            self.styleVisibleText()
        }
    }

    // MARK: - Edits

    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions,
                                 range: NSRange, changeInLength delta: Int) {
        guard mask.contains(.editedCharacters) else { return }
        MainActor.assumeIsolated {
            lineIndex.update(storage.mutableString, edited: range, delta: delta)
            lineKinds = nil
        }
    }

    func textDidChange(_ notification: Notification) {
        ruler.updateWidth()
        ruler.needsDisplay = true
        updateLineKinds(after: .milliseconds(80))
        styleVisibleText()
        updatePair()
        document?.textDidChange()
    }

    // MARK: - Lists

    /// Return in a Markdown list starts the next item, and in an empty item ends the list.
    /// Returns false where it has to be an ordinary Return.
    func continueList() -> Bool {
        guard language == .markdown else { return false }
        let selection = textView.selectedRange()
        let index = lineIndex.line(at: selection.location), start = lineIndex.starts[index]
        guard var line = lines(index..<index + 1) else { return false }
        if line.last == 10 { line.removeLast() }
        guard let action = ListItem.onReturn(line, caret: selection.location - start), !isCode(index) else { return false }
        textView.breakUndoCoalescing() // so that undo takes back the marker alone
        switch action {
        case .next(let item): textView.insertText(String(decoding: item, as: UTF16.self), replacementRange: selection)
        case .end where selection.length > 0: return false
        case .end: textView.insertText("", replacementRange: NSRange(location: start, length: line.count))
        }
        textView.breakUndoCoalescing()
        textView.scrollRangeToVisible(textView.selectedRange())
        return true
    }

    /// Tab moves the selected items of a Markdown list one level deeper and Shift-Tab moves them back.
    /// Returns false where it has to be an ordinary Tab.
    func shiftList(deeper: Bool) -> Bool {
        guard language == .markdown else { return false }
        let selection = textView.selectedRange()
        let first = lineIndex.line(at: selection.location)
        // A selection that ends at the start of a line does not include that line.
        let last = selection.length == 0 ? first : lineIndex.line(at: selection.upperBound - 1)
        guard let units = lines(first..<last + 1) else { return false }
        let start = lineIndex.starts[first], starts = lineIndex.starts[first...last].map { $0 - start }
        let parts = zip(starts, starts.dropFirst() + [units.count]).map { units[$0..<$1] }
        // The kinds take a pass over the text, so an ordinary Tab does not ask for them.
        guard parts.contains(where: ListItem.isItem) else { return false }
        let kinds = kinds(through: last)
        let selected = parts.enumerated().map { (units: $1, isCode: kinds[first + $0] == .code) }
        let changes = ListItem.shift(selected, deeper: deeper) { distance in
            let line = first - 1 - distance
            guard line >= 0, let units = lines(line..<line + 1) else { return nil }
            return (units[...], kinds[line] == .code)
        }
        guard let changes else { return false }
        guard let head = changes.first, let tail = changes.last else { return true }

        // One replacement for everything, with the look of the text as it is.
        let range = NSRange(start + starts[head.line]..<start + starts[tail.line] + tail.length)
        let part = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        for change in changes.reversed() {
            part.replaceCharacters(in: NSRange(location: starts[change.line] - starts[head.line], length: change.length),
                                   with: NSAttributedString(string: String(decoding: change.text, as: UTF16.self), attributes: baseAttributes))
        }
        /// The same place in the text; in the indentation, the same distance from the text.
        func moved(_ position: Int) -> Int {
            var delta = 0
            for change in changes {
                let line = start + starts[change.line]
                if position < line || (position == line && selection.length > 0) { break }
                if position < line + change.length { return line + delta + max(0, change.text.count - (line + change.length - position)) }
                delta += change.text.count - change.length
            }
            return position + delta
        }
        let caret = NSRange(moved(selection.location)..<moved(selection.upperBound))
        textView.breakUndoCoalescing()
        guard textView.shouldChangeText(in: range, replacementString: part.string) else { return true }
        storage.replaceCharacters(in: range, with: part)
        textView.didChangeText()
        textView.breakUndoCoalescing()
        textView.setSelectedRange(caret)
        textView.scrollRangeToVisible(caret)
        return true
    }

    private func isCode(_ line: Int) -> Bool {
        let kind = kinds(through: line)[line]
        return kind == .code || kind == .fence
    }

    /// Right after an edit the kinds of lines are not known yet, and only the text above matters.
    private func kinds(through line: Int) -> [LineKind] {
        if let lineKinds { return lineKinds }
        let end = line + 1 < lineIndex.count ? lineIndex.starts[line + 1] : storage.length
        var units = [unichar](repeating: 0, count: end)
        storage.mutableString.getCharacters(&units, range: NSRange(location: 0, length: end))
        return Syntax.lineKinds(units, starts: Array(lineIndex.starts[...line]))
    }

    // MARK: - Lines

    /// The number of the line with the cursor, from 1.
    var currentLine: Int { lineIndex.line(at: textView.selectedRange().location) + 1 }

    /// Puts the cursor at the start of the line, in the middle of the window. A number after the end means the last line.
    func goToLine(_ number: Int) {
        let start = lineIndex.starts[min(max(number, 1), lineIndex.count) - 1]
        let range = NSRange(location: start, length: 0)
        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range) // lays out the text there
        let glyph = layout.glyphIndexForCharacter(at: min(start, max(0, storage.length - 1)))
        guard storage.length > 0 else { return }
        let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let height = scrollView.contentView.bounds.height
        textView.scroll(NSPoint(x: 0, y: max(0, line.midY + textView.textContainerOrigin.y - height / 2)))
        textView.scrollRangeToVisible(range)
    }

    // MARK: - Pairs

    func textViewDidChangeSelection(_ notification: Notification) { updatePair() }

    /// Marks the quote or bracket next to the cursor together with its pair.
    /// A pair that is far away is looked for in short steps, so typing never waits.
    private func updatePair() {
        pairTask?.cancel()
        pairTask = nil
        textView.pair = []
        let selection = textView.selectedRange()
        guard selection.length == 0 else { return }
        for mark in [selection.location, selection.location - 1] where mark >= 0 && mark < storage.length {
            guard PairSearch.isMark(storage.mutableString.character(at: mark)) else { continue }
            let line = lineIndex.line(at: mark)
            guard let units = lines(line..<line + 1) else { return }
            switch PairSearch.start(units, at: mark - lineIndex.starts[line], as: language) {
            case .none: continue
            case .found(let found): textView.pair = [mark, lineIndex.starts[line] + found]
            case .further(let search): continueSearch(search, from: line, mark: mark)
            }
            return
        }
    }

    private func continueSearch(_ search: PairSearch, from line: Int, mark: Int) {
        var search = search
        var next = search.isForward ? line + 1 : line // the end of the next part when going back
        /// Works for a few milliseconds; true when there is nothing left to do.
        func step() -> Bool {
            let end = ContinuousClock.now + .milliseconds(3)
            repeat {
                var part = next..<next
                if search.isForward {
                    guard next < lineIndex.count else { return true }
                    let last = lineIndex.line(at: lineIndex.starts[next] + Self.pairStep)
                    part = next..<max(next + 1, last)
                    next = part.upperBound
                } else {
                    guard next > 0 else { return true }
                    let first = lineIndex.line(at: max(0, lineIndex.starts[next] - Self.pairStep))
                    part = min(next - 1, first + 1)..<next
                    if first == 0 { part = 0..<next }
                    next = part.lowerBound
                }
                guard let units = lines(part) else { return true }
                if let found = search.next(units) {
                    textView.pair = [mark, lineIndex.starts[part.lowerBound] + found]
                    return true
                }
            } while ContinuousClock.now < end
            return false
        }
        if step() { return }
        pairTask = Task {
            repeat {
                try? await Task.sleep(for: .milliseconds(1)) // lets keys and scrolling through
                if Task.isCancelled { return }
            } while !step()
        }
    }

    private static let pairStep = 32_768

    /// Nil for a huge line: reading it on every move of the cursor would be slow.
    private func lines(_ range: Range<Int>) -> [UInt16]? {
        let start = lineIndex.starts[range.lowerBound]
        let end = range.upperBound < lineIndex.count ? lineIndex.starts[range.upperBound] : storage.length
        guard end - start <= 1_000_000 else { return nil }
        return [UInt16](unsafeUninitializedCapacity: end - start) { buffer, count in
            if end > start { storage.mutableString.getCharacters(buffer.baseAddress!, range: NSRange(location: start, length: end - start)) }
            count = end - start
        }
    }

    func undoManager(for view: NSTextView) -> UndoManager? { document?.undoManager }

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

    func didShow() { scrolled() }
}

/// Plain text only, with one kind of line ending.
final class TextView: NSTextView {
    /// Two characters to put on a strong plate, or none.
    var pair: [Int] = [] {
        didSet {
            guard pair != oldValue, let layout = layoutManager, let length = textStorage?.length else { return }
            // The whole text: an edit may have moved the old marks.
            for key in TextLook.pair.keys where !oldValue.isEmpty {
                layout.removeTemporaryAttribute(key, forCharacterRange: NSRange(location: 0, length: length))
            }
            for index in pair { layout.addTemporaryAttributes(TextLook.pair, forCharacterRange: NSRange(location: index, length: 1)) }
        }
    }

    var continuesList: () -> Bool = { false }
    var shiftsList: (_ deeper: Bool) -> Bool = { _ in false }
    private var isShiftDown = false

    override func keyDown(with event: NSEvent) {
        isShiftDown = event.modifierFlags.contains(.shift)
        defer { isShiftDown = false }
        super.keyDown(with: event)
    }

    /// Shift-Return is always an ordinary new line.
    override func insertNewline(_ sender: Any?) {
        if isShiftDown || !continuesList() { super.insertNewline(sender) }
    }

    override func insertTab(_ sender: Any?) {
        if !shiftsList(true) { super.insertTab(sender) }
    }

    override func insertBacktab(_ sender: Any?) {
        if !shiftsList(false) { super.insertBacktab(sender) }
    }

    override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let string = pasteboard.string(forType: .string), string.utf16.contains(13) else {
            return super.readSelection(from: pasteboard, type: type)
        }
        insertText(TextFormat.normalize(string), replacementRange: selectedRange())
        return true
    }
}
