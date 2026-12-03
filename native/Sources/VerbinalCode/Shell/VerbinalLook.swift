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
/// matches the Windows client's Robot glyph) for everything about AI agents. The app (Xcode build) uses the symbol
/// itself; wherever there is no asset catalog (a `swift run` binary, tests) it draws the SAME glyph from RobotGlyph —
/// never a different icon.
enum AgentIcon {
    static let available = NSImage(named: "robot") != nil
    static var image: Image { available ? Image("robot") : Image(nsImage: glyph) }
    static var nsImage: NSImage? { NSImage(named: "robot") ?? glyph }

    /// The robot drawn from its paths, as a template image (tinted like a symbol), at a toolbar glyph's size.
    static let glyph: NSImage = {
        let size = NSSize(width: 16 * RobotGlyph.aspect, height: 16)
        let image = NSImage(size: size, flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.addPath(RobotGlyph().path(in: rect).cgPath)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fillPath(using: .evenOdd)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "AI Agent"
        return image
    }()
}

extension View {
    /// At least `side` × `side` points to hit, whatever is drawn — Verbinal's hitArea, for its borderless toolbar icons.
    func hitArea(_ side: CGFloat = 20) -> some View {
        frame(minWidth: side, minHeight: side).contentShape(Rectangle())
    }

    /// A form section's explanatory note. Left-aligned like any paragraph — a grouped Form sets footers flush right,
    /// and a ragged left edge is hard to read (NN/g) — and one size up from caption2, in secondary gray.
    func formNote() -> some View {
        font(.subheadline).foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
