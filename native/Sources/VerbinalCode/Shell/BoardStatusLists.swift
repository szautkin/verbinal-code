// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import SwiftUI
import AppKit

/// The status pills answer when asked (E1, E2 — spec C): "3 selected" and the git pill open the list behind their
/// count. A chevron on the pill says it opens (Norman: a signifier); each row frames its node and opens its code.

// MARK: - E1 · "N selected"

struct SelectionPill: View {
    @ObservedObject var model: AppModel
    @State private var open = false

    var body: some View {
        if !model.selection.isEmpty {
            Button { open.toggle() } label: {
                BoardStatusPills.pill("\(model.selection.count) selected", icon: "square.dashed",
                                      tint: Color(red: 0.25, green: 1.0, blue: 0.85), opens: true)
            }
            .buttonStyle(.plain)
            .help("What is selected — click for the list")
            .accessibilityLabel("\(model.selection.count) selected — show the list")
            .popover(isPresented: $open, arrowEdge: .bottom) { SelectionList(model: model, close: { open = false }) }
            .pointable("board.selection", opens: "Selection")    // QA4-02: open_ui / close_ui "Selection", as the click
            .uiPresented("Selection", .popover, isPresented: $open)
        }
    }
}

/// The selection, file by file and function by function: click one to frame it and open its code; Clear empties it.
struct SelectionList: View {
    @ObservedObject var model: AppModel
    var close: () -> Void = {}
    static let maxRows = 200

    struct Row: Identifiable, Equatable {
        let id: String        // the canonical node id
        let name: String
        let place: String     // its folder (a file) or its file (a function)
        let path: String
        let line: Int?
        let isFunction: Bool
    }

    /// The selection as rows, files and functions by path — what the list shows and its tests read.
    static func rows(_ model: AppModel) -> [Row] {
        var out: [Row] = []
        for id in model.selection {
            if let p = NodeID.filePath(id) {
                out.append(Row(id: id, name: (p as NSString).lastPathComponent, place: (p as NSString).deletingLastPathComponent,
                               path: p, line: nil, isFunction: false))
            } else if let f = NodeID.functionID(id),
                      let fn = model.functionsByFile.values.lazy.flatMap({ $0 }).first(where: { $0.id == f }) {
                out.append(Row(id: id, name: fn.name + "()", place: (fn.filePath as NSString).lastPathComponent,
                               path: fn.filePath, line: fn.startLine, isFunction: true))
            }
        }
        return out.sorted { ($0.path, $0.line ?? 0, $0.name) < ($1.path, $1.line ?? 0, $1.name) }
    }

    var body: some View {
        let rows = Self.rows(model)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("\(model.selection.count) selected").font(.headline)
                Spacer()
                Button("Clear") { model.clearSelection(); close() }
                    .keyboardShortcut(.delete, modifiers: [])
                    .help("Select nothing")
            }
            .padding(10)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows.prefix(Self.maxRows)) { r in
                        Button { go(r) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: r.isFunction ? "function" : "doc.text").foregroundStyle(.secondary).frame(width: 14)
                                Text(r.name).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(r.place).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Frame \(r.path) and open it in the Code tab")
                    }
                    if rows.count > Self.maxRows {
                        Text("+\(rows.count - Self.maxRows) more").foregroundStyle(.secondary).padding(10)
                    }
                }
            }
            .frame(maxHeight: 320)
        }
        .frame(width: 340)
        .font(.callout)
    }

    private func go(_ r: Row) {
        let a = AppActions(model: model)
        _ = a.cameraFrame(r.id)
        _ = a.openFile(r.path, line: r.line)
    }
}

// MARK: - E2 · the git pill's files

/// The working tree's changes, by state, in the glow's own colours: click a file to fly to it and open it.
struct GitChangesList: View {
    @ObservedObject var model: AppModel
    static let order: [GitChange] = [.unstaged, .partial, .staged, .untracked, .skipped]

