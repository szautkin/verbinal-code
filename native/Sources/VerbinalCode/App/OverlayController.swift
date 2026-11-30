import Foundation
import simd

/// The GROUP-overlay mutation verbs, extracted from AppModel. Everything here funnels one-directionally
/// through `model.overlayChanged()` (bump sceneVersion + debounced overlay.json save) with NO coupling to
/// anything else — the cleanly-separable slice.
///
/// Scope note (why not more): the audit floated folding slabs + island-style in here too, but on
/// inspection that region is ~33 methods of which ~25 are island INTERACTION / pick / selection-mapping
/// coupled to the partition + selection systems (a different concern from overlay persistence), the
/// mutators dispatch into each other (island-style → slab), and moving the few clean ones would poke holes
/// in `basesMode`'s private setter and fragment cohesive interaction code. Groups is the honest boundary;
/// the rest stays on AppModel until/unless island-INTERACTION is first separated from overlay-MUTATION.
///
/// Follows the HistoryController/WatchController template: a plain `@MainActor final class` (NOT
/// ObservableObject) that AppModel owns via a `let` and delegates to with 1-line forwarders, so every
/// UI + MCP call site is unchanged. The observable state — `@Published overlay` / `activeGroupID` /
/// `selection` — stays ON AppModel and is written via `model.…`, so its change notifications fire on
/// AppModel exactly as before. `unowned let model` because the controller's lifetime is nested in
/// AppModel's (AppModel owns it via a `let`, is a singleton in production, and outlives it in tests).
@MainActor
final class OverlayController {
    private unowned let model: AppModel
    init(model: AppModel) { self.model = model }

    // MARK: groups (scene overlay)

    func groupMembers(_ id: String) -> Set<String> {
        guard let g = model.overlay.groups.first(where: { $0.id == id }) else { return [] }
        return model.overlay.effectiveMembers(of: g, in: model.codeGraph)
    }

    @discardableResult
    func createGroup(name: String, members: Set<String>, rule: GroupRule?, colorHex: String?) -> String {
        let id = "group:\(UUID().uuidString)"
        model.overlay.groups.append(BoardGroup(id: id, name: name, members: members, rule: rule, colorHex: colorHex))
        model.activeGroupID = id        // newly-created group is the one Move-drag relocates
        model.overlayChanged()
        return id
    }
    @discardableResult
    func createGroupFromSelection(name: String, colorHex: String?) -> String {
        createGroup(name: name, members: model.selection, rule: nil, colorHex: colorHex)
    }
    func deleteGroup(_ id: String) {
        model.overlay.groups.removeAll { $0.id == id }
        if model.activeGroupID == id { model.activeGroupID = nil }   // don't strand Move/Resize on a deleted group
        model.overlayChanged()
    }
    func renameGroup(_ id: String, _ name: String) { mutateGroup(id) { $0.name = name } }
    func addToGroup(_ id: String, _ ids: Set<String>) { mutateGroup(id) { $0.members.formUnion(ids) } }
    func removeFromGroup(_ id: String, _ ids: Set<String>) { mutateGroup(id) { $0.members.subtract(ids) } }
    func setGroupRule(_ id: String, _ rule: GroupRule?) { mutateGroup(id) { $0.rule = rule } }
    func setGroupColor(_ id: String, _ colorHex: String?) { mutateGroup(id) { $0.colorHex = colorHex } }
    func setGroupOffset(_ id: String, dx: Float, dz: Float) { mutateGroup(id) { $0.dx = dx; $0.dz = dz } }

    /// Arrange the groups as concentric "onion" rings by their order (group 0 innermost → outermost),
    /// offsetting each group's files so its centroid lands on its ring. Files on disk are untouched.
    /// Idempotent — offsets are computed from the un-offset treemap, not the current arrangement.
    func applyOnionLayout(spacing: Float) {
        guard let repo = model.repo else { return }
        let centers = model.globalTreemap?.centers ?? AppModel.treemapCenters(repo: repo)
        let golden = 2.39996323   // ~137.5° — spreads same-radius rings so clusters don't stack
        for (i, g) in model.overlay.groups.enumerated() {
            let pts = groupMembers(g.id).compactMap { AppModel.fileOfNode($0).flatMap { centers[$0] } }
            guard !pts.isEmpty else { continue }
            let cx = pts.reduce(Float(0)) { $0 + $1.x } / Float(pts.count)
            let cz = pts.reduce(Float(0)) { $0 + $1.y } / Float(pts.count)
            let radius = Double(i) * Double(spacing), angle = Double(i) * golden
            model.overlay.groups[i].dx = Float(radius * cos(angle)) - cx
            model.overlay.groups[i].dz = Float(radius * sin(angle)) - cz
        }
        model.overlayChanged()
    }
    /// Clear all group rearrange offsets AND scatter (back to the packed treemap layout).
    func resetLayout() {
        for i in model.overlay.groups.indices { model.overlay.groups[i].dx = 0; model.overlay.groups[i].dz = 0; model.overlay.groups[i].scatter = 0 }
        model.overlayChanged()
    }

    /// Spread a group's members apart, fanning them out about the group's centre without touching disk
    /// (and without moving non-members). `setGroupScatter` is absolute; `scatterActiveGroup` is the
    /// incremental UI gesture. Clamped so members don't fly off the board.
    func setGroupScatter(_ id: String, _ amount: Float) { mutateGroup(id) { $0.scatter = max(0, min(3, amount)) } }
    func groupScatter(_ id: String) -> Float { model.overlay.groups.first { $0.id == id }?.scatter ?? 0 }
    func scatterActiveGroup(by delta: Float) {
        guard let id = model.activeGroupID else { return }
        setGroupScatter(id, groupScatter(id) + delta)
    }
    /// Add a finished drag's total delta to the active group's offset (one rebuild + persist on release).
    func nudgeActiveGroup(dx: Float, dz: Float) {
        guard let id = model.activeGroupID else { return }
        mutateGroup(id) { $0.dx += dx; $0.dz += dz }
    }
    private func mutateGroup(_ id: String, _ body: (inout BoardGroup) -> Void) {
        guard let i = model.overlay.groups.firstIndex(where: { $0.id == id }) else { return }
        body(&model.overlay.groups[i])
        model.overlayChanged()
    }
}
