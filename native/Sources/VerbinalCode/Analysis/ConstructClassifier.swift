import Foundation

/// The architectural role a function plays, recovered heuristically from the program graph — the shape
/// grammar's classification layer (arc-dec/repo-to-3d-shape-grammar.md §3). Each construct maps to ONE base
/// shape via `shape` (§4 role-isomorphism: same role ⇒ same shape). Deterministic: same graph in, same
/// labels out — a hard requirement for stable, trustworthy visuals.
enum Construct: String, Codable, CaseIterable, Sendable {
    case reducer, valueObject, factory, entity, useCase, port, adapter
    case handler, entryPoint, godObject, isr, eventLog, actor, component, plain

    /// Role → base shape (the grammar mapping). `plain` (unclassified) keeps the box.
    var shape: ShapeClass {
        switch self {
        case .reducer:     return .octahedron
        case .valueObject: return .icosahedron
        case .factory:     return .frustum
        case .entity:      return .sphere
        case .useCase:     return .cylinder
        case .port:        return .torus
        case .adapter:     return .cone
        case .handler:     return .cappedPrism
        case .entryPoint:  return .pyramid
        case .godObject:   return .spikedSphere
        case .isr:         return .shard
        case .eventLog:    return .strata
        case .actor:       return .capsule
        case .component:   return .panel
        case .plain:       return .prism
        }
    }

    var label: String { rawValue }

    /// The roles the legend offers a per-construct style row for: every case except `.plain`, which is the
    /// unclassified default box (styled at the category level, not as a recovered role). Lives here, next to
    /// the enum, so the Legend panel reads a named list instead of filtering `allCases` inside its body —
    /// and so the "everything but plain" rule is one testable place.
    static let assignableRoles: [Construct] = allCases.filter { $0 != .plain }
}

/// One function's classification: its recovered role + a confidence in [0,1] that drives opacity (the
/// grammar's "heuristic honesty" — faint when unsure).
struct Classification: Equatable, Sendable {
    var construct: Construct
    var confidence: Double
}

/// Features extracted for one function from the analysis + call graph.
struct ConstructFeatures {
    var loc: Int
    var fanIn: Int                       // callers
    var fanOut: Int                      // callees
    var isAsync: Bool
    var kind: FunctionKind
    var effects: Set<ExternalChannel>
    var nameTokens: [String]             // lowercased, camelCase/underscore split
    var folderTokens: Set<String>        // path-component names, lowercased

    func nameStartsWithAny(_ verbs: Set<String>) -> Bool { nameTokens.first.map(verbs.contains) ?? false }
    func nameHasAny(_ words: Set<String>) -> Bool { !Set(nameTokens).isDisjoint(with: words) }
    func inFolder(_ names: Set<String>) -> Bool { !folderTokens.isDisjoint(with: names) }
}

enum ConstructClassifier {

    /// Named cut-offs + weights for `classify`, gathered so the scoring is tunable in one place rather than
    /// sprinkled as bare literals. Structural thresholds are call-graph degrees; weights are score increments.
    private enum Score {
        // Structural degree thresholds (fan-in = callers, fan-out = callees).
        static let moderateFanOut = 5         // enough callees to look like orchestration
        static let strongFanOut = 8           // unmistakable orchestration (classifies on its own)
        static let godObjectFanIn = 6         // a hub is heavily depended-ON …
        static let godObjectFanOut = 6        // … AND branches out heavily
        static let largeLOC = 80              // a big body that, with high fan-out, reads as a god object
        // Orchestration weights — `strong` is the OLD cumulative (moderate+strong) value, preserved exactly.
        static let moderateOrchestration = 1.5
        static let strongOrchestration = 3.0
        static let godObjectHub = 3.0         // fan-in AND fan-out both high
        static let godObjectLarge = 1.5       // large LOC + strong fan-out
        // Decision + confidence.
        static let classifyFloor = 2.0        // top score must clear this, else `plain`
        static let plainConfidence = 0.25     // faint default box
        static let strengthNormalizer = 4.0   // score that maps to full "strength"
        static let confidenceBase = 0.30      // floor once classified
        static let strengthWeight = 0.45      // weight of absolute evidence
        static let marginWeight = 0.25        // weight of the gap to the runner-up
    }