    /// Files by state, each sorted — what the list shows and its tests read.
    static func groups(_ w: GitWorkingState) -> [(change: GitChange, files: [String])] {
        order.compactMap { c in
            let files = w.files.filter { $0.value == c }.map(\.key).sorted()
            return files.isEmpty ? nil : (c, files)
        }
    }

    var body: some View {
        let groups = Self.groups(model.gitWorking)
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(groups, id: \.change) { g in
                        HStack(spacing: 6) {
                            Circle().fill(model.gitGlow.swatch(g.change)).frame(width: 8, height: 8)
                            Text("\(g.change.title) · \(g.files.count)").font(.headline)
                        }
                        .padding(.horizontal, 10).padding(.top, 8)
                        ForEach(g.files.prefix(SelectionList.maxRows), id: \.self) { p in
                            Button { go(p) } label: {
                                HStack(spacing: 6) {
                                    Text((p as NSString).lastPathComponent).lineLimit(1)
                                    Spacer(minLength: 8)
                                    Text((p as NSString).deletingLastPathComponent).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                                }
                                .padding(.horizontal, 10).padding(.vertical, 3)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Fly to \(p) and open it")
                        }
                    }
                }
                .padding(.bottom, 6)
            }
            .frame(maxHeight: 360)
            Divider()
            Button("Git glow settings…") { SettingsWindowController.shared.show(.general) }
                .buttonStyle(.borderless).padding(10)
        }
        .frame(width: 340)
        .font(.callout)
    }

    private func go(_ path: String) {
        let a = AppActions(model: model)
        _ = a.cameraFrame(NodeID.file(path))
        _ = a.openFile(path)
    }
}

// MARK: - E4 · the board's key

/// The board's key (spec D): only what is on now — heights, link colours, a walk-through's marks, collision rings.
/// Folds to a "Key" chip on user toggle OR automatically on compact viewports so it never clips off the right edge.
struct BoardKeyView: View {
    @ObservedObject var model: AppModel
    var compact: Bool = false
    var maxCardWidth: CGFloat = 340
    @State private var compactPopoverOpen = false

    var body: some View {
        let entries = model.boardKeyEntries()
        if !entries.isEmpty {
            Group {
                if compact {
                    Button { compactPopoverOpen.toggle() } label: {
                        Label("Key", systemImage: "list.bullet.rectangle")
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(.black.opacity(0.60), in: Capsule())
                            .overlay(Capsule().strokeBorder(compactPopoverOpen ? Color.cyan.opacity(0.55) : Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                    .help("What the board's colours and marks mean now")
                    .popover(isPresented: $compactPopoverOpen, arrowEdge: .bottom) {
                        keyLines(entries, showFold: false)
                            .padding(12)
                            .frame(maxWidth: 340)
                    }
                } else if model.boardKeyOpen {
                    keyLines(entries, showFold: true)
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .frame(maxWidth: maxCardWidth, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.12)))
                } else {
                    Button { model.boardKeyOpen = true } label: {
                        Label("Key", systemImage: "list.bullet.rectangle").padding(.horizontal, 10).padding(.vertical, 5)
                            .background(.black.opacity(0.58), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .help("What the board's colours and marks mean now")
                }
            }
            .font(.system(size: 11, design: .rounded))
            .foregroundStyle(.white.opacity(0.92))
            .background(Color.clear)
            .pointableArea("board.key", label: "Key")
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.boardKeyFrame = $0 }
            .onDisappear { model.boardKeyFrame = nil }
        }
    }

    @ViewBuilder
    private func keyLines(_ entries: [BoardKeyEntry], showFold: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("KEY").font(.system(size: 10, weight: .bold, design: .rounded)).foregroundStyle(.secondary)
                Spacer(minLength: 12)
                if showFold {
                    Button { model.boardKeyOpen = false } label: { Image(systemName: "chevron.up") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("Fold the key").accessibilityLabel("Fold the key")
                }
            }
            ForEach(entries) { e in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Self.mark(e).frame(width: 18, height: 12)
                    Text(e.label).fontWeight(.semibold).fixedSize(horizontal: true, vertical: false)
                    Text(e.means).foregroundStyle(.white.opacity(0.7)).lineLimit(2).truncationMode(.tail)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel([e.label, e.tierWords, e.means].compactMap { $0 }.joined(separator: ", "))
            }
        }
    }

    @ViewBuilder static func mark(_ e: BoardKeyEntry) -> some View {
        let c = e.color.swiftColor
        switch e.mark {
        case .dot: Circle().fill(c).frame(width: 8, height: 8)
        case .line: Capsule().fill(c).frame(width: 16, height: 3)
        case .ring: Circle().strokeBorder(c, lineWidth: 2).frame(width: 10, height: 10)
        case .faded: RoundedRectangle(cornerRadius: 2).fill(c.opacity(0.5)).frame(width: 10, height: 8)
        case .tier(let level, let n):
            // A little stack, one bar per height in use (at most 5), its own lit: the top tier lights the top bar.
            let bars = min(max(n, 2), 5), lit = n > 1 ? Int((Double(level) * Double(bars - 1) / Double(n - 1)).rounded()) : 0
            VStack(spacing: 1.5) {
                ForEach(0..<bars, id: \.self) { b in
                    RoundedRectangle(cornerRadius: 1).fill(b == lit ? c : c.opacity(0.22)).frame(width: 12, height: 2)
                }
            }
        }
    }
}

// MARK: - Shared Board Floating Toolbar Chrome + Bottom-Right Viewport Controls

/// Shared dark-glass floating toolbar surface reused across bottom-center (`ShapeDock`) and bottom-right
/// (`BoardViewportToolbar`) chrome so every floating board bar speaks one cohesive visual language (DRY).
struct BoardFloatingToolbar<Content: View>: View {
    var horizontalPadding: CGFloat = 9
    var verticalPadding: CGFloat = 6
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.15)))
            .shadow(color: .black.opacity(0.28), radius: 8, y: 2)
    }
}

