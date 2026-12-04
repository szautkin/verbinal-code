// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// Worked examples, not features (E): five architectures, each built from the composable tools in ONE `apply_changes`
/// call — slabs for the parts, `set_island` for where they stand and what they are tagged, `set_dependency_rules` for
/// what may depend on what. No architecture has code of its own: an assistant adapts a recipe (the `under` folders, the
/// names, the numbers) or composes its own the same way. The tests run every recipe as written.
enum ArchitectureRecipes {
    struct Recipe {
        let key: String
        let title: String
        let summary: String
        let steps: [[String: Any]]
    }

    private static func slab(_ name: String, _ under: String, _ color: String, _ shape: String = "octagon") -> [String: Any] {
        ["tool": "create_slab", "args": ["name": name, "under": under, "color": color, "shape": shape]]
    }
    /// A slab over several folders (QA3-07): a file under any of them is the slab's.
    private static func slab(_ name: String, _ under: [String], _ color: String, _ shape: String = "octagon") -> [String: Any] {
        ["tool": "create_slab", "args": ["name": name, "under": under, "color": color, "shape": shape]]
    }
    private static func place(_ name: String, x: Double, z: Double, y: Double = 0, tags: [String], yaw: Double? = nil) -> [String: Any] {
        var a: [String: Any] = ["id": name, "x": x, "z": z, "y": y, "tags": tags]
        if let yaw { a["yaw"] = yaw }
        return ["tool": "set_island", "args": a]
    }
    private static func rules(_ r: [(String, String, Bool, String)], default def: String = "allow") -> [String: Any] {
        ["tool": "set_dependency_rules", "args": ["rules": r.map { ["from": $0.0, "to": $0.1, "allow": $0.2, "why": $0.3] }, "default": def]]
    }
    private static let slabsOnly: [String: Any] = ["tool": "set_slabs_only", "args": ["on": true]]

