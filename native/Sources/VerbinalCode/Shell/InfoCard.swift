import SwiftUI

// A compact CAD callout for non-function strata elements: underground import markers and
// sky channel anchors. Same visual language as FunctionCard / ScreenCard.
struct InfoCard: View {
    let icon: String
    let title: String
    let tag: String
    let tagColor: Color
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 12)).foregroundStyle(tagColor)
                Text(title)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle)
            }
            Text(tag)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(tagColor)
            Divider().overlay(Color.white.opacity(0.08))
            Text(detail)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(3)
        }
        .padding(10)
        .frame(width: 240, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.12), lineWidth: 1))
        .shadow(radius: 8, y: 4)
    }

    // Underground package (one resistor per package).
    static func forPackage(module: String, external: Bool, importers: Int) -> InfoCard {
        InfoCard(
            icon: external ? "shippingbox" : "folder",
            title: module,
            tag: external ? "UNDERGROUND · external package" : "UNDERGROUND · internal module",
            tagColor: external ? .orange : .secondary,
            detail: "imported by \(importers) file" + (importers == 1 ? "" : "s")
        )
    }

    // Sky channel anchor.
    static func forChannel(_ ch: ExternalChannel) -> InfoCard {
        InfoCard(
            icon: ch.sfSymbol,
            title: ch.displayName,
            tag: "SKY · external \(ch.inbound ? "input" : "I/O")",
            tagColor: ch.swatch,
            detail: ch.blurb
        )
    }
}

extension ExternalChannel {
    var displayName: String {
        switch self {
        case .userEvent: return "User / Events"
        case .network:   return "Network"
        case .storage:   return "Storage"
        case .console:   return "Console / Log"
        case .timer:     return "Timer"
        }
    }
    var sfSymbol: String {
        switch self {
        case .userEvent: return "person.wave.2"
        case .network:   return "network"
        case .storage:   return "externaldrive"
        case .console:   return "terminal"
        case .timer:     return "timer"
        }
    }
    var blurb: String {
        switch self {
        case .userEvent: return "External input — UI events and program entry points arrive here."
        case .network:   return "Outbound network I/O (URLSession / fetch / sockets)."
        case .storage:   return "Filesystem and persistence I/O (FileManager / UserDefaults / DB)."
        case .console:   return "Logging and console output leaving the system."
        case .timer:     return "Scheduled / timer-driven work (Timer / asyncAfter)."
        }
    }
    var inbound: Bool { self == .userEvent }
    var swatch: Color {
        let c = Glossary.channelColor(self)
        return Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
    }
}
