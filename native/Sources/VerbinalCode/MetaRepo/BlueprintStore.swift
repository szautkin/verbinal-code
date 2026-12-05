// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// The blueprint's one file, `.verbinal-code/architecture.json` — committed with the code it plans, so a team and
/// every assistant share it. Byte-deterministic (sorted keys, no escaped slashes, a final newline), so saving the same
/// blueprint twice is no diff; written through the same confined writer as every other repo write (the
/// `CodeFlowStore` pattern).
enum BlueprintStore {
    static let path = ".verbinal-code/architecture.json"

    static func encode(_ graph: BlueprintGraph) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(graph.canonical) + Data("\n".utf8)
    }

    /// Writes the blueprint unless the file already holds exactly these bytes (no needless writes for the watcher).
    @discardableResult
    static func save(_ graph: BlueprintGraph, root: String) throws -> Bool {
        let data = try encode(graph)
        if FileManager.default.contents(atPath: (root as NSString).appendingPathComponent(path)) == data { return false }
        try RepoPaths.write(data, to: path, root: root)
        return true
    }

    /// The file as read: its blueprint when it is a good one, else what is wrong with it — so a hand-edit that broke
    /// the JSON never silently drops the person's blueprint (Norman: an error you can see is one you can fix).
    struct Entry {
        let exists: Bool
        let graph: BlueprintGraph?
        let problem: String?
        static let absent = Entry(exists: false, graph: nil, problem: nil)
    }

    static func load(root: String) -> Entry {
        let url = URL(fileURLWithPath: root).appendingPathComponent(path)
        guard let data = FileManager.default.contents(atPath: url.path) else { return .absent }
        guard let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return Entry(exists: true, graph: nil, problem: "\(path) is not a JSON object")
        }
        let problems = BlueprintGraph.problems(in: raw)
        guard problems.isEmpty, let graph = try? JSONDecoder().decode(BlueprintGraph.self, from: data) else {
            return Entry(exists: true, graph: nil, problem: problems.isEmpty ? "\(path) can't be read" : problems.joined(separator: "; "))
        }
        return Entry(exists: true, graph: graph, problem: nil)
    }
}
