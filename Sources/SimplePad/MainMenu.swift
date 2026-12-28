import AppKit

@MainActor
enum MainMenu {
    private static let recentFiles = RecentFiles()

    static func make() -> NSMenu {
        let recent = submenu("Open Recent", [])
        recent.submenu!.delegate = recentFiles
        let menu = NSMenu()
        menu.addItem(submenu("SimplePad", [
            item("About SimplePad", #selector(AppDelegate.showAbout(_:))),
            .separator(),
            item("Hide SimplePad", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit SimplePad", #selector(NSApplication.terminate(_:)), "q"),
        ]))
        menu.addItem(submenu("File", [
            item("New", #selector(NSDocumentController.newDocument(_:)), "n"),
            item("Open…", #selector(NSDocumentController.openDocument(_:)), "o"),
            recent,
            item("Reopen Closed File", #selector(AppDelegate.reopenClosedFile(_:)), "t", [.command, .shift]),
            .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
            item("Save", #selector(NSDocument.save(_:)), "s"),
            item("Save As…", #selector(NSDocument.saveAs(_:)), "s", [.command, .shift]),
        ]))
        menu.addItem(submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            find("Find…", "f", .showFindInterface),
            find("Find and Replace…", "f", .showReplaceInterface, [.command, .option]),
            find("Find Next", "g", .nextMatch),
            find("Find Previous", "g", .previousMatch, [.command, .shift]),
            item("Go to Line…", #selector(Document.goToLine(_:)), "l"),
            .separator(),
            item("Format", #selector(Document.formatText(_:)), "f", [.command, .shift]),
        ]))
        let bigger = item("Bigger", #selector(AppDelegate.makeTextBigger(_:)), "+")
        // The same key without Shift.
        let biggerWithoutShift = item("Bigger", #selector(AppDelegate.makeTextBigger(_:)), "=")
        biggerWithoutShift.isHidden = true
        biggerWithoutShift.allowsKeyEquivalentWhenHidden = true
        menu.addItem(submenu("View", [
            bigger, biggerWithoutShift,
            item("Smaller", #selector(AppDelegate.makeTextSmaller(_:)), "-"),
            .separator(),
        ]))
        menu.addItem(submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("Next File", #selector(AppDelegate.selectNextFile(_:)), "\t", .control),
            item("Previous File", #selector(AppDelegate.selectPreviousFile(_:)), "\u{19}", [.control, .shift]),
        ]))
        menu.addItem(submenu("Help", [item("Keyboard Shortcuts", #selector(AppDelegate.showShortcuts(_:)), "/")]))
        return menu
    }

    private static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let menu = NSMenu(title: title)
        menu.items = items
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private static func item(_ title: String, _ action: Selector, _ key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    private static func find(_ title: String, _ key: String, _ action: NSTextFinder.Action,
                             _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = item(title, #selector(NSResponder.performTextFinderAction(_:)), key, modifiers)
        item.tag = action.rawValue
        return item
    }
}
