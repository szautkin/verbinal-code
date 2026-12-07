// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// Blueprint Mode (dev_info/architecture-builder-dev-plan.md): an architecture PLANNED as a chain of parts before its
/// code exists — each part a role (entry, process, store…) with what it must do and its contracts, each wire what
/// travels between two parts. Reading a repository draws what is there; a blueprint draws what is meant to be.
///
/// The one file people and assistants edit is `.verbinal-code/architecture.json` (DRY): the PSL specs, the plan, the
/// dependency rules, the walk-through and the build packets are all projected from it. Where a part STANDS is not here
/// — each part is shown as a slab, and the slab's place is the layout's (R2).
struct BlueprintGraph: Codable, Equatable, Sendable {
    var schemaVersion = 1
    var project: BlueprintProjectMeta
    var containers: [BlueprintContainer] = []   // high-level architectural boundaries (Frontend, Backend, Data…)
    var nodes: [BlueprintNode] = []
    var edges: [BlueprintEdge] = []
    var flows: [BlueprintFlow] = []

    init(project: BlueprintProjectMeta, containers: [BlueprintContainer] = [], nodes: [BlueprintNode] = [],
         edges: [BlueprintEdge] = [], flows: [BlueprintFlow] = []) {
        self.project = project; self.containers = containers; self.nodes = nodes; self.edges = edges; self.flows = flows
    }
    enum CodingKeys: String, CodingKey { case schemaVersion, project, containers, nodes, edges, flows }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        project = try c.decodeIfPresent(BlueprintProjectMeta.self, forKey: .project) ?? BlueprintProjectMeta(name: "")
        containers = try c.decodeIfPresent([BlueprintContainer].self, forKey: .containers) ?? []
        nodes = try c.decodeIfPresent([BlueprintNode].self, forKey: .nodes) ?? []
        edges = try c.decodeIfPresent([BlueprintEdge].self, forKey: .edges) ?? []
        flows = try c.decodeIfPresent([BlueprintFlow].self, forKey: .flows) ?? []
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(project, forKey: .project)
        try c.encodeUnlessEmpty(containers, forKey: .containers)
        try c.encode(nodes, forKey: .nodes)
        try c.encode(edges, forKey: .edges)
        try c.encodeUnlessEmpty(flows, forKey: .flows)
    }

    /// Parts, wires and flows in id order — the one form the app keeps and writes, so a blueprint built by hand and
    /// the same one built by an assistant, in any order, is the same file (spec 01: human ↔ AI symmetry). The build
    /// order is worked out from the wires, never from where an entry sits in the file.
    var canonical: BlueprintGraph {
        var g = self
        g.containers.sort { ($0.order, $0.id) < ($1.order, $1.id) }
        g.nodes.sort { $0.id < $1.id }; g.edges.sort { $0.id < $1.id }; g.flows.sort { $0.id < $1.id }
        return g
    }

    func container(_ id: String) -> BlueprintContainer? { containers.first { $0.id == id } }
    func node(_ id: String) -> BlueprintNode? { nodes.first { $0.id == id } }
    func edge(_ id: String) -> BlueprintEdge? { edges.first { $0.id == id } }
    func outgoing(_ id: String) -> [BlueprintEdge] { edges.filter { $0.from == id } }
    func incoming(_ id: String) -> [BlueprintEdge] { edges.filter { $0.to == id } }
}