/// Tactile square icon button inside `BoardViewportToolbar` with clear Norman hover/active signifiers.
private struct ViewportStripButton<LabelContent: View>: View {
    var height: CGFloat = CenterFitButton.size
    var active: Bool = false
    var action: () -> Void
    @ViewBuilder var label: () -> LabelContent
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            label()
                .frame(width: CenterFitButton.size, height: height)
                .background(
                    active ? Color.cyan.opacity(0.20) : (hovered ? Color.white.opacity(0.12) : Color.clear),
                    in: RoundedRectangle(cornerRadius: 8)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(active ? Color.cyan.opacity(0.45) : Color.clear, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// Bottom-right grouped viewport control panel — reuses `BoardFloatingToolbar` to stack the Projection Globe
/// (Top 2D · 3D Ortho · 3D Perspective · Front Elevation + lens toggle), quick Zoom `+`/`−`, and Center & Fit
/// in one clean vertical pill opposite the minimap.
struct BoardViewportToolbar: View {
    @ObservedObject var model: AppModel
    @State private var projectionPopoverOpen = false

    static let width: CGFloat = CenterFitButton.size + 8
    /// Horizontal width reserved at the bottom-right for this grouped panel (panel width + gap).
    static let reserve: CGFloat = width + 12

    var body: some View {
        BoardFloatingToolbar(horizontalPadding: 4, verticalPadding: 4) {
            VStack(spacing: 3) {
                // 1. Projection Globe — switches between Top (2D), 3D Ortho, 3D Perspective, Front Elevation + Lens
                let preset = model.cameraProjection
                let nonDefault = preset != .perspective
                ViewportStripButton(height: 36, active: projectionPopoverOpen || nonDefault) {
                    projectionPopoverOpen.toggle()
                } label: {
                    VStack(spacing: 1) {
                        Image(systemName: "globe")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(projectionPopoverOpen || nonDefault ? Color.cyan : .white.opacity(0.9))
                        Text(preset.shortBadge)
                            .font(.system(size: 7.5, weight: .bold, design: .rounded))
                            .tracking(0.3)
                            .foregroundStyle(projectionPopoverOpen || nonDefault ? Color.cyan.opacity(0.95) : .white.opacity(0.62))
                            .lineLimit(1)
                    }
                }
                .help("Camera Projection: \(preset.displayName) — click for Top (2D), 3D Ortho, 3D Perspective, Front")
                .accessibilityLabel("Camera Projection, \(preset.displayName)")
                .pointable("board.projection", opens: "Projection")
                .uiPresented("Projection", .popover, isPresented: $projectionPopoverOpen)
                .popover(isPresented: $projectionPopoverOpen, arrowEdge: .leading) {
                    ProjectionMenuPopover(model: model, isPresented: $projectionPopoverOpen)
                }

                Rectangle().fill(Color.white.opacity(0.12)).frame(width: 24, height: 1)

                // 2. Render detail — a cathedral (every file, full light) over a house (folders as shapes, lighter light).
                // Both choices stay visible and the current one is lit (recognition, not recall; NN/g #6), and each says
                // in its tooltip what it costs and gives.
                RenderDetailButtons(model: model)

                // 3. The little developers: walk the code (or, on the Blueprint layer, point at the plan) — on / off.
                DevnionToggle(model: model)

                Rectangle().fill(Color.white.opacity(0.12)).frame(width: 24, height: 1)

                // 4. Quick Zoom In / Zoom Out — crisp dolly companion for trackpads & mice
                VStack(spacing: 1) {
                    ViewportStripButton(height: 26) { model.zoomCamera(stepIn: true) } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.88))
                    }
                    .help("Zoom in (+)")
                    .accessibilityLabel("Zoom In")
                    .pointable("board.zoomIn")

                    ViewportStripButton(height: 26) { model.zoomCamera(stepIn: false) } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.88))
                    }
                    .help("Zoom out (−)")
                    .accessibilityLabel("Zoom Out")
                    .pointable("board.zoomOut")
                }

