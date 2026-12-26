import AppKit
import ObjectiveC
import Testing
@testable import SimplePad

/// Stands between AppKit and the screen of the person at the Mac. The main window stays fully
/// transparent; any other window, sheet or alert is not shown and fails the test that asked for it.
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
                guard mayShow(window) else { return }
                window.alphaValue = 0
                window.ignoresMouseEvents = true
            }
            originalOrder(window, order, place, other)
        } as @convention(block) (NSWindow, Int, Int) -> Void)

        let regardless = #selector(NSWindow.orderFrontRegardless)
        typealias Front = @convention(c) (NSWindow, Selector) -> Void
        let originalFront = unsafeBitCast(method(NSWindow.self, regardless), to: Front.self)
        replace(NSWindow.self, regardless, { window in
            guard mayShow(window) else { return }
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

    /// True for the main window. The highlight of found text belongs to the find bar and fades in
    /// by itself, so it is left out without failing the test.
    private static func mayShow(_ window: NSWindow) -> Bool {
        if window.windowController is MainWindow { return true }
        let name = String(describing: type(of: window))
        if name != "_NSTextFinderOverlayWindow" { blocked("window \(name) “\(window.title)”") }
        return false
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
