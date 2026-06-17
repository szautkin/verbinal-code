import Foundation
import simd

/// Thin main-actor facade the MCP tools call — the single seam between the wire protocol and the app's
/// state (AppModel / Camera / EditorDocument). Also the unit-test surface for the tools.
@MainActor
enum AppActions {
    static var m: AppModel { .shared }

    static func json(_ obj: Any) -> String {
        guard JSONSerialization.isValidJSONObject(obj),
              let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let s = String(data: d, encoding: .utf8) else { return "\(obj)" }
        return s
    }

    // MARK: query
    static func describeApp() -> String {
        "Verbinal Code — a native macOS 3D repo viewer. The board renders files/functions/packages as " +
        "shaped, colored glyphs; a right panel has Files, Code, and Legend tabs. These MCP tools drive " +
        "the camera, selection, code view, the editable shape legend, and (if enabled) code edits."
    }
    static func currentView() -> String {
        var d: [String: Any] = [
            "repo": m.repo?.root ?? "",
            "viewMode": m.viewMode == .function ? "function" : "file",
            "tab": m.rightTab.rawValue,
            "selectedFile": m.selectedPath ?? "",
            "selectedFunction": m.selectedFunction?.name ?? "",
            "shapeEditMode": m.shapeEditMode
        ]
        if let c = m.boardCamera {
            d["camera"] = ["azimuth": Double(c.azimuth), "elevation": Double(c.elevation),
                           "distance": Double(c.distance), "orthographic": c.isOrthographic]
        }
        return json(d)
    }
    static func listFiles(_ limit: Int) -> String { json(Array((m.repo?.files ?? []).prefix(limit).map { $0.path })) }
    static func listFunctions(_ file: String?) -> String {
        if let file {
            return json((m.functionsByFile[file] ?? []).map { ["id": $0.id, "name": $0.name, "start": $0.startLine, "end": $0.endLine] })
        }
        return json(m.functionsByFile.mapValues { $0.count })
    }
    static func repoSummary() -> String {
        json(["files": m.repo?.files.count ?? 0,
              "functions": m.functionsByFile.values.reduce(0) { $0 + $1.count },
              "packages": Set(m.importsByFile.values.flatMap { $0.map { $0.module } }).count])
    }

    // MARK: camera (board free-runs → next frame applies the change)
    static func orbit(_ daz: Double, _ del: Double) -> String { m.boardCamera?.orbit(dx: Float(daz), dy: Float(del)); return "ok" }
    static func pan(_ dx: Double, _ dy: Double) -> String { m.boardCamera?.pan(dx: Float(dx), dy: Float(dy)); return "ok" }
    static func zoom(_ d: Double) -> String { m.boardCamera?.zoom(Float(d)); return "ok" }
    static func resetCamera() -> String { m.boardCamera?.goHome(); return "ok" }
    static func setProjection(_ ortho: Bool) -> String { m.boardCamera?.isOrthographic = ortho; return "ok" }

    // MARK: selection / navigation
    static func selectFunction(_ id: String) -> String {
        for fns in m.functionsByFile.values where !fns.isEmpty {
            if let f = fns.first(where: { $0.id == id }) {
                m.selectedFunction = f; m.selectedPath = f.filePath; m.selectedFocusID = f.id; m.rightTab = .code
                return "selected \(f.name)"
            }
        }
        return "no function with id \(id)"
    }
    static func selectFile(_ path: String) -> String { m.selectedPath = path; m.selectedFunction = nil; m.selectedFocusID = path; return "selected \(path)" }
    static func clearSelection() -> String { m.selectedFunction = nil; m.selectedPath = nil; m.selectedFocusID = nil; return "cleared" }
    static func openFile(_ path: String) -> String { m.selectedPath = path; m.selectedFunction = nil; m.rightTab = .code; return "opened \(path)" }
    static func setViewMode(_ mode: String) -> String {
        if (mode == "function") != (m.viewMode == .function) { m.toggleViewMode() }
        return "viewMode=\(m.viewMode == .function ? "function" : "file")"
    }
    static func setTab(_ tab: String) -> String {
        if let t = AppModel.RightTab(rawValue: tab) { m.rightTab = t; return "tab=\(tab)" }
        return "unknown tab \(tab)"
    }
    static func showInfo(_ text: String) -> String { m.mcpInfo = text; return "shown" }
    static func hideInfo() -> String { m.mcpInfo = nil; return "hidden" }

    // MARK: legend
    static func promoteDir(_ dir: String, _ on: Bool) -> String { m.setDirectoryPromoted(dir, on); return "ok" }
    static func setCategoryMaterial(_ cat: String, _ rough: Double?, _ metal: Double?, _ colorHex: String?) -> String {
        guard let category = PrimitiveCategory(rawValue: cat) else { return "unknown category \(cat)" }
        var s = m.legend.categories[category] ?? PrimitiveStyle()
        if let rough { s.roughness = Float(rough) }
        if let metal { s.metalness = Float(metal) }
        if let colorHex, let c = colorFromHex(colorHex) { s.color = c }
        m.setCategoryStyle(category, s)
        return "ok"
    }

    // MARK: code edit (guarded; registered only when VERBINAL_MCP_ALLOW_EDIT is set)
    static func applyEdit(_ path: String, _ content: String) -> String {
        guard let root = m.repo?.root else { return "no repo loaded" }
        let url = URL(fileURLWithPath: root + "/" + path)
        do { try Data(content.utf8).write(to: url, options: .atomic) } catch { return "write failed: \(error.localizedDescription)" }
        if m.document.path == path { m.document.reloadFromDisk() }
        return "wrote \(content.utf8.count) bytes to \(path)"
    }
    static func saveFile() -> String { "\(m.document.save())" }

    private static func colorFromHex(_ hex: String) -> SIMD3<Float>? {
        var s = hex.trimmingCharacters(in: .whitespaces); if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return SIMD3(Float((v >> 16) & 0xFF) / 255, Float((v >> 8) & 0xFF) / 255, Float(v & 0xFF) / 255)
    }
}
