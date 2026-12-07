// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// A role a blueprint part can play (spec page 02): its silhouette and colour, its tier, the PSL constructs it is
/// written in, its ports, what the linter asks of it, what it must never depend on, and the system prompt an assistant
/// is given whenever it specifies or builds a part of this role. Six are built in; more come from JSON files in
/// `.verbinal-code/shapes/` (the project's, committed) or the app's support folder (the person's own).
struct ShapeArchetype: Codable, Equatable, Sendable {
    struct Port: Codable, Equatable, Sendable {
        var name: String
        var required = false
        init(_ name: String, required: Bool = false) { self.name = name; self.required = required }
        enum CodingKeys: String, CodingKey { case name, required }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            required = try c.decodeIfPresent(Bool.self, forKey: .required) ?? false
        }
    }
    struct Ports: Codable, Equatable, Sendable {
        var `in`: [Port] = []
        var out: [Port] = []
        /// The outgoing ports are named per wire (a decision's branches), not fixed.
        var branches = false
        init(in i: [Port] = [], out o: [Port] = [], branches: Bool = false) { self.in = i; self.out = o; self.branches = branches }
        enum CodingKeys: String, CodingKey { case `in`, out, branches }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.in = try c.decodeIfPresent([Port].self, forKey: .in) ?? []
            out = try c.decodeIfPresent([Port].self, forKey: .out) ?? []
            branches = try c.decodeIfPresent(Bool.self, forKey: .branches) ?? false
        }
    }
    struct LintPolicy: Codable, Equatable, Sendable {
        var requiresIncomingEdge = false
        var requiresOutgoingEdge = false
        var requiresErrorPolicy = false
        var minOutgoingBranches = 0
        init(requiresIncomingEdge: Bool = false, requiresOutgoingEdge: Bool = false, requiresErrorPolicy: Bool = false, minOutgoingBranches: Int = 0) {
            self.requiresIncomingEdge = requiresIncomingEdge; self.requiresOutgoingEdge = requiresOutgoingEdge
            self.requiresErrorPolicy = requiresErrorPolicy; self.minOutgoingBranches = minOutgoingBranches
        }
        enum CodingKeys: String, CodingKey { case requiresIncomingEdge, requiresOutgoingEdge, requiresErrorPolicy, minOutgoingBranches }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            requiresIncomingEdge = try c.decodeIfPresent(Bool.self, forKey: .requiresIncomingEdge) ?? false
            requiresOutgoingEdge = try c.decodeIfPresent(Bool.self, forKey: .requiresOutgoingEdge) ?? false
            requiresErrorPolicy = try c.decodeIfPresent(Bool.self, forKey: .requiresErrorPolicy) ?? false
            minOutgoingBranches = try c.decodeIfPresent(Int.self, forKey: .minOutgoingBranches) ?? 0
        }
    }

    var id: String
    var displayName: String
    var glyph2D: String
    var geometry: String                  // a `ShapeCatalog.geometries` name
    var color: String                     // #RRGGBB
    var defaultElevation: Double          // its tier: 0 ground, 10 middle, 20 top (the recipes' heights)
    var defaultTag: String                // its layer: domain, application, outer…
    var summary: String                   // the one-sentence mandate shown on hover
    var pslConstructs: [String]
    var ports = Ports()
    var lintPolicy = LintPolicy()
    var neverDependsOn: [String] = []     // roles (archetype ids) a part of this role must never depend on
    var systemPrompt: String
    var pslTemplate: String?              // a custom shape's module body; the built-ins have their own emitters

    enum CodingKeys: String, CodingKey {
        case id, displayName, glyph2D, geometry, color, defaultElevation, defaultTag, summary, pslConstructs, ports, lintPolicy
        case neverDependsOn, systemPrompt, pslTemplate
        case schema = "$schema"
    }
    static let schemaID = "verbinal-code/shape-archetype/v1"

    init(id: String, displayName: String, glyph2D: String, geometry: String, color: String, defaultElevation: Double,
         defaultTag: String, summary: String, pslConstructs: [String], ports: Ports = Ports(), lintPolicy: LintPolicy = LintPolicy(),
         neverDependsOn: [String] = [], systemPrompt: String, pslTemplate: String? = nil) {
        self.id = id; self.displayName = displayName; self.glyph2D = glyph2D; self.geometry = geometry; self.color = color
        self.defaultElevation = defaultElevation; self.defaultTag = defaultTag; self.summary = summary
        self.pslConstructs = pslConstructs; self.ports = ports; self.lintPolicy = lintPolicy
        self.neverDependsOn = neverDependsOn; self.systemPrompt = systemPrompt; self.pslTemplate = pslTemplate
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? id
        glyph2D = try c.decodeIfPresent(String.self, forKey: .glyph2D) ?? "◆"
        geometry = try c.decode(String.self, forKey: .geometry)
        color = try c.decode(String.self, forKey: .color)
        defaultElevation = try c.decodeIfPresent(Double.self, forKey: .defaultElevation) ?? 0
        defaultTag = try c.decodeIfPresent(String.self, forKey: .defaultTag) ?? "domain"
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        pslConstructs = try c.decodeIfPresent([String].self, forKey: .pslConstructs) ?? []
        ports = try c.decodeIfPresent(Ports.self, forKey: .ports) ?? Ports()
        lintPolicy = try c.decodeIfPresent(LintPolicy.self, forKey: .lintPolicy) ?? LintPolicy()
        neverDependsOn = try c.decodeIfPresent([String].self, forKey: .neverDependsOn) ?? []
        systemPrompt = try c.decode(String.self, forKey: .systemPrompt)
        pslTemplate = try c.decodeIfPresent(String.self, forKey: .pslTemplate)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.schemaID, forKey: .schema)
        try c.encode(id, forKey: .id); try c.encode(displayName, forKey: .displayName); try c.encode(glyph2D, forKey: .glyph2D)
        try c.encode(geometry, forKey: .geometry); try c.encode(color, forKey: .color)
        try c.encode(defaultElevation, forKey: .defaultElevation); try c.encode(defaultTag, forKey: .defaultTag)
        try c.encode(summary, forKey: .summary); try c.encode(pslConstructs, forKey: .pslConstructs)
        try c.encode(ports, forKey: .ports); try c.encode(lintPolicy, forKey: .lintPolicy)
        try c.encode(neverDependsOn, forKey: .neverDependsOn); try c.encode(systemPrompt, forKey: .systemPrompt)
        try c.encodeIfPresent(pslTemplate, forKey: .pslTemplate)
    }

    /// The mesh it is drawn with.
    var shapeClass: ShapeClass? { ShapeCatalog.geometries[geometry] }
    /// A part of this role starts or receives a flow from outside the system (it may have no wire in).
    var isTrigger: Bool { pslConstructs.contains("TRIGGER") || pslConstructs.contains("ROUTE") }
}