                Rectangle().fill(Color.white.opacity(0.12)).frame(width: 24, height: 1)

                // 5. Center & Fit (QA4-05) — emergency exit framing everything from the active projection angle
                ViewportStripButton(height: CenterFitButton.size) { model.fitWhatIsShown() } label: {
                    Image(systemName: "arrow.up.left.and.down.right.and.arrow.up.right.and.down.left")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                }
                .help("Center & Fit — F, ⌘0")
                .accessibilityLabel("Center & Fit")
                .pointable("board.fit")
            }
        }
        .pointableArea("board.viewportControls", label: "Viewport controls")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.fitButtonFrame = $0 }
        .onDisappear { model.fitButtonFrame = nil }
    }
}

/// The render-detail pair in the bottom-right panel: Detailed (a cathedral) above Optimized (a house). The lit one is in
/// force; clicking the other switches the board. On a huge repository the tooltip says what the switch does to it.
private struct RenderDetailButtons: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 1) {
            ForEach(RenderDetail.allCases) { d in
                let on = model.renderDetail == d
                ViewportStripButton(height: 26, active: on) { model.setRenderDetail(d) } label: {
                    RenderDetailIcon(detail: d)
                        .foregroundStyle(on ? Color.cyan : Color.white.opacity(0.72))
                        .frame(width: 15, height: 15)
                }
                .help("\(d.title) — \(d.summary)\(on ? " (on)" : "")")
                .accessibilityLabel("\(d.title) render")
                .accessibilityValue(on ? "selected" : "")
                .accessibilityAddTraits(on ? .isSelected : [])
                .pointable("board.render.\(d.rawValue)")
            }
        }
    }
}

/// The devnion toggle: one of our little developers, lit while they walk the board. On the Blueprint layer the figure is
/// the architect with the pointer stick — the devnions that layer gets.
private struct DevnionToggle: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let on = model.showPeople
        let presenter = model.blueprintLayer == .blueprint && model.blueprint != nil
        let who = presenter ? "Architects point at the plan" : "Little developers walk the code"
        ViewportStripButton(height: 28, active: on) { model.setShowPeople(!on) } label: {
            DevnionIcon(presenter: presenter)
                .foregroundStyle(on ? Color.cyan : Color.white.opacity(0.55))
                .frame(width: 15, height: 15)
        }
        .help(on ? "\(who) — on (click to send them home)" : "\(who) — off (click to let them in)")
        .accessibilityLabel(presenter ? "Architects" : "Little developers")
        .accessibilityValue(on ? "on" : "off")
        .accessibilityAddTraits(on ? .isSelected : [])
        .pointable("board.people")
    }
}

