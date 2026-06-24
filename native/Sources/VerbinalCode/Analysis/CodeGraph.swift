import Foundation

// Layer-0 heuristics for building a coarse code graph. These approximate the
// real call/import/effect structure well enough to be useful and are designed
// to be replaced by tree-sitter-backed analysis behind the same public seam.

// MARK: - Symbol id parsing

/// Parses a function's stable id, `"<filePath>#<name>#<occurrence>"` (see `FunctionSymbol.id`). The filePath
/// may itself contain `#` in pathological repos, so the two delimiters are taken from the RIGHT: the last `#`
/// precedes the occurrence, the one before it precedes the name. Single source of truth for splitting ids out
/// of call-edge endpoints (used by `CallGraph.confidentEdges` and `CycleDetection`).
enum SymbolID {
    /// (file, name) of a raw id, or nil if it isn't in the expected `path#name#occ` shape.
    static func parse(_ id: String) -> (file: String, name: String)? {
        guard let lastHash = id.lastIndex(of: "#") else { return nil }
        let beforeOcc = id[..<lastHash]
        guard let nameHash = beforeOcc.lastIndex(of: "#") else { return nil }
        let file = String(beforeOcc[..<nameHash])
        let name = String(beforeOcc[beforeOcc.index(after: nameHash)...])
        guard !file.isEmpty, !name.isEmpty else { return nil }
        return (file, name)
    }

    /// Just the repo-relative file path embedded in an id (the segment before the FIRST `#`). Tolerant of ids
    /// that aren't fully well-formed — callers only need the file prefix for file-level grouping.
    static func file(of id: String) -> String? {
        let f = id.prefix { $0 != "#" }
        return f.isEmpty ? nil : String(f)
    }
}

// MARK: - Call graph

/// Extracts approximate call edges by scanning each function body for textual
/// references to known function names followed by an opening parenthesis.
///
/// OVER-LINKING APPROXIMATION (important): resolution is name-only. When a call `foo()` has no same-file
/// `foo`, the edge is linked to EVERY function named `foo` across the repo (`edges(forFile:)`, the
/// `sameFile.isEmpty ? targets` branch). For a common short name (`run`, `get`, `add`) that fans one call
/// site out to N targets — manufacturing fan-in/fan-out and even file cycles that don't really exist. These
/// edges are fine for the board's *visual* arcs (an approximate "calls something named foo" cue), but they
/// must NOT drive classification. So a downstream **confidence** filter exists — `confidentEdges(_:functionsByFile:)`
/// — which drops the ambiguous cross-file edges (cross-file + target name shared by >1 function); the
/// godObject/orchestration scorer (`ConstructClassifier`) and the cycle detector (`CycleDetection`) consume
/// only the confident subset, so a 3-char-name coincidence can no longer fabricate a god object or a cycle.
/// Real edges are untouched (a same-file call, or a cross-file call to a UNIQUELY-named function, stays).
enum CallGraph {
    /// The name index + precompiled matchers, built once from all files. Extracting edges then
    /// becomes a cheap per-file operation against this — which lets the caller drive a progress bar
    /// over files instead of freezing on one opaque whole-repo call (the expensive part is the
    /// functions×matchers regex scan in `edges(forFile:)`).
    struct Index {
        let symbolsByName: [String: [FunctionSymbol]]
        let matchers: [(name: String, regex: NSRegularExpression)]
    }

    static func buildIndex(functionsByFile: [String: [FunctionSymbol]]) -> Index {
        // Index every known function by name for quick lookup.
        var symbolsByName: [String: [FunctionSymbol]] = [:]
        for (_, symbols) in functionsByFile {
            for symbol in symbols {
                symbolsByName[symbol.name, default: []].append(symbol)
            }
        }
        // A matcher per qualifying name (length >= 3 to cut noise), from the process-wide regex cache so a
        // name's `\bNAME\s*\(` isn't recompiled on every rebuild (the same names recur across saves).
        var matchers: [(name: String, regex: NSRegularExpression)] = []
        for name in symbolsByName.keys where name.count >= 3 {
            if let regex = cachedMatcher(name) { matchers.append((name, regex)) }
        }
        return Index(symbolsByName: symbolsByName, matchers: matchers)
    }

    /// Compiled `\bNAME\s*\(` matcher for a function name, memoized process-wide. `NSCache` is itself
    /// thread-safe (buildIndex runs off-main), so no lock is needed; it self-evicts under memory pressure.
    nonisolated(unsafe) private static let regexCache = NSCache<NSString, NSRegularExpression>()
    private static func cachedMatcher(_ name: String) -> NSRegularExpression? {
        let key = name as NSString
        if let r = regexCache.object(forKey: key) { return r }
        let pattern = "\\b\(NSRegularExpression.escapedPattern(for: name))\\s*\\("
        guard let r = try? NSRegularExpression(pattern: pattern) else { return nil }
        regexCache.setObject(r, forKey: key)
        return r
    }

