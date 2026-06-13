import Foundation

// Layer-0 heuristics for building a coarse code graph. These approximate the
// real call/import/effect structure well enough to be useful and are designed
// to be replaced by tree-sitter-backed analysis behind the same public seam.

// MARK: - Call graph

/// Extracts approximate call edges by scanning each function body for textual
/// references to known function names followed by an opening parenthesis.
enum CallGraph {
    static func extract(
        functionsByFile: [String: [FunctionSymbol]],
        contentsByFile: [String: [String]]
    ) -> [CallEdge] {
        // Index every known function by name for quick lookup.
        var symbolsByName: [String: [FunctionSymbol]] = [:]
        for (_, symbols) in functionsByFile {
            for symbol in symbols {
                symbolsByName[symbol.name, default: []].append(symbol)
            }
        }

        // Precompile a matcher per qualifying name (length >= 3 to cut noise).
        var matchers: [(name: String, regex: NSRegularExpression)] = []
        for name in symbolsByName.keys where name.count >= 3 {
            let pattern = "\\b\(NSRegularExpression.escapedPattern(for: name))\\s*\\("
            if let regex = try? NSRegularExpression(pattern: pattern) {
                matchers.append((name, regex))
            }
        }

        var edges = Set<CallEdge>()

        for (_, symbols) in functionsByFile {
            for fn in symbols {
                guard let lines = contentsByFile[fn.filePath] else { continue }
                guard let body = bodyString(lines: lines, start: fn.startLine, end: fn.endLine) else { continue }
                let range = NSRange(body.startIndex..<body.endIndex, in: body)

                for matcher in matchers {
                    guard matcher.regex.firstMatch(in: body, range: range) != nil else { continue }
                    guard let targets = symbolsByName[matcher.name] else { continue }

                    // Prefer same-file targets; otherwise link to all targets of that name.
                    let sameFile = targets.filter { $0.filePath == fn.filePath }
                    let resolved = sameFile.isEmpty ? targets : sameFile
                    for target in resolved where target.id != fn.id {
                        edges.insert(CallEdge(fromID: fn.id, toID: target.id))
                    }
                }
            }
        }

        return Array(edges)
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
