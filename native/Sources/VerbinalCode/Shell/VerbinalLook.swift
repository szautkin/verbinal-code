import SwiftUI
import AppKit

/// The links Verbinal Code shares with the Verbinal family's apps (Help ▸, Settings ▸ About).
enum AppLinks {
    static let site = URL(string: "https://verbinal.com/verbinal-code")!
    static let help = URL(string: "https://verbinal.com/verbinal-code/support")!
    static let privacy = URL(string: "https://verbinal.com/verbinal-code/privacy")!
    /// A new email to support, already saying which version it is about.
    static var reportIssue: URL {
        let subject = "Verbinal Code \(AppInfo.current.display) — "
        var c = URLComponents(); c.scheme = "mailto"; c.path = "support@verbinal.com"
        c.queryItems = [URLQueryItem(name: "subject", value: subject)]
        return c.url ?? URL(string: "mailto:support@verbinal.com")!
    }
}

/// Verbinal's "robot" — its own symbol (Packaging/Assets.xcassets/robot.symbolset, copied from Verbinal, where it
/// matches the Windows client's Robot glyph) for everything about AI agents. A `swift run` binary has no asset catalog,
/// so there it falls back to an SF Symbol.
enum AgentIcon {
    static var available: Bool { NSImage(named: "robot") != nil }
    static var image: Image { available ? Image("robot") : Image(systemName: fallback) }
    static var nsImage: NSImage? { NSImage(named: "robot") ?? NSImage(systemSymbolName: fallback, accessibilityDescription: "AI Agent") }
    private static let fallback = "person.crop.circle.badge.checkmark"
}
