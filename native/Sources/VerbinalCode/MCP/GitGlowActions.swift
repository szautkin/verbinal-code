// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// The git glow over MCP (GIT-04): what is in flight, and how it shows.
extension AppActions {
    /// `get_git_status`: the working tree's changes, by file (and how many functions each touches).
    func getGitStatus() -> String {
        guard m.repo != nil else { return fail("no repo loaded") }
        m.refreshGitWorking()   // the next read is fresher; this one answers with what the board shows now
        let w = m.gitWorking
        var files: [[String: Any]] = []
        for (path, change) in w.files.sorted(by: { $0.key < $1.key }) {
            let fns = w.functions.filter { NodeID.fileOf(NodeID.function($0.key)) == path }.count
            files.append(["path": path, "state": change.rawValue, "functions": fns])
        }
        return json(["files": files, "changed": w.count(.unstaged) + w.count(.partial),
                     "staged": w.count(.staged) + w.count(.partial), "new": w.count(.untracked),
                     "glow": m.gitGlow.enabled ? "on" : "off"])
    }

    /// `set_git_glow`: on/off, strength, breathing, and which states show.
    func setGitGlow(_ a: [String: Any]) -> String {
        var g = m.gitGlow
        if let on = a["on"] as? Bool { g.enabled = on }
        if let v = a["intensity"] as? Double { g.intensity = Float(max(0.3, min(2.0, v))) }
        if let b = a["breathe"] as? Bool { g.breathe = b }
        if let s = a["unstaged"] as? Bool { g.showUnstaged = s }
        if let s = a["staged"] as? Bool { g.showStaged = s }
        if let s = a["new"] as? Bool { g.showUntracked = s }
        if a["reset"] as? Bool == true { g = .default }
        m.gitGlow = g
        return "git glow \(g.enabled ? "on" : "off") — strength \(String(format: "%.1f", g.intensity)), \(g.breathe ? "breathing" : "steady")"
    }
}

