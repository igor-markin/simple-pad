import AppKit

let app = NSApplication.shared
_ = DocumentController() // the first controller created becomes the shared one
let delegate = AppDelegate()
app.delegate = delegate
app.mainMenu = MainMenu.make()
app.windowsMenu = app.mainMenu?.item(withTitle: "Window")?.submenu
app.run()
