// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import SwiftUI

/// Everything that speaks from the top of the board, in ONE column — so nothing up there can cover anything else.
/// (QA-10: four overlays each picked their own top offset — pills at 40, the info banner at 56, the scale notices at
/// 56/96, the agent banner at 8 — and the info banner sat on the "N selected" pill.)
///
/// Order: the person's own state first — what is selected, which tool is on, what is being dragged — at a place that
/// never moves (Norman: visibility of system status, and no mode the person can't see). The transient messages stack
/// below it: an assistant at work, an assistant's note, then the standing notices about the repository's scale.
struct BoardTopHUD: View {
    @ObservedObject var model: AppModel

    static let topInset: CGFloat = 8
    static let spacing: CGFloat = 6

    var body: some View {
        VStack(spacing: Self.spacing) {
            BoardStatusPills(model: model)
            WorldStreamingPill(model: model)   // Game-world spatial streaming indicator & toggle
            HiddenIslandsPill(model: model)   // C5: a board with things missing says so, and one click shows them
            AgentActivitySnackbar()
            if let info = model.mcpInfo {
                InfoBanner(text: info) { model.mcpInfo = nil }
                    .transition(.opacity)
            }
            if RepoScaleNotices.isShowing(model) {
                RepoScaleNotices(model: model)
                    .transition(.opacity)
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.statusColumnFrame = $0.height > 1 ? $0 : nil }
        .padding(.top, Self.topInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.easeInOut(duration: 0.15), value: model.mcpInfo)
    }
}

/// The person's state on the board: a live file drag, the selection count, the active tool. Cyan = the selection,
/// amber = the active tool, green = a drop in progress — so no two read alike. App state, not a screen point, so it
/// survives orbit and zoom. Read-only: it never takes a click meant for the board.
struct BoardStatusPills: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: BoardTopHUD.spacing) {
            if model.fileDragActive {   // how many are riding the cursor + where to drop them
                let n = model.selectionFileIDs().count
                Self.pill("Moving \(n) file\(n == 1 ? "" : "s") — drop on an island", icon: "hand.draw.fill",
                          tint: Color(red: 0.3, green: 1.0, blue: 0.5))   // green = the live drop (matches the command flash)
                    .allowsHitTesting(false)
            }
            SelectionPill(model: model)   // E1: opens the list of what is selected
            BlueprintPill(model: model)   // Blueprint Mode: its parts and gaps — opens them
            if let mode = Self.activeMode(model) {
                Self.pill(mode.text, icon: mode.icon, tint: Color(red: 1.0, green: 0.72, blue: 0.2))
                    .allowsHitTesting(false)
            }
            GitGlowLegendPill(model: model)   // what the git glow is showing, counted — opens its files (E2)
        }
        .animation(.easeInOut(duration: 0.15), value: model.selection.count)
        .animation(.easeInOut(duration: 0.15), value: model.fileDragActive)
    }

    /// Each mode's pill wears its toolbar button's icon, so the board says which button is on (one icon per tool).
    static func activeMode(_ model: AppModel) -> (text: String, icon: String)? {
        if model.moveFilesMode { return ("MOVE FILES — drag the selected files onto a slab", "rectangle.2.swap") }
        if model.moveMode {   // C6: the keys say themselves; while a hand moves islands, where they are
            if let live = model.liveDragReadout { return ("MOVE — \(live)", "arrow.up.and.down.and.arrow.left.and.right") }
            let n = model.islandsInHand.count
            return ("MOVE — drag · ⇧ raises · ⌥ tumbles · ⌘ no snap · arrows nudge" + (n > 1 ? " · \(n) islands" : ""),
                    "arrow.up.and.down.and.arrow.left.and.right")
        }
        if model.rotateMode { return ("ROTATE — drag to spin · ⇧ rolls", "rotate.right") }
        if model.resizeMode { return ("RESIZE — drag the slab edge", "arrow.up.left.and.arrow.down.right") }
        return nil
    }

    static func pill(_ text: String, icon: String, tint: Color, opens: Bool = false) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon); Text(text)
            if opens { Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.8) }   // it opens
        }
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(tint)
            .padding(.horizontal, 11).padding(.vertical, 5)
            .background(.black.opacity(0.55), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.5)))
    }
}

