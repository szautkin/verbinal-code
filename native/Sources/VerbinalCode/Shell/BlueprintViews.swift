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
/// part; then the layer toggle and Compile with the lint's verdict on it.
struct ShapeDock: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let diags = model.blueprintDiagnostics
        let errors = diags.filter { $0.severity == .error }.count
        HStack(spacing: 4) {
            ForEach(model.shapeCatalog.ordered, id: \.id) { role in
                Button { model.addBlueprintPart(role.id) } label: {
                    VStack(spacing: 1) {
                        Text(role.glyph2D).font(.system(size: 17)).foregroundStyle(Color(hex: role.color))
                        Text(role.displayName).font(.system(size: 9.5, weight: .medium))
                    }
                    .frame(minWidth: 50).padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Add a part: \(role.displayName) — \(role.summary)")
                .accessibilityLabel("Add a \(role.displayName) part")
                .pointable("blueprint.dock.\(role.id)")
            }
            Divider().frame(height: 28).padding(.horizontal, 4)
            Picker("", selection: $model.blueprintLayer) {
                Text("Blueprint").tag(BlueprintLayer.blueprint)
                Text("Both").tag(BlueprintLayer.both)
                Text("Code").tag(BlueprintLayer.code)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 190)
            .help("Show the planned parts, the code, or both together")
            .pointable("blueprint.dock.layer")
            Divider().frame(height: 28).padding(.horizontal, 4)
            Button {
                let r = model.blueprintActions.compileBlueprint([:])
                model.flashInfo(ToolOutcome.isFailure(r) ? String(r.dropFirst(ToolOutcome.failureMark.count)) : r.components(separatedBy: "\n").first ?? r)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: errors > 0 ? "xmark.octagon" : (diags.isEmpty ? "checkmark.seal" : "sparkles"))
                        .foregroundStyle(errors > 0 ? Color.red : (diags.isEmpty ? Color.green : Color(red: 0.95, green: 0.78, blue: 0.40)))
                    Text("Compile")
                    if !diags.isEmpty { Text("\(diags.count)").font(.system(size: 10, weight: .bold)).monospacedDigit().foregroundStyle(.secondary) }
                }
                .foregroundStyle(errors > 0 ? Color.red : (diags.isEmpty ? Color.green : Color.white.opacity(0.9)))
            }
            .buttonStyle(.plain)
            .help(errors > 0 ? "Fix the errors first — the Blueprint pill lists them"
                  : diags.isEmpty ? "Write the specs (spec/), the rules and the walk-throughs" : "Compile — \(diags.count) gap(s) the specs will carry")
            .pointable("blueprint.dock.compile")
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.14)))
        .pointableArea("blueprint.dock", label: "The blueprint dock")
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
        if let g = model.blueprint {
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
            Text(g?.project.name.isEmpty == false ? g!.project.name : "Blueprint").font(.headline)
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
        }
        .padding(14).frame(width: 360)
    }

    private func open(_ nodeID: String?) {
        guard let nodeID else { return }
        close()
        model.blueprintPinRequest = BlueprintProjection.slabID(nodeID)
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

/// An empty blueprint never leaves a blank board with no clue (spec 01 §1.1): what to do first, and an example.
struct BlueprintStarterCue: View {
    @ObservedObject var model: AppModel
    var body: some View {
        if let g = model.blueprint, g.nodes.isEmpty {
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
            }
            .padding(20)
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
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
