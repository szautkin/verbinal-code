// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// `apply_changes` (C4): the composition point. Small tools, each doing one thing (Pragmatic: orthogonality), become
/// one change here — create the slabs, place them, tag them, declare the rules — with ONE approval and ONE undo step.
/// All or nothing (crash early): every step is checked before any runs; a step that fails puts the work back exactly as
/// it was before step 1 and the answer names it.
extension AppActions {
    /// Kinds a step may be: the authored work and the view. Code, files, projects, settings keep their own permissions.
    nonisolated static func isBatchable(_ c: ToolClass?) -> Bool {
        switch c {
        case .view?: return true
        case .change(let k)?: return [.layout, .notesMarks, .removeNotesMarks, .removeAssistantMade, .everythingAtOnce].contains(k)
        default: return false
        }
    }

    func applyChanges(_ a: [String: Any], registry: [String: VerbinalTool]) -> String {
        guard let raw = a["steps"] as? [Any], !raw.isEmpty else { return fail("steps is a list of {tool, args}") }
        // 1. Check every step before anything runs.
        var steps: [(tool: VerbinalTool, args: [String: Any])] = []
        var bad: [String] = []
        for (i, s) in raw.enumerated() {
            let n = i + 1
            guard let step = s as? [String: Any], let name = step["tool"] as? String else { bad.append("step \(n) is not {tool, args}"); continue }
            guard name != "apply_changes" else { bad.append("step \(n): a batch can't hold a batch"); continue }
            guard let tool = registry[name] else { bad.append("step \(n): no tool “\(name)”"); continue }
            guard Self.isBatchable(ToolClass.of(name)) else {
                bad.append("step \(n): \(name) can't be in a batch — code, files, projects and settings keep their own permissions"); continue
            }
            var args = step["args"] as? [String: Any] ?? [:]
            args.removeValue(forKey: "why")   // the batch's why covers every step
            if let problem = MCPServer.missingRequired(args, schema: tool.inputSchema).map({ "missing required `\($0)`" })
                ?? MCPServer.invalidArgument(args, schema: tool.inputSchema) {
                bad.append("step \(n) (\(name)): \(problem)"); continue
            }
            steps.append((tool, args))
        }
        guard bad.isEmpty else { return fail("nothing changed — " + bad.joined(separator: "; ")) }

        // 2. Run them in order; the first failure puts everything back.
        let before = m.authoredState
        var done: [String] = []
        for (i, s) in steps.enumerated() {
            let r = s.tool.invoke(s.args)
            if ToolOutcome.isFailure(r) {
                m.restoreAuthored(before)
                let why = String(r.dropFirst(ToolOutcome.failureMark.count))
                return fail("nothing changed — step \(i + 1) (\(s.tool.name)) failed: \(why). Steps 1–\(i) were taken back.")
            }
            done.append("\(i + 1). \(s.tool.name): \(r.prefix(160))")
        }
        // If this batch populated a fresh blueprint (or added multiple connected blueprint parts without manual
        // `set_island` placement), run the spatial composition pass once over the full graph so parallel lanes and
        // columns land cleanly instead of a 1D rail — and auto-frame the camera.
        let addedBP = steps.filter { $0.tool.name == "add_blueprint_node" }.count
        let wiredBP = steps.filter { $0.tool.name == "connect_blueprint_nodes" }.count
        let manualMove = steps.contains { $0.tool.name == "set_island" }
        if (before.blueprint?.nodes.isEmpty ?? true), addedBP >= 2, wiredBP >= 1, !manualMove {
            m.arrangeBlueprint()
        } else if addedBP >= 2 || ((before.blueprint?.nodes.isEmpty ?? true) && addedBP >= 1) {
            m.pendingBlueprintAutoFit = true
        }
        return "applied \(steps.count) step\(steps.count == 1 ? "" : "s") as one change (one undo):\n" + done.joined(separator: "\n")
    }
}
