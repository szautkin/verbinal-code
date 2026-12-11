// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import AppKit
import SwiftUI

/// Blueprint Mode's own controls on the board (spec page 06 §3): the dock of roles, the status pill and its list, the
/// wiring banner, the part's card, the starter cue. Each edit goes through the same tool an assistant calls (one
/// path, one set of checks — the human ↔ AI symmetry of spec page 01), and each control is pointable.

// MARK: - the dock

/// The roles a part can play, each with its silhouette and name (NN/g #6: recognition, not recall) — click one to add a
/// part; then C4 Detail Level, Wire Labels, Layer toggle, and Compile with the lint's verdict on it.
///
/// Designed around Don Norman's principles:
/// - **Discoverability & Signifiers:** When shapes exceed the available width, the role palette becomes a smooth
///   scrollable ribbon with left/right edge fade masks AND clickable `‹`/`›` stepper chevrons (never silently hidden).
/// - **Affordances & Feedback:** Hovering any shape tile highlights its tactile hit region; single-line labels never
///   break mid-word (`Middleware`); `Compile` wears a clear tinted primary pill that never clips off-screen.
/// - **Responsive Constraints:** Strictly respects `maxWidth` from `BoardChromeLayout` so compact viewports switch
///   secondary pickers to sleek menu pills rather than overflowing or squishing the minimap.
struct ShapeDock: View {
    @ObservedObject var model: AppModel
    var maxWidth: CGFloat = 1100
    var compactControls: Bool = false

    @State private var scrollIndex: Int = 0
    @State private var addPartPopoverOpen = false

    /// The dock draws its own segments: the system's segmented control is sized by the OS (wider on macOS 26 and
    /// later, in glass), so a fixed frame let it spill over its neighbours. These widths are what the layout reserves.
    static let layerSegmentWidths: [CGFloat] = [66, 46, 46]      // Blueprint · Both · Code
    static let detailSegmentWidths: [CGFloat] = [60, 60]         // Overview · Detailed

    /// Estimated natural width of all role tiles laid out side by side (used to decide when scroll signifiers appear).
    static func estimatedRoleStripWidth(_ roles: [ShapeArchetype]) -> CGFloat {
        roles.reduce(CGFloat(0)) { sum, r in
            sum + max(48, CGFloat(r.displayName.count) * 6.4 + 18) + 3
        }
    }

    var body: some View {
        let diags = model.blueprintDiagnostics
        let errors = diags.filter { $0.severity == .error }.count
        let roles = model.shapeCatalog.ordered
        let isCodeOnly = (model.blueprintLayer == .code)
        let hasContainers = !(model.blueprint?.containers.isEmpty ?? true)
        let ribbonBudget = BoardChromeLayout.shapeRibbonBudget(maxDockWidth: maxWidth,
                                                               hasContainers: hasContainers,
                                                               compactControls: compactControls)
        let naturalStripW = Self.estimatedRoleStripWidth(roles)
        let needsScroll = naturalStripW > ribbonBudget + 4
        let usePaletteButton = ribbonBudget < 126

        BoardFloatingToolbar(horizontalPadding: 9, verticalPadding: 6) {
            HStack(spacing: 4) {
            if !isCodeOnly {
                // Zone 1 — Add Parts (adaptive: full strip → scrollable ribbon with ‹/› signifiers → compact "+ Part" popover)
                if usePaletteButton {
                    Button { addPartPopoverOpen.toggle() } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus.square.on.square")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.cyan)
                            Text("Add Part")
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                            Image(systemName: "chevron.up")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 9).padding(.vertical, 6)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .help("Choose an architectural shape to add to the blueprint")
                    .popover(isPresented: $addPartPopoverOpen, arrowEdge: .top) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Add Blueprint Part").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 6)], spacing: 6) {
                                ForEach(roles, id: \.id) { role in
                                    ShapeDockTile(role: role) {
                                        addPartPopoverOpen = false
                                        model.addBlueprintPart(role.id)
                                    }
                                }
                            }
                        }
                        .padding(12)
                        .frame(width: 320)
                    }
                } else if needsScroll {
                    scrollableRibbon(roles: roles, width: ribbonBudget)
                } else {
                    HStack(spacing: 3) {
                        ForEach(roles, id: \.id) { role in
                            ShapeDockTile(role: role) { model.addBlueprintPart(role.id) }
                        }
                    }
                }

                Divider().frame(height: 26).padding(.horizontal, 2)

                // Zone 2 — C4 Abstraction Level (Overview ↔ Detailed)
                if let containers = model.blueprint?.containers, !containers.isEmpty {
                    let allCollapsed = containers.allSatisfy(\.collapsed)
                    if compactControls {
                        Button { model.setBlueprintContainersCollapsed(!allCollapsed) } label: {
                            HStack(spacing: 4) {
                                Image(systemName: allCollapsed ? "square.stack.3d.up" : "square.grid.2x2")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.cyan)
                                Text(allCollapsed ? "Overview" : "Detailed")
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                        .help(allCollapsed ? "Currently C4 Overview — click to expand all containers to Detailed" : "Currently C4 Detailed — click to collapse all containers to Overview")
                        .pointable("blueprint.dock.detail")
                    } else {
                        DockSegments(options: [(true, "Overview"), (false, "Detailed")],
                                     widths: Self.detailSegmentWidths,
                                     selection: allCollapsed,
                                     pointPrefix: "blueprint.dock.detail") { model.setBlueprintContainersCollapsed($0) }
                        .help("C4 Detail Level — Overview (high-level containers) vs. Detailed (internal routes, middleware, endpoints, services)")
                        .pointable("blueprint.dock.detail")
                    }
                    Divider().frame(height: 26).padding(.horizontal, 2)
                }

                // Zone 3 — Three independent Blueprint Label switches (All + High / Parts / Wires; High ON by default)
                BlueprintLabelSwitches(model: model, compact: compactControls)

                Divider().frame(height: 26).padding(.horizontal, 2)
            }