/// Every role a blueprint can use: the six built in, then the person's own (the app's support folder), then the
/// project's (`.verbinal-code/shapes/`, committed) — a later one with the same id replaces an earlier one. A file that
/// can't be read stays listed with its problem (Norman: an error you can see is one you can fix), never just vanishes.
struct ShapeCatalog: Sendable {
    enum Source: Equatable, Sendable {
        case builtIn, global(String), project(String)
        var label: String {
            switch self { case .builtIn: return "built in"; case .global(let p): return p; case .project(let p): return p }
        }
    }
    struct Entry: Sendable {
        var id: String
        var archetype: ShapeArchetype?
        var source: Source
        var problem: String?
    }

    /// The meshes a role can be drawn with — every one already in the renderer (no new geometry).
    static let geometries: [String: ShapeClass] = [
        "cone": .cone, "box": .prism, "cylinder": .cylinder, "octahedron": .octahedron, "panel": .panel, "capsule": .capsule,
        "frustum": .frustum, "sphere": .sphere, "icosahedron": .icosahedron, "pyramid": .pyramid, "torus": .torus,
        "strata": .strata, "capped": .cappedPrism,
    ]
    static let projectFolder = ".verbinal-code/shapes"
    /// The person's own shapes: in the app's support folder (in the sandbox, its container — `~/.config` is out of reach).
    static var globalFolder: URL { AppContainer.supportDirectory().appendingPathComponent("shapes", isDirectory: true) }

    private(set) var entries: [Entry]
    private(set) var shapes: [String: ShapeArchetype]

    init(entries: [Entry]) {
        self.entries = entries
        var s: [String: ShapeArchetype] = [:]
        for e in entries { if let a = e.archetype { s[e.id] = a } }   // later sources replace earlier ones
        shapes = s
    }

    static let builtInOnly = ShapeCatalog(entries: builtIn.map { Entry(id: $0.id, archetype: $0, source: .builtIn, problem: nil) })

