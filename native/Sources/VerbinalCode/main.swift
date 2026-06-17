import AppKit

// MCP bridge mode: an MCP client launches `VerbinalCode mcp` as a subprocess; it splices the client's
// stdio to the already-running app's unix socket (advertised via a sidecar) and never starts the GUI.
if CommandLine.arguments.dropFirst().contains("mcp") {
    MCPStdioBridge.runAndExit()
}

// Entry point. As a bare SwiftPM executable (no .app bundle) we drive NSApplication
// explicitly and set .regular so the window + Dock icon appear from `swift run`.
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
