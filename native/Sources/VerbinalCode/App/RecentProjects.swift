// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// The recent projects the app offers (toolbar switcher, File ▸ Open Recent, the empty board), and how each is named.
///
/// The project registry remembers every folder ever opened; this decides what is worth OFFERING. A folder that is
/// gone is left out (kept in the registry: a disk that comes back brings it back), the list is short, and two
/// folders with the same name never read alike — each then shows where it lives (NN/g: recognition rather than
/// recall; a menu of twenty identical "verbinal-code" items asks the person to remember which is which).
enum RecentProjects {
    /// Like macOS's own Open Recent.
    static let limit = 10

    /// Newest first, folders that still exist, at most `limit`.
    static func visible(_ projects: [ProjectMeta], limit: Int = limit,
                        exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [ProjectMeta] {
        var shown: [ProjectMeta] = []
        for p in projects.sorted(by: { $0.lastOpenedAt > $1.lastOpenedAt }) where shown.count < limit {
            if exists(p.repoRoot) { shown.append(p) }   // checks only as far as it must
        }
        return shown
    }

    /// The menu title for each project id: its name, or — when another project in `projects` has the same name —
    /// its name and the folder it sits in.
    static func titles(_ projects: [ProjectMeta], home: String = NSHomeDirectory()) -> [String: String] {
        let counts = Dictionary(projects.map { ($0.name, 1) }, uniquingKeysWith: +)
        return Dictionary(projects.map { p in
            (p.id, counts[p.name, default: 0] > 1 ? "\(p.name) — \(where_(p.repoRoot, home: home))" : p.name)
        }, uniquingKeysWith: { a, _ in a })
    }

    /// The folder a project sits in, home as `~` (`~/projects` for `~/projects/verbinal-code`).
    static func where_(_ root: String, home: String) -> String {
        let parent = (root as NSString).deletingLastPathComponent
        if parent == home { return "~" }
        return parent.hasPrefix(home + "/") ? "~" + parent.dropFirst(home.count) : parent
    }
}
