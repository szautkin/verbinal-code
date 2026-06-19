import simd

/// The architectural *paradigm* a module follows (the shape grammar's second channel: hue = paradigm,
/// arc-dec/repo-to-3d-shape-grammar.md §5). Recovered per top-level module from its construct mix + folder
/// and import idioms. `neutral` (grey) is the honest default — most modules don't strongly fingerprint as
/// any one paradigm, and the grammar says so rather than guessing.
enum Paradigm: String, Codable, CaseIterable, Sendable {
    case onion, mvu, otp, realtime, dataflow, neutral

    /// Paradigm → hue (the doc's palette).
    var hue: SIMD3<Float> {
        switch self {
        case .onion:    return SIMD3(0.42, 0.40, 0.85)   // indigo
        case .mvu:      return SIMD3(0.80, 0.45, 0.85)   // orchid
        case .otp:      return SIMD3(0.30, 0.78, 0.82)   // aqua
        case .realtime: return SIMD3(0.95, 0.62, 0.22)   // amber
        case .dataflow: return SIMD3(0.62, 0.85, 0.30)   // lime
        case .neutral:  return SIMD3(0.62, 0.64, 0.68)   // grey
        }
    }
    var label: String { rawValue }
}

enum ParadigmClassifier {
    /// The top-level module (first path component) a file belongs to — the same partition the plate layout
    /// uses, so paradigm hue and plate separation agree.
    static func module(of path: String) -> String {
        path.contains("/") ? String(path.prefix(while: { $0 != "/" })) : "·root"
    }

    private struct Signals {
        var constructs: [Construct: Int] = [:]
        var folders: Set<String> = []
        var imports: Set<String> = []
    }

    /// Paradigm per top-level module, from the construct mix + folder / import idioms. Deterministic.
    static func classifyModules(functionsByFile: [String: [FunctionSymbol]],
                                importsByFile: [String: [ImportSpec]],
                                classifications: [String: Classification]) -> [String: Paradigm] {
        var byModule: [String: Signals] = [:]
        for (path, fns) in functionsByFile {
            let mod = module(of: path)
            var sig = byModule[mod] ?? Signals()
            for tok in path.lowercased().components(separatedBy: "/") where !tok.isEmpty { sig.folders.insert(tok) }
            for fn in fns { if let c = classifications[fn.id]?.construct { sig.constructs[c, default: 0] += 1 } }
            byModule[mod] = sig
        }
        for (path, imps) in importsByFile {
            let mod = module(of: path)
            var sig = byModule[mod] ?? Signals()
            for i in imps { sig.imports.insert(i.module.lowercased()) }
            byModule[mod] = sig
        }
        return byModule.mapValues(score)
    }

    private static func score(_ sig: Signals) -> Paradigm {
        func n(_ c: Construct) -> Double { Double(sig.constructs[c] ?? 0) }
        func folder(_ words: Set<String>) -> Double { sig.folders.isDisjoint(with: words) ? 0 : 1 }
        func imp(_ words: Set<String>) -> Double { sig.imports.isDisjoint(with: words) ? 0 : 1 }

        // Accumulated stepwise (long mixed-arithmetic expressions blow up Swift's type-checker).
        var mvu = n(.reducer) * 1.5
        mvu += n(.component)
        mvu += folder(["reducers", "store", "stores", "state", "viewmodels", "mvu"]) * 2
        mvu += imp(["swiftui", "redux", "elm", "composablearchitecture"]) * 1.5

        var onion = n(.port) * 1.5
        onion += n(.adapter) * 1.2
        onion += n(.useCase) * 1.2
        onion += n(.entity) * 0.8
        onion += folder(["domain", "usecases", "usecase", "ports", "adapters", "infrastructure", "application"]) * 2

        var otp = n(.actor) * 2
        otp += folder(["actors", "agents", "otp", "supervisors"]) * 2
        otp += imp(["distributed"])

        var realtime = n(.isr) * 2
        realtime += folder(["isr", "interrupts", "irq", "drivers", "rtos"]) * 2

        var dataflow = n(.adapter)
        dataflow += n(.eventLog) * 0.8
        dataflow += folder(["streams", "pipeline", "pipelines", "flow", "dataflow", "rx"]) * 2
        dataflow += imp(["rxswift", "combine", "reactiveswift"]) * 1.5

        let s: [Paradigm: Double] = [.mvu: mvu, .onion: onion, .otp: otp, .realtime: realtime, .dataflow: dataflow]
        // Deterministic argmax over the non-neutral paradigms (strict `>` → ties go to the earlier allCases
        // entry); below the threshold → neutral (the honest default).
        var best: Paradigm = .neutral
        var bestScore = 0.0
        for p in Paradigm.allCases where p != .neutral {
            let sc = s[p] ?? 0
            if sc > bestScore { bestScore = sc; best = p }
        }
        return bestScore >= 2.5 ? best : .neutral
    }
}