    subscript(_ id: String) -> ShapeArchetype? { shapes[id] }

    /// The roles in a stable order: the built-in six as the dock shows them, then the others by id.
    var ordered: [ShapeArchetype] {
        let core = Self.builtIn.map(\.id)
        return core.compactMap { shapes[$0] } + shapes.keys.filter { !core.contains($0) }.sorted().compactMap { shapes[$0] }
    }

    /// The catalog for a repository (nil: built-in and the person's own only).
    static func load(root: String?, globalFolder: URL? = ShapeCatalog.globalFolder) -> ShapeCatalog {
        var entries = builtIn.map { Entry(id: $0.id, archetype: $0, source: .builtIn, problem: nil) }
        if let g = globalFolder { entries += files(in: g, source: { .global($0) }) }
        if let root { entries += files(in: URL(fileURLWithPath: root).appendingPathComponent(projectFolder), source: { .project($0) }) }
        return ShapeCatalog(entries: entries)
    }

    private static func files(in dir: URL, source: (String) -> Source) -> [Entry] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
        return names.map { name in
            let path = dir.appendingPathComponent(name).path
            let fallbackID = String(name.dropLast(5))
            guard let data = FileManager.default.contents(atPath: path) else {
                return Entry(id: fallbackID, archetype: nil, source: source(path), problem: "can't be read")
            }
            do {
                let a = try JSONDecoder().decode(ShapeArchetype.self, from: data)
                let problems = Self.problems(a)
                return Entry(id: a.id, archetype: problems.isEmpty ? a : nil, source: source(path),
                             problem: problems.isEmpty ? nil : problems.joined(separator: "; "))
            } catch let DecodingError.keyNotFound(key, _) {
                return Entry(id: fallbackID, archetype: nil, source: source(path), problem: "missing `\(key.stringValue)`")
            } catch {
                return Entry(id: fallbackID, archetype: nil, source: source(path), problem: "not a shape definition (\(error.localizedDescription))")
            }
        }
    }

    /// What is wrong with a role definition; empty when it is fine.
    static func problems(_ a: ShapeArchetype) -> [String] {
        var out: [String] = []
        if !BlueprintGraph.isSlug(a.id) { out.append("id “\(a.id)” — use lowercase letters, digits and _") }
        if geometries[a.geometry] == nil { out.append("geometry “\(a.geometry)” — use \(geometries.keys.sorted().joined(separator: ", "))") }
        if !CodeFlowSpec.isHex(a.color) { out.append("color “\(a.color)” — use #RRGGBB") }
        if a.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append("systemPrompt is empty — every role carries its discipline") }
        for p in a.ports.in + a.ports.out where !BlueprintGraph.isSlug(p.name) { out.append("port “\(p.name)” — use lowercase letters, digits and _") }
        if !a.defaultElevation.isFinite { out.append("defaultElevation is not a number") }
        return out
    }

    static func encode(_ a: ShapeArchetype) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(a) + Data("\n".utf8)
    }

    /// What a wire means for the code (R1): its own `kind`, else by the tiers of the parts it joins — down or level is
    /// a call (`from` uses `to`), up is a flow (`from` hands its result on).
    func kind(of edge: BlueprintEdge, in graph: BlueprintGraph) -> BlueprintEdge.Kind {
        if let k = edge.kind { return k }
        let up = { (id: String) in graph.node(id).flatMap { self[$0.shapeID] }?.defaultElevation ?? 0 }
        return up(edge.to) <= up(edge.from) ? .call : .flow
    }
}

// MARK: - the six built-in roles (spec page 02 — the system prompts verbatim)