/// A high-level architectural boundary / subsystem (C4 Level 1 Container: e.g. Frontend React SPA, Backend ASP.NET Core,
/// Data & Security). Renders as a sculptural 3D district platform enclosing its member parts, and collapses cleanly to
/// a single Level-1 architectural monolith with aggregated cross-container boundary arrows.
struct BlueprintContainer: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var name: String
    var subtitle: String = ""
    var color: String = "#3B82F6"
    var elevation: Float = 0
    var order: Int = 0
    var collapsed: Bool = false
    var shape: PlateShape = .rect
    var scale: Float = 1.0

    init(id: String, name: String, subtitle: String = "", color: String = "#3B82F6",
         elevation: Float = 0, order: Int = 0, collapsed: Bool = false,
         shape: PlateShape = .rect, scale: Float = 1.0) {
        self.id = id; self.name = name; self.subtitle = subtitle; self.color = color
        self.elevation = elevation; self.order = order; self.collapsed = collapsed
        self.shape = shape; self.scale = scale
    }
    enum CodingKeys: String, CodingKey { case id, name, subtitle, color, elevation, order, collapsed, shape, scale }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? "#3B82F6"
        elevation = try c.decodeIfPresent(Float.self, forKey: .elevation) ?? 0
        order = try c.decodeIfPresent(Int.self, forKey: .order) ?? 0
        collapsed = try c.decodeIfPresent(Bool.self, forKey: .collapsed) ?? false
        shape = try c.decodeIfPresent(PlateShape.self, forKey: .shape) ?? .rect
        scale = try c.decodeIfPresent(Float.self, forKey: .scale) ?? 1.0
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        if !subtitle.isEmpty { try c.encode(subtitle, forKey: .subtitle) }
        try c.encode(color, forKey: .color)
        if elevation != 0 { try c.encode(elevation, forKey: .elevation) }
        if order != 0 { try c.encode(order, forKey: .order) }
        if collapsed { try c.encode(true, forKey: .collapsed) }
        if shape != .rect { try c.encode(shape, forKey: .shape) }
        if abs(scale - 1.0) > 0.001 { try c.encode(scale, forKey: .scale) }
    }
}

/// Architectural composition patterns baked into Blueprint Mode: each governs how `BlueprintLayout` arranges parts
/// spatially so a blueprint reads immediately as an intentional software architecture diagram.
enum BlueprintPattern: String, Codable, CaseIterable, Sendable {
    case pipeline
    case verticalSlices = "vertical_slices"
    case layered
    case hexagonal
    case hubAndSpoke = "hub_and_spoke"

    var displayName: String {
        switch self {
        case .pipeline:       return "Pipeline / Flow"
        case .verticalSlices: return "Vertical Slices / CQRS"
        case .layered:        return "Layered / N-Tier"
        case .hexagonal:      return "Hexagonal / Ports & Adapters"
        case .hubAndSpoke:    return "Hub & Spoke / Gateway"
        }
    }

    var summary: String {
        switch self {
        case .pipeline:       return "Left→right topological flow with crossing-minimized parallel lanes."
        case .verticalSlices: return "Dedicated horizontal swimlanes per feature slice (Read / Write / Auth) progressing left→right."
        case .layered:        return "Strict architectural strata left→right by role (View → Entry → Decision → Process → Store/External)."
        case .hexagonal:      return "Domain/application core at center, driving adapters (Views/Entries) on the west arc, driven adapters (Stores/Externals) on the east arc."
        case .hubAndSpoke:    return "Central coordinator/gateway at focal center with callers on the left arc and downstream services/stores radiating right."
        }
    }
}

struct BlueprintProjectMeta: Codable, Equatable, Sendable {
    var name: String
    var summary = ""
    var globalInvariants: [String] = []   // system-wide PSL INVARIANTs
    var targetNotes: String?              // non-binding notes on the stack ("stack-agnostic")
    var pattern: BlueprintPattern?        // spatial architecture pattern (pipeline, vertical_slices, layered, hexagonal, hub_and_spoke)

    init(name: String, summary: String = "", globalInvariants: [String] = [], targetNotes: String? = nil, pattern: BlueprintPattern? = nil) {
        self.name = name; self.summary = summary; self.globalInvariants = globalInvariants
        self.targetNotes = targetNotes; self.pattern = pattern
    }
    enum CodingKeys: String, CodingKey { case name, summary, globalInvariants, targetNotes, pattern }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        globalInvariants = try c.decodeIfPresent([String].self, forKey: .globalInvariants) ?? []
        targetNotes = try c.decodeIfPresent(String.self, forKey: .targetNotes)
        pattern = (try c.decodeIfPresent(String.self, forKey: .pattern)).flatMap(BlueprintPattern.init(rawValue:))
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(summary, forKey: .summary)
        try c.encodeUnlessEmpty(globalInvariants, forKey: .globalInvariants)
        try c.encodeIfPresent(targetNotes, forKey: .targetNotes)
        try c.encodeIfPresent(pattern, forKey: .pattern)
    }
}

