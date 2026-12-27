import AppKit
import SimplePadCore

/// The only window: open files on the left, the text of the selected one on the right.
/// The window controller belongs to the selected document, so menus, the title and sheets
/// work as in any document-based app.
final class MainWindow: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    static var shared = MainWindow()

    private(set) var documents: [Document] = []
    /// Files closed since the launch, the last one at the end.
    private var closedFiles: [URL] = []
    let list = NSTableView()
    private let pane = NSView()
    private var isRestoring = false
    /// Set when the app quits: the system then closes files one by one, and all of them must come back.
    var isQuitting = false
    var current: Document? { document as? Document }

    init() {
        let window = FileWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                backing: .buffered, defer: true)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.backgroundColor = .textBackgroundColor
        window.tabbingMode = .disallowed
        window.contentMinSize = NSSize(width: 480, height: 240)
        window.delegate = self
        // Closing the window keeps the files open; the Dock icon brings it back.
        window.standardWindowButton(.closeButton)?.target = self
        window.standardWindowButton(.closeButton)?.action = #selector(hideWindow(_:))

        let column = NSTableColumn()
        column.resizingMask = .autoresizingMask
        list.addTableColumn(column)
        list.headerView = nil
        list.style = .sourceList
        list.selectionHighlightStyle = .none
        list.rowHeight = 44
        list.allowsEmptySelection = true
        list.refusesFirstResponder = true // typing always goes to the text
        list.dataSource = self
        list.delegate = self
        list.setAccessibilityLabel("Open files")
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        list.menu = menu
        let listScroll = NSScrollView()
        listScroll.documentView = list
        listScroll.hasVerticalScroller = true
        listScroll.drawsBackground = false

        let left = NSViewController(), right = NSViewController()
        left.view = listScroll
        right.view = pane
        let sidebar = NSSplitViewItem(sidebarWithViewController: left)
        sidebar.canCollapse = false
        sidebar.minimumThickness = 150
        sidebar.maximumThickness = 420
        let split = NSSplitViewController()
        split.addSplitViewItem(sidebar)
        split.addSplitViewItem(NSSplitViewItem(viewController: right))
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1280, height: 800))
        split.splitView.setPosition(200, ofDividerAt: 0)
        window.center()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // MARK: - Files

    func add(_ document: Document) {
        guard !documents.contains(document) else { return }
        documents.append(document)
        reload()
        saveSession()
    }

    func remove(_ document: Document) {
        guard let index = documents.firstIndex(of: document) else { return }
        documents.remove(at: index)
        if !isQuitting, let url = document.fileURL { closedFiles.append(url) }
        if document === current {
            document.removeWindowController(self)
            document.editor?.view.removeFromSuperview()
            if documents.isEmpty { window?.orderOut(nil) } else { select(documents[min(index, documents.count - 1)]) }
        }
        reload()
        saveSession()
    }

    func select(_ document: Document) {
        guard document !== current, documents.contains(document), let editor = document.editor else { return }
        if let old = current {
            old.removeWindowController(self)
            old.editor?.view.removeFromSuperview()
        }
        document.addWindowController(self)
        let view = editor.view
        view.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: pane.safeAreaLayoutGuide.topAnchor),
            view.leadingAnchor.constraint(equalTo: pane.safeAreaLayoutGuide.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
        ])
        synchronizeWindowTitleWithDocumentName()
        window?.isDocumentEdited = document.isDocumentEdited
        window?.makeFirstResponder(editor.textView)
        reload()
        saveSession()
        DispatchQueue.main.async { document.didShow() }
    }

    var canReopenClosedFile: Bool { !closedFiles.isEmpty && window?.attachedSheet == nil }

    /// Opens the file closed last; the next call opens the one closed before it.
    func reopenClosedFile() {
        while let url = closedFiles.popLast() {
            if NSDocumentController.shared.document(for: url) != nil { continue } // opened again in another way
            do {
                try Document.open(url).showWindows()
            } catch {
                Alerts.show("“\(url.lastPathComponent)” could not be opened", error.localizedDescription, on: documents.isEmpty ? nil : window)
            }
            return
        }
    }

    func show() {
        window?.makeKeyAndOrderFront(nil)
    }

    @objc func hideWindow(_ sender: Any?) { window?.orderOut(sender) }

    /// Moves the selection by `offset` files, around the ends of the list.
    func step(_ offset: Int) {
        guard let current, let index = documents.firstIndex(of: current) else { return }
        select(documents[(index + offset + documents.count) % documents.count])
    }

    // MARK: - Session

    /// Opens files without touching the saved session until all of them are back.
    func restoring(_ work: () -> Void) {
        isRestoring = true
        work()
        isRestoring = false
        saveSession()
    }

    private var session: Session {
        let files = documents.map { Session.File(id: $0.draftID, path: $0.fileURL?.path(percentEncoded: false)) }
        return Session(files: files, selected: current?.draftID)
    }

    func saveSession() {
        guard !isRestoring, !isQuitting else { return }
        Document.drafts.save(session)
    }

    /// Saves the list for the last time: quitting then closes the files one by one,
    /// and that must not shorten the saved list.
    func saveSessionAndQuit() {
        guard !isQuitting else { return }
        Document.drafts.saveNow(session)
        isQuitting = true
    }

    // MARK: - List

    /// Names, unsaved marks and the selection.
    func reload() {
        list.reloadData()
        guard let current, let row = documents.firstIndex(of: current) else { return }
        list.selectRowIndexes([row], byExtendingSelection: false)
        list.scrollRowToVisible(row)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { documents.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        FileCell(documents[row], isCurrent: documents[row] === current)
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { FileRow() }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard documents.indices.contains(list.selectedRow) else { return }
        select(documents[list.selectedRow])
    }

    /// The menu belongs to the file under the pointer, which may be not the one on the screen.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.items = documents.indices.contains(list.clickedRow) ? fileMenu(documents[list.clickedRow]) : []
    }

    func fileMenu(_ document: Document) -> [NSMenuItem] {
        func item(_ title: String, _ action: Selector, isEnabled: Bool = true) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = document
            item.isEnabled = isEnabled
            return item
        }
        let hasFile = document.fileURL != nil
        return [
            item("Close", #selector(Document.closeFile(_:))),
            item("Save", #selector(Document.saveFile(_:))),
            .separator(),
            item("Reveal in Finder", #selector(Document.revealInFinder(_:)), isEnabled: hasFile),
            item("Copy Path", #selector(Document.copyPath(_:)), isEnabled: hasFile),
        ]
    }

    // MARK: - Window

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { current?.undoManager }
    func windowDidBecomeKey(_ notification: Notification) { current?.didShow() }
}

/// The name with the folder under it. At the right: ● for unsaved text, or ✕ while the pointer is over the row.
final class FileCell: NSStackView {
    let name: NSTextField
    let folder: NSTextField
    let mark: NSTextField
    let closeButton: NSButton
    var isHovered = false {
        didSet {
            closeButton.isHidden = !isHovered
            mark.isHidden = isHovered
        }
    }

    init(_ document: Document, isCurrent: Bool) {
        let isEdited = document.isDocumentEdited
        name = NSTextField(labelWithString: document.displayName ?? "")
        name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: isCurrent ? .bold : .regular)
        name.textColor = TextLook.text
        folder = NSTextField(labelWithString: document.folder ?? "Not saved yet")
        folder.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        folder.textColor = TextLook.text.withAlphaComponent(0.8)
        mark = NSTextField(labelWithString: isEdited ? "●" : "")
        mark.textColor = TextLook.text
        mark.setAccessibilityLabel(isEdited ? "Unsaved" : "")
        // A letter: a system symbol here takes about two megabytes more memory.
        closeButton = NSButton(title: "✕", target: document, action: #selector(Document.closeFile(_:)))
        closeButton.isBordered = false
        closeButton.contentTintColor = TextLook.text
        closeButton.setAccessibilityLabel("Close")
        closeButton.refusesFirstResponder = true
        closeButton.isHidden = true
        super.init(frame: .zero)

        let lines = NSStackView(views: [name, folder])
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = 1
        for label in [name, folder] {
            label.lineBreakMode = .byTruncatingMiddle
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        lines.setHuggingPriority(.defaultLow, for: .horizontal)
        // One place for both, so the name does not move under the pointer.
        let side = NSView()
        for view in [mark, closeButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            side.addSubview(view)
            NSLayoutConstraint.activate([view.centerXAnchor.constraint(equalTo: side.centerXAnchor),
                                         view.centerYAnchor.constraint(equalTo: side.centerYAnchor)])
        }
        NSLayoutConstraint.activate([
            side.widthAnchor.constraint(equalToConstant: 22), side.heightAnchor.constraint(equalToConstant: 28),
            closeButton.widthAnchor.constraint(equalTo: side.widthAnchor), closeButton.heightAnchor.constraint(equalTo: side.heightAnchor),
        ])
        addArrangedSubview(lines)
        addArrangedSubview(side)
        distribution = .fill
        spacing = 4
        toolTip = (document.path ?? "Not saved yet") + (isEdited ? "\nUnsaved changes" : "")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}

/// A gray selection with a solid bar at its left edge: it does not depend on hue or on a faint shade.
final class FileRow: NSTableRowView {
    override var isSelected: Bool { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    var isHovered = false { didSet { showHover() } }

    private func showHover() {
        for case let cell as FileCell in subviews { cell.isHovered = isHovered }
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        showHover()
    }

    /// Rows are made anew or move under a pointer that stands still, so its place is checked here too.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
        guard let window, window.isKeyWindow else { return }
        isHovered = visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func drawBackground(in dirtyRect: NSRect) {
        guard isSelected else { return }
        NSColor.labelColor.withAlphaComponent(0.14).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 10, dy: 0), xRadius: 7, yRadius: 7).fill()
        TextLook.text.setFill()
        NSBezierPath(roundedRect: NSRect(x: 3, y: 5, width: 3, height: bounds.height - 10), xRadius: 1.5, yRadius: 1.5).fill()
    }
}

final class FileWindow: NSWindow {
    /// Cmd+W closes the file, not the window.
    override func performClose(_ sender: Any?) {
        if let document = MainWindow.shared.current { document.closeFile(sender) } else { orderOut(sender) }
    }
}