/// Our little developer, drawn (SF Symbols has no minifig): the boxy head with its glasses, the hoodie, two stubby legs
/// and an open laptop held at the chest — or, for the Blueprint layer, the architect: a cap, and an arm raised with a stick.
struct DevnionIcon: View {
    let presenter: Bool
    var body: some View { DevnionShape(presenter: presenter).fill() }
}

/// One path: the figure's pieces united, the details (glasses, the laptop's screen edge) cut out of it.
struct DevnionShape: Shape {
    let presenter: Bool

    func path(in rect: CGRect) -> Path {
        func r(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) -> CGRect {
            CGRect(x: rect.minX + x0 * rect.width, y: rect.minY + y0 * rect.height,
                   width: (x1 - x0) * rect.width, height: (y1 - y0) * rect.height)
        }
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height) }
        let k = min(rect.width, rect.height)
        func rounded(_ c: CGRect, _ rad: CGFloat) -> Path { Path(roundedRect: c, cornerRadius: rad * k) }
        let top: CGFloat = presenter ? 0.10 : 0.04
        var body = rounded(r(0.30, top, 0.70, top + 0.34), 0.07)                       // head
            .union(rounded(r(0.22, 0.44, 0.78, 0.80), 0.06))                            // hoodie
            .union(Path(r(0.28, 0.80, 0.46, 1.0))).union(Path(r(0.54, 0.80, 0.72, 1.0)))   // legs
        var cut = Path(r(0.34, top + 0.13, 0.66, top + 0.19))                            // the glasses band
        if presenter {
            body = body.union(rounded(r(0.28, 0.02, 0.72, 0.13), 0.05)).union(Path(r(0.20, 0.10, 0.82, 0.14)))   // cap + brim
            var arm = Path(); arm.move(to: pt(0.70, 0.48)); arm.addLine(to: pt(0.89, 0.31))
            var stick = Path(); stick.move(to: pt(0.87, 0.33)); stick.addLine(to: pt(0.99, 0.01))
            body = body.union(arm.strokedPath(StrokeStyle(lineWidth: 0.11 * k, lineCap: .round)))
                       .union(stick.strokedPath(StrokeStyle(lineWidth: 0.065 * k, lineCap: .round)))
        } else {
            // The open laptop: its screen inset into the hoodie (a cut edge around it) over a keyboard wider than the dev.
            body = body.union(rounded(r(0.12, 0.70, 0.88, 0.77), 0.025))
            cut = cut.union(Path(r(0.27, 0.49, 0.73, 0.70)).subtracting(Path(r(0.31, 0.53, 0.69, 0.66))))
            cut = cut.union(Path(r(0.12, 0.665, 0.88, 0.70)))   // the hinge gap between screen and keyboard
        }
        return body.subtracting(cut)
    }
}

/// The two render-detail icons: a drawn cathedral (SF Symbols has none) and the SF house.
struct RenderDetailIcon: View {
    let detail: RenderDetail
    var body: some View {
        switch detail {
        case .detailed: CathedralShape().fill(style: FillStyle(eoFill: true))
        case .optimized: Image(systemName: "house.fill").font(.system(size: 12.5, weight: .semibold))
        }
    }
}

