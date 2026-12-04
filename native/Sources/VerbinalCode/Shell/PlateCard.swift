import SwiftUI

/// The plate info card: what a base ISLAND is, WHY it became its own island (the clustering criteria, made
/// legible per-island), and its dependency links to the other islands. Pure presentation — all data comes
/// from the in-memory `BasePartition` — wrapped in the spacecraft-glass `HoloPanel`. Shown on hover and
/// pinned on click (see `ContentView`). Dependency rows call `onJump` to focus that island.
struct PlateCard: View {
    let base: Base
    let partition: BasePartition
    var onJump: (String) -> Void = { _ in }
    var yawDegrees: Double = 0   // camera-driven turn, so the card lives in 3-D space
    // Style editing (a DEFAULT island can be renamed, tinted + floor-captioned like a slab). nil handlers →
    // the read-only card (hover); the PINNED card wires them so the popover is where you restyle the island.
    var colorHex: String? = nil                 // current tint override (nil → the hashed district colour)
    var displayName: String? = nil              // current rename override (nil → the directory name)
    var caption: String? = nil                  // current floor caption (the line UNDER the name)
    var onSetColor: ((String) -> Void)? = nil   // "#RRGGBB"
    var onSetName: ((String) -> Void)? = nil    // "" restores the directory name
    var onSetCaption: ((String) -> Void)? = nil // "" clears
    var footer: AnyView? = nil                  // the island's place as numbers (C6), when the card is pinned

    @State private var nameDraft = ""
    @State private var captionDraft = ""

    private var tint: Color { base.isHub ? .holoAmber : .holoCyan }
    private var links: (inbound: [BaseLink], outbound: [BaseLink]) { partition.links(forBase: base.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            header
            divider
            stats
            if onSetColor != nil || onSetCaption != nil {
                divider
                styleRow
            }
            divider
            whySection
            if !links.inbound.isEmpty || !links.outbound.isEmpty {
                divider
                linksSection
            }
            if let footer { divider; footer }
        }
        .holoPanel(width: 256, tint: tint, yawDegrees: yawDegrees)
        .onAppear { nameDraft = displayName ?? ""; captionDraft = caption ?? "" }
    }