/// One planned part: its role (`shapeID`, a `ShapeCatalog` archetype), what it must do (`intent`), its contracts, and —
/// once code exists — where that code lives (`boundPaths`). Its lifecycle (planned → building → implemented → verified)
/// is worked out from the repository, never stored (R3): only `building`, an assistant's claim that it is on it.
struct BlueprintNode: Codable, Equatable, Sendable, Identifiable {
    var id: String                        // a stable slug: [a-z][a-z0-9_]*
    var shapeID: String
    var name: String
    var intent = ""
    var customSystemPrompt: String?       // added to the role's system prompt for this part only
    var contracts = BlueprintContracts()
    var boundPaths: [String] = []         // repo-relative folders/files its code lives in (its slab claims them)
    var building = false
    var exports: BlueprintExports?        // the interface it offers its callers (R8); defaulted from its id and role
    var lane: String?                     // optional architectural slice/zone (e.g. "read", "write", "auth", "core", "hub")
    var container: String?                // optional parent BlueprintContainer.id (e.g. "frontend", "backend", "data")
    var customShape: ShapeClass? = nil    // optional per-piece 3D shape override (else role archetype's shape)
    var customColor: String? = nil        // optional per-piece #RRGGBB color override (else role archetype's color)
    var customScale: Float? = nil         // optional per-piece size scale override (0.6...2.2; nil = 1.0)

    init(id: String, shapeID: String, name: String, intent: String = "", customSystemPrompt: String? = nil,
         contracts: BlueprintContracts = .init(), boundPaths: [String] = [], building: Bool = false,
         exports: BlueprintExports? = nil, lane: String? = nil, container: String? = nil,
         customShape: ShapeClass? = nil, customColor: String? = nil, customScale: Float? = nil) {
        self.id = id; self.shapeID = shapeID; self.name = name; self.intent = intent
        self.customSystemPrompt = customSystemPrompt; self.contracts = contracts; self.boundPaths = boundPaths
        self.building = building; self.exports = exports; self.lane = lane; self.container = container
        self.customShape = customShape; self.customColor = customColor; self.customScale = customScale
    }
    enum CodingKeys: String, CodingKey {
        case id, shapeID, name, intent, customSystemPrompt, contracts, boundPaths, building, exports, lane, container
        case customShape, customColor, customScale
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        shapeID = try c.decode(String.self, forKey: .shapeID)
        name = try c.decode(String.self, forKey: .name)
        intent = try c.decodeIfPresent(String.self, forKey: .intent) ?? ""
        customSystemPrompt = try c.decodeIfPresent(String.self, forKey: .customSystemPrompt)
        contracts = try c.decodeIfPresent(BlueprintContracts.self, forKey: .contracts) ?? .init()
        boundPaths = try c.decodeIfPresent([String].self, forKey: .boundPaths) ?? []
        building = try c.decodeIfPresent(Bool.self, forKey: .building) ?? false
        exports = try c.decodeIfPresent(BlueprintExports.self, forKey: .exports)
        lane = try c.decodeIfPresent(String.self, forKey: .lane)
        container = try c.decodeIfPresent(String.self, forKey: .container)
        customShape = try c.decodeIfPresent(ShapeClass.self, forKey: .customShape)
        customColor = try c.decodeIfPresent(String.self, forKey: .customColor)
        customScale = try c.decodeIfPresent(Float.self, forKey: .customScale)
    }
    /// A key is written only when it says something, so a file stays short and its diffs say what changed.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(shapeID, forKey: .shapeID)
        try c.encode(name, forKey: .name)
        try c.encode(intent, forKey: .intent)
        try c.encodeIfPresent(customSystemPrompt, forKey: .customSystemPrompt)
        if contracts != .init() { try c.encode(contracts, forKey: .contracts) }
        try c.encodeUnlessEmpty(boundPaths, forKey: .boundPaths)
        if building { try c.encode(true, forKey: .building) }
        try c.encodeIfPresent(exports, forKey: .exports)
        try c.encodeIfPresent(lane, forKey: .lane)
        try c.encodeIfPresent(container, forKey: .container)
        try c.encodeIfPresent(customShape, forKey: .customShape)
        try c.encodeIfPresent(customColor, forKey: .customColor)
        if let s = customScale, abs(s - 1.0) > 0.001 { try c.encode(s, forKey: .customScale) }
    }
}

