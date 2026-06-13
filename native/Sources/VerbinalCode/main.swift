import AppKit

// Entry point. As a bare SwiftPM executable (no .app bundle) we drive NSApplication
// explicitly and set .regular so the window + Dock icon appear from `swift run`.
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