    /// Call edges originating from one file's functions. `fromID` is always file-local, so unioning
    /// these across every file reproduces the whole-repo graph with no cross-file duplicates.
    static func edges(forFile file: String, symbols: [FunctionSymbol],
                      contentsByFile: [String: [String]], index: Index) -> [CallEdge] {
        guard let lines = contentsByFile[file] else { return [] }
        var edges = Set<CallEdge>()
        for fn in symbols {
            guard let body = bodyString(lines: lines, start: fn.startLine, end: fn.endLine) else { continue }
            let range = NSRange(body.startIndex..<body.endIndex, in: body)

            for matcher in index.matchers {
                guard matcher.regex.firstMatch(in: body, range: range) != nil else { continue }
                guard let targets = index.symbolsByName[matcher.name] else { continue }

                // Prefer same-file targets; otherwise link to ALL targets of that name (the over-linking
                // approximation documented on `CallGraph` — confident-only consumers gate it out via
                // `confidentEdges`; the visual arcs keep the full set).
                let sameFile = targets.filter { $0.filePath == fn.filePath }
                let resolved = sameFile.isEmpty ? targets : sameFile
                for target in resolved where target.id != fn.id {
                    edges.insert(CallEdge(fromID: fn.id, toID: target.id))
                }
            }
        }
        return Array(edges)
    }

    static func extract(
        functionsByFile: [String: [FunctionSymbol]],
        contentsByFile: [String: [String]]
    ) -> [CallEdge] {
        let index = buildIndex(functionsByFile: functionsByFile)
        var all: [CallEdge] = []
        for (file, symbols) in functionsByFile {
            all.append(contentsOf: edges(forFile: file, symbols: symbols,
                                         contentsByFile: contentsByFile, index: index))
        }
        return all
    }

    /// The high-confidence subset of `edges` for CLASSIFICATION/diagnostics — it drops the manufactured edges
    /// from the name-only over-linking (see the `CallGraph` doc): a CROSS-file edge whose target NAME is shared
    /// by more than one function repo-wide. Such an edge can't be trusted to point at a specific function (one
    /// call site was fanned out to every same-named target), so letting it inflate fan-in/out or close a file
    /// cycle would be a false positive. Confident edges — same-file calls, and cross-file calls to a UNIQUELY
    /// named function — are kept verbatim. Real edges are never altered; this only *filters*. The full edge set
    /// still feeds the board's visual arcs.
    static func confidentEdges(_ edges: [CallEdge], functionsByFile: [String: [FunctionSymbol]]) -> [CallEdge] {
        var nameCount: [String: Int] = [:]
        for (_, symbols) in functionsByFile {
            for s in symbols { nameCount[s.name, default: 0] += 1 }
        }
        return edges.filter { edge in
            guard let to = SymbolID.parse(edge.toID) else { return true }   // unparseable id → keep (be permissive)
            let crossFile = SymbolID.file(of: edge.fromID) != to.file
            let ambiguous = (nameCount[to.name] ?? 0) > 1
            return !(crossFile && ambiguous)                                 // drop only manufactured cross-file links
        }
    }

    /// Joins a function's body lines into a string, clamping to valid bounds.
    private static func bodyString(lines: [String], start: Int, end: Int) -> String? {
        guard !lines.isEmpty else { return nil }
        let lower = max(0, start - 1)
        let upper = min(lines.count, end)
        guard lower < upper else { return nil }
        return lines[lower..<upper].joined(separator: "\n")
    }
}

// MARK: - Imports

/// Extracts import declarations using language-specific line patterns.
enum ImportExtractor {
    static func extract(path: String, content: String) -> [ImportSpec] {
        let ext = (path as NSString).pathExtension.lowercased()
        let lines = content.components(separatedBy: .newlines)

        switch ext {
        case "swift":
            return dedup(extractSwift(lines: lines))
        case "js", "jsx", "ts", "tsx", "mjs", "cjs":
            return dedup(extractJSTS(content: content))
        case "py":
            return dedup(extractPython(lines: lines))
        default:
            return []
        }
    }

    private static func extractSwift(lines: [String]) -> [ImportSpec] {
        var specs: [ImportSpec] = []
        let regex = try? NSRegularExpression(pattern: "^\\s*import\\s+([A-Za-z_]\\w*)")
        for line in lines {
            guard let module = firstCapture(regex, in: line) else { continue }
            specs.append(ImportSpec(module: module, isExternal: true))
        }
        return specs
    }