    /// Restyle the island from its card: tint, RENAME (the big floor spray + panel/card title), and a
    /// caption sprayed UNDER the name — available for repo-default islands, not just user slabs.
    private var styleRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let onSetColor {
                    CompactColorWell(color: BoardLayout.groupColor(colorHex, base.id).swiftColor,
                                     onPick: { onSetColor(SlabsPanel.hexString($0)) },
                                     help: "Island colour")
                }
                if let onSetName {
                    TextField(base.name, text: $nameDraft)
                        .textFieldStyle(.roundedBorder).controlSize(.small).font(.cadCaption)
                        .onSubmit { onSetName(nameDraft) }
                        .help("Rename this island — empty restores “\(base.name)”")
                }
            }
            if let onSetCaption {
                TextField("caption under the name…", text: $captionDraft)
                    .textFieldStyle(.roundedBorder).controlSize(.small).font(.cadCaption)
                    .onSubmit { onSetCaption(captionDraft) }
            }
        }
    }

    private var divider: some View { Rectangle().fill(Color.cardHairline).frame(height: 1) }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: base.isHub ? "sun.max.fill" : "hexagon.fill")
                .font(.system(size: 12)).foregroundStyle(tint)
            Text(displayName?.isEmpty == false ? displayName! : base.name)
                .font(.cadTitle).foregroundStyle(.primary).lineLimit(1)
            if base.isHub {
                Text("HUB").font(.cadLabel).foregroundStyle(tint)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(tint.opacity(0.20), in: Capsule())
                    .overlay(Capsule().strokeBorder(tint.opacity(0.5)))
            }
            Spacer(minLength: 0)
        }
    }

    private var stats: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let r = base.rootPath {
                Text(r).font(.cadCaption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            Text("\(base.files.count) files · \(base.loc.formatted()) LOC\(sharePct)")
                .font(.cadBody).foregroundStyle(.primary.opacity(0.92))
        }
    }

    private var sharePct: String {
        let total = partition.totalLOC
        guard total > 0 else { return "" }
        let p = Double(base.loc) / Double(total) * 100
        return p >= 0.5 ? "  ·  \(Int(p.rounded()))% of repo" : ""
    }

    private var whySection: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("WHY THIS IS AN ISLAND").font(.cadLabel).foregroundStyle(.secondary.opacity(0.8))
            Text(whyText).font(.cadCaption).foregroundStyle(.primary.opacity(0.88)).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The clustering rationale, from `BaseClustering` (`base.origin`) + the live inbound count.
    private var whyText: String {
        let inN = links.inbound.count
        switch base.origin {
        case .hub:                    return "HUB — a God-module \(inN) island\(inN == 1 ? "" : "s") import. Kept whole and placed central."
        case .topLevel:               return "A top-level folder — its own island by default."
        case .splitFromParent(let p): return "A big, cohesive subtree split out of \(p)."
        case .rootCatchAll:           return "Loose files at the repo root (manifests, config)."
        }
    }

    @ViewBuilder private var linksSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !links.inbound.isEmpty {
                linkGroup("DEPENDED ON BY", links.inbound, incoming: true)
            }
            if !links.outbound.isEmpty {
                linkGroup("DEPENDS ON", links.outbound, incoming: false)
            }
        }
    }

    @ViewBuilder private func linkGroup(_ title: String, _ all: [BaseLink], incoming: Bool) -> some View {
        let shown = Array(all.sorted { $0.weight > $1.weight }.prefix(5))
        Text(title).font(.cadLabel).foregroundStyle(.secondary.opacity(0.8))
        ForEach(shown) { link in   // BaseLink is Identifiable (one link per ordered pair)
            linkRow(id: incoming ? link.from : link.to, weight: link.weight, incoming: incoming)
        }
        if all.count > shown.count {
            Text("+\(all.count - shown.count) more").font(.cadCaption).foregroundStyle(.secondary)
        }
    }

    private func linkRow(id: String, weight: Int, incoming: Bool) -> some View {
        Button { onJump(id) } label: {
            HStack(spacing: 5) {
                Image(systemName: incoming ? "arrow.down.right" : "arrow.up.right")
                    .font(.system(size: 8)).foregroundStyle(tint.opacity(0.8))
                Text(name(for: id)).font(.cadCaption).foregroundStyle(.primary.opacity(0.9)).lineLimit(1)
                Spacer(minLength: 6)
                Text("\(weight)").font(.cadCaption).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Focus \(name(for: id))")
    }

    private func name(for baseID: String) -> String {
        partition.bases.first { $0.id == baseID }?.name ?? baseID.replacingOccurrences(of: "base:", with: "")
    }
}

/// The info card for a user SLAB (a free zone) — shown on hover/click like the base card, but for slabs:
/// its name (tinted with the slab's colour), how many files it claims, its filter rule, and how to place/size
/// it. Wrapped in the same spacecraft-glass `HoloPanel`.
struct SlabCard: View {
    let slab: Slab
    let fileCount: Int
    var yawDegrees: Double = 0
    // Pinned-card editing: recolour + rename the slab + caption its floor, right from its popover
    // (all nil on the hover card).
    var onSetColor: ((String) -> Void)? = nil   // "#RRGGBB"
    var onRename: ((String) -> Void)? = nil
    var caption: String? = nil                  // current floor caption (the line UNDER the name)
    var onSetCaption: ((String) -> Void)? = nil
    var footer: AnyView? = nil                  // the island's place as numbers (C6), when the card is pinned

    @State private var nameDraft = ""
    @State private var captionDraft = ""

    private var tint: Color { BoardLayout.groupColor(slab.colorHex, slab.id).swiftColor }
    private var divider: some View { Rectangle().fill(Color.cardHairline).frame(height: 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                if let onSetColor {
                    CompactColorWell(color: tint,
                                     onPick: { onSetColor(SlabsPanel.hexString($0)) },
                                     help: "Slab colour")
                } else {
                    Image(systemName: "square.stack.3d.up.fill").font(.system(size: 12)).foregroundStyle(tint)
                }
                if let onRename {
                    TextField("name", text: $nameDraft)
                        .textFieldStyle(.plain).font(.cadTitle)
                        .onSubmit { onRename(nameDraft) }
                        .onAppear { nameDraft = slab.name }
                } else {
                    Text(slab.name.isEmpty ? "Slab" : slab.name).font(.cadTitle).foregroundStyle(.primary).lineLimit(1)
                }
                Spacer(minLength: 6)
                Text("SLAB").font(.cadLabel).foregroundStyle(tint)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(tint.opacity(0.20), in: Capsule())
                    .overlay(Capsule().strokeBorder(tint.opacity(0.5)))
            }
            divider
            VStack(alignment: .leading, spacing: 6) {
                Text("\(fileCount) file\(fileCount == 1 ? "" : "s") on this slab")
                    .font(.cadBody).foregroundStyle(.primary.opacity(0.92))
                if let onSetCaption {
                    TextField("caption under the name…", text: $captionDraft)
                        .textFieldStyle(.roundedBorder).controlSize(.small).font(.cadCaption)
                        .onSubmit { onSetCaption(captionDraft) }
                        .onAppear { captionDraft = caption ?? "" }
                }
            }
            if let rule = ruleText {
                divider
                VStack(alignment: .leading, spacing: 3) {
                    Text("CLAIMS").font(.cadLabel).foregroundStyle(.secondary.opacity(0.8))
                    Text(rule).font(.cadCaption).foregroundStyle(.primary.opacity(0.88)).fixedSize(horizontal: false, vertical: true)
                }
            }
            divider
            Text("Drag to move · ⇧-drag raises · ⇧-click adds an island · “Resize” then drag the edge · filter in the Slabs tab")
                .font(.cadCaption).foregroundStyle(.secondary.opacity(0.85))
                .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            if let footer { divider; footer }
        }
        .holoPanel(width: 248, tint: tint, yawDegrees: yawDegrees)
    }

    private var ruleText: String? {
        var parts: [String] = []
        if let q = slab.rule?.query, !q.isEmpty { parts.append("contains “\(q)”") }
        if let fs = slab.rule?.folders, !fs.isEmpty { parts.append("under " + fs.map { "“\($0)”" }.joined(separator: " or ")) }
        if !slab.members.isEmpty { parts.append("\(slab.members.count) hand-placed") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