    /// Classify every function in the analysis. Fan-in/out come from `callEdges`, effects from the I/O scan.
    static func classifyAll(functionsByFile: [String: [FunctionSymbol]],
                            callEdges: [CallEdge],
                            externalRefs: [ExternalRef]) -> [String: Classification] {
        // Fan-in/out (which drive the orchestration + godObject signals) are counted from the CONFIDENT edge
        // subset only — the name-only over-linking (`CallGraph` doc) otherwise fabricates fan via a 3-char-name
        // coincidence and manufactures a god object. Real edges are untouched; this just filters the count.
        let confident = CallGraph.confidentEdges(callEdges, functionsByFile: functionsByFile)
        var fanOut: [String: Int] = [:], fanIn: [String: Int] = [:]
        for e in confident { fanOut[e.fromID, default: 0] += 1; fanIn[e.toID, default: 0] += 1 }
        var effectsBy: [String: Set<ExternalChannel>] = [:]
        for r in externalRefs { effectsBy[r.functionID, default: []].insert(r.channel) }

        var out: [String: Classification] = [:]
        for fns in functionsByFile.values {
            for fn in fns {
                let feats = features(fn, fanIn: fanIn[fn.id] ?? 0, fanOut: fanOut[fn.id] ?? 0,
                                     effects: effectsBy[fn.id] ?? [])
                out[fn.id] = classify(feats)
            }
        }
        return out
    }

    static func features(_ fn: FunctionSymbol, fanIn: Int, fanOut: Int,
                         effects: Set<ExternalChannel>) -> ConstructFeatures {
        let folder = (fn.filePath as NSString).deletingLastPathComponent
            .components(separatedBy: "/").map { $0.lowercased() }.filter { !$0.isEmpty }
        return ConstructFeatures(loc: fn.loc, fanIn: fanIn, fanOut: fanOut, isAsync: fn.isAsync,
                                 kind: fn.kind, effects: effects,
                                 nameTokens: tokenize(fn.name), folderTokens: Set(folder))
    }