/// Design by Contract for one part: what it takes and gives, what must hold before and after, what can go wrong.
struct BlueprintContracts: Codable, Equatable, Sendable {
    var inputs: [BlueprintField] = []
    var outputs: [BlueprintField] = []
    var requires: [String] = []           // preconditions
    var ensures: [String] = []            // postconditions
    var invariants: [String] = []
    var throwsErrors: [BlueprintErrorSpec] = []
    var entityFields: [BlueprintField] = []   // a store's ENTITY
    var states: [String] = []                 // a decision's terminal outcomes / a state machine's states

    init(inputs: [BlueprintField] = [], outputs: [BlueprintField] = [], requires: [String] = [], ensures: [String] = [],
         invariants: [String] = [], throwsErrors: [BlueprintErrorSpec] = [], entityFields: [BlueprintField] = [], states: [String] = []) {
        self.inputs = inputs; self.outputs = outputs; self.requires = requires; self.ensures = ensures
        self.invariants = invariants; self.throwsErrors = throwsErrors; self.entityFields = entityFields; self.states = states
    }
    enum CodingKeys: String, CodingKey { case inputs, outputs, requires, ensures, invariants, throwsErrors, entityFields, states }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        inputs = try c.decodeIfPresent([BlueprintField].self, forKey: .inputs) ?? []
        outputs = try c.decodeIfPresent([BlueprintField].self, forKey: .outputs) ?? []
        requires = try c.decodeIfPresent([String].self, forKey: .requires) ?? []
        ensures = try c.decodeIfPresent([String].self, forKey: .ensures) ?? []
        invariants = try c.decodeIfPresent([String].self, forKey: .invariants) ?? []
        throwsErrors = try c.decodeIfPresent([BlueprintErrorSpec].self, forKey: .throwsErrors) ?? []
        entityFields = try c.decodeIfPresent([BlueprintField].self, forKey: .entityFields) ?? []
        states = try c.decodeIfPresent([String].self, forKey: .states) ?? []
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeUnlessEmpty(inputs, forKey: .inputs)
        try c.encodeUnlessEmpty(outputs, forKey: .outputs)
        try c.encodeUnlessEmpty(requires, forKey: .requires)
        try c.encodeUnlessEmpty(ensures, forKey: .ensures)
        try c.encodeUnlessEmpty(invariants, forKey: .invariants)
        try c.encodeUnlessEmpty(throwsErrors, forKey: .throwsErrors)
        try c.encodeUnlessEmpty(entityFields, forKey: .entityFields)
        try c.encodeUnlessEmpty(states, forKey: .states)
    }
}

struct BlueprintField: Codable, Equatable, Sendable {
    var name: String
    var type: String                      // a PSL type: Text, Number, Boolean, UUID, Text?, List of …, or a RECORD
    var constraints: [String] = []        // primary_key, unique, non_empty, email, min_len:3 …

    init(name: String, type: String, constraints: [String] = []) { self.name = name; self.type = type; self.constraints = constraints }
    enum CodingKeys: String, CodingKey { case name, type, constraints }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "Text"
        constraints = try c.decodeIfPresent([String].self, forKey: .constraints) ?? []
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(type, forKey: .type)
        try c.encodeUnlessEmpty(constraints, forKey: .constraints)
    }
}