    private static func extractJSTS(content: String) -> [ImportSpec] {
        var specs: [ImportSpec] = []
        // Matches the quoted specifier in import/require/dynamic-import forms.
        let patterns = [
            "import\\s+[^'\"]*from\\s+['\"]([^'\"]+)['\"]",   // import X from '...'
            "import\\s+['\"]([^'\"]+)['\"]",                  // import '...'
            "require\\(\\s*['\"]([^'\"]+)['\"]\\s*\\)",       // require('...')
            "import\\(\\s*['\"]([^'\"]+)['\"]\\s*\\)"         // import('...')
        ]
        let range = NSRange(content.startIndex..<content.endIndex, in: content)
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: content, range: range) {
                guard match.numberOfRanges > 1,
                      let r = Range(match.range(at: 1), in: content) else { continue }
                let spec = String(content[r])
                let isExternal = !(spec.hasPrefix(".") || spec.hasPrefix("/"))
                specs.append(ImportSpec(module: spec, isExternal: isExternal))
            }
        }
        return specs
    }

    private static func extractPython(lines: [String]) -> [ImportSpec] {
        var specs: [ImportSpec] = []
        let importRegex = try? NSRegularExpression(pattern: "^\\s*import\\s+(\\S+)")
        let fromRegex = try? NSRegularExpression(pattern: "^\\s*from\\s+(\\S+)\\s+import")

        for line in lines {
            if let captured = firstCapture(importRegex, in: line) {
                // `import a.b as c, d` -> take first comma-segment, strip `as ...`.
                let firstSegment = captured.components(separatedBy: ",").first ?? captured
                let withoutAlias = firstSegment.components(separatedBy: " as ").first ?? firstSegment
                if let module = topLevelPackage(withoutAlias.trimmingCharacters(in: .whitespaces)) {
                    specs.append(ImportSpec(module: module, isExternal: !module.hasPrefix(".")))
                }
            }
            if let captured = firstCapture(fromRegex, in: line) {
                if let module = topLevelPackage(captured) {
                    specs.append(ImportSpec(module: module, isExternal: !module.hasPrefix(".")))
                }
            }
        }
        return specs
    }

    /// Returns the top-level package component (before the first `.`),
    /// preserving a leading-dot prefix that signals a relative import.
    private static func topLevelPackage(_ raw: String) -> String? {
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix(".") { return raw }
        let top = raw.components(separatedBy: ".").first ?? raw
        return top.isEmpty ? nil : top
    }

    private static func firstCapture(_ regex: NSRegularExpression?, in line: String) -> String? {
        guard let regex else { return nil }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = regex.firstMatch(in: line, range: range),
              match.numberOfRanges > 1,
              let r = Range(match.range(at: 1), in: line) else { return nil }
        return String(line[r])
    }

    private static func dedup(_ specs: [ImportSpec]) -> [ImportSpec] {
        var seen = Set<ImportSpec>()
        var result: [ImportSpec] = []
        for spec in specs where seen.insert(spec).inserted {
            result.append(spec)
        }
        return result
    }
}

// MARK: - External effect classification

/// Classifies a function's external interactions (network, storage, etc.) by
/// scanning its body for characteristic substrings, plus user-event inference.
enum ExternalClassifier {
    static func classify(_ fn: FunctionSymbol, bodyLines: [String]) -> [ExternalRef] {
        let body = bodyLines.joined(separator: "\n")
        var refs: [ExternalRef] = []
        var seenChannels = Set<ExternalChannel>()

        func add(_ channel: ExternalChannel, outbound: Bool) {
            guard seenChannels.insert(channel).inserted else { return }
            refs.append(ExternalRef(functionID: fn.id, channel: channel, outbound: outbound))
        }

        // Inbound user-driven entry points.
        if fn.kind == .event || fn.kind == .entry {
            add(.userEvent, outbound: false)
        }

        let networkTokens = ["URLSession", "URLRequest", "dataTask", "fetch(",
                             "https://", "http://", "NWConnection", "Socket",
                             "WebSocket", "axios"]
        if containsAny(body, networkTokens) {
            add(.network, outbound: true)
        }

        let storageTokens = ["FileManager", "Data(contentsOf", ".write(to", "FileHandle",
                             "UserDefaults", "fopen", "open(", "SQLite", "CoreData", "fs."]
        if containsAny(body, storageTokens) {
            add(.storage, outbound: true)
        }

        let consoleTokens = ["print(", "NSLog", "os_log", "console.log",
                            "Logger(", "logger.", "os.Logger"]
        if containsAny(body, consoleTokens) {
            add(.console, outbound: true)
        }

        let timerTokens = ["Timer(", "asyncAfter", "setTimeout(", "setInterval(",
                          "DispatchSource.makeTimerSource", "sleep("]
        if containsAny(body, timerTokens) {
            add(.timer, outbound: true)
        }

        return refs
    }

    private static func containsAny(_ body: String, _ tokens: [String]) -> Bool {
        for token in tokens where body.contains(token) {
            return true
        }
        return false
    }
}