/// A Gothic cathedral facade on a unit grid: two spired towers flanking a gabled nave, with the door, the rose window and
/// the tower lancets cut out (even-odd fill) — the "every detail" counterpart of the plain house.
struct CathedralShape: Shape {
    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height) }
        var path = Path()
        // Silhouette: left tower + spire, nave gable, right tower + spire.
        path.move(to: p(0.04, 1.0))
        path.addLine(to: p(0.04, 0.40))
        path.addLine(to: p(0.17, 0.0))
        path.addLine(to: p(0.30, 0.40))
        path.addLine(to: p(0.30, 0.52))
        path.addLine(to: p(0.50, 0.24))
        path.addLine(to: p(0.70, 0.52))
        path.addLine(to: p(0.70, 0.40))
        path.addLine(to: p(0.83, 0.0))
        path.addLine(to: p(0.96, 0.40))
        path.addLine(to: p(0.96, 1.0))
        path.closeSubpath()
        // Pointed-arch door.
        path.move(to: p(0.41, 1.0))
        path.addLine(to: p(0.41, 0.80))
        path.addQuadCurve(to: p(0.50, 0.66), control: p(0.41, 0.70))
        path.addQuadCurve(to: p(0.59, 0.80), control: p(0.59, 0.70))
        path.addLine(to: p(0.59, 1.0))
        path.closeSubpath()
        // Rose window.
        path.addEllipse(in: CGRect(origin: p(0.43, 0.46), size: CGSize(width: 0.14 * rect.width, height: 0.14 * rect.height)))
        // Tower lancets.
        for x in [CGFloat(0.135), 0.795] {
            path.addRoundedRect(in: CGRect(origin: p(x, 0.52), size: CGSize(width: 0.07 * rect.width, height: 0.22 * rect.height)),
                                cornerSize: CGSize(width: 0.035 * rect.width, height: 0.035 * rect.width))
        }
        return path
    }
}

/// Interactive camera projection picker opened from the bottom-right Globe button.
private struct ProjectionMenuPopover: View {
    @ObservedObject var model: AppModel
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Projection & View", systemImage: "globe")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(model.cameraProjection.isOrthographic ? "Ortho" : "Persp")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.cyan)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.cyan.opacity(0.16), in: Capsule())
            }

            VStack(spacing: 4) {
                ForEach(AppModel.CameraProjectionPreset.allCases) { preset in
                    let selected = model.cameraProjection == preset
                    Button {
                        model.applyCameraProjection(preset)
                        isPresented = false
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: preset.icon)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(selected ? Color.cyan : Color.secondary)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(preset.displayName)
                                    .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                                    .foregroundStyle(.primary)
                                Text(preset.subtitle)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(.cyan)
                            }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(selected ? Color.cyan.opacity(0.14) : Color.primary.opacity(0.04),
                                    in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(selected ? Color.cyan.opacity(0.40) : Color.clear, lineWidth: 1))
                        .contentShape(RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .pointable("board.projection.\(preset.rawValue)")
                }
            }

            Divider()

            HStack(spacing: 8) {
                Text("Lens")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Picker("", selection: Binding<Bool>(
                    get: { model.cameraProjection.isOrthographic },
                    set: { model.setCameraOrthographic($0) }
                )) {
                    Text("Orthographic").tag(true)
                    Text("Perspective").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("Toggle Orthographic vs. Perspective lens at the current orbit angle (P)")
            }
        }
        .padding(12)
        .frame(width: 248)
    }
}

// MARK: - QA4-05 · Center & Fit

/// The board's way back to "I can see everything" (QA4-05) — sizing token shared with `BoardViewportToolbar` and `MinimapView`.
struct CenterFitButton: View {
    @ObservedObject var model: AppModel
    static let size: CGFloat = 34
    /// What bottom-centre chrome leaves free at its right for the bottom-right viewport control strip.
    static let reserve: CGFloat = BoardViewportToolbar.reserve

    var body: some View {
        Button { model.fitWhatIsShown() } label: {
            Image(systemName: "arrow.up.left.and.down.right.and.arrow.up.right.and.down.left")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: Self.size, height: Self.size)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.12)))
                .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .help("Center & Fit — F, ⌘0")
        .accessibilityLabel("Center & Fit")
        .pointable("board.fit")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.fitButtonFrame = $0 }
        .onDisappear { model.fitButtonFrame = nil }
    }
}