struct BlueprintErrorSpec: Codable, Equatable, Sendable {
    var name: String                      // DuplicateAccountError
    var when: String                      // username or email already exists
    var handling: String?                 // becomes the flow's `ERROR AT step N: …`
}

/// The interface a part offers its callers (R8), e.g. `AccountRepository.createAccount`. Either half may be left out:
/// it then comes from the part's id and role, so the names in the specs never depend on chance.
struct BlueprintExports: Codable, Equatable, Sendable {
    var interface: String?
    var operation: String?
}

/// A wire from one part to the next: what travels (`label`, `payloadType`) and what happens when the hop fails.
/// `kind` says what the wire means for the code (R1): `call` — `from` uses `to`'s interface, so it may depend on it;
/// `flow` — `from` hands its result on, so `to` may know `from`'s output but neither imports the other's insides;
/// `feedback` — a deliberate loop (a retry, a state machine), left out of the build order. Omitted, it comes from the
/// parts' tiers: a wire down or level is a call, a wire up is a flow.
struct BlueprintEdge: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, CaseIterable, Sendable { case call, flow, feedback }

    var id: String
    var from: String
    var to: String
    var fromPort: String?                 // a named port, or a decision's branch ("granted", "denied")
    var toPort: String?
    var label = ""                        // what travels ("SignupRequest")
    var payloadType: String?              // the RECORD it travels as
    var payloadFields: [BlueprintField] = []   // optional narrow per-wire RECORD fields (overrides source's outputs on fan-out)
    var errorPolicy: String?              // what happens if this hop fails
    var cancelPolicy: String?             // PSL `CANCEL AT`
    var kind: Kind?

    init(id: String? = nil, from: String, to: String, fromPort: String? = nil, toPort: String? = nil, label: String = "",
         payloadType: String? = nil, payloadFields: [BlueprintField] = [], errorPolicy: String? = nil, cancelPolicy: String? = nil, kind: Kind? = nil) {
        self.id = id ?? Self.defaultID(from: from, to: to, port: fromPort)
        self.from = from; self.to = to; self.fromPort = fromPort; self.toPort = toPort; self.label = label
        self.payloadType = payloadType; self.payloadFields = payloadFields; self.errorPolicy = errorPolicy; self.cancelPolicy = cancelPolicy; self.kind = kind
    }
    /// `e_<from>_<to>` (and the branch, when a decision has several wires to one part).
    static func defaultID(from: String, to: String, port: String?) -> String {
        "e_\(from)_\(to)" + (port.map { "_\($0)" } ?? "")
    }
    enum CodingKeys: String, CodingKey { case id, from, to, fromPort, toPort, label, payloadType, payloadFields, errorPolicy, cancelPolicy, kind }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        from = try c.decode(String.self, forKey: .from)
        to = try c.decode(String.self, forKey: .to)
        fromPort = try c.decodeIfPresent(String.self, forKey: .fromPort)
        toPort = try c.decodeIfPresent(String.self, forKey: .toPort)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? Self.defaultID(from: from, to: to, port: fromPort)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        payloadType = try c.decodeIfPresent(String.self, forKey: .payloadType)
        payloadFields = try c.decodeIfPresent([BlueprintField].self, forKey: .payloadFields) ?? []
        errorPolicy = try c.decodeIfPresent(String.self, forKey: .errorPolicy)
        cancelPolicy = try c.decodeIfPresent(String.self, forKey: .cancelPolicy)
        // An unknown kind is reported by `BlueprintGraph.problems(in:)`; here it reads as "from the tiers".
        kind = (try c.decodeIfPresent(String.self, forKey: .kind)).flatMap(Kind.init(rawValue:))
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(from, forKey: .from)
        try c.encode(to, forKey: .to)
        try c.encodeIfPresent(fromPort, forKey: .fromPort)
        try c.encodeIfPresent(toPort, forKey: .toPort)
        try c.encode(label, forKey: .label)
        try c.encodeIfPresent(payloadType, forKey: .payloadType)
        try c.encodeUnlessEmpty(payloadFields, forKey: .payloadFields)
        try c.encodeIfPresent(errorPolicy, forKey: .errorPolicy)
        try c.encodeIfPresent(cancelPolicy, forKey: .cancelPolicy)
        try c.encodeIfPresent(kind, forKey: .kind)
    }
}

