// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// "Suggest from This Repository's Code" (the empty blueprint's cue): a first architecture drawn from what the app
/// already knows, its islands and the links between them, for the person to review before anything is saved.
///
/// - Every island with code becomes a part, bound to its folder, with a role guessed from its name and its files.
/// - Every link between two kept islands becomes a wire, pointing the way the code depends: a part hands on to what
///   it calls. Of two opposite links only the heavier stays, and each part keeps its three heaviest.
/// - Tests, docs and the loose files at the repository's root are left out, and say so.
///
/// Pure and deterministic: the same partition in, the same draft out. No AI; nothing leaves the Mac.
enum BlueprintSuggester {
    /// A suggested part: one island.
    struct Part: Equatable, Sendable, Identifiable {
        var id: String            // the part's slug
        var name: String
        var role: String          // a built-in role id
        var boundPaths: [String]
        var files: Int
        var loc: Int
        var reason: String        // why this role, in a few words
    }
    /// A suggested wire: `from` depends on `to` (part ids).
    struct Wire: Equatable, Sendable, Identifiable {
        var from: String
        var to: String
        var weight: Int
        var id: String { BlueprintEdge.defaultID(from: from, to: to, port: nil) }
    }
    /// An island that is not suggested, and why.
    struct LeftOut: Equatable, Sendable {
        var name: String
        var why: String
    }
    struct Draft: Equatable, Sendable {
        var parts: [Part] = []
        var wires: [Wire] = []
        var leftOut: [LeftOut] = []
    }

    /// The largest islands that become parts; a board of more reads as a map, not an architecture.
    static let maxParts = 24
    /// The heaviest links each part keeps as wires.
    static let maxWiresPerPart = 3

    static func suggest(_ partition: BasePartition) -> Draft {
        var draft = Draft()
        var candidates: [(base: Base, role: String, reason: String)] = []
        for b in partition.bases {
            guard let root = b.rootPath else {
                draft.leftOut.append(LeftOut(name: b.name, why: "loose files at the repository's root")); continue
            }
            let words = Self.words(b.name + " " + root)
            let testFiles = b.files.filter(BlueprintVerifier.isTestFile).count
            if !words.isDisjoint(with: testWords) || (!b.files.isEmpty && testFiles * 2 >= b.files.count) {
                draft.leftOut.append(LeftOut(name: b.name, why: "tests")); continue
            }
            if !words.isDisjoint(with: docWords) {
                draft.leftOut.append(LeftOut(name: b.name, why: "documentation")); continue
            }
            let guess = role(words: words, files: b.files, isHub: b.isHub)
            if guess.role != "store", !b.files.contains(where: isSource) {
                draft.leftOut.append(LeftOut(name: b.name, why: "no source code")); continue
            }
            candidates.append((b, guess.role, guess.reason))
        }
        candidates.sort { a, b in
            if a.base.loc != b.base.loc { return a.base.loc > b.base.loc }
            return a.base.name < b.base.name
        }
        for extra in candidates.dropFirst(maxParts) {
            draft.leftOut.append(LeftOut(name: extra.base.name, why: "smaller than the \(maxParts) largest islands"))
        }

        var partByBase: [String: String] = [:]
        var taken: Set<String> = []
        for c in candidates.prefix(maxParts) {
            let id = uniqueSlug(c.base.name, taken: &taken)
            partByBase[c.base.id] = id
            draft.parts.append(Part(id: id, name: c.base.name, role: c.role, boundPaths: [c.base.rootPath ?? ""],
                                    files: c.base.files.count, loc: c.base.loc, reason: c.reason))
        }

        // Links between kept parts; of two opposite ones, the heavier (a tie: the first by id) shows the direction.
        var weight: [String: [String: Int]] = [:]
        for l in partition.links {
            guard let a = partByBase[l.from], let b = partByBase[l.to], a != b else { continue }
            weight[a, default: [:]][b, default: 0] += l.weight
        }
        var wires: [Wire] = []
        for (a, outs) in weight {
            for (b, w) in outs {
                let back = weight[b]?[a] ?? 0
                guard w > back || (w == back && a < b) else { continue }
                wires.append(Wire(from: a, to: b, weight: w))
            }
        }
        let bySource = Dictionary(grouping: wires, by: \.from)
        var kept: [Wire] = []
        for outs in bySource.values {
            let heaviest = outs.sorted { a, b in a.weight != b.weight ? a.weight > b.weight : a.to < b.to }
            kept.append(contentsOf: heaviest.prefix(maxWiresPerPart))
        }
        draft.wires = kept.sorted { a, b in a.from != b.from ? a.from < b.from : a.to < b.to }
        draft.leftOut.sort { a, b in a.why != b.why ? a.why < b.why : a.name < b.name }
        return draft
    }