    static let all: [Recipe] = [
        Recipe(key: "layered", title: "Layered, in stepped tiers",
               summary: "Domain on the ground, Application a tier up, Presentation and Infrastructure on top; an inner layer never depends on an outer one.",
               steps: [
                   slab("Domain", "domain", "#10B981"), slab("Application", "application", "#F59E0B"),
                   slab("Presentation", ["presentation", "ui"], "#8B5CF6", "rect"), slab("Infrastructure", "infrastructure", "#64748B", "rect"),
                   place("Domain", x: 0, z: 0, y: 0, tags: ["domain"]),
                   place("Application", x: 0, z: 30, y: 10, tags: ["application"]),
                   place("Presentation", x: -22, z: 60, y: 20, tags: ["presentation", "outer"]),
                   place("Infrastructure", x: 22, z: 60, y: 20, tags: ["infrastructure", "outer"]),
                   rules([("tag:domain", "tag:application", false, "the domain knows no use case"),
                          ("tag:domain", "tag:outer", false, "the domain knows no UI or database"),
                          ("tag:application", "tag:outer", false, "use cases don't reach outward")]),
                   slabsOnly,
               ]),
        Recipe(key: "hexagonal", title: "Hexagonal (ports and adapters)",
               summary: "The domain in the middle, its ports round it, the adapters outside; the core never depends on an adapter, adapters reach it through ports.",
               steps: [
                   slab("Domain", "domain", "#10B981", "circle"), slab("Ports", "ports", "#06B6D4", "circle"),
                   slab("Web Adapter", "web", "#8B5CF6"), slab("Storage Adapter", "db", "#64748B"),
                   place("Domain", x: 0, z: 0, tags: ["domain", "core"]),
                   place("Ports", x: 0, z: -28, tags: ["port", "core"]),
                   place("Web Adapter", x: -40, z: 25, y: 6, tags: ["adapter"]),
                   place("Storage Adapter", x: 40, z: 25, y: 6, tags: ["adapter"]),
                   rules([("tag:core", "tag:adapter", false, "the hexagon's inside never knows its outside"),
                          ("tag:adapter", "tag:port", true, "adapters plug into ports"),
                          ("tag:adapter", "tag:domain", false, "adapters go through a port, not round it")]),
                   slabsOnly,
               ]),
        Recipe(key: "mvc", title: "Model–View–Controller",
               summary: "Model, Controller and View as three rising tiers; the model knows neither the controller nor the view.",
               steps: [
                   slab("Model", "model", "#10B981", "circle"), slab("Controller", "controller", "#F59E0B"), slab("View", "view", "#8B5CF6", "rect"),
                   place("Model", x: 0, z: 0, y: 0, tags: ["model"]),
                   place("Controller", x: 0, z: 28, y: 8, tags: ["controller"]),
                   place("View", x: 0, z: 56, y: 16, tags: ["view"]),
                   rules([("tag:model", "tag:view", false, "the model never draws"),
                          ("tag:model", "tag:controller", false, "the model is told, it doesn't ask")]),
                   slabsOnly,
               ]),
        Recipe(key: "pipeline", title: "A left-to-right pipeline",
               summary: "Stages in a row; each may use only the next. Everything else is a break (default deny).",
               steps: [
                   slab("Read", "stage1", "#FDE047"), slab("Parse", "stage2", "#F59E0B"),
                   slab("Analyse", "stage3", "#10B981"), slab("Draw", "stage4", "#3B82F6"),
                   place("Read", x: 0, z: 0, tags: ["stage-1"]), place("Parse", x: 30, z: 0, tags: ["stage-2"]),
                   place("Analyse", x: 60, z: 0, tags: ["stage-3"]), place("Draw", x: 90, z: 0, tags: ["stage-4"]),
                   rules([("tag:stage-1", "tag:stage-2", true, "each stage hands to the next"),
                          ("tag:stage-2", "tag:stage-3", true, "each stage hands to the next"),
                          ("tag:stage-3", "tag:stage-4", true, "each stage hands to the next")], default: "deny"),
                   slabsOnly,
               ]),
        Recipe(key: "microkernel", title: "Microkernel (a core with plug-ins)",
               summary: "A core in the middle, plug-ins in a ring facing it; plug-ins use the core, never each other, and the core never knows them.",
               steps: [
                   slab("Core", "core", "#10B981", "circle"),
                   slab("Plug-in A", "plugins/a", "#EC4899"), slab("Plug-in B", "plugins/b", "#8B5CF6"), slab("Plug-in C", "plugins/c", "#F59E0B"),
                   place("Core", x: 0, z: 0, tags: ["core"]),
                   place("Plug-in A", x: 0, z: -36, tags: ["plugin"], yaw: 0),
                   place("Plug-in B", x: 31.2, z: 18, tags: ["plugin"], yaw: 120),
                   place("Plug-in C", x: -31.2, z: 18, tags: ["plugin"], yaw: 240),
                   rules([("tag:core", "tag:plugin", false, "the core never knows a plug-in"),
                          ("tag:plugin", "tag:plugin", false, "plug-ins stay independent")]),
                   slabsOnly,
               ]),
    ]

    /// `architecture_recipes`: the recipes as ready batches — adapt the `under` folders, names and numbers, then pass
    /// `steps` to `apply_changes`. One undo takes a whole recipe back.
    static func listing(_ key: String?) -> String {
        let chosen = key.map { k in all.filter { $0.key == k } } ?? all
        guard !chosen.isEmpty else { return ToolOutcome.fail("no recipe “\(key ?? "")” — \(all.map(\.key).joined(separator: ", "))") }
        let out: [String: Any] = [
            "howTo": "Each recipe is ONE apply_changes call. Replace each slab's `under` with this repository's folders (list_files / list_bases), "
                + "keep or change the names, positions (x, z on the ground, y height) and tags, then call apply_changes(steps: …, why: …). "
                + "Compose your own the same way: create_slab for the parts, set_island for place and tags, set_dependency_rules for what may depend on what.",
            "recipes": chosen.map { ["key": $0.key, "title": $0.title, "summary": $0.summary, "steps": $0.steps] },
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys, .prettyPrinted]),
              let s = String(data: data, encoding: .utf8) else { return ToolOutcome.fail("could not write the recipes") }
        return s
    }
}
