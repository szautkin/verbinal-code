import AppKit
import Darwin

// Ignore SIGPIPE process-wide. A write to a unix-domain socket (the MCP server's replies) or a stdout
// pipe (the `mcp` stdio bridge) whose peer has already hung up would otherwise raise SIGPIPE, whose
// default disposition terminates the process — so a routine client disconnect mid-reply would crash
// the app. Ignored, the write fails with EPIPE instead, which the transports already surface as
// MCPTransportError.io. Set before any I/O, covering BOTH the GUI and the bridge subprocess.
_ = signal(SIGPIPE, SIG_IGN)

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
// Dock + About icon: a bare binary has no bundle Info.plist to name one, so set it at runtime from
// the SPM resource bundle. Resolved NON-fatally by probing next to the executable / in Resources —
// `Bundle.module` fatalErrors at launch when the bundle isn't shipped alongside the binary (a copied
// binary, or a packaging step that forgets to embed it). Missing bundle → generic icon, not a crash.
// (The signed .app gets the icon from its asset catalog anyway.)
let iconBundleName = "VerbinalCode_VerbinalCode.bundle"
let iconBundleDirs = [Bundle.main.resourceURL,
                      Bundle.main.executableURL?.deletingLastPathComponent()].compactMap { $0 }
if let iconURL = iconBundleDirs.lazy
       .compactMap({ Bundle(url: $0.appendingPathComponent(iconBundleName)) })
       .compactMap({ $0.url(forResource: "AppIcon", withExtension: "icns") }).first,
   let icon = NSImage(contentsOf: iconURL) {
    app.applicationIconImage = icon
}
app.run()