    /// Split an identifier into lowercased word tokens (camelCase + snake/kebab case).
    static func tokenize(_ name: String) -> [String] {
        var tokens: [String] = [], current = ""
        for ch in name {
            if ch == "_" || ch == "-" {
                if !current.isEmpty { tokens.append(current.lowercased()); current = "" }
            } else if ch.isUppercase {
                if !current.isEmpty { tokens.append(current.lowercased()) }
                current = String(ch)
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { tokens.append(current.lowercased()) }
        return tokens
    }

    /// Score every construct from the feature vector, then argmax with a deterministic tie-break (by
    /// `Construct.allCases` order). Below the threshold → `plain` (a faint default box). Confidence clears a
    /// floor on classification and grows with the margin over the runner-up.
    static func classify(_ f: ConstructFeatures) -> Classification {
        var s: [Construct: Double] = [:]
        func add(_ c: Construct, _ w: Double) { s[c, default: 0] += w }

        // Name-lexicon signals (leading-verb convention). The handler/factory verb tables are shared with the
        // function extractor (`RoleLexicon`) so the two layers agree on the same vocabulary; the classifier
        // additionally treats `init` as a factory verb (Swift initializers).
        if f.nameStartsWithAny(Set(RoleLexicon.handlerVerbs)) || f.nameHasAny(["handler", "listener", "callback"]) { add(.handler, 2) }
        if f.kind == .event { add(.handler, 2) }
        if f.nameStartsWithAny(Set(RoleLexicon.factoryVerbs + ["init"])) || f.kind == .factory { add(.factory, 2) }
        if f.nameStartsWithAny(["reduce", "apply", "fold", "compute", "calc", "transform", "next", "step", "derive"]) { add(.reducer, 2) }
        if f.nameStartsWithAny(["to", "from", "convert", "adapt", "wrap", "map", "parse", "serialize", "decode", "encode"]) { add(.adapter, 2) }
        if f.nameStartsWithAny(["of", "with", "value"]) { add(.valueObject, 1) }
        if f.nameStartsWithAny(["get", "set", "load", "save", "fetch", "find", "update", "delete", "store"]) { add(.entity, 1.5) }
        if f.nameStartsWithAny(["emit", "publish", "append", "record", "log", "dispatch", "commit"]) { add(.eventLog, 2) }
        if f.nameStartsWithAny(["send", "request", "call", "invoke", "connect", "subscribe"]) { add(.port, 1.5) }
        if f.nameTokens == ["main"] { add(.entryPoint, 2.5) }

        // Folder-role signals.
        if f.inFolder(["reducers", "reducer", "state"]) { add(.reducer, 1.5) }
        if f.inFolder(["factories", "factory", "builders"]) { add(.factory, 1.5) }
        if f.inFolder(["models", "model", "entities", "entity", "domain"]) { add(.entity, 1.5) }
        if f.inFolder(["usecases", "usecase", "services", "service", "controllers", "controller", "interactors"]) { add(.useCase, 1.5) }
        if f.inFolder(["ports", "port", "api", "apis", "interfaces", "protocols", "contracts"]) { add(.port, 1.5) }
        if f.inFolder(["adapters", "adapter", "mappers", "gateways", "infra", "infrastructure"]) { add(.adapter, 1.5) }
        if f.inFolder(["handlers", "handler", "events", "listeners"]) { add(.handler, 1.5) }
        if f.inFolder(["valueobjects", "values", "vo"]) { add(.valueObject, 1.5) }
        if f.inFolder(["actors", "actor", "agents"]) { add(.actor, 1.5) }
        if f.inFolder(["components", "views", "ui", "widgets"]) { add(.component, 1.5) }
        if f.inFolder(["interrupts", "isr", "irq", "drivers"]) { add(.isr, 1.5) }
        if f.inFolder(["store", "stores", "journal", "eventstore"]) { add(.eventLog, 1) }

        // Structural / effect signals.
        if f.kind == .pure { add(.reducer, 1); add(.valueObject, 0.5) }
        if f.kind == .component { add(.component, 2) }
        if f.kind == .entry { add(.entryPoint, 2.5) }
        if f.isAsync { add(.port, 0.5); add(.actor, 0.5) }
        if f.effects.contains(.timer) { add(.isr, 1.5) }
        if f.effects.contains(.network) { add(.port, 1); add(.adapter, 0.5) }
        if f.effects.contains(.storage) { add(.entity, 0.5); add(.eventLog, 0.5) }
        // Orchestration by fan-out — one graded rule (was two cumulative `>=5`/`>=8` rules adding 1.5 each):
        // 5..7 callees → moderate (1.5), 8+ → strong (3.0, the old cumulative total → classifies on its own).
        if f.fanOut >= Score.moderateFanOut && f.kind != .pure {
            add(.useCase, f.fanOut >= Score.strongFanOut ? Score.strongOrchestration : Score.moderateOrchestration)
        }
        if f.fanIn >= Score.godObjectFanIn && f.fanOut >= Score.godObjectFanOut { add(.godObject, Score.godObjectHub) }
        if f.loc >= Score.largeLOC && f.fanOut >= Score.strongFanOut { add(.godObject, Score.godObjectLarge) }

        // Deterministic argmax (ties broken by allCases order).
        let ranked = Construct.allCases.enumerated()
            .map { (construct: $0.element, score: s[$0.element] ?? 0, idx: $0.offset) }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.idx < $1.idx }
        let top = ranked[0]
        guard top.score >= Score.classifyFloor else { return Classification(construct: .plain, confidence: Score.plainConfidence) }
        let second = ranked.count > 1 ? ranked[1].score : 0
        // Confidence weighs BOTH absolute strength (how much evidence) and margin (how clear the winner) —
        // so a lone weak-but-unambiguous signal isn't over-trusted just for lacking a runner-up.
        let strength = min(1.0, top.score / Score.strengthNormalizer)
        let margin = (top.score - second) / top.score
        return Classification(construct: top.construct,
                              confidence: min(1.0, Score.confidenceBase + Score.strengthWeight * strength + Score.marginWeight * margin))
    }
}
