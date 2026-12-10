import SwiftUI
import AppKit

/// The island card (D2, spec B) — ONE card for every island, a base or a slab alike (they are the same kind of thing,
/// pass-2 C3), explaining it at a glance from its summary (`islandSummary`, D1): what it is and why, how big, what is
/// changing in it, what it breaks, its landmark files and who it talks to.
///
/// Progressive disclosure (Norman, NN/g #8): hovering shows the header, the purpose and the numbers; the pinned card
/// shows everything, and is where the island is renamed, recoloured and captioned. Wrapped in the spacecraft-glass
/// `HoloPanel`; `onJump` focuses another island (a connection row).
/// Equatable on what it shows (the island, pinned or not): its host re-renders it on every camera tick to place it, and
/// that must not re-run this body — the model it observes still updates it on every change of its own.
struct IslandCard: View, Equatable {
    @ObservedObject var model: AppModel
    let key: String
    var pinned = false
    var onJump: (String) -> Void = { _ in }
    var footer: AnyView? = nil                  // the island's place as numbers and its rule breaks (pinned)

    @State private var nameDraft = ""
    @State private var captionDraft = ""
    @State private var explaining = false
    @State private var lowerHeight: CGFloat = 0          // the pinned card's lower part, as laid out
    @State private var upperHeight: CGFloat = 150        // its header, purpose and numbers, as laid out
    @SwiftUI.Environment(\.cardRoomHeight) private var room: CGFloat?   // the height the board can give the card (QA4-04)

    nonisolated static func == (a: IslandCard, b: IslandCard) -> Bool {
        a.key == b.key && a.pinned == b.pinned   // the model is the app's one; it re-renders the card itself
    }

    var body: some View {
        if let s = model.cachedIslandSummary(key) {
            card(s)
                .onAppear { nameDraft = s.name; captionDraft = s.purpose ?? "" }
                .onChange(of: s.name) { _, n in nameDraft = n }
                .onChange(of: s.purpose) { _, p in captionDraft = p ?? "" }
        }
    }

    private func tint(_ s: IslandSummary) -> Color {
        s.kind == "slab" ? s.color.swiftColor : (s.hub ? .holoAmber : .holoCyan)
    }
    private var divider: some View { Rectangle().fill(Color.cardHairline).frame(height: 1) }

    private static let spacing: CGFloat = 7
    static let width: CGFloat = 272
    /// The width inside the panel's padding. Everything is laid out to it: a scrolling part takes its content's ideal
    /// width, not the card's, so the numbers ran past the rim and the scroll view stuck out of the card.
    static let contentWidth: CGFloat = width - 2 * HoloPanel.sidePadding
    /// The host's close button (13-pt glyph, 5-pt padding) at the top-right corner overlapped the kind badge.
    private static let closeButtonRoom: CGFloat = 12