extension ShapeCatalog {
    static let builtIn: [ShapeArchetype] = [
        ShapeArchetype(
            id: "entry", displayName: "Entry", glyph2D: "△", geometry: "cone", color: "#F59E0B", defaultElevation: 20, defaultTag: "outer",
            summary: "Where input enters the system: a form, a route, a command or an event — parsed into a typed record.",
            pslConstructs: ["TRIGGER", "ROUTE", "COMPONENT", "RECORD"],
            ports: .init(out: [.init("payload")]),
            lintPolicy: .init(requiresOutgoingEdge: true),
            neverDependsOn: ["store"],
            systemPrompt: """
            ROLE: Boundary Entry / Intake Node (PSL: TRIGGER, ROUTE, Input COMPONENT, RECORD).
            MANDATE:
            1. Own ONLY the external boundary where input enters the system (user form submission, HTTP ROUTE, CLI command, or event TRIGGER).
            2. Parse and normalize raw input into an explicit, strongly-typed PSL RECORD (explicit nullability, trimmed strings, bounded lengths).
            3. Declare clear REQUIRES preconditions for syntactic well-formedness and emit typed InputError exceptions on malformed input.
            4. Forward the normalized payload strictly through the declared downstream INTERFACE.
            CONSTRAINTS (MUST NOT):
            - NEVER embed core business policy, authorization decisions, or direct database/repository calls here.
            - NEVER silently swallow missing fields; make defaults or rejection explicit in the contract.
            """),
        ShapeArchetype(
            id: "process", displayName: "Process", glyph2D: "▭", geometry: "box", color: "#3B82F6", defaultElevation: 10, defaultTag: "application",
            summary: "Business rules, validation and policy: pure where it can be, every outcome a typed result.",
            pslConstructs: ["FUNCTION", "SERVICE", "MIDDLEWARE", "EXCEPTION"],
            ports: .init(in: [.init("input", required: true)], out: [.init("result"), .init("error")]),
            lintPolicy: .init(requiresIncomingEdge: true, requiresErrorPolicy: true),
            neverDependsOn: ["entry", "view"],
            systemPrompt: """
            ROLE: Domain Logic, Validation & Policy Node (PSL: FUNCTION, SERVICE, MIDDLEWARE, EXCEPTION).
            MANDATE:
            1. Own pure business rules, access/authorization evaluation, validation invariants, and domain transformations.
            2. Express every behavioral guarantee via Design by Contract: REQUIRES (preconditions), ENSURES (postconditions), INVARIANT, and explicit THROWS / EXCEPTION cases.
            3. Prefer pure, deterministic functions wherever possible; isolate any required state lookups behind injected upstream/downstream INTERFACEs.
            4. Make every denial, validation failure, or edge case a first-class typed outcome — never an implicit null or generic error string.
            CONSTRAINTS (MUST NOT):
            - NEVER couple to UI rendering widgets, raw HTTP request/response objects, or concrete database driver internals.
            - NEVER mutate global state outside declared repository calls.
            """),
        ShapeArchetype(
            id: "store", displayName: "Store", glyph2D: "⌭", geometry: "cylinder", color: "#10B981", defaultElevation: 0, defaultTag: "domain",
            summary: "The data and its identity: an entity with its keys and invariants, behind a narrow repository.",
            pslConstructs: ["ENTITY", "REPOSITORY", "CONFIG", "INVARIANT"],
            ports: .init(in: [.init("command"), .init("query")], out: [.init("record"), .init("error")]),
            lintPolicy: .init(requiresIncomingEdge: true, requiresErrorPolicy: true),
            neverDependsOn: ["entry", "view"],
            systemPrompt: """
            ROLE: Persistence & Identity Store Node (PSL: ENTITY, REPOSITORY, CONFIG, INVARIANT).
            MANDATE:
            1. Own the canonical data schema (ENTITY with explicit PRIMARY KEY, field types, nullability, RELATIONs, and INDEXes).
            2. Enforce data-integrity INVARIANTs (e.g., uniqueness constraints, referential integrity, atomic writes, idempotency).
            3. Expose a narrow, capability-named REPOSITORY INTERFACE (create, findBy..., update, delete) hiding all concrete storage mechanics.
            4. Translate storage conflicts (e.g., duplicate key, not found, unavailable) into explicit domain EXCEPTIONs.
            CONSTRAINTS (MUST NOT):
            - NEVER import UI components, HTTP routing, or presentation formatting logic.
            - NEVER leak raw ORM/SQL cursor types across the module boundary.
            """),
        ShapeArchetype(
            id: "decision", displayName: "Decision", glyph2D: "◇", geometry: "octahedron", color: "#06B6D4", defaultElevation: 10, defaultTag: "application",
            summary: "Branching and routing: every outcome goes down a named branch — no silent fall-through.",
            pslConstructs: ["STATE MACHINE", "MATCH", "FLOW"],
            ports: .init(in: [.init("condition", required: true)], branches: true),
            lintPolicy: .init(minOutgoingBranches: 2),
            systemPrompt: """
            ROLE: Branching, Routing & State Transition Node (PSL: STATE MACHINE, MATCH, FLOW).
            MANDATE:
            1. Own explicit control-flow routing, state transitions, and exhaustive outcome dispatch across named branches.
            2. Guarantee exhaustiveness: every possible input variant or state MUST map to an explicit outgoing branch (zero silent fallthroughs or dead ends).
            3. Document guard conditions cleanly (MATCH variants or STATE MACHINE TRANSITION: from -> to WHEN condition DO action).
            CONSTRAINTS (MUST NOT):
            - NEVER hide side effects, network calls, or persistence mutations inside a branch predicate.
            - Keep routing logic transparent, flat, and independently unit-testable.
            """),
        ShapeArchetype(
            id: "view", displayName: "View", glyph2D: "▯", geometry: "panel", color: "#8B5CF6", defaultElevation: 20, defaultTag: "outer",
            summary: "What the person sees: its states (loading, empty, success, error) and the actions it sends on.",
            pslConstructs: ["COMPONENT", "STATE", "DERIVED", "HANDLER", "RENDER"],
            ports: .init(in: [.init("state")], out: [.init("action")]),
            neverDependsOn: ["store"],
            systemPrompt: """
            ROLE: Reactive Presentation / View Node (PSL: COMPONENT, STATE, DERIVED, EFFECT, HANDLER, RENDER).
            MANDATE:
            1. Own visual presentation, local UI STATE, DERIVED display values, and user interaction HANDLERs.
            2. Explicitly specify all UI states: loading, empty, success, and error (Norman: visible feedback for every system state).
            3. Dispatch user intent outward strictly via typed actions/callbacks to declared upstream/downstream contracts.
            CONSTRAINTS (MUST NOT):
            - NEVER query databases, enforce security-critical authorization solely client-side, or embed business invariants duplicated from Process/Store nodes.
            """),
        ShapeArchetype(
            id: "external", displayName: "External", glyph2D: "⬭", geometry: "capsule", color: "#EC4899", defaultElevation: 20, defaultTag: "outer",
            summary: "A system outside this one — an API, a gateway, a broker — behind a small interface that can be mocked.",
            pslConstructs: ["SERVICE", "STREAM", "INTERFACE", "EXCEPTION"],
            ports: .init(in: [.init("request")], out: [.init("response"), .init("failure")]),
            lintPolicy: .init(requiresErrorPolicy: true),
            neverDependsOn: ["entry", "view"],
            systemPrompt: """
            ROLE: External System Boundary Node (PSL: External SERVICE, STREAM, INTERFACE, EXCEPTION).
            MANDATE:
            1. Wrap third-party APIs, identity providers, email/SMS gateways, webhooks, or message brokers behind a minimal, mockable INTERFACE.
            2. Declare explicit operational contracts: timeout bounds, retry/idempotency policy, rate-limit behavior, and ERROR AT / CANCEL AT fallback handling.
            3. Isolate external payload schemas via anti-corruption mapping into internal PSL RECORDs.
            CONSTRAINTS (MUST NOT):
            - NEVER leak third-party SDK types or raw HTTP responses into Domain/Process nodes.
            - NEVER hardcode secrets or endpoints; bind them via PSL CONFIG declarations.
            """),
    ]