/// A named flow through the blueprint (R5): what starts it and the part it enters at. Its steps are the parts reachable
/// from `entry` in build order — never a list to keep in step by hand.
struct BlueprintFlow: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var name: String
    var trigger: String
    var entry: String
}

// MARK: - ids

extension BlueprintGraph {
    /// A part's id: lowercase letters, digits and underscores, starting with a letter — it names files and PSL modules.
    static func isSlug(_ s: String) -> Bool {
        guard let f = s.unicodeScalars.first, s.count <= 64, ("a"..."z").contains(f) else { return false }
        return s.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" }
    }
    /// An id from a name: "Validate & Grant Access" → "validate_grant_access".
    static func slug(_ name: String) -> String {
        let words = name.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        var s = words.joined(separator: "_")
        if let f = s.first, !f.isLetter { s = "n_" + s }
        return s.isEmpty ? "node" : String(s.prefix(64))
    }
    /// `base` if it is free, else base_2, base_3…
    func freeID(_ base: String) -> String {
        let taken = Set(nodes.map(\.id))
        guard taken.contains(base) else { return base }
        var n = 2
        while taken.contains("\(base)_\(n)") { n += 1 }
        return "\(base)_\(n)"
    }
}

// MARK: - order

extension BlueprintGraph {
    /// The build order: Kahn's algorithm over the wires that are not `feedback`, ties broken by id, so every compiler
    /// numbers the same way and adding a part never reorders the others needlessly. `cycle` is a loop (in order, its
    /// first part repeated at the end) when there is one — the order then holds only the parts before it.
    func topologicalOrder() -> (order: [String], cycle: [String]?) {
        let ids = Set(nodes.map(\.id))
        let wires = edges.filter { $0.kind != .feedback && ids.contains($0.from) && ids.contains($0.to) && $0.from != $0.to }
        var indegree = Dictionary(uniqueKeysWithValues: ids.map { ($0, 0) })
        var next: [String: [String]] = [:]
        for e in wires { indegree[e.to, default: 0] += 1; next[e.from, default: []].append(e.to) }
        var ready = indegree.filter { $0.value == 0 }.map(\.key).sorted()
        var order: [String] = []
        while !ready.isEmpty {
            let n = ready.removeFirst()
            order.append(n)
            for m in next[n] ?? [] {
                indegree[m]! -= 1
                if indegree[m] == 0 { ready.insert(m, at: ready.firstIndex { $0 > m } ?? ready.count) }   // kept sorted
            }
        }
        guard order.count < ids.count else {
            // A self-wire that is not feedback is a loop of one.
            if let selfLoop = edges.first(where: { $0.from == $0.to && $0.kind != .feedback && ids.contains($0.from) }) {
                return (order, [selfLoop.from, selfLoop.from])
            }
            return (order, nil)
        }
        // Walk the parts left over (each has a remaining wire in) until one repeats: that is a loop.
        let left = ids.subtracting(order)
        var prev: [String: String] = [:]
        for e in wires where left.contains(e.from) && left.contains(e.to) { if prev[e.to] == nil || e.from < prev[e.to]! { prev[e.to] = e.from } }
        var walk = [left.sorted()[0]]
        var seen: Set<String> = [walk[0]]
        while let p = prev[walk.last!] {
            if seen.contains(p) { walk.append(p); break }
            walk.append(p); seen.insert(p)
        }
        let start = walk.last!
        let loop = Array(walk[walk.firstIndex(of: start)!...]).reversed()
        return (order, Array(loop))
    }