    /// The blueprint the person accepted: the parts they kept, each in the role they chose, and the wires between them.
    /// `grouped`: each part stands on the foundation its role belongs to, when the parts span two foundations or more
    /// (one platform round everything groups nothing).
    static func graph(_ draft: Draft, keeping kept: Set<String>, roles: [String: String], project: BlueprintProjectMeta,
                      grouped: Bool = true) -> BlueprintGraph {
        var g = BlueprintGraph(project: project)
        let chosen = draft.parts.filter { kept.contains($0.id) }
        let roleOf = Dictionary(uniqueKeysWithValues: chosen.map { ($0.id, roles[$0.id] ?? $0.role) })
        let used = Set(roleOf.values.map(foundationID(forRole:)))
        let groups = grouped && used.count >= 2
        if groups {
            g.containers = foundations.filter { used.contains($0.id) }.map {
                BlueprintContainer(id: $0.id, name: $0.name, subtitle: $0.subtitle, color: $0.color, order: $0.order)
            }
        }
        for p in chosen {
            let role = roleOf[p.id] ?? p.role
            let place = p.boundPaths.first.map { "\($0)/" } ?? "this island"
            let size = "\(p.files) file\(p.files == 1 ? "" : "s"), \(p.loc) lines"
            g.nodes.append(BlueprintNode(id: p.id, shapeID: role, name: p.name,
                                         intent: "The existing code in \(place) (\(size)).", boundPaths: p.boundPaths,
                                         container: groups ? foundationID(forRole: role) : nil))
        }
        for w in draft.wires where kept.contains(w.from) && kept.contains(w.to) {
            g.edges.append(BlueprintEdge(from: w.from, to: w.to))
        }
        return g
    }

    // MARK: - foundations

    /// A foundation (a C4 level-1 district: a tinted platform round its parts) that a suggestion groups parts into.
    struct Foundation: Equatable, Sendable {
        let id: String
        let name: String
        let subtitle: String
        let color: String
        let order: Int
    }

    /// The four a suggestion uses, each in the colour of the role that leads it: what people see, what runs the rules,
    /// what is kept, and the outside services the code talks to.
    static let foundations: [Foundation] = [
        Foundation(id: "frontend", name: "Frontend", subtitle: "what people see", color: "#8B5CF6", order: 0),
        Foundation(id: "backend", name: "Backend", subtitle: "entries, rules and decisions", color: "#3B82F6", order: 1),
        Foundation(id: "data", name: "Data", subtitle: "what is kept", color: "#10B981", order: 2),
        Foundation(id: "integrations", name: "Integrations", subtitle: "outside services", color: "#EC4899", order: 3),
    ]

    /// The foundation a role stands on: View → Frontend; Store → Data; External → Integrations; Entry, Process,
    /// Decision and any role of the person's own → Backend.
    static func foundationID(forRole role: String) -> String {
        switch role {
        case "view": return "frontend"
        case "store": return "data"
        case "external": return "integrations"
        default: return "backend"
        }
    }

    static func foundationName(forRole role: String) -> String {
        let id = foundationID(forRole: role)
        return foundations.first { $0.id == id }?.name ?? id
    }

    // MARK: - guessing a role