    private func card(_ s: IslandSummary) -> some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            VStack(alignment: .leading, spacing: Self.spacing) {
                header(s)
                purpose(s)
                numbers(s)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { upperHeight = $0 }
            if pinned {
                // Whole when it fits; when the board is too short for it, the lower part scrolls and the card stays
                // inside the board (QA4-04: a 600-pt card ran off the bottom of a short window). Both parts measured,
                // so the card is never taller than it needs to be (a scroll view takes all the room it is offered) and
                // the scrolling part is exactly the room left (a guessed 150-pt top cut its last row off).
                let chrome = 2 * HoloPanel.verticalPadding + Self.spacing
                let fits = room.map { chrome + upperHeight + lowerHeight <= $0 } ?? true
                if fits {
                    lower(s).frame(width: Self.contentWidth, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { lowerHeight = $0 }
                } else {
                    // The scroll bar runs in the panel's side padding, never over the numbers at the right.
                    ScrollView {
                        lower(s).frame(width: Self.contentWidth, alignment: .leading)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { lowerHeight = $0 }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollIndicators(.visible)
                    .frame(width: Self.contentWidth + HoloPanel.scrollGutter, height: max(80, (room ?? 0) - chrome - upperHeight))
                    .padding(.trailing, -HoloPanel.scrollGutter)
                }
            }
        }
        .holoPanel(width: Self.width, tint: tint(s))
    }

    private func lower(_ s: IslandSummary) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if !s.landmarks.isEmpty { divider; landmarks(s) }
            if !s.inbound.isEmpty || !s.outbound.isEmpty { divider; connections(s) }
            divider
            actions(s)
            if explaining { explanation(s) }
            if let footer { divider; footer }
        }
    }

    // MARK: what it is

    private func header(_ s: IslandSummary) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                if pinned {
                    CompactColorWell(color: s.color.swiftColor, onPick: { model.setIslandColor(key, SlabsPanel.hexString($0)) },
                                     help: "Island colour")
                    TextField(s.name, text: $nameDraft)
                        .textFieldStyle(.plain).font(.cadTitle)
                        .onSubmit { model.setIslandName(key, nameDraft) }
                        .help(s.kind == "slab" ? "Rename this slab" : "Rename this island — empty restores its folder's name")
                } else {
                    Circle().fill(s.color.swiftColor).frame(width: 9, height: 9).accessibilityHidden(true)
                    Text(s.name).font(.cadTitle).foregroundStyle(.primary).lineLimit(1)
                }
                Spacer(minLength: 4)
                badge(s.hub ? "HUB" : s.kind == "slab" ? "SLAB" : "ISLAND", tint(s))
            }
            .padding(.trailing, pinned ? Self.closeButtonRoom : 0)   // the pinned card's close button sits there
            if !s.tags.isEmpty {
                HStack(spacing: 4) {
                    ForEach(s.tags, id: \.self) { t in
                        Text(t).font(.cadCaption).foregroundStyle(.secondary)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.16), in: Capsule())
                    }
                }
                .accessibilityElement(children: .combine).accessibilityLabel("Tagged " + s.tags.joined(separator: ", "))
            }
        }
    }

    private func badge(_ text: String, _ tint: Color) -> some View {
        Text(text).font(.cadLabel).foregroundStyle(tint)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(tint.opacity(0.20), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.5)))
    }

    /// Its purpose: its caption — the line the person or an assistant wrote about it (decision 5).
    @ViewBuilder private func purpose(_ s: IslandSummary) -> some View {
        if pinned {
            TextField("what this island is for…", text: $captionDraft)
                .textFieldStyle(.roundedBorder).controlSize(.small).font(.cadCaption)
                .onSubmit { model.setIslandCaption(key, captionDraft) }
                .help("Its purpose, in a line — on its card, and lettered under its name on the water when that is on")
        } else if let p = s.purpose {
            Text(p).font(.cadCaption).foregroundStyle(.primary.opacity(0.88)).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: how big, what is changing, what it breaks

    private func numbers(_ s: IslandSummary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("\(s.files) file\(s.files == 1 ? "" : "s") · \(s.functions) function\(s.functions == 1 ? "" : "s") · \(s.loc.formatted()) LOC")
                .font(.cadBody).foregroundStyle(.primary.opacity(0.92))
            let git = GitChange.allCases.compactMap { c in s.git[c].map { (c, $0) } }
            if !git.isEmpty || s.breaksOut + s.breaksIn > 0 || s.cycles > 0 {
                HStack(spacing: 8) {
                    ForEach(git, id: \.0) { c, n in
                        HStack(spacing: 3) {
                            Circle().fill(model.gitGlow.swatch(c)).frame(width: 6, height: 6)
                            Text("\(n) \(Self.word(c))")
                        }
                    }
                    if s.breaksOut + s.breaksIn > 0 {
                        let n = s.breaksOut + s.breaksIn
                        Text("\(n) rule break\(n == 1 ? "" : "s")").foregroundStyle(.red)
                            .help("\(s.breaksOut) from it, \(s.breaksIn) into it")
                    }
                    if s.cycles > 0 { Text("\(s.cycles) cycle\(s.cycles == 1 ? "" : "s")").foregroundStyle(.orange)
                        .help("Dependency cycles among its own files") }
                }
                .font(.cadCaption).foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }
        }
    }

    static func word(_ c: GitChange) -> String {
        switch c { case .unstaged: "changed"; case .staged: "staged"; case .partial: "partly staged"; case .untracked: "new"; case .skipped: "skipped" }
    }

    // MARK: its landmark files and who it talks to (pinned)

    private func landmarks(_ s: IslandSummary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("LANDMARKS").font(.cadLabel).foregroundStyle(.secondary.opacity(0.8))
            ForEach(s.landmarks, id: \.path) { l in
                Button { open(l.path) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.text").font(.system(size: 9)).foregroundStyle(.secondary)
                        Text((l.path as NSString).lastPathComponent).font(.cadCaption).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(l.links > 0 ? "\(l.links) link\(l.links == 1 ? "" : "s")" : "\(l.loc) LOC").font(.cadCaption).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open \(l.path) in the Code tab")
                .accessibilityLabel("Open \((l.path as NSString).lastPathComponent)")
            }
        }
    }

    /// A landmark opens in the Code tab and the camera frames it.
    private func open(_ path: String) {
        let a = AppActions(model: model)
        _ = a.openFile(path)
        _ = a.cameraFrame(NodeID.file(path))
    }

    @ViewBuilder private func connections(_ s: IslandSummary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !s.outbound.isEmpty { linkGroup("DEPENDS ON", s.outbound, incoming: false) }
            if !s.inbound.isEmpty { linkGroup("DEPENDED ON BY", s.inbound, incoming: true) }
        }
    }

    @ViewBuilder private func linkGroup(_ title: String, _ all: [IslandSummary.Link], incoming: Bool) -> some View {
        let shown = Array(all.prefix(5))
        Text(title).font(.cadLabel).foregroundStyle(.secondary.opacity(0.8))
        ForEach(shown, id: \.island) { l in
            let breaks = l.verdict == .breaks
            Button { onJump(l.island) } label: {
                HStack(spacing: 5) {
                    Image(systemName: incoming ? "arrow.down.right" : "arrow.up.right")
                        .font(.system(size: 8)).foregroundStyle(breaks ? .red : .secondary)
                    Text(l.name).font(.cadCaption).foregroundStyle(breaks ? Color.red : Color.primary.opacity(0.9)).lineLimit(1)
                    Spacer(minLength: 6)
                    Text("\(l.weight)").font(.cadCaption).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(breaks ? "Breaks a dependency rule — Explain says which" : "Focus \(l.name)")
            .accessibilityLabel("\(l.name), \(l.weight) links\(breaks ? ", breaks a rule" : "")")
        }
        if all.count > shown.count {
            Text("+\(all.count - shown.count) more").font(.cadCaption).foregroundStyle(.secondary)
        }
    }

    // MARK: actions

    private func actions(_ s: IslandSummary) -> some View {
        HStack(spacing: 10) {
            Button("Focus") { model.focusIsland(key) }
                .help("Frame this island")
            if model.dissectedIsland == key {
                Toggle("Explode", isOn: Binding(get: { model.explodeDissection }, set: { model.setExplodeDissection($0) }))
                    .toggleStyle(.button)
                    .help("Set each district out on its own plate — or back together")
            } else {
                Button("Dissect") { model.dissectIsland(key) }
                    .help("Make this island the stage: the rest recedes and it opens up (double-click, or Return)")
            }
            Button("Show files") { model.selection = Set(model.filesOnIsland(key).map(NodeID.file)) }
                .help("Select its \(s.files) files — the selection pill lists them")
            Button(explaining ? "Less" : "Explain") { withAnimation(.easeOut(duration: 0.15)) { explaining.toggle() } }
                .help("Why it is an island, the rules it falls under, and a summary to hand to an assistant")
        }
        .buttonStyle(.borderless).controlSize(.small).font(.cadCaption)
    }

    /// "Explain this island" (decision 4): the facts, in words — and the same words, ready to hand to an assistant (the
    /// app can't start an assistant's turn; MCP is called by the assistant).
    private func explanation(_ s: IslandSummary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("WHY THIS IS AN ISLAND").font(.cadLabel).foregroundStyle(.secondary.opacity(0.8))
            Text(s.why).font(.cadCaption).fixedSize(horizontal: false, vertical: true)
            let rules = model.rulesNaming(key)
            if !rules.isEmpty {
                Text("ITS RULES").font(.cadLabel).foregroundStyle(.secondary.opacity(0.8))
                ForEach(Array(rules.enumerated()), id: \.offset) { _, r in
                    Text("\(r.from) → \(r.to): \(r.allow ? "allowed" : "not allowed")\(r.why.map { " — \($0)" } ?? "")")
                        .font(.cadCaption).foregroundStyle(r.allow ? Color.primary.opacity(0.85) : Color.red.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(model.islandBrief(s), forType: .string)
                model.flashInfo("Copied — paste it to an assistant to have this island explained")
            } label: { Label("Copy for an assistant", systemImage: "doc.on.doc") }
                .buttonStyle(.borderless).controlSize(.small).font(.cadCaption)
                .help("Copies this island's facts as a question for an assistant")
        }
    }
}

extension AppModel {
    /// The files on island `key` now.
    func filesOnIsland(_ key: String) -> [String] {
        let byFile = basesMode ? effectivePartition.keyByFile : [:]
        return ((displayRepo ?? repo)?.files ?? []).map(\.path).filter { (basesMode ? byFile[$0] : ParadigmClassifier.module(of: $0)) == key }
    }

    /// The dependency rules that name this island — by its id or name, one of its tags, or its kind.
    func rulesNaming(_ key: String) -> [DependencyRule] {
        let name = islandDisplayName(key), tags = islandTags(key)
        func names(_ sel: String) -> Bool { sel != "*" && DependencyRuleSet.matches(sel, key: key, name: name, tags: tags) }
        return overlay.dependencyRules.rules.filter { names($0.from) || names($0.to) }
    }

    /// An island's facts as a question for an assistant (the card's "Copy for an assistant").
    func islandBrief(_ s: IslandSummary) -> String {
        var lines = ["Explain the island “\(s.name)” (\(s.key)) on the Verbinal Code board of this repository.",
                     s.why,
                     "\(s.files) files, \(s.functions) functions, \(s.loc) lines."]
        if let p = s.purpose { lines.append("Its purpose, as written: \(p)") }
        if !s.tags.isEmpty { lines.append("Tags: " + s.tags.joined(separator: ", ") + ".") }
        if !s.landmarks.isEmpty { lines.append("Landmark files: " + s.landmarks.map(\.path).joined(separator: ", ") + ".") }
        if !s.outbound.isEmpty { lines.append("Depends on: " + s.outbound.map { $0.name + ($0.verdict == .breaks ? " (breaks a rule)" : "") }.joined(separator: ", ") + ".") }
        if !s.inbound.isEmpty { lines.append("Depended on by: " + s.inbound.map(\.name).joined(separator: ", ") + ".") }
        lines.append("list_islands(ids: [\"\(s.key)\"], detail: true) gives these facts; read_file the landmarks to say what it does.")
        return lines.joined(separator: "\n")
    }
}
