import AppKit
import XCTest
@testable import VerbinalCode

/// J2: docs/agent-ui-parity.md maps every interaction to its tool, or says why it is the person's alone — and stays
/// true: every registered tool is in it, every tool it names is registered, every item of the menu bar is in its
/// matrix, and no description or handshake names a tool that does not exist. Verbinal's AgentToolCatalogParityTests,
/// for this app.
@MainActor
final class InteractionMatrixTests: XCTestCase {
    private static let doc: String = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return (try? String(contentsOf: root.appendingPathComponent("docs/agent-ui-parity.md"), encoding: .utf8)) ?? ""
    }()

    /// The matrix itself: from "## Every interaction" to the next top-level section.
    private static var matrix: String {
        guard let start = doc.range(of: "## Every interaction") else { return "" }
        let rest = doc[start.lowerBound...]
        let end = rest.range(of: "\n## ", range: rest.index(rest.startIndex, offsetBy: 3)..<rest.endIndex)?.lowerBound ?? rest.endIndex
        return String(rest[..<end])
    }

    private var registered: [VerbinalTool] { VerbinalTools.all(model: .shared) }

    func testTheDocAndItsMatrixAreThere() {
        XCTAssertFalse(Self.doc.isEmpty, "docs/agent-ui-parity.md is read from the repository")
        XCTAssertTrue(Self.matrix.contains("### Menu bar"))
    }

    func testEveryRegisteredToolIsInTheDoc() {
        let missing = registered.map(\.name).filter { !Self.doc.contains("`\($0)`") }
        XCTAssertTrue(missing.isEmpty, "tools the doc never names — add each to its row of the matrix:\n" + missing.sorted().joined(separator: "\n"))
    }

    func testTheMatrixNamesOnlyRealTools() {
        let names = Set(registered.map(\.name))
        let regex = try! NSRegularExpression(pattern: "`([a-z][a-z0-9]*(?:_[a-z0-9]+)+)`")
        let text = Self.matrix as NSString
        let unknown = Set(regex.matches(in: Self.matrix, range: NSRange(location: 0, length: text.length))
            .map { text.substring(with: $0.range(at: 1)) }).subtracting(names)
        XCTAssertTrue(unknown.isEmpty, "the matrix names tools that are not registered: \(unknown.sorted())")
    }

    func testEveryMenuItemIsInTheMatrix() {
        let delegate = AppDelegate()
        let menu = delegate.makeMainMenu()
        var missing: [String] = []
        for top in menu.items {
            guard let sub = top.submenu else { continue }
            if !sub.title.isEmpty, !Self.matrix.contains(sub.title) { missing.append(sub.title) }
            if sub.delegate != nil { delegate.menuNeedsUpdate(sub) }   // the View menu is built when it opens
            for item in sub.items where !item.isSeparatorItem {
                if item.title == "Open Recent" || item.title == "Services" {   // their items are the person's recents / macOS's
                    if !Self.matrix.contains(item.title) { missing.append(item.title) }
                    continue
                }
                if !Self.matrix.contains(item.title) { missing.append("\(sub.title) ▸ \(item.title)") }
            }
        }
        XCTAssertTrue(missing.isEmpty, "menu items not in the matrix — give each its tool, or say why it is the person's:\n"
                      + missing.joined(separator: "\n"))
    }

    /// A tool's description that names another tool names one that exists (Verbinal's QA found `set_search_tab` for
    /// `select_search_tab` in three descriptions).
    func testEveryToolADescriptionNamesIsRegistered() {
        let names = Set(registered.map(\.name))
        let verbs = ["get", "set", "list", "show", "open", "close", "select", "clear", "find", "read", "search", "capture", "camera",
                     "create", "add", "remove", "delete", "update", "move", "rename", "reset", "apply", "focus", "enter",
                     "highlight", "view", "return", "assign", "unassign", "send", "mark", "start", "withdraw", "undo", "explain",
                     "export", "describe", "point", "navigate", "copy", "pause", "resume", "retry", "frame", "reveal", "deselect",
                     "edit", "extract", "save", "load", "cluster", "collapse", "promote", "scatter", "rotate", "hide", "classify"]
        let regex = try! NSRegularExpression(pattern: "\\b(?:" + verbs.joined(separator: "|") + ")_[a-z0-9]+(?:_[a-z0-9]+)*\\b")
        var unknown: [String] = []
        for tool in registered {
            let text = tool.description as NSString
            for m in regex.matches(in: tool.description, range: NSRange(location: 0, length: text.length)) {
                let name = text.substring(with: m.range)
                if !names.contains(name) { unknown.append("\(tool.name) names \(name)") }
            }
        }
        XCTAssertTrue(unknown.isEmpty, "descriptions name tools that are not registered:\n" + unknown.joined(separator: "\n"))
    }

    /// What every assistant reads first — the handshake's instructions — names only real tools.
    func testTheHandshakeNamesOnlyRealTools() {
        let names = Set(registered.map(\.name)).union(["start_session"])
        let text = AgentSession.instructions + "\n" + MCPServer.instructions
        let regex = try! NSRegularExpression(pattern: "`([a-z][a-z0-9]*(?:_[a-z0-9]+)+)")
        let ns = text as NSString
        let unknown = Set(regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) })
            .subtracting(names)
        XCTAssertTrue(unknown.isEmpty, "the handshake names tools that are not registered: \(unknown.sorted())")
    }
}
