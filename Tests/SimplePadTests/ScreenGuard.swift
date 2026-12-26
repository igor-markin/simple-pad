import AppKit
import ObjectiveC
import Testing
@testable import SimplePad

/// Stands between AppKit and the screen of the person at the Mac. The main window and the
/// system highlight of found text stay fully transparent; any other window, sheet or alert is not shown and fails the test that asked for it.
@MainActor
enum ScreenGuard {
    private(set) static var isInstalled = false
    private(set) static var attempts: [String] = []

    static func install() {
        guard !isInstalled else { return }
        NSApp.setActivationPolicy(.prohibited)

        typealias Order = @convention(c) (NSWindow, Selector, Int, Int) -> Void
        let order = Selector(("orderWindow:relativeTo:"))
        let originalOrder = unsafeBitCast(method(NSWindow.self, order), to: Order.self)
        replace(NSWindow.self, order, { window, place, other in
            if place != NSWindow.OrderingMode.out.rawValue {
                guard isExpected(window) else { return blocked("window \(type(of: window)) “\(window.title)”") }
                window.alphaValue = 0
                window.ignoresMouseEvents = true
            }
            originalOrder(window, order, place, other)
        } as @convention(block) (NSWindow, Int, Int) -> Void)

        let regardless = #selector(NSWindow.orderFrontRegardless)
        typealias Front = @convention(c) (NSWindow, Selector) -> Void
        let originalFront = unsafeBitCast(method(NSWindow.self, regardless), to: Front.self)
        replace(NSWindow.self, regardless, { window in
            guard isExpected(window) else { return blocked("window \(type(of: window))") }
            window.alphaValue = 0
            originalFront(window, regardless)
        } as @convention(block) (NSWindow) -> Void)

        replace(NSAlert.self, #selector(NSAlert.runModal), { alert in
            blocked("alert “\(alert.messageText)”")
            return NSApplication.ModalResponse.abort.rawValue
        } as @convention(block) (NSAlert) -> Int)

        replace(NSApplication.self, #selector(NSApplication.runModal(for:)), { _, window in
            blocked("modal window \(type(of: window))")
            return NSApplication.ModalResponse.abort.rawValue
        } as @convention(block) (NSApplication, NSWindow) -> Int)

        for name in ["beginSheet:completionHandler:", "beginCriticalSheet:completionHandler:"] {
            replace(NSWindow.self, Selector((name)), { _, sheet, done in
                blocked("sheet \(type(of: sheet))")
                done?(NSApplication.ModalResponse.abort.rawValue)
            } as @convention(block) (NSWindow, NSWindow, (@convention(block) (Int) -> Void)?) -> Void)
        }
        isInstalled = true
    }

    private static func isExpected(_ window: NSWindow) -> Bool {
        window.windowController is MainWindow || String(describing: type(of: window)) == "_NSTextFinderOverlayWindow"
    }

    private static func blocked(_ what: String) {
        attempts.append(what)
        Issue.record("A test tried to show \(what)")
    }

    private static func method(_ type: AnyClass, _ selector: Selector) -> IMP {
        method_getImplementation(class_getInstanceMethod(type, selector)!)
    }

    private static func replace(_ type: AnyClass, _ selector: Selector, _ block: Any) {
        method_setImplementation(class_getInstanceMethod(type, selector)!, imp_implementationWithBlock(block))
    }
}