/// An assistant's note on the board (`show_info`), closable.
struct InfoBanner: View {
    let text: String
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill").foregroundStyle(.blue)
            Text(text).font(.system(size: 11, design: .monospaced)).lineLimit(3)
            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close note")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.black.opacity(0.6), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.1)))
    }
}

/// "3 islands hidden · Slabs only" — while islands are off the board (C5). A board with things missing must say so
/// (NN/g #1), and the way back is one click on the message itself (#3: user control and freedom).
struct HiddenIslandsPill: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let n = model.userHiddenIslands.count
        if n > 0 {
            Button { model.showAllIslands() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "eye.slash")
                    Text(Self.text(count: n, slabsOnly: model.overlay.slabsOnly, files: model.userHiddenFileCount,
                                   shown: model.overlay.slabsOnly ? model.shownSlabCounts : nil))
                    Text("Show all").foregroundStyle(.secondary)
                }
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(Color(red: 0.75, green: 0.8, blue: 1.0))
                .padding(.horizontal, 11).padding(.vertical, 5)
                .background(.black.opacity(0.55), in: Capsule())
                .overlay(Capsule().strokeBorder(Color(red: 0.75, green: 0.8, blue: 1.0).opacity(0.5)))
            }
            .buttonStyle(.plain)
            .help("Put every island back on the board")
            .pointable("board.hiddenIslands")
            .transition(.opacity)
        }
    }

    /// E3: with "Slabs only", what is SHOWN as well as what is hidden — "Slabs only · 12 slabs (310 files) · 11 hidden
    /// (333 files)" — the visible scope, not only what is missing (NN/g #1).
    static func text(count: Int, slabsOnly: Bool, files: Int, shown: (slabs: Int, files: Int)? = nil) -> String {
        func plural(_ n: Int, _ w: String) -> String { "\(n) \(w)\(n == 1 ? "" : "s")" }
        guard slabsOnly else { return "\(plural(count, "island")) hidden (\(plural(files, "file")))" }
        guard let shown else { return "Slabs only · \(plural(count, "island")) hidden (\(plural(files, "file")))" }
        return "Slabs only · \(plural(shown.slabs, "slab")) (\(plural(shown.files, "file"))) · \(count) hidden (\(plural(files, "file")))"
    }
}

/// Game-world spatial streaming status pill: shows how many nearby districts are actively streamed vs total in the
/// World Atlas, with a one-click toggle between `Nearby` streaming and `Show all`.
struct WorldStreamingPill: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let accent = Color(red: 0.34, green: 0.92, blue: 0.82)
        if let stream = model.streamingSelection {
            Button { model.worldStreamingEnabled = false } label: {
                HStack(spacing: 6) {
                    Image(systemName: "scope")
                    Text(stream.macroOverviewOnly
                         ? "Horizon overview · \(stream.horizonIslands.count) / \(stream.totalIslands) districts"
                         : "Nearby · \(stream.activeIslands.count) active · \(stream.horizonIslands.count) horizon / \(stream.totalIslands)")
                    Text("Show all").foregroundStyle(.secondary)
                }
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(accent)
                .padding(.horizontal, 11).padding(.vertical, 5)
                .background(.black.opacity(0.55), in: Capsule())
                .overlay(Capsule().strokeBorder(accent.opacity(0.45)))
            }
            .buttonStyle(.plain)
            .help("Game-world streaming renders only nearby slabs for 60–120 FPS — pan or click the Minimap to travel, or click to render all districts")
            .transition(.opacity)
        } else if !model.worldStreamingEnabled, !model.isPureBlueprintMode, model.basesMode,
                  (model.repo?.files.count ?? 0) > AppModel.clusterAboveFiles,
                  model.worldAtlasForBuild.totalIslands > StreamingConfig.default.activateAboveIslands {
            let total = model.worldAtlasForBuild.totalIslands
            Button { model.worldStreamingEnabled = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "globe")
                    Text("All \(total) districts rendered")
                    Text("Stream nearby").foregroundStyle(accent)
                }
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 11).padding(.vertical, 5)
                .background(.black.opacity(0.55), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.22)))
            }
            .buttonStyle(.plain)
            .help("Re-enable game-world proximity streaming (renders only the closest slabs around the camera)")
            .transition(.opacity)
        }
    }
}