    /// The parts a flow walks through: those reachable from its entry over non-feedback wires, in build order.
    func steps(of flow: BlueprintFlow) -> [String] {
        var reach: Set<String> = [flow.entry]
        var frontier = [flow.entry]
        while let n = frontier.popLast() {
            for e in outgoing(n) where e.kind != .feedback && !reach.contains(e.to) { reach.insert(e.to); frontier.append(e.to) }
        }
        let order = topologicalOrder().order
        return order.filter(reach.contains) + reach.subtracting(order).sorted()
    }

    /// The fields of the RECORD a wire carries (R8): the wire's own `payloadFields` if given (narrow fan-out schema),
    /// else its source's `outputs` — or, when its one output IS that record, the source's `inputs`.
    func recordFields(of edge: BlueprintEdge) -> [BlueprintField] { Self.recordFields(of: edge, source: node(edge.from)) }
    static func recordFields(of edge: BlueprintEdge, source: BlueprintNode?) -> [BlueprintField] {
        if !edge.payloadFields.isEmpty { return edge.payloadFields }
        guard let src = source else { return [] }
        let type = edge.payloadType ?? edge.label
        let outs = src.contracts.outputs
        if outs.count == 1, outs[0].type == type { return src.contracts.inputs }
        return outs
    }
}

// MARK: - checking a file before it is used

extension BlueprintGraph {
    /// Every field set — the source of the keys a file may use (the `CodeFlowSpec.fullSample` pattern).
    static let fullSample = BlueprintGraph(
        project: BlueprintProjectMeta(name: "n", summary: "s", globalInvariants: ["i"], targetNotes: "t", pattern: .pipeline),
        containers: [BlueprintContainer(id: "c", name: "n", subtitle: "s", color: "#3B82F6", elevation: 1, order: 1, collapsed: true, shape: .octagon, scale: 1.2)],
        nodes: [BlueprintNode(id: "a", shapeID: "s", name: "n", intent: "i", customSystemPrompt: "p",
                              contracts: BlueprintContracts(inputs: [BlueprintField(name: "f", type: "t", constraints: ["c"])],
                                                            outputs: [BlueprintField(name: "f", type: "t", constraints: ["c"])],
                                                            requires: ["r"], ensures: ["e"], invariants: ["i"],
                                                            throwsErrors: [BlueprintErrorSpec(name: "n", when: "w", handling: "h")],
                                                            entityFields: [BlueprintField(name: "f", type: "t", constraints: ["c"])],
                                                            states: ["s"]),
                              boundPaths: ["p"], building: true, exports: BlueprintExports(interface: "i", operation: "o"),
                              lane: "l", container: "c", customShape: .torus, customColor: "#3B82F6", customScale: 1.2)],
        edges: [BlueprintEdge(id: "e", from: "a", to: "a", fromPort: "p", toPort: "p", label: "l", payloadType: "t",
                              payloadFields: [BlueprintField(name: "f", type: "t", constraints: ["c"])],
                              errorPolicy: "e", cancelPolicy: "c", kind: .call)],
        flows: [BlueprintFlow(id: "f", name: "n", trigger: "t", entry: "a")])

