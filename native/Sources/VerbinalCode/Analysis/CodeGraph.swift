import Foundation

// MARK: - Deterministic parallel map

/// The one primitive the analyze pipeline's embarrassingly-parallel per-file loops are built on. It runs a
/// PURE transform over `inputs` on `DispatchQueue.concurrentPerform` (all cores), but the result is identical
/// regardless of thread scheduling: each input `i` writes ONLY into its own slot `out[i]`, so the returned
/// array is in INPUT ORDER, never finish order. The caller passes inputs in a stable (e.g. sorted) order, so a
/// serial walk and a parallel walk produce byte-identical output.
///
/// SAFETY — why raw, not `Array` subscript: a Swift `Array`'s subscript SETTER does uniqueness / CoW
/// bookkeeping on the shared backing buffer, which is NOT safe to invoke concurrently even for disjoint
/// indices (it raced → SIGABRT under `-c release`). So the destination is a manually-allocated
/// `UnsafeMutableBufferPointer<Out>` whose base address is fixed for the whole region; each iteration calls
/// `initializeElement(at:i:)` EXACTLY once on its own `i` — distinct addresses, no refcount/CoW on a shared
/// header, no two iterations touching one element ⇒ genuinely race-free. The buffer is then handed to
/// `Array(unsafeUninitializedCapacity:)` (moved, not copied). Below a small threshold it stays serial — the
/// dispatch + allocation overhead isn't worth it for a handful of files.
enum ParallelMerge {
    /// `out[i] = transform(inputs[i])`, computed across cores, returned in input order. `transform` must be a
    /// pure function of its argument (no shared mutable state) — the whole point is order-/schedule-independence.
    static func map<In, Out>(_ inputs: [In], minParallel: Int = 8,
                             _ transform: @Sendable (In) -> Out) -> [Out] {
        let n = inputs.count
        guard n > 0 else { return [] }
        guard n >= minParallel else { return inputs.map(transform) }      // serial for tiny inputs

        let raw = UnsafeMutableBufferPointer<Out>.allocate(capacity: n)
        defer { raw.deallocate() }
        // `nonisolated(unsafe)` documents the deliberate, race-free fill: a fixed base address, one
        // `initializeElement` per disjoint index. The Swift-5 mode doesn't enforce it; this states the invariant.
        nonisolated(unsafe) let dst = raw
        nonisolated(unsafe) let src = inputs
        DispatchQueue.concurrentPerform(iterations: n) { i in
            dst.initializeElement(at: i, to: transform(src[i]))
        }
        // Move the fully-initialised storage into a Swift Array (copies element bitwise; we then deallocate raw).
        return Array(unsafeUninitializedCapacity: n) { buf, count in
            _ = buf.moveInitialize(fromContentsOf: raw)
            count = n
        }
    }
}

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

    /// The repo-relative file path embedded in an id — delegates to the canonical NodeID decode so
    /// this and NodeID.fileOf can't disagree on a '#'-containing path (one codec, per the round-trip
    /// contract). Falls back to the before-first-'#' prefix for a bare (non-file:/fn:) id.
    static func file(of id: String) -> String? {
        if let p = parse(id) { return p.file }   // RIGHTMOST split — agrees with parse on '#'-containing paths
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
    /// The name index, built once from all files. Extracting edges then becomes a cheap per-file
    /// operation against this — which lets the caller drive a progress bar over files instead of
    /// freezing on one opaque whole-repo call.
    ///
    /// `qualifyingNames` is the set of function names that can be a call TARGET: exactly those of
    /// length >= 3 (the noise cut). It is the tokenize-once successor to the old per-name regex
    /// matcher list — `edges(forFile:)` now walks each body ONCE collecting `name(`-shaped identifier
    /// runs and intersects them with this set, instead of testing every body against a `\bNAME\s*\(`
    /// matcher per qualifying name (the old O(functions × distinct-names) scan).
    struct Index {
        let symbolsByName: [String: [FunctionSymbol]]
        let qualifyingNames: Set<String>
    }

    static func buildIndex(functionsByFile: [String: [FunctionSymbol]]) -> Index {
        // Index every known function by name for quick lookup.
        var symbolsByName: [String: [FunctionSymbol]] = [:]
        for (_, symbols) in functionsByFile {
            for symbol in symbols {
                symbolsByName[symbol.name, default: []].append(symbol)
            }
        }
        // The names that qualify as a call target (length >= 3 to cut noise) — same predicate the old
        // matcher list used (`where name.count >= 3`). `name.count` is the grapheme count, kept exactly
        // so a combining-mark name behaves identically to before.
        var qualifyingNames = Set<String>()
        for name in symbolsByName.keys where name.count >= 3 { qualifyingNames.insert(name) }
        return Index(symbolsByName: symbolsByName, qualifyingNames: qualifyingNames)
    }

    /// True for a Unicode scalar in ICU's `\w` word class — the boundary alphabet the old `\b…` matcher
    /// used. ASCII fast path first (`[0-9A-Za-z_]`), else Alphabetic / Mark / decimal-digit / connector
    /// punctuation / ZWJ-ZWNJ. Verified byte-identical to `\w` for all real source (the sole ICU divergence
    /// is a handful of irregular Apple transcoding-hint code points in U+F870..F8FF, which cannot occur in a
    /// function identifier). Determines maximal identifier runs so a token like `running` never matches `run`.
    @inline(__always) private static func isWordScalar(_ u: Unicode.Scalar) -> Bool {
        let v = u.value
        if v < 0x80 { return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 95 }
        let p = u.properties
        if p.isAlphabetic { return true }
        switch p.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber, .connectorPunctuation: return true
        default: break
        }
        return v == 0x200C || v == 0x200D
    }

    /// True for a Unicode scalar in ICU's `\s` whitespace class — the `\s*` the old matcher skipped between
    /// `NAME` and `(`. ASCII fast path (space + `\t\n\v\f\r`), then NEL / NBSP and the Zs/Zl/Zp separators.
    /// Verified byte-identical to `\s` across the full Unicode range. Because the body is the function's lines
    /// joined by `\n`, this class includes that `\n` — so a `name` that is the LAST token on its row and a `(`
    /// at the start of the NEXT row still match (the regex `\s*` spanned the newline; the walk spans it too).
    @inline(__always) private static func isSpaceScalar(_ u: Unicode.Scalar) -> Bool {
        let v = u.value
        if v < 0x80 { return v == 0x20 || (v >= 0x09 && v <= 0x0D) }
        if v == 0x85 || v == 0xA0 { return true }
        switch u.properties.generalCategory {
        case .spaceSeparator, .lineSeparator, .paragraphSeparator: return true
        default: return false
        }
    }

    /// The distinct qualifying call-target names referenced (as `name(`) anywhere in `body`. ONE pass over the
    /// body's scalars: each maximal word-run that is a known qualifying name and is immediately followed —
    /// skipping `\s` (incl. newlines) — by `(` is collected. This is the tokenize-once replacement for testing
    /// the body against every name's `\bNAME\s*\(` regex; it yields the identical name set by construction
    /// (`\b` ⇔ run is maximal; the `\s*\(` tail ⇔ next non-space scalar is `(`).
    static func calledNames(in body: String, qualifyingNames: Set<String>) -> Set<String> {
        var found = Set<String>()
        let scalars = Array(body.unicodeScalars)
        let n = scalars.count
        var i = 0
        while i < n {
            guard isWordScalar(scalars[i]) else { i += 1; continue }
            let start = i
            i += 1
            while i < n && isWordScalar(scalars[i]) { i += 1 }      // maximal run ⇒ left/right \b both hold
            // Cheap early-out: a qualifying name is >= 3 graphemes, hence >= 3 scalars, so a shorter run can't
            // be one (and we avoid materialising the String). The authoritative gate is the set membership below.
            guard i - start >= 3 else { continue }
            var j = i
            while j < n && isSpaceScalar(scalars[j]) { j += 1 }     // \s*
            guard j < n && scalars[j] == "(" else { continue }      // \(
            let name = String(String.UnicodeScalarView(scalars[start..<i]))
            if qualifyingNames.contains(name) { found.insert(name) }
        }
        return found
    }

    /// Call edges originating from one file's functions. `fromID` is always file-local, so unioning
    /// these across every file reproduces the whole-repo graph with no cross-file duplicates.
    static func edges(forFile file: String, symbols: [FunctionSymbol],
                      contentsByFile: [String: [String]], index: Index) -> [CallEdge] {
        guard let lines = contentsByFile[file] else { return [] }
        var edges = Set<CallEdge>()
        for fn in symbols {
            guard let body = bodyString(lines: lines, start: fn.startLine, end: fn.endLine) else { continue }

            for name in calledNames(in: body, qualifyingNames: index.qualifyingNames) {
                guard let targets = index.symbolsByName[name] else { continue }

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

    /// All call edges across the repo. The per-file work (`edges(forFile:)`) is independent, so it is fanned
    /// out across cores with `DispatchQueue.concurrentPerform` — but DETERMINISTICALLY: the files are walked in
    /// a STABLE (sorted) key order, each file's slice lands in its own preallocated index, and the slices are
    /// concatenated in that same key order (never append-as-finished). Each file's slice is itself sorted by
    /// `(fromID, toID)` so the flat array is byte-identical run to run regardless of thread scheduling (the per
    /// file `edges(forFile:)` returns a `Set` in arbitrary order). The output is the SAME MULTISET the old
    /// serial dictionary-order loop produced — only the order is now stable, and order never mattered (every
    /// consumer treats the edge list as a set; `Index` makes `fromID` file-local so there are no cross-file
    /// duplicates to begin with).
    static func extract(
        functionsByFile: [String: [FunctionSymbol]],
        contentsByFile: [String: [String]]
    ) -> [CallEdge] {
        let index = buildIndex(functionsByFile: functionsByFile)
        let files = functionsByFile.keys.sorted()                 // stable work order ⇒ deterministic merge
        let perFile = ParallelMerge.map(files) { file -> [CallEdge] in
            var e = edges(forFile: file, symbols: functionsByFile[file] ?? [],
                          contentsByFile: contentsByFile, index: index)
            e.sort { $0.fromID == $1.fromID ? $0.toID < $1.toID : $0.fromID < $1.fromID }
            return e
        }
        return perFile.flatMap { $0 }                             // concat in sorted-key order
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
        let raw = content.components(separatedBy: .newlines)

        switch ext {
        case "swift":
            // Mask COMMENTS (keep string content — the specifier lives in a string) so a commented-out
            // `// import Secret` can't manufacture an import edge (the FP-free bar).
            return dedup(extractSwift(lines: FunctionExtractor.codeMask(raw, tripleStrings: true, rawStrings: true, blankStrings: false).map { String($0) }))
        case "js", "jsx", "ts", "tsx", "mjs", "cjs":
            let masked = FunctionExtractor.codeMask(raw, blankStrings: false).map { String($0) }.joined(separator: "\n")
            return dedup(extractJSTS(content: masked))
        case "py":
            return dedup(extractPython(lines: FunctionExtractor.codeMask(raw, slashComments: false, hashComments: true, tripleStrings: true, blankStrings: false).map { String($0) }))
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
    /// The characteristic substrings per channel — SAME tokens/order as before. Each token is stored as its
    /// UTF-8 bytes (for a fast first-byte-gated byte prefilter) PAIRED with the original string (for the
    /// authoritative grapheme-aware confirmation). The byte scan rejects the common "token absent" case without
    /// touching String machinery; a byte hit is then CONFIRMED with `String.contains`, so the verdict is
    /// byte-for-byte identical to the original all-`String.contains` classifier — including the pathological case
    /// where a combining mark fuses onto a token's last character (token bytes present, but no grapheme-aligned
    /// substring, so `String.contains` is false). `String.contains` runs only on a positive byte hit (rare per
    /// token), so the bulk of the work stays in fast byte-land — the speed win — while output parity is exact.
    private struct Token { let bytes: [UInt8]; let string: String }

    private static let networkTokens = tokens(["URLSession", "URLRequest", "dataTask", "fetch(",
                                               "https://", "http://", "NWConnection", "Socket",
                                               "WebSocket", "axios"])
    private static let storageTokens = tokens(["FileManager", "Data(contentsOf", ".write(to", "FileHandle",
                                               "UserDefaults", "fopen", "open(", "SQLite", "CoreData", "fs."])
    private static let consoleTokens = tokens(["print(", "NSLog", "os_log", "console.log",
                                               "Logger(", "logger.", "os.Logger"])
    private static let timerTokens   = tokens(["Timer(", "asyncAfter", "setTimeout(", "setInterval(",
                                               "DispatchSource.makeTimerSource", "sleep("])

    private static func tokens(_ ts: [String]) -> [Token] { ts.map { Token(bytes: Array($0.utf8), string: $0) } }

    static func classify(_ fn: FunctionSymbol, bodyLines: [String]) -> [ExternalRef] {
        let bodyString = bodyLines.joined(separator: "\n")   // built once per function
        let bodyBytes = Array(bodyString.utf8)               // byte view for the fast prefilter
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

        if containsAny(bodyBytes, bodyString, networkTokens) { add(.network, outbound: true) }
        if containsAny(bodyBytes, bodyString, storageTokens) { add(.storage, outbound: true) }
        if containsAny(bodyBytes, bodyString, consoleTokens) { add(.console, outbound: true) }
        if containsAny(bodyBytes, bodyString, timerTokens)   { add(.timer,   outbound: true) }

        return refs
    }

    /// True if any token occurs in the body. The first-byte-gated byte scan rejects the common "token absent"
    /// case cheaply; a byte hit is CONFIRMED with `String.contains`, so the verdict matches the original
    /// grapheme-aware classifier exactly (a `String.contains` hit always implies the bytes are present, so the
    /// byte prefilter never rejects a real match — it only skips the expensive String scan on the common miss).
    private static func containsAny(_ bodyBytes: [UInt8], _ bodyString: String, _ tokens: [Token]) -> Bool {
        for t in tokens where contains(bodyBytes, t.bytes) && bodyString.contains(t.string) { return true }
        return false
    }

    /// Naive contiguous byte search (tokens are short; first-byte gate keeps the inner loop rare).
    private static func contains(_ body: [UInt8], _ token: [UInt8]) -> Bool {
        let n = body.count, m = token.count
        guard m > 0, m <= n else { return m == 0 }
        let first = token[0]
        let lastStart = n - m
        var i = 0
        while i <= lastStart {
            if body[i] == first {
                var k = 1
                while k < m && body[i + k] == token[k] { k += 1 }
                if k == m { return true }
            }
            i += 1
        }
        return false
    }
}
