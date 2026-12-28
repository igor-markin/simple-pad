import AppKit

/// The only place where the app itself shows an alert, so tests can keep every one off the screen.
@MainActor
enum Alerts {
    /// Shows the alert on the window, if there is one, and gives the number of the pressed button, from 0.
    static var show: (NSAlert, NSWindow?, @escaping (Int) -> Void) -> Void = { alert, window, answer in
        func number(_ response: NSApplication.ModalResponse) -> Int { response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue }
        if let window {
            alert.beginSheetModal(for: window) { answer(number($0)) }
        } else {
            answer(number(alert.runModal()))
        }
    }

    static func show(_ message: String, _ details: String, buttons: [String] = [], field: NSTextField? = nil, on window: NSWindow? = nil,
                     answer: @escaping (Int) -> Void = { _ in }) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = details
        for button in buttons { alert.addButton(withTitle: button) }
        if let field {
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
        }
        show(alert, window, answer)
    }
}
