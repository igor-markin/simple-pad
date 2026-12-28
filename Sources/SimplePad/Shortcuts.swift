import AppKit

/// Help → Keyboard Shortcuts: everything from the menu, and the keys that work in lists.
@MainActor
enum Shortcuts {
    struct Section {
        let title: String
        let rows: [(keys: String, action: String)]
    }

    static var sections: [Section] {
        let menus = MainMenu.make().items.map { menu in
            Section(title: menu.title, rows: menu.submenu!.items.filter { !$0.isHidden && !$0.keyEquivalent.isEmpty }.map { (keys($0), $0.title) })
        }
        let lists = Section(title: "Markdown Lists", rows: [
            ("↩", "Next item, or end the list in an empty one"), ("⇧↩", "New line without a marker"),
            ("⇥", "Move the item one level deeper"), ("⇧⇥", "Move the item one level back"),
        ])
        return menus + [lists]
    }

    private static func keys(_ item: NSMenuItem) -> String {
        let signs: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        let key = ["\t", "\u{19}"].contains(item.keyEquivalent) ? "⇥" : item.keyEquivalent.uppercased()
        return signs.filter { item.keyEquivalentModifierMask.contains($0.0) }.map(\.1).joined() + key
    }

    private static let panel = makePanel()

    static func show() {
        if !panel.isVisible { panel.center() }
        panel.makeKeyAndOrderFront(nil)
    }

    static func makePanel() -> NSPanel {
        let panel = Panel(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        panel.title = "Keyboard Shortcuts"
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.hidesOnDeactivate = false
        panel.isExcludedFromWindowsMenu = true

        // Edit is the longest menu, so it starts the second column.
        let sections = sections
        let edit = sections.firstIndex { $0.title == "Edit" }!
        let left = Array(sections[..<edit]) + sections.suffix(1), right = Array(sections[edit...].dropLast())
        let content = NSView(), columns = [grid(left), grid(right)]
        for column in columns {
            column.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(column)
            column.topAnchor.constraint(equalTo: content.topAnchor, constant: 20).isActive = true
            column.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -24).isActive = true
        }
        NSLayoutConstraint.activate([
            columns[0].leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            columns[1].leadingAnchor.constraint(equalTo: columns[0].trailingAnchor, constant: 40),
            columns[1].trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
        ])
        panel.contentView = content
        panel.setContentSize(content.fittingSize)
        return panel
    }

    private static func grid(_ sections: [Section]) -> NSGridView {
        let grid = NSGridView()
        grid.rowSpacing = 5
        grid.columnSpacing = 14
        for section in sections {
            let title = NSTextField(labelWithString: section.title)
            title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            let header = grid.addRow(with: [title, NSGridCell.emptyContentView])
            header.mergeCells(in: NSRange(location: 0, length: 2))
            if grid.numberOfRows > 1 { header.topPadding = 14 }
            for row in section.rows { grid.addRow(with: [row.keys, row.action].map(NSTextField.init(labelWithString:))) }
        }
        // Without this the shorter column stretches to the height of the longer one.
        grid.setContentHuggingPriority(.required, for: .vertical)
        for case let label as NSTextField in grid.subviews { label.textColor = TextLook.text }
        return grid
    }

    private final class Panel: NSPanel {
        override func cancelOperation(_ sender: Any?) { close() }
    }
}