    /// Architectural shape packs that projects can register in one step (`.verbinal-code/shapes/*.json`) so real
    /// engineering concepts (Frontend Routes, Backend Middleware, HTTP Endpoints, Client State) render with distinct
    /// silhouettes and disciplines alongside the 6 universal core roles.
    static func shapePack(named id: String) -> [ShapeArchetype]? {
        switch id.lowercased() {
        case "web_fullstack", "web", "fullstack": return webFullStackPack
        default: return nil
        }
    }

    static let availableShapePacks: [(id: String, name: String, roles: [String])] = [
        ("web_fullstack", "Web Full-Stack (Routes · Client State · Middleware · Endpoints)",
         ["route", "client_state", "middleware", "endpoint"]),
    ]

    static let webFullStackPack: [ShapeArchetype] = [
        ShapeArchetype(
            id: "route", displayName: "Route", glyph2D: "⌘", geometry: "panel", color: "#A855F7", defaultElevation: 20, defaultTag: "outer",
            summary: "A frontend URL route / page (e.g. /, /posts/:slug, /login, /studio) with its UI states and user actions.",
            pslConstructs: ["ROUTE", "COMPONENT", "STATE", "HANDLER", "RENDER"],
            ports: .init(in: [.init("params")], out: [.init("action")]),
            neverDependsOn: ["store"],
            systemPrompt: """
            ROLE: Frontend URL Route / Page Component (PSL: ROUTE, COMPONENT, STATE, HANDLER, RENDER).
            MANDATE:
            1. Own one explicit client URL route (path, params, layout) and its complete UI states (loading, empty, success, error).
            2. Dispatch user mutations and queries through typed frontend client/state hooks — never raw ad-hoc fetch calls duplicated across pages.
            3. Enforce client-side route guards for UX affordance only; backend middleware and services remain authoritative for security.
            CONSTRAINTS (MUST NOT):
            - NEVER import backend modules, database repositories, or signing secrets.
            """),
        ShapeArchetype(
            id: "client_state", displayName: "Client State", glyph2D: "◎", geometry: "torus", color: "#6366F1", defaultElevation: 20, defaultTag: "outer",
            summary: "Frontend state store, session context, or typed HTTP API client bridging Routes to Backend Endpoints.",
            pslConstructs: ["STATE", "SERVICE", "INTERFACE", "RECORD"],
            ports: .init(in: [.init("action")], out: [.init("request"), .init("state")]),
            lintPolicy: .init(requiresErrorPolicy: true),
            neverDependsOn: ["store"],
            systemPrompt: """
            ROLE: Frontend State & Typed API Client Boundary (PSL: STATE, SERVICE, INTERFACE, RECORD).
            MANDATE:
            1. Own client auth session hydration, query caching/invalidation, and strongly-typed HTTP transport to backend endpoints.
            2. Attach auth credentials consistently and normalize RFC 7807 ProblemDetails / 401/403/404/409 responses into typed frontend error objects.
            CONSTRAINTS (MUST NOT):
            - NEVER persist plaintext passwords or duplicate authoritative backend business invariants.
            """),
        ShapeArchetype(
            id: "middleware", displayName: "Middleware", glyph2D: "⛨", geometry: "strata", color: "#F59E0B", defaultElevation: 10, defaultTag: "outer",
            summary: "A backend HTTP pipeline stage (CORS, JWT Auth, Rate Limiting, ProblemDetails Error Handling) intercepting requests before endpoints.",
            pslConstructs: ["MIDDLEWARE", "FUNCTION", "EXCEPTION"],
            ports: .init(in: [.init("request", required: true)], out: [.init("next"), .init("reject")]),
            lintPolicy: .init(requiresErrorPolicy: true),
            neverDependsOn: ["store", "view", "route"],
            systemPrompt: """
            ROLE: Backend HTTP Pipeline Middleware (PSL: MIDDLEWARE, FUNCTION, EXCEPTION).
            MANDATE:
            1. Own a single cross-cutting HTTP pipeline concern (e.g. JWT token verification & principal attachment, RFC 7807 exception mapping, CORS, request correlation).
            2. Short-circuit invalid/unauthenticated requests cleanly with explicit status codes, or forward enriched context to the next stage.
            CONSTRAINTS (MUST NOT):
            - NEVER embed domain entity persistence or business CRUD logic inside HTTP middleware.
            """),
        ShapeArchetype(
            id: "endpoint", displayName: "Endpoint", glyph2D: "⟐", geometry: "pyramid", color: "#0EA5E9", defaultElevation: 10, defaultTag: "outer",
            summary: "A backend HTTP API endpoint group (e.g. /api/auth/*, /api/posts/*) parsing DTOs and mapping domain outcomes to HTTP status codes.",
            pslConstructs: ["ROUTE", "TRIGGER", "RECORD", "EXCEPTION"],
            ports: .init(in: [.init("http")], out: [.init("command")]),
            lintPolicy: .init(requiresOutgoingEdge: true, requiresErrorPolicy: true),
            neverDependsOn: ["store"],
            systemPrompt: """
            ROLE: Backend HTTP API Endpoint Group (PSL: ROUTE, TRIGGER, RECORD, EXCEPTION).
            MANDATE:
            1. Map concrete HTTP verbs and paths to strongly-typed request/response DTOs and invoke declared application services.
            2. Translate domain Result/Error outcomes cleanly to exact HTTP status codes (200/201/204/400/401/403/404/409) and RFC 7807 ProblemDetails.
            CONSTRAINTS (MUST NOT):
            - NEVER call repositories/DbContext directly or embed domain invariants inside endpoint handlers.
            """),
    ]
}