            // Zone 4 — Blueprint / Both / Code layer switcher (always available; in Code mode it stands alone with zero false signifiers)
            if compactControls && !isCodeOnly {
                Menu {
                    Button { model.blueprintLayer = .blueprint } label: {
                        Label("Blueprint", systemImage: model.blueprintLayer == .blueprint ? "checkmark" : "")
                    }
                    Button { model.blueprintLayer = .both } label: {
                        Label("Both", systemImage: model.blueprintLayer == .both ? "checkmark" : "")
                    }
                    Button { model.blueprintLayer = .code } label: {
                        Label("Code", systemImage: model.blueprintLayer == .code ? "checkmark" : "")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.2.layers.3d")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.8))
                        Text(layerLabel(model.blueprintLayer))
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Switch between pure Architecture (Blueprint), pure Code, or Both together")
                .pointable("blueprint.dock.layer")
            } else {
                DockSegments(options: [(BlueprintLayer.blueprint, "Blueprint"), (.both, "Both"), (.code, "Code")],
                             widths: Self.layerSegmentWidths,
                             selection: model.blueprintLayer,
                             pointPrefix: "blueprint.dock.layer") { model.blueprintLayer = $0 }
                .help("Switch between pure Architecture (Blueprint), pure Code, or Both together")
                .pointable("blueprint.dock.layer")
            }

            if !isCodeOnly {
                Divider().frame(height: 26).padding(.horizontal, 2)

                // Zone 5 — Primary Action: Compile (high-affordance tinted pill, NEVER clipped)
                let compileTint: Color = errors > 0 ? .red : (diags.isEmpty ? .green : Color(red: 0.95, green: 0.78, blue: 0.40))
                Button {
                    let r = model.blueprintActions.compileBlueprint([:])
                    model.flashInfo(ToolOutcome.isFailure(r) ? String(r.dropFirst(ToolOutcome.failureMark.count)) : r.components(separatedBy: "\n").first ?? r)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: errors > 0 ? "xmark.octagon" : (diags.isEmpty ? "checkmark.seal" : "sparkles"))
                            .font(.system(size: 12, weight: .semibold))
                        Text("Compile")
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                        if !diags.isEmpty {
                            Text("\(diags.count)")
                                .font(.system(size: 10, weight: .bold))
                                .monospacedDigit()
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(compileTint.opacity(0.22), in: Capsule())
                        }
                    }
                    .foregroundStyle(compileTint)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(compileTint.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(compileTint.opacity(0.38), lineWidth: 1))
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
                .help(errors > 0 ? "Fix the errors first — the Blueprint pill lists them"
                      : diags.isEmpty ? "Write the specs (spec/), the rules and the walk-throughs" : "Compile — \(diags.count) gap(s) the specs will carry")
                .pointable("blueprint.dock.compile")
            }
            }
        }
        .frame(maxWidth: maxWidth)
        .pointableArea("blueprint.dock", label: "The blueprint dock")
    }

    private func layerLabel(_ layer: BlueprintLayer) -> String {
        switch layer {
        case .blueprint: return "Blueprint"
        case .both:      return "Both"
        case .code:      return "Code"
        }
    }

    /// Scrollable shape ribbon with unmistakable Norman signifiers: clickable `‹`/`›` stepper buttons + soft edge fade masks.
    @ViewBuilder
    private func scrollableRibbon(roles: [ShapeArchetype], width: CGFloat) -> some View {
        let clampedIndex = min(max(0, scrollIndex), max(0, roles.count - 1))
        let canStepLeft = clampedIndex > 0
        let canStepRight = clampedIndex < roles.count - 1
        ScrollViewReader { proxy in
            HStack(spacing: 2) {
                Button {
                    let target = max(0, clampedIndex - 3)
                    scrollIndex = target
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(roles[target].id, anchor: .leading)
                    }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(canStepLeft ? Color.white.opacity(0.85) : Color.white.opacity(0.24))
                        .frame(width: 18, height: 32)
                        .background(canStepLeft ? Color.white.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .disabled(!canStepLeft)
                .help("Scroll shapes left")

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(roles, id: \.id) { role in
                            ShapeDockTile(role: role) { model.addBlueprintPart(role.id) }
                                .id(role.id)
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .frame(width: max(84, width - 42))
                .fixedSize(horizontal: false, vertical: true)
                .mask(
                    LinearGradient(stops: [
                        .init(color: canStepLeft ? .clear : .black, location: 0.0),
                        .init(color: .black, location: 0.06),
                        .init(color: .black, location: 0.94),
                        .init(color: canStepRight ? .clear : .black, location: 1.0)
                    ], startPoint: .leading, endPoint: .trailing)
                )

                Button {
                    let target = min(roles.count - 1, clampedIndex + 3)
                    scrollIndex = target
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(roles[target].id, anchor: .trailing)
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(canStepRight ? Color.white.opacity(0.85) : Color.white.opacity(0.24))
                        .frame(width: 18, height: 32)
                        .background(canStepRight ? Color.white.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .disabled(!canStepRight)
                .help("Scroll shapes right — more architectural roles available")
            }
        }
    }
}

/// One shape tile in `ShapeDock`: tactile hover feedback + single-line non-wrapping label.
private struct ShapeDockTile: View {
    let role: ShapeArchetype
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Text(role.glyph2D)
                    .font(.system(size: 15))
                    .foregroundStyle(Color(hex: role.color))
                Text(role.displayName)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(hovered ? Color.white : Color.white.opacity(0.88))
                    .lineLimit(1)
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .fixedSize(horizontal: true, vertical: false)
            .background(hovered ? Color.white.opacity(0.11) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(hovered ? Color(hex: role.color).opacity(0.55) : Color.clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("Add a part: \(role.displayName) — \(role.summary)")
        .accessibilityLabel("Add a \(role.displayName) part")
        .pointable("blueprint.dock.\(role.id)")
    }
}

/// Three independent Blueprint label switches + quick `All` master toggle (Norman: discoverable labeled switches
/// instead of a mystery icon — High-level ON by default; Parts and Wires reveal on hover/select when OFF).
/// A segmented switch drawn like the dock's label switches: fixed widths (so the dock's layout reserves exactly what
/// it draws, on any macOS), the chosen segment tinted, each segment a button with its own pointable id.
struct DockSegments<Value: Hashable>: View {
    let options: [(Value, String)]
    let widths: [CGFloat]
    let selection: Value
    let pointPrefix: String
    let choose: (Value) -> Void

    static var spacing: CGFloat { 2 }
    static var inset: CGFloat { 2 }
    /// The width a switch with these segment widths takes.
    static func width(_ widths: [CGFloat]) -> CGFloat {
        widths.reduce(0, +) + spacing * CGFloat(max(0, widths.count - 1)) + inset * 2
    }

    var body: some View {
        HStack(spacing: Self.spacing) {
            ForEach(options.indices, id: \.self) { i in
                let (value, title) = options[i]
                let on = value == selection
                Button { if !on { choose(value) } } label: {
                    Text(title)
                        .font(.system(size: 11, weight: on ? .semibold : .medium))
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(on ? Color.white : Color.white.opacity(0.62))
                        .frame(width: i < widths.count ? widths[i] : 52, height: 24)
                        .background(on ? Color.accentColor.opacity(0.85) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityAddTraits(on ? .isSelected : [])
                .pointable("\(pointPrefix).\(title.lowercased())")
            }
        }
        .padding(Self.inset)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
        .fixedSize()
    }
}

private struct BlueprintLabelSwitches: View {
    @ObservedObject var model: AppModel
    var compact: Bool = false
    @State private var popoverOpen = false

    private var allOn: Bool {
        model.showBlueprintContainerLabels && model.showBlueprintComponentLabels && model.showBlueprintWireLabels
    }
    private var activeCount: Int {
        (model.showBlueprintContainerLabels ? 1 : 0)
            + (model.showBlueprintComponentLabels ? 1 : 0)
            + (model.showBlueprintWireLabels ? 1 : 0)
    }

    var body: some View {
        if compact {
            Button { popoverOpen.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: activeCount > 0 ? "tag.fill" : "tag")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(activeCount > 0 ? Color.cyan : Color.white.opacity(0.75))
                    Text("Labels")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                    Text("\(activeCount)/3")
                        .font(.system(size: 9.5, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .help("Toggle Blueprint label visibility (High-level, Components, Connections)")
            .popover(isPresented: $popoverOpen, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Blueprint Labels").font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Button(allOn ? "Hide All" : "Show All") { setAll(!allOn) }
                            .controlSize(.small)
                    }
                    Divider()
                    Toggle(isOn: $model.showBlueprintContainerLabels) {
                        Label("High-level containers", systemImage: "square.stack.3d.up")
                    }
                    Toggle(isOn: $model.showBlueprintComponentLabels) {
                        Label("Components (parts)", systemImage: "cube")
                    }
                    Toggle(isOn: $model.showBlueprintWireLabels) {
                        Label("Connections (wires)", systemImage: "arrow.right.circle")
                    }
                    Text("Toggle each Blueprint label group independently — off means completely hidden.")
                        .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .padding(12)
                .frame(width: 240)
            }
            .pointable("blueprint.dock.labels")
        } else {
            HStack(spacing: 2) {
                switchButton(title: "All",
                             icon: allOn ? "tag.fill" : "tag",
                             on: allOn,
                             tint: Color(red: 0.45, green: 0.88, blue: 1.0),
                             help: allOn ? "Hide all Blueprint labels" : "Show all Blueprint labels (High-level, Parts, and Wires)",
                             pointID: "blueprint.dock.labels.all") {
                    setAll(!allOn)
                }
                Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1, height: 18).padding(.horizontal, 1)
                switchButton(title: "High",
                             icon: model.showBlueprintContainerLabels ? "square.stack.3d.up.fill" : "square.stack.3d.up",
                             on: model.showBlueprintContainerLabels,
                             tint: Color.cyan,
                             help: "Toggle high-level C4 container headers (on by default)",
                             pointID: "blueprint.dock.labels.high") {
                    model.showBlueprintContainerLabels.toggle()
                }
                switchButton(title: "Parts",
                             icon: model.showBlueprintComponentLabels ? "cube.fill" : "cube",
                             on: model.showBlueprintComponentLabels,
                             tint: Color.cyan,
                             help: "Show or hide component labels",
                             pointID: "blueprint.dock.labels.parts") {
                    model.showBlueprintComponentLabels.toggle()
                }
                switchButton(title: "Wires",
                             icon: model.showBlueprintWireLabels ? "arrow.right.circle.fill" : "arrow.right.circle",
                             on: model.showBlueprintWireLabels,
                             tint: Color.cyan,
                             help: "Show or hide connection/wire labels",
                             pointID: "blueprint.dock.wireLabels") {
                    model.showBlueprintWireLabels.toggle()
                }
            }
            .padding(2)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
        }
    }

    private func setAll(_ on: Bool) {
        model.showBlueprintContainerLabels = on
        model.showBlueprintComponentLabels = on
        model.showBlueprintWireLabels = on
    }

    @ViewBuilder
    private func switchButton(title: String, icon: String, on: Bool, tint: Color,
                              help: String, pointID: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 8.5, weight: on ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(on ? tint : Color.white.opacity(0.58))
            .frame(minWidth: 32)
            .padding(.horizontal, 4).padding(.vertical, 3)
            .background(on ? tint.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel("\(title) labels: \(on ? "on" : "off")")
        .pointable(pointID)
    }
}

extension Color {
    /// "#RRGGBB" → a colour (grey when it isn't one).
    init(hex: String) { self = (BoardLayout.parseHexColor(hex) ?? SIMD3(0.7, 0.7, 0.7)).swiftColor }
}

// MARK: - the status pill and its list

/// "Blueprint · 4 parts · 1 with code · ⚠ 2" (NN/g #1) — opens the gaps and the parts; a row opens its part.
struct BlueprintPill: View {
    @ObservedObject var model: AppModel
    @State private var open = false

    var body: some View {
        if let g = model.blueprint, model.blueprintLayer == .code {
            // The Code view shows no blueprint, so it never pays for checking it against the code: on Show all Chromium
            // that check (a second partition of 506,924 files + a test scan of every path) froze the board for 2.5 s on
            // each analysis — opening an island runs one. The count is free; the lifecycles are a click away.
            Button { model.blueprintLayer = .both } label: {
                BoardStatusPills.pill("Blueprint · \(g.nodes.count) part\(g.nodes.count == 1 ? "" : "s")", icon: "square.on.square.dashed",
                                      tint: Color(red: 0.55, green: 0.85, blue: 1.0).opacity(0.75))
            }
            .buttonStyle(.plain)
            .help("This repository has a blueprint — show it with the code (Both)")
            .pointable("board.blueprint")
        } else if let g = model.blueprint {
            let diags = model.blueprintDiagnostics
            let states = model.blueprintStates
            let built = states.values.filter { $0.lifecycle == .implemented || $0.lifecycle == .verified }.count
            let breaks = states.values.reduce(0) { $0 + $1.breaks.count }
            let text = "Blueprint · \(g.nodes.count) part\(g.nodes.count == 1 ? "" : "s") · \(built) built"
                + (breaks > 0 ? " · ⛔︎ \(breaks) broken rule\(breaks == 1 ? "" : "s")" : "") + (diags.isEmpty ? " · ✓" : " · ⚠ \(diags.count)")
            Button { open.toggle() } label: {
                BoardStatusPills.pill(text, icon: "square.on.square.dashed",
                                      tint: diags.contains { $0.severity == .error } || breaks > 0 ? .red : Color(red: 0.55, green: 0.85, blue: 1.0), opens: true)
            }
            .buttonStyle(.plain)
            .help("The blueprint — its gaps and its parts")
            .popover(isPresented: $open, arrowEdge: .bottom) { BlueprintList(model: model, close: { open = false }) }
            .pointable("board.blueprint", opens: "Blueprint")
            .uiPresented("Blueprint", .popover, isPresented: $open)
        }
    }
}

struct BlueprintList: View {
    @ObservedObject var model: AppModel
    var close: () -> Void = {}

    var body: some View {
        let g = model.blueprint
        let diags = model.blueprintDiagnostics
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(g?.project.name.isEmpty == false ? g!.project.name : "Blueprint").font(.headline)
                Spacer()
                if let g, !g.nodes.isEmpty {
                    Button {
                        close()
                        model.arrangeBlueprint()
                    } label: {
                        Label("Arrange", systemImage: "square.grid.3x1.below.line.grid.1x2")
                    }
                    .controlSize(.small)
                    .help("Re-compose parts into clean left→right columns and parallel lanes")
                    .pointable("blueprint.arrange")
                }
            }
            if let p = model.blueprintProblem { Text("The file can’t be read: \(p)").font(.caption).foregroundStyle(.red) }
            if diags.isEmpty {
                Label("No gaps — ready to compile", systemImage: "checkmark.seal").font(.callout).foregroundStyle(.green)
            } else {
                Text("Gaps").font(.subheadline.weight(.semibold))
                ForEach(Array(diags.enumerated()), id: \.offset) { _, d in
                    Button { open(d.node ?? g?.edge(d.edge ?? "")?.from) } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(d.severity == .error ? "⛔︎" : "⚠︎") \(d.message)").font(.callout)
                            Text(d.suggestion).font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
            Divider()
            Text("Parts").font(.subheadline.weight(.semibold))
            ForEach(BlueprintCompileContext(g ?? BlueprintGraph(project: .init(name: "")), catalog: model.shapeCatalog).flowOrder, id: \.self) { id in
                if let n = g?.node(id) {
                    Button { open(id) } label: {
                        HStack {
                            Text(model.shapeCatalog[n.shapeID]?.glyph2D ?? "◆").foregroundStyle(Color(hex: model.shapeCatalog[n.shapeID]?.color ?? ""))
                            Text(n.name)
                            Spacer()
                            Text(model.blueprintStatus(id)).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            clearRow
        }
        .padding(14).frame(width: 360)
    }

    @ViewBuilder
    private var clearRow: some View {
        if model.canClearBlueprint {
            Divider()
            HStack {
                Spacer()
                Button(role: .destructive) { close(); ClearArchitecturePrompt.show() } label: { Text("Clear Architecture…") }
                    .controlSize(.small)
                    .help("Remove every part, wire and foundation, to start again (from a new suggestion, say). Asks first; Undo brings it back.")
                    .pointable("blueprint.clear")
            }
        }
    }

    private func open(_ nodeID: String?) {
        guard let nodeID else { return }
        close()
        model.blueprintPinRequest = BlueprintProjection.slabID(nodeID)
    }
}

/// Clear Architecture's question, asked as a sheet on the board's window: what goes, and that Undo brings it back.
/// The File menu and the Blueprint pill both ask it.
@MainActor
enum ClearArchitecturePrompt {
    static func show() { show(model: .shared) }

    static func show(model: AppModel) {
        guard let what = model.blueprintContentsSummary else { return }
        let alert = NSAlert()
        alert.messageText = "Clear this repository’s architecture?"
        alert.informativeText = "Its \(what) are removed. Its name and purpose stay, and the empty blueprint offers to start again: the sign-up example, or a suggestion from the code. Edit ▸ Undo brings it all back."
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        let respond: (NSApplication.ModalResponse) -> Void = { if $0 == .alertFirstButtonReturn { model.clearBlueprint() } }
        if let window = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) {
            alert.beginSheetModal(for: window, completionHandler: respond)
        } else {
            respond(alert.runModal())
        }
    }
}

// MARK: - wiring

/// The wiring mode, said where the eye is (Norman: a visible mode is a mode you can leave): which part the wire leaves,
/// what to do next, and how to stop.
struct BlueprintWiringBanner: View {
    @ObservedObject var model: AppModel
    var body: some View {
        if let from = model.blueprintWiringFrom, let n = model.blueprint?.node(from) {
            HStack(spacing: 8) {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                Text("Wiring from “\(n.name)” — click the part it hands on to")
                Button("Cancel") { model.cancelWiring() }.keyboardShortcut(.cancelAction)
            }
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Color(red: 0.95, green: 0.75, blue: 0.3).opacity(0.92), in: Capsule())
            .foregroundStyle(.black)
            .pointableArea("blueprint.wiring", label: "Wiring a part")
        }
    }
}

/// The wire just drawn asks what travels on it (BP-W06 would say it later; asking now is cheaper — NN/g #5).
struct BlueprintLabelPrompt: View {
    @ObservedObject var model: AppModel
    @State private var label = ""
    @FocusState private var focused: Bool
    var body: some View {
        if let id = model.blueprintLabelPrompt, let e = model.blueprint?.edge(id) {
            let fromName = model.blueprint?.node(e.from)?.name ?? e.from
            let toName = model.blueprint?.node(e.to)?.name ?? e.to
            HStack(spacing: 8) {
                Text("What travels from \(fromName) → \(toName)?").font(.system(size: 12, weight: .semibold))
                TextField("e.g. SignupRequest", text: $label).textFieldStyle(.roundedBorder).frame(width: 180)
                    .focused($focused)
                    .onSubmit(save)
                    .pointable("blueprint.wireLabel")
                Button("Done", action: save).keyboardShortcut(.defaultAction)
                Button("Later") { model.blueprintLabelPrompt = nil }
            }
            .padding(10)
            .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.16)))
            .onAppear { label = e.label; focused = true }
            .onChange(of: id) { _, _ in label = model.blueprint?.edge(id)?.label ?? ""; focused = true }
        }
    }
    private func save() {
        guard let id = model.blueprintLabelPrompt else { return }
        let l = label.trimmingCharacters(in: .whitespaces)
        if !l.isEmpty { _ = model.blueprintActions.updateBlueprintEdge(["id": id, "label": l]) }
        model.blueprintLabelPrompt = nil; label = ""
    }
}

// MARK: - the starter cue

/// An empty blueprint never leaves a blank board with no clue (spec 01 §1.1): what to do first, an example, and, in a
/// repository with code, an architecture suggested from that code.
struct BlueprintStarterCue: View {
    @ObservedObject var model: AppModel
    var body: some View {
        if let g = model.blueprint, g.nodes.isEmpty, g.containers.isEmpty {
            VStack(spacing: 10) {
                Text("An empty blueprint").font(.title3.weight(.semibold))
                Text("Add its first part from the dock below — start with △ Entry: where input comes in. Then wire each part to the one it hands on to.")
                    .multilineTextAlignment(.center).font(.callout).foregroundStyle(.secondary).frame(maxWidth: 380)
                Button("Load the sign-up example  △ → ▭ → ⌭ → ◇") {
                    var ex = BlueprintExamples.signup
                    ex.project.name = g.project.name.isEmpty ? ex.project.name : g.project.name
                    model.applyBlueprint(ex)
                }
                .pointable("blueprint.example")
                if model.canSuggestBlueprint {
                    Button("Suggest from This Repository's Code…") { SuggestArchitectureWindow.shared.show() }
                        .help("A first architecture from this repository's islands and the links between them, to review before it's added")
                        .pointable("blueprint.suggest")
                }
            }
            .padding(20)
            // Nearly opaque: the islands' names on the board behind must not show through its text.
            .background(.black.opacity(0.9), in: RoundedRectangle(cornerRadius: 14))
            .pointableArea("blueprint.starter", label: "Empty blueprint — what to do first")
        }
    }
}

// MARK: - the part's card

/// The text forms the card edits contracts in — one entry per line — and back. Pure, so the round trip is tested.
enum BlueprintCardText {
    /// "name: Type [c1, c2]"
    static func fields(_ f: [BlueprintField]) -> String {
        f.map { "\($0.name): \($0.type)" + ($0.constraints.isEmpty ? "" : " [\($0.constraints.joined(separator: ", "))]") }.joined(separator: "\n")
    }
    static func fields(from text: String) -> [BlueprintField] {
        lines(text).compactMap { line in
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let name = parts.first, !name.isEmpty else { return nil }
            var rest = parts.count > 1 ? parts[1] : "Text"
            var constraints: [String] = []
            if let open = rest.firstIndex(of: "["), let close = rest.lastIndex(of: "]"), open < close {
                constraints = rest[rest.index(after: open)..<close].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                rest = String(rest[..<open]).trimmingCharacters(in: .whitespaces)
            }
            return BlueprintField(name: name, type: rest.isEmpty ? "Text" : rest, constraints: constraints)
        }
    }
    /// "Name: when → handling"
    static func errors(_ e: [BlueprintErrorSpec]) -> String {
        e.map { "\($0.name): \($0.when)" + ($0.handling.map { " → \($0)" } ?? "") }.joined(separator: "\n")
    }
    static func errors(from text: String) -> [BlueprintErrorSpec] {
        lines(text).compactMap { line in
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let name = parts.first, !name.isEmpty else { return nil }
            let rest = parts.count > 1 ? parts[1] : ""
            let split = rest.components(separatedBy: " → ").count > 1 ? rest.components(separatedBy: " → ") : rest.components(separatedBy: " -> ")
            return BlueprintErrorSpec(name: name, when: split[0].trimmingCharacters(in: .whitespaces),
                                      handling: split.count > 1 ? split[1...].joined(separator: " → ").trimmingCharacters(in: .whitespaces) : nil)
        }
    }
    static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    /// Comma- or newline-separated repo-relative folders/files for `boundPaths`.
    static func paths(from text: String) -> [String] {
        text.split { $0 == "," || $0.isNewline }
            .map { var p = $0.trimmingCharacters(in: .whitespaces)
                while p.hasPrefix("./") { p.removeFirst(2) }
                while p.hasSuffix("/") { p.removeLast() }
                return p
            }
            .filter { !$0.isEmpty }
    }
}

/// One planned part (spec page 06 §3.3): what it is, what to build (always open), its contracts, its role's discipline,
/// its PSL, its gaps, and what to do next. Pinned, it edits — each field saved when you leave it; hovering, it reads.
struct BlueprintCard: View {
    @ObservedObject var model: AppModel
    let nodeID: String
    let pinned: Bool
    @SwiftUI.Environment(\.cardRoomHeight) private var roomHeight

    var body: some View {
        if let n = model.blueprint?.node(nodeID) {
            let role = model.shapeCatalog[n.shapeID]
            let tint = Color(hex: role?.color ?? "")
            let scrollMax = max(180, (roomHeight ?? 560) - (pinned ? 82 : 40))
            VStack(alignment: .leading, spacing: 0) {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 9) {
                        header(n, role, tint)
                        foundationRow(n)
                        code(n)
                        section("What to build") {
                            CommitText(text: n.intent, placeholder: "In a sentence: what this part must do", editable: pinned, lines: 3) {
                                update(["intent": $0])
                            }
                        }
                        if pinned {
                            DisclosureGroup("Contracts") { contracts(n) }.font(.caption.weight(.semibold))
                            DisclosureGroup("Role discipline") {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(role?.systemPrompt ?? "").font(.system(size: 9.5, design: .monospaced)).foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                    Text("For this part only").font(.caption2.weight(.semibold))
                                    CommitText(text: n.customSystemPrompt ?? "", placeholder: "Instructions added to the role's, for this part", editable: true, lines: 2) {
                                        update(["customSystemPrompt": $0])
                                    }
                                }
                            }.font(.caption.weight(.semibold))
                            DisclosureGroup("PSL") {
                                Text(PSLCompiler.module(n, BlueprintCompileContext(model.blueprint!, catalog: model.shapeCatalog)))
                                    .font(.system(size: 9.5, design: .monospaced)).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.font(.caption.weight(.semibold))
                        }
                        gaps(n)
                    }
                    .padding(12)
                }
                .frame(maxHeight: scrollMax)
                .fixedSize(horizontal: false, vertical: true)
                if pinned {
                    Divider().overlay(Color.white.opacity(0.10))
                    footer(n)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                }
            }
            .frame(width: 330)
            .background(.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(tint.opacity(0.65)))
        }
    }

    private func header(_ n: BlueprintNode, _ role: ShapeArchetype?, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Text(role?.glyph2D ?? "◆").font(.system(size: 18)).foregroundStyle(tint)
                CommitText(text: n.name, placeholder: "Name", editable: pinned, lines: 1, font: .system(size: 14, weight: .semibold)) {
                    if !$0.isEmpty { update(["name": $0]) }
                }
                Spacer(minLength: 4)
                Text(model.blueprintStatus(n.id)).font(.system(size: 9, weight: .bold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(tint.opacity(0.25), in: Capsule())
            }
            HStack(spacing: 4) {
                Text("\(role?.displayName ?? n.shapeID) · \(role?.defaultTag ?? "")").font(.caption2).foregroundStyle(.secondary)
                ForEach(role?.pslConstructs.prefix(3).map { $0 } ?? [], id: \.self) { c in
                    Text(c).font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 3))
                }
            }
        }
    }

    /// Always-visible Foundation Group membership & 1-click attachment/transfer picker directly on the Part Card.
    @ViewBuilder private func foundationRow(_ n: BlueprintNode) -> some View {
        let containers = (model.blueprint?.containers ?? []).sorted { ($0.order, $0.id) < ($1.order, $1.id) }
        let current = n.container.flatMap { model.blueprint?.container($0) }
        let badgeColor = current.map { Color(hex: $0.color) } ?? Color.white.opacity(0.45)
        HStack(spacing: 6) {
            Text("Foundation").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if pinned {
                Menu {
                    ForEach(containers, id: \.id) { c in
                        Button {
                            model.assignBlueprintNode(n.id, toContainer: c.id)
                        } label: {
                            Label(c.name, systemImage: n.container == c.id ? "checkmark" : "square.stack.3d.up")
                        }
                    }
                    if !containers.isEmpty { Divider() }
                    Button {
                        model.assignBlueprintNode(n.id, toContainer: nil)
                    } label: {
                        Label("Free-floating (No Foundation)", systemImage: n.container == nil ? "checkmark" : "circle.dashed")
                    }
                    Button {
                        _ = model.createBlueprintContainer(aroundNode: n.id)
                    } label: {
                        Label("New Foundation Around Piece…", systemImage: "plus.rectangle.on.rectangle")
                    }
                } label: {
                    HStack(spacing: 5) {
                        Circle().fill(badgeColor).frame(width: 7, height: 7)
                        Text(current?.name ?? "Free-floating (attach…)").font(.caption.weight(.medium))
                            .foregroundStyle(current != nil ? .primary : .secondary)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(badgeColor.opacity(0.45), lineWidth: 0.75))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .pointable("blueprintCard.foundation")
                .help("Attach this piece to a Foundation Group, move it to another foundation, or detach it")
                Spacer(minLength: 4)
                Button {
                    model.blueprintCustomizeTarget = .node(n.id)
                } label: {
                    Label("Style", systemImage: "paintbrush")
                        .font(.caption2.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .pointable("blueprintCard.style")
                .help("Customize 3D shape, size, color, and foundation")
            } else {
                HStack(spacing: 5) {
                    Circle().fill(badgeColor).frame(width: 7, height: 7)
                    Text(current?.name ?? "Free-floating — click card to attach").font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Its code on the board, its bound folder(s), and any rule that code breaks — said where the eye already is.
    @ViewBuilder private func code(_ n: BlueprintNode) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let st = model.blueprintStates[n.id] {
                let testText = st.tests > 0 ? " · \(st.tests) test\(st.tests == 1 ? "" : "s")" : " · no tests yet"
                let folder = n.boundPaths.isEmpty ? "" : " in \(n.boundPaths.joined(separator: ", "))"
                Text(st.files == 0 ? (n.boundPaths.isEmpty ? "No code yet — set a folder below so code lands here" : "No code yet\(folder)")
                     : "\(st.files) file\(st.files == 1 ? "" : "s")\(testText)\(folder)")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(Array(st.breaks.enumerated()), id: \.offset) { _, b in
                    Text("⛔︎ \(b.from) → \(b.to): \(b.why)" + (b.files.first.map { " — \($0)" } ?? ""))
                        .font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            if pinned {
                HStack(spacing: 6) {
                    Text("Folder").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    CommitText(text: n.boundPaths.joined(separator: ", "),
                               placeholder: "e.g. src/\(n.id)", editable: true, lines: 1, font: .caption) {
                        update(["boundPaths": BlueprintCardText.paths(from: $0)])
                    }
                    .pointable("blueprintCard.boundPaths")
                }
            }
        }
    }

    @ViewBuilder private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    @ViewBuilder private func contracts(_ n: BlueprintNode) -> some View {
        let c = n.contracts
        VStack(alignment: .leading, spacing: 7) {
            lines("REQUIRES — before it runs", c.requires.joined(separator: "\n"), "contracts.requires") { ["requires": BlueprintCardText.lines($0)] }
            lines("ENSURES — after it runs", c.ensures.joined(separator: "\n"), "contracts.ensures") { ["ensures": BlueprintCardText.lines($0)] }
            lines("INVARIANT — always", c.invariants.joined(separator: "\n"), "contracts.invariants") { ["invariants": BlueprintCardText.lines($0)] }
            lines("ERRORS — Name: when → handling", BlueprintCardText.errors(c.throwsErrors), "contracts.throwsErrors") {
                ["throwsErrors": BlueprintCardText.errors(from: $0).map { e -> [String: Any] in
                    var d: [String: Any] = ["name": e.name, "when": e.when]; if let h = e.handling { d["handling"] = h }; return d }]
            }
            lines("INPUTS — name: Type [constraints]", BlueprintCardText.fields(c.inputs), "contracts.inputs") { ["inputs": fieldDicts($0)] }
            lines("OUTPUTS — name: Type [constraints]", BlueprintCardText.fields(c.outputs), "contracts.outputs") { ["outputs": fieldDicts($0)] }
            if n.shapeID == "store" {
                lines("ENTITY — name: Type [primary_key, unique…]", BlueprintCardText.fields(c.entityFields), "contracts.entityFields") { ["entityFields": fieldDicts($0)] }
            }
            if n.shapeID == "decision" {
                lines("OUTCOMES — one per line", c.states.joined(separator: "\n"), "contracts.states") { ["states": BlueprintCardText.lines($0)] }
            }
        }
        .padding(.top, 4)
    }

    private func fieldDicts(_ text: String) -> [[String: Any]] {
        BlueprintCardText.fields(from: text).map { ["name": $0.name, "type": $0.type, "constraints": $0.constraints] }
    }

    private func lines(_ title: String, _ text: String, _ id: String, _ patch: @escaping (String) -> [String: Any]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.secondary)
            CommitText(text: text, placeholder: "one per line", editable: true, lines: 2) { update(["contracts": patch($0)]) }
                .pointable("blueprintCard.\(id)")
        }
    }

    @ViewBuilder private func gaps(_ n: BlueprintNode) -> some View {
        let edges = Set(model.blueprint?.edges.filter { $0.from == n.id || $0.to == n.id }.map(\.id) ?? [])
        let mine = model.blueprintDiagnostics.filter { $0.node == n.id || edges.contains($0.edge ?? "") }
        if !mine.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(mine.enumerated()), id: \.offset) { _, d in
                    HStack(alignment: .top, spacing: 4) {
                        Text(d.severity == .error ? "⛔︎" : "⚠︎")
                            .foregroundStyle(d.severity == .error ? Color.red : Color(red: 0.95, green: 0.75, blue: 0.35))
                        Text("\(d.message) — \(d.suggestion)")
                            .foregroundStyle(d.severity == .error ? Color.red : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.caption)
                }
            }
        }
    }

    private func footer(_ n: BlueprintNode) -> some View {
        HStack(spacing: 8) {
            Button("Connect →") { model.startWiring(from: n.id) }.pointable("blueprintCard.connect")
                .help("Wire this part to the one it hands on to: click it next")
            Button("Play") {
                let r = model.playBlueprintWalkThrough(through: n.id)
                if ToolOutcome.isFailure(r) { model.flashInfo(String(r.dropFirst(ToolOutcome.failureMark.count))) }
            }.pointable("blueprintCard.play").help("Play the walk-through this part is in")
            Button("Open .psl") {
                if let root = model.repo?.root, FileManager.default.fileExists(atPath: root + "/spec/modules/\(n.id).psl") {
                    _ = model.blueprintActions.openFile("spec/modules/\(n.id).psl")
                } else { model.flashInfo("Compile first — the dock's Compile writes spec/modules/\(n.id).psl") }
            }.pointable("blueprintCard.openPSL")
            Spacer()
            Button(role: .destructive) { _ = model.blueprintActions.removeBlueprintNode(["id": n.id]) } label: { Text("Delete") }
                .pointable("blueprintCard.delete").help("Remove this part, its wires and its slab — ⌘Z brings it back")
        }
        .font(.caption)
    }

    private func update(_ patch: [String: Any]) {
        let r = model.blueprintActions.updateBlueprintNode(patch.merging(["id": nodeID]) { a, _ in a })
        if ToolOutcome.isFailure(r) { model.flashInfo(String(r.dropFirst(ToolOutcome.failureMark.count))) }
    }
}

/// A text the card edits: shown as it is, saved when the field is left (or ⏎ on one line) — never on every keystroke,
/// so an edit is one undo step and a half-typed word never reaches the specs.
struct CommitText: View {
    let text: String
    let placeholder: String
    let editable: Bool
    let lines: Int
    var font: Font = .callout
    let commit: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        if !editable {
            Text(text.isEmpty ? placeholder : text).font(font).foregroundStyle(text.isEmpty ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            TextField(placeholder, text: $draft, axis: lines > 1 ? .vertical : .horizontal)
                .lineLimit(lines > 1 ? lines...(lines * 4) : 1...1)
                .font(font)
                .textFieldStyle(.plain)
                .padding(5)
                .background(Color.white.opacity(focused ? 0.10 : 0.05), in: RoundedRectangle(cornerRadius: 5))
                .focused($focused)
                .onAppear { draft = text }
                .onChange(of: text) { _, now in if !focused { draft = now } }
                .onChange(of: focused) { _, isFocused in if !isFocused, draft != text { commit(draft) } }
                .onSubmit { if lines == 1, draft != text { commit(draft) } }
        }
    }
}

// MARK: - Right-Click Blueprint Customize Popover (Foundations + Individual Architecture Pieces)

/// Floating dark-glass customization sheet opened via right-click (`Customize Foundation…` or `Customize Piece…`)
/// so users can tune shape, size, color, elevation, and role with live board feedback and full Undo/Redo support.
struct BlueprintCustomizePopover: View {
    @ObservedObject var model: AppModel
    let target: BlueprintCustomizeTarget
    var onClose: () -> Void

    var body: some View {
        BoardFloatingToolbar(horizontalPadding: 12, verticalPadding: 12) {
            Group {
                switch target {
                case .container(let cid):
                    if let c = model.blueprint?.container(cid) {
                        containerEditor(c)
                    } else {
                        missingView
                    }
                case .node(let nid):
                    if let n = model.blueprint?.node(nid) {
                        nodeEditor(n)
                    } else {
                        missingView
                    }
                }
            }
            .frame(width: 268)
        }
        .pointableArea("blueprint.customize", label: "Customize blueprint element")
    }

    private var missingView: some View {
        HStack {
            Text("Element no longer exists").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Close", action: onClose).controlSize(.small)
        }
    }

    @ViewBuilder
    private func containerEditor(_ c: BlueprintContainer) -> some View {
        let tint = Color(hex: c.color)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Circle().fill(tint).frame(width: 9, height: 9)
                Text(c.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plain)
            }
            Text("Foundation Group · \(c.collapsed ? "C4 Overview" : "C4 Detailed")")
                .font(.caption2).foregroundStyle(.secondary)

            // Shape selector
            VStack(alignment: .leading, spacing: 4) {
                Text("Foundation Shape").font(.caption2).foregroundStyle(.secondary)
                Picker("", selection: Binding(
                    get: { c.shape },
                    set: { model.updateBlueprintContainerStyle(c.id, shape: $0) }
                )) {
                    ForEach(PlateShape.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
            }

            // Size scale slider
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Size").font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.2f×", c.scale)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
                Slider(value: Binding(
                    get: { Double(c.scale) },
                    set: { model.updateBlueprintContainerStyle(c.id, scale: Float($0)) }
                ), in: 0.65...1.8, step: 0.05)
                .controlSize(.small)
            }

            // Elevation slider
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Tier Height").font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(c.elevation.rounded()))").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
                Slider(value: Binding(
                    get: { Double(c.elevation) },
                    set: { model.updateBlueprintContainerStyle(c.id, elevation: Float($0)) }
                ), in: 0...30, step: 1)
                .controlSize(.small)
            }

            // Color swatches + ColorPicker
            colorSection(currentHex: c.color, resetTitle: nil, onPick: { hex in
                model.updateBlueprintContainerStyle(c.id, color: hex)
            }, onReset: nil)

            Divider()

            HStack {
                Button("Apply Shape to All") {
                    model.updateBlueprintContainerStyle(c.id, shape: c.shape, applyShapeToAll: true)
                }.controlSize(.small)
                Spacer()
                Button("Reset") {
                    model.updateBlueprintContainerStyle(c.id, shape: .rect, scale: 1.0)
                }.controlSize(.small)
            }

            Divider()

            // The foundation as a group: take it away and keep its pieces, or delete it with them. Undo brings either back.
            let onIt = model.blueprintPartCount(onContainer: c.id)
            HStack {
                Button("Remove (Keep Pieces)") { model.removeBlueprintContainer(c.id) }
                    .controlSize(.small)
                    .help("Take the foundation away; its pieces stay on the board")
                    .pointable("blueprint.foundation.remove")
                Spacer()
                if onIt > 0 {
                    Button(role: .destructive) { model.removeBlueprintContainer(c.id, withParts: true) } label: {
                        Text("Delete with \(onIt) Piece\(onIt == 1 ? "" : "s")")
                    }
                    .controlSize(.small)
                    .help("Delete the foundation and every piece on it, with their wires. Edit ▸ Undo brings them back.")
                    .pointable("blueprint.foundation.deleteWithParts")
                }
            }
        }
    }

    @ViewBuilder
    private func nodeEditor(_ n: BlueprintNode) -> some View {
        let role = model.shapeCatalog[n.shapeID]
        let effColor = n.customColor ?? role?.color ?? "#94A3B8"
        let effScale = n.customScale ?? 1.0
        let tint = Color(hex: effColor)

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(role?.glyph2D ?? "◆").font(.system(size: 13)).foregroundStyle(tint)
                Text(n.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plain)
            }
            Text("Architecture Piece · \(role?.displayName ?? n.shapeID)")
                .font(.caption2).foregroundStyle(.secondary)

            // 3D Shape picker
            HStack {
                Text("Shape").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: Binding<ShapeClass?>(
                    get: { n.customShape },
                    set: { model.updateBlueprintNodeStyle(n.id, customShape: .some($0)) }
                )) {
                    Text("Default (\(role?.shapeClass?.label ?? "Prism"))").tag(ShapeClass?.none)
                    ForEach(ShapeClass.allCases, id: \.self) { Text($0.label).tag(ShapeClass?.some($0)) }
                }
                .pickerStyle(.menu).labelsHidden().controlSize(.small)
            }

            // Architectural role switcher
            HStack {
                Text("Role").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: Binding<String>(
                    get: { n.shapeID },
                    set: { model.updateBlueprintNodeStyle(n.id, shapeID: $0) }
                )) {
                    ForEach(model.shapeCatalog.ordered, id: \.id) { r in
                        Text("\(r.glyph2D) \(r.displayName)").tag(r.id)
                    }
                }
                .pickerStyle(.menu).labelsHidden().controlSize(.small)
            }

            // Foundation Group attachment / transfer picker
            HStack {
                Text("Foundation").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: Binding<String?>(
                    get: { n.container },
                    set: { model.assignBlueprintNode(n.id, toContainer: $0) }
                )) {
                    Text("None (Free)").tag(String?.none)
                    ForEach((model.blueprint?.containers ?? []).sorted(by: { ($0.order, $0.id) < ($1.order, $1.id) }), id: \.id) { c in
                        Text(c.name).tag(String?.some(c.id))
                    }
                }
                .pickerStyle(.menu).labelsHidden().controlSize(.small)
            }

            // Size scale slider
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Size").font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.2f×", effScale)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
                Slider(value: Binding(
                    get: { Double(effScale) },
                    set: { model.updateBlueprintNodeStyle(n.id, customScale: .some(Float($0))) }
                ), in: 0.6...2.2, step: 0.05)
                .controlSize(.small)
            }

            // Color swatches + ColorPicker
            colorSection(currentHex: effColor,
                         resetTitle: n.customColor != nil ? "Role Default" : nil,
                         onPick: { hex in model.updateBlueprintNodeStyle(n.id, customColor: .some(hex)) },
                         onReset: { model.updateBlueprintNodeStyle(n.id, customColor: .some(nil)) })

            Divider()

            HStack {
                Button("Apply to All \(role?.displayName ?? n.shapeID)") {
                    model.updateBlueprintNodeStyle(n.id,
                                                   customShape: .some(n.customShape),
                                                   customColor: .some(n.customColor),
                                                   customScale: .some(n.customScale),
                                                   applyToRole: true)
                }.controlSize(.small)
                Spacer()
                Button("Reset") {
                    model.updateBlueprintNodeStyle(n.id, customShape: .some(nil), customColor: .some(nil), customScale: .some(nil))
                }.controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private func colorSection(currentHex: String, resetTitle: String?,
                              onPick: @escaping (String) -> Void, onReset: (() -> Void)?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Color").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                if let resetTitle, let onReset {
                    Button(resetTitle, action: onReset).font(.caption2).buttonStyle(.plain).foregroundStyle(.cyan)
                }
                ColorPicker("", selection: Binding(
                    get: { Color(hex: currentHex) },
                    set: { onPick(SlabsPanel.hexString($0)) }
                ), supportsOpacity: false)
                .labelsHidden()
            }
            HStack(spacing: 6) {
                ForEach(BlueprintColorSwatch.all) { sw in
                    let active = currentHex.caseInsensitiveCompare(sw.hex) == .orderedSame
                    Button { onPick(sw.hex) } label: {
                        Circle().fill(Color(hex: sw.hex))
                            .frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(active ? Color.white : Color.white.opacity(0.22),
                                                           lineWidth: active ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                    .help(sw.name)
                }
            }
        }
    }
}
