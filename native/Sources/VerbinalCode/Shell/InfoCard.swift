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
                Image(systemName: icon).font(.panelMeta).foregroundStyle(tagColor)
                Text(title)
                    .font(.cadTitle)
                    .lineLimit(1).truncationMode(.middle)
            }
            Text(tag)
                .font(.cadLabel)
                .foregroundStyle(tagColor)
            Divider().overlay(Color.cardHairline)
            Text(detail)
                .font(.cadCaption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
        }
        .cadCallout(width: 240)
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

    // Semantic Cluster Super-Shape on a large-repo island slab.
    /// A district of a dissected island: its folder, its size, and what a click and a double-click do.
    static func forDistrict(path: String, files: Int, focused: Bool, dissected: Bool) -> InfoCard {
        let name = DissectLayout.name(ofPiece: path, folders: 0)
        let hint = dissected ? "On the stage · Explode takes it apart · Esc puts it back"
            : focused ? "Double-click to dissect it · Esc steps out"
            : "Click to focus · double-click to dissect it"
        let c = Glossary.districtColor(path)
        return InfoCard(icon: "folder", title: path.hasSuffix("·rest") ? name : path, tag: "DISTRICT",
                        tagColor: Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z)),
                        detail: "\(files.formatted()) files\n\(hint)")
    }

    static func forCluster(path: String, fileCount: Int, loc: Int, role: String, canSubdivide: Bool) -> InfoCard {
        let name = path.hasSuffix("/·other") || path == "·other" ? "Other Subsystems" : (path as NSString).lastPathComponent
        let style = CodeClusterLayout.classify(folderName: name)
        let locText = loc >= 1_000_000 ? String(format: "%.1fM LOC", Double(loc) / 1_000_000)
            : (loc >= 1_000 ? String(format: "%.1fk LOC", Double(loc) / 1_000) : "\(loc) LOC")
        let icon: String
        switch style.shape {
        case .capsule:     icon = "checkmark.seal"
        case .cylinder:    icon = "cylinder"
        case .octahedron:  icon = "point.3.connected.trianglepath.dotted"
        case .cone:        icon = "bolt.fill"
        case .strata:      icon = "square.3.layers.3d"
        default:           icon = "cube.fill"
        }
        let actionHint = canSubdivide
            ? "Double-click to drill into sub-clusters · Right-click for options"
            : "Double-click to ungroup into individual files · Right-click for options"
        return InfoCard(
            icon: icon,
            title: path,
            tag: "CLUSTER · \(role)",
            tagColor: Color(red: Double(style.color.x), green: Double(style.color.y), blue: Double(style.color.z)),
            detail: "\(fileCount.formatted()) files · \(locText)\n\(actionHint)"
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