    /// What is wrong with `json` as a blueprint file, every problem at once; empty when it is fine. Plain `Codable`
    /// drops keys it doesn't know, so a misspelt `contract` would silently lose a part's contracts.
    static func problems(in json: [String: Any]) -> [String] {
        do {
            _ = try JSONDecoder().decode(BlueprintGraph.self, from: JSONSerialization.data(withJSONObject: json))
        } catch let DecodingError.keyNotFound(key, ctx) {
            return ["missing `\(path(ctx.codingPath + [key]))`"]
        } catch let DecodingError.typeMismatch(type, ctx) {
            return ["`\(path(ctx.codingPath))` should be \(type)"]
        } catch {
            return ["not a blueprint: \(error.localizedDescription)"]
        }
        var out: [String] = []
        let known = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(fullSample))) as? [String: Any] ?? [:]
        unknownKeys(json, known: known, at: "", into: &out)
        if let proj = json["project"] as? [String: Any], let p = proj["pattern"] as? String, BlueprintPattern(rawValue: p) == nil {
            out.append("project.pattern is “\(p)” — use \(BlueprintPattern.allCases.map(\.rawValue).joined(separator: ", ")), or leave it out")
        }
        for (i, e) in ((json["edges"] as? [[String: Any]]) ?? []).enumerated() {
            if let k = e["kind"] as? String, BlueprintEdge.Kind(rawValue: k) == nil {
                out.append("edges[\(i)].kind is “\(k)” — use \(BlueprintEdge.Kind.allCases.map(\.rawValue).joined(separator: ", ")), or leave it out")
            }
        }
        return out
    }

    private static func unknownKeys(_ value: Any, known: Any, at path: String, into out: inout [String]) {
        if let obj = value as? [String: Any], let k = known as? [String: Any] {
            for key in obj.keys.sorted() {
                let here = path.isEmpty ? key : "\(path).\(key)"
                guard let sub = k[key] else {
                    if obj[key] is NSNull { continue }
                    out.append("unknown key `\(here)` — valid \(path.isEmpty ? "at the top" : "in \(path)"): \(k.keys.sorted().joined(separator: ", "))")
                    continue
                }
                unknownKeys(obj[key]!, known: sub, at: here, into: &out)
            }
        } else if let arr = value as? [Any], let k = (known as? [Any])?.first {
            for (i, v) in arr.enumerated() { unknownKeys(v, known: k, at: "\(path)[\(i)]", into: &out) }
        }
    }

    private static func path(_ keys: [CodingKey]) -> String {
        keys.reduce("") { s, k in k.intValue.map { "\(s)[\($0)]" } ?? (s.isEmpty ? k.stringValue : "\(s).\(k.stringValue)") }
    }
}

extension KeyedEncodingContainer {
    /// Writes `value` only when it has something in it — so an absent list and an empty one read the same.
    mutating func encodeUnlessEmpty<T: Encodable & Collection>(_ value: T, forKey key: Key) throws {
        if !value.isEmpty { try encode(value, forKey: key) }
    }
}

// MARK: - naming a change (Edit ▸ Undo …)

extension BlueprintGraph {
    /// The name of one change to the blueprint, for the Undo menu and the history.
    static func describe(before b: BlueprintGraph?, after a: BlueprintGraph?) -> String {
        guard let a else { return "Remove Blueprint" }
        guard let b else { return "Start Blueprint" }
        let bn = Dictionary(b.nodes.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        let an = Dictionary(a.nodes.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        let added = a.nodes.filter { bn[$0.id] == nil }, removed = b.nodes.filter { an[$0.id] == nil }
        let be = Set(b.edges.map(\.id)), ae = Set(a.edges.map(\.id))
        if !added.isEmpty, removed.isEmpty {
            if added.count > 1 || ae.count > be.count + 1 { return "Build Blueprint (\(added.count) part\(added.count == 1 ? "" : "s"))" }
            return "Add Part “\(added[0].name)”"
        }
        if !removed.isEmpty, added.isEmpty { return removed.count == 1 ? "Delete Part “\(removed[0].name)”" : "Delete \(removed.count) Parts" }
        if added.isEmpty, removed.isEmpty {
            let newEdges = a.edges.filter { !be.contains($0.id) }, goneEdges = b.edges.filter { !ae.contains($0.id) }
            if newEdges.count == 1, goneEdges.isEmpty { return "Connect \(newEdges[0].from) → \(newEdges[0].to)" }
            if goneEdges.count == 1, newEdges.isEmpty { return "Disconnect \(goneEdges[0].from) → \(goneEdges[0].to)" }
            let changed = a.nodes.filter { bn[$0.id] != $0 }
            if changed.count == 1, newEdges.isEmpty, goneEdges.isEmpty, a.edges == b.edges, a.project == b.project, a.flows == b.flows {
                return "Edit “\(changed[0].name)”"
            }
        }
        return "Edit Blueprint"
    }
}
