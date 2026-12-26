import AppKit
import SimplePadCore

/// The only window: open files on the left, the text of the selected one on the right.
/// The window controller belongs to the selected document, so menus, the title and sheets
/// work as in any document-based app.
final class MainWindow: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static var shared = MainWindow()

    private(set) var documents: [Document] = []
    private let list = NSTableView()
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
        list.rowHeight = 28
        list.allowsEmptySelection = true
        list.refusesFirstResponder = true // typing always goes to the text
        list.dataSource = self
        list.delegate = self
        list.setAccessibilityLabel("Open files")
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

    /// The name, with the folder if another open file has the same one.
    func title(_ document: Document) -> String {
        let name = document.displayName ?? ""
        guard let folder = document.fileURL?.deletingLastPathComponent().lastPathComponent,
              documents.contains(where: { $0 !== document && $0.displayName == name }) else { return name }
        return "\(name) — \(folder)"
    }

    func numberOfRows(in tableView: NSTableView) -> Int { documents.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let document = documents[row]
        let name = NSTextField(labelWithString: title(document))
        name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: document === current ? .bold : .regular)
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        name.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let mark = NSTextField(labelWithString: document.isDocumentEdited ? "●" : "")
        name.textColor = TextLook.text
        mark.textColor = TextLook.text
        mark.setAccessibilityLabel(document.isDocumentEdited ? "Unsaved" : "")
        let cell = NSStackView(views: [name, mark])
        cell.distribution = .fill
        cell.toolTip = (document.fileURL?.path(percentEncoded: false) ?? document.displayName)
            + (document.isDocumentEdited ? "\nUnsaved changes" : "")
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { FileRow() }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard documents.indices.contains(list.selectedRow) else { return }
        select(documents[list.selectedRow])
    }

    // MARK: - Window

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { current?.undoManager }
    func windowDidBecomeKey(_ notification: Notification) { current?.didShow() }
}

/// A gray selection with a solid bar at its left edge: it does not depend on hue or on a faint shade.
final class FileRow: NSTableRowView {
    override var isSelected: Bool { didSet { needsDisplay = true } }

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
        if let document = MainWindow.shared.current { document.closeFile() } else { orderOut(sender) }
    }
}