    private static let testWords: Set<String> = ["test", "tests", "spec", "specs", "e2e", "fixtures", "testing", "__tests__"]
    private static let docWords: Set<String> = ["doc", "docs", "documentation", "examples", "samples"]
    private static let storeWords: Set<String> = ["db", "database", "data", "dal", "dao", "migration", "migrations", "schema", "schemas",
                                                  "persistence", "repository", "repositories", "storage", "store", "stores",
                                                  "entity", "entities", "model", "models", "sql", "prisma", "orm"]
    private static let entryWords: Set<String> = ["api", "apis", "controller", "controllers", "route", "routes", "router", "routers",
                                                  "handler", "handlers", "endpoint", "endpoints", "server", "host", "cmd", "cli",
                                                  "main", "gateway", "functions", "lambda", "lambdas", "webhook", "webhooks",
                                                  "grpc", "rest", "graphql"]
    private static let externalWords: Set<String> = ["integration", "integrations", "adapter", "adapters", "infrastructure", "infra",
                                                     "client", "clients", "sdk", "provider", "providers", "vendor", "external",
                                                     "connector", "connectors"]
    private static let decisionWords: Set<String> = ["rule", "rules", "policy", "policies", "workflow", "workflows",
                                                     "statemachine", "statemachines", "fsm", "decision", "decisions"]
    private static let viewWords: Set<String> = ["ui", "frontend", "views", "view", "components", "component", "pages", "page",
                                                 "screens", "screen", "widgets", "templates", "layouts", "styles"]
    private static let uiExtensions: Set<String> = ["tsx", "jsx", "vue", "svelte", "html", "htm", "css", "scss", "sass", "less",
                                                    "cshtml", "razor", "xaml", "storyboard", "xib"]

    /// The role an island most likely plays, and why. Files decide UI; otherwise its name does, in this order: store,
    /// entry, external, decision, view; with no sign, process (where the rules live).
    static func role(words: Set<String>, files: [String], isHub: Bool) -> (role: String, reason: String) {
        let ui = files.filter { uiExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
        let uiShare = files.isEmpty ? 0 : Double(ui.count) / Double(files.count)
        func named(_ set: Set<String>) -> String? { words.intersection(set).sorted().first }
        if uiShare >= 0.3 {
            let exts = Set(ui.map { ($0 as NSString).pathExtension.lowercased() }).sorted().prefix(3).map { "." + $0 }
            return ("view", "\(Int((uiShare * 100).rounded()))% UI files (\(exts.joined(separator: ", ")))")
        }
        if let w = named(storeWords) { return ("store", "“\(w)” in its name") }
        if let w = named(entryWords) { return ("entry", "“\(w)” in its name") }
        // "web" or "www" with UI files is a front end; without, it is the server people reach.
        if !words.isDisjoint(with: ["web", "www"]) {
            return ui.isEmpty ? ("entry", "“web” in its name, no UI files") : ("view", "“web” in its name, with UI files")
        }
        if let w = named(externalWords) { return ("external", "“\(w)” in its name") }
        if let w = named(decisionWords) { return ("decision", "“\(w)” in its name") }
        if let w = named(viewWords) { return ("view", "“\(w)” in its name") }
        return ("process", isHub ? "a hub many islands depend on" : "no clear sign: business logic")
    }

    /// The lower-case words of a name or path: split at punctuation and at camelCase ("Ugw.Infrastructure",
    /// "ApiClients" → ugw, infrastructure, api, clients).
    static func words(_ s: String) -> Set<String> {
        var out: Set<String> = [], cur = ""
        var prevLower = false
        func flush() { if !cur.isEmpty { out.insert(cur.lowercased()) }; cur = "" }
        for ch in s {
            if ch.isLetter || ch.isNumber {
                if ch.isUppercase && prevLower { flush() }
                cur.append(ch)
                prevLower = ch.isLowercase || ch.isNumber
            } else {
                flush(); prevLower = false
            }
        }
        flush()
        return out
    }

    private static func isSource(_ path: String) -> Bool {
        ImportExtractor.handles(path: path) || FunctionExtractor.handles(path: path) || FunctionExtractor.unreadLanguage(path) != nil
    }

    /// A part id from an island name: lower-case letters, digits and _, starting with a letter, unique in the draft.
    static func uniqueSlug(_ name: String, taken: inout Set<String>) -> String {
        var s = ""
        for ch in name.lowercased() {
            if ch.isASCII && (ch.isLetter || ch.isNumber) { s.append(ch) }
            else if !s.hasSuffix("_") { s.append("_") }
        }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        if s.isEmpty || !(s.first?.isLetter ?? false) { s = "part_" + s }
        if s.hasSuffix("_") { s.removeLast() }
        var id = s, n = 2
        while taken.contains(id) { id = "\(s)_\(n)"; n += 1 }
        taken.insert(id)
        return id
    }
}
