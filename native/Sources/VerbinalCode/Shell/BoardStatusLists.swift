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
/// Folds to a "Key" chip, and the app remembers which (NN/g #3: the person decides what stays on screen).
struct BoardKeyView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let entries = model.boardKeyEntries()
        if !entries.isEmpty {
            Group {
                if model.boardKeyOpen {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("KEY").font(.system(size: 10, weight: .bold, design: .rounded)).foregroundStyle(.secondary)
                            Spacer(minLength: 12)
                            Button { model.boardKeyOpen = false } label: { Image(systemName: "chevron.up") }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                                .help("Fold the key").accessibilityLabel("Fold the key")
                        }
                        ForEach(entries) { e in
                            HStack(spacing: 7) {
                                Self.mark(e).frame(width: 18, height: 12)
                                Text(e.label).fontWeight(.semibold)
                                Text(e.means).foregroundStyle(.white.opacity(0.7))
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel([e.label, e.tierWords, e.means].compactMap { $0 }.joined(separator: ", "))
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .fixedSize()   // as wide as its lines, never the board's width
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
                } else {
                    Button { model.boardKeyOpen = true } label: {
                        Label("Key", systemImage: "list.bullet.rectangle").padding(.horizontal, 10).padding(.vertical, 5)
                            .background(.black.opacity(0.55), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("What the board's colours and marks mean now")
                }
            }
            .font(.system(size: 11, design: .rounded))
            .foregroundStyle(.white.opacity(0.92))
            // One container, so the tag and the frame are the key's, not its first child's (X-2: 21 × 13, its button).
            .fixedSize()
            .background(Color.clear)
            .pointableArea("board.key", label: "Key")
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.boardKeyFrame = $0 }
            .onDisappear { model.boardKeyFrame = nil }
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

// MARK: - QA4-05 · Center & Fit

/// The board's way back to "I can see everything" (QA4-05): bottom right, opposite the minimap. It frames what is shown
/// clear of the board's controls, from the board's home angle — the same as Go ▸ Center & Fit (⌘0) and F with nothing
/// selected (Norman: a signifier for a hidden key; NN/g #3: an emergency exit from any camera).
struct CenterFitButton: View {
    @ObservedObject var model: AppModel
    static let size: CGFloat = 34
    /// What the walk-through bar leaves free at its right for this button.
    static let reserve: CGFloat = size + 12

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
