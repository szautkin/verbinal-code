import Foundation
import ParserKit

/// Layer-0 function extractor. Swift uses SwiftSyntax (via ParserKit) for accurate spans + the
/// canonical decl set; JS/TS/Python remain heuristic (brace/indentation) until the pure-Swift
/// engine lands. The kind classification stays header-string-based, so the board's shapes/colors
/// are unchanged — only Swift spans/coverage improve.
enum FunctionExtractor {

    static func extract(path: String, content: String) -> [FunctionSymbol] {
        let relPath = repoRelative(path)
        var syms: [FunctionSymbol]
        switch language(forPath: path) {
        case .swift:        syms = extractSwift(path: relPath, content: content)
        case .jsts(let jsx): syms = extractJSTS(path: relPath, content: content, jsx: jsx)
        case .python:       syms = extractPython(path: relPath, content: content)
        case .none:         return []
        }
        // Assign each function its occurrence index among same-named functions in this file (document
        // order). This makes `FunctionSymbol.id` independent of `startLine` (see FunctionSymbol).
        var counts: [String: Int] = [:]
        for i in syms.indices {
            let n = counts[syms[i].name, default: 0]
            syms[i].occurrence = n
            counts[syms[i].name] = n + 1
        }
        return syms
    }

    // MARK: - Language detection

    private enum Language {
        case swift
        case jsts(jsx: Bool)   // jsx == true for .jsx / .tsx
        case python
        case none
    }

    private static func language(forPath path: String) -> Language {
        switch fileExtension(path).lowercased() {
        case "swift":
            return .swift
        case "jsx", "tsx":
            return .jsts(jsx: true)
        case "js", "ts", "mjs", "cjs":
            return .jsts(jsx: false)
        case "py":
            return .python
        default:
            // Deliberate scope: only Swift / JS-TS / Python get function extraction today. Go, Rust, Java,
            // C/C++, C#, Kotlin, Ruby, PHP, … open with file boxes but NO function glyphs/cards/call-graph
            // (the widest gap vs ParserKit's ~20 highlighter languages); routing them through ParserKit is a
            // tracked follow-up. `FunctionExtractorScopeTests` pins this set so a regression is detectable.
            return .none
        }
    }

    private static func fileExtension(_ path: String) -> String {
        guard let dot = path.lastIndex(of: ".") else { return "" }
        // Ignore a dot that belongs to a parent directory rather than the file.
        if let slash = path.lastIndex(of: "/"), slash > dot { return "" }
        return String(path[path.index(after: dot)...])
    }

    /// Best-effort repo-relative path. Callers are expected to pass repo-relative
    /// paths already; this only trims a leading "./" for tidiness.
    private static func repoRelative(_ path: String) -> String {
        if path.hasPrefix("./") { return String(path.dropFirst(2)) }
        return path
    }

    // MARK: - Shared helpers

    /// Strips line comments (`//`) and string/char literal contents from a Swift
    /// or JS/TS line so a running brace counter isn't fooled by braces inside
    /// comments or strings. Best-effort: handles `"`, `'`, and backtick strings
    /// with backslash escapes; does not track multi-line constructs.
    private static func sanitizedBraceLine(_ line: String) -> String {
        var out = String()
        out.reserveCapacity(line.count)
        var inString = false
        var quote: Character = "\""
        var escaped = false
        var prev: Character = "\0"
        for ch in line {
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == quote {
                    inString = false
                }
                prev = ch
                continue   // never emit characters inside a string literal
            }
            // Start of a line comment terminates the rest of the line.
            if ch == "/" && prev == "/" {
                out.removeLast()   // drop the first '/' already emitted
                break
            }
            if ch == "\"" || ch == "'" || ch == "`" {
                inString = true
                quote = ch
                prev = ch
                continue
            }
            out.append(ch)
            prev = ch
        }
        return out
    }

    /// Given the header line index (0-based) of a brace-delimited body, returns
    /// the 1-based end line by running a brace counter forward. Assumes the body
    /// opens on or after the header line. If braces never balance, the span ends
    /// at the last line.
    private static func braceMatchedEnd(lines: [String], headerIndex: Int) -> Int {
        var depth = 0
        var seenOpen = false
        var i = headerIndex
        while i < lines.count {
            let sanitized = sanitizedBraceLine(lines[i])
            for ch in sanitized {
                if ch == "{" {
                    depth += 1
                    seenOpen = true
                } else if ch == "}" {
                    depth -= 1
                    if seenOpen && depth <= 0 {
                        return i + 1   // 1-based, closing brace line
                    }
                }
            }
            i += 1
        }
        return lines.count   // ran off the end → last line
    }

    /// Leading-whitespace width (tabs counted as 1) for indentation math.
    private static func indentWidth(_ line: String) -> Int {
        var n = 0
        for ch in line {
            if ch == " " || ch == "\t" { n += 1 } else { break }
        }
        return n
    }

    private static func isBlank(_ line: String) -> Bool {
        return line.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Extracts the identifier appearing immediately before a target substring,
    /// e.g. the name in `func NAME(` given target `"("` after the keyword. The
    /// search starts at `from` and reads a run of identifier characters ending
    /// right before `terminator`.
    private static func identifier(in line: String, after keyword: String, terminator: Character) -> String? {
        guard let kwRange = line.range(of: keyword) else { return nil }
        let rest = line[kwRange.upperBound...]
        var name = String()
        for ch in rest {
            if ch == " " || ch == "\t" { if name.isEmpty { continue } else { break } }
            if ch == terminator { break }
            if ch == "(" || ch == "<" || ch == ":" || ch == "=" { break }
            if ch.isLetter || ch.isNumber || ch == "_" || ch == "$" {
                name.append(ch)
            } else {
                break
            }
        }
        return name.isEmpty ? nil : name
    }

    private static func matchesPrefixPattern(_ name: String, prefixes: [String], requireUppercaseAfter: Bool) -> Bool {
        for p in prefixes where name.hasPrefix(p) {
            if !requireUppercaseAfter { return true }
            let idx = name.index(name.startIndex, offsetBy: p.count)
            if idx < name.endIndex, name[idx].isUppercase { return true }
        }
        return false
    }

    /// Joins a span's lines back into a single string for body content checks
    /// (e.g. detecting `yield`). Capped to keep work bounded on huge bodies.
    private static func bodyText(lines: [String], startIndex: Int, endLine1Based: Int) -> String {
        let end = min(lines.count, endLine1Based)
        let cap = min(end, startIndex + 4000)   // bound work for pathological files
        guard startIndex < cap else { return "" }
        return lines[startIndex..<cap].joined(separator: "\n")
    }

    // MARK: - Swift

    private static func extractSwift(path: String, content: String) -> [FunctionSymbol] {
        ParserKit.swiftDecls(content).map { d in
            let kind: FunctionKind
            switch d.role {
            case .initializer:
                kind = .factory
            case .computedProperty:
                kind = swiftKind(name: d.name, header: d.header, isComputedVar: true, isBody: d.name == "body")
            case .function:
                kind = swiftKind(name: d.name, header: d.header, isComputedVar: false, isBody: false)
            }
            return FunctionSymbol(name: d.name, filePath: path, startLine: d.startLine, endLine: d.endLine,
                                  kind: kind, isAsync: headerIsAsync(d.header), isExported: headerIsExported(d.header))
        }
    }

    private static func headerIsAsync(_ header: String) -> Bool {
        return header.contains(" async ") || header.contains(" async->") || header.contains("async ->")
            || header.contains(" async\t") || header.hasSuffix(" async")
    }

    private static func headerIsExported(_ header: String) -> Bool {
        // Word-ish checks to avoid matching identifiers containing these strings.
        return tokenPresent(header, "public") || tokenPresent(header, "open")
    }

    private static func tokenPresent(_ line: String, _ token: String) -> Bool {
        guard let r = line.range(of: token) else { return false }
        let before = r.lowerBound == line.startIndex ? nil : line[line.index(before: r.lowerBound)]
        let after = r.upperBound == line.endIndex ? nil : line[r.upperBound]
        let okBefore = before.map { !($0.isLetter || $0.isNumber || $0 == "_") } ?? true
        let okAfter = after.map { !($0.isLetter || $0.isNumber || $0 == "_") } ?? true
        return okBefore && okAfter
    }

    private static func isWordBoundaryBefore(_ line: String, _ idx: String.Index) -> Bool {
        guard idx > line.startIndex else { return true }
        let prev = line[line.index(before: idx)]
        return !(prev.isLetter || prev.isNumber || prev == "_" || prev == ".")
    }

    private static func swiftKind(name: String, header: String, isComputedVar: Bool, isBody: Bool) -> FunctionKind {
        // First match wins, per spec ordering.
        if name == "main" || header.contains("@main") { return .entry }
        // (init is handled at call sites as .factory and never reaches here.)
        if isComputedVar {
            if isBody { return .component }
            return .pure
        }
        if matchesPrefixPattern(name, prefixes: ["on", "handle"], requireUppercaseAfter: true)
            || header.contains("@objc") || header.contains("@IBAction") {
            return .event
        }
        if matchesPrefixPattern(name, prefixes: ["make", "create", "build", "new"], requireUppercaseAfter: true) {
            return .factory
        }
        return .impure
    }

    // MARK: - JavaScript / TypeScript

    private static func extractJSTS(path: String, content: String, jsx: Bool) -> [FunctionSymbol] {
        let lines = content.components(separatedBy: "\n")
        var symbols: [FunctionSymbol] = []

        for (idx, raw) in lines.enumerated() {
            let line = raw
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            var decl: (name: String, isGenerator: Bool)? = nil

            // `function NAME(` or `function* NAME(`
            if let r = line.range(of: "function"), isWordBoundaryBefore(line, r.lowerBound) {
                let afterKw = line[r.upperBound...]
                let isGen = afterKw.drop(while: { $0 == " " || $0 == "\t" }).first == "*"
                let kw = isGen ? "function*" : "function"
                if let name = identifier(in: line, after: kw, terminator: "(") {
                    decl = (name, isGen)
                }
            }

            // `const/let/var NAME = (…) =>` | `= async (…) =>` | `= function`
            if decl == nil, let name = jstsAssignedFunctionName(line) {
                let isGen = line.contains("function*")
                decl = (name, isGen)
            }

            // Class methods: `NAME(...) {` (best-effort; excludes keywords/calls).
            if decl == nil, let name = jstsMethodName(line) {
                decl = (name, false)
            }

            guard let d = decl else { continue }

            let end = braceMatchedEnd(lines: lines, headerIndex: idx)
            let body = bodyText(lines: lines, startIndex: idx, endLine1Based: end)
            let isGenerator = d.isGenerator || body.contains("yield ")
            let isAsync = line.contains("async")
            let isExported = line.contains("export")
            let kind = jstsKind(name: d.name, jsx: jsx, isGenerator: isGenerator)
            symbols.append(FunctionSymbol(name: d.name, filePath: path, startLine: idx + 1,
                                          endLine: end, kind: kind, isAsync: isAsync, isExported: isExported))
        }
        return symbols
    }

    /// Matches `const NAME = (…) =>`, `= x =>`, `= async (…) =>`, or `= function`. Returns NAME.
    private static func jstsAssignedFunctionName(_ line: String) -> String? {
        var keyword: String? = nil
        for kw in ["const ", "let ", "var "] where line.range(of: kw).map({ isWordBoundaryBefore(line, $0.lowerBound) }) == true {
            keyword = kw
            break
        }
        guard let kw = keyword else { return nil }
        guard let eq = line.range(of: "=") else { return nil }
        let rhs = line[eq.upperBound...]
        // The RHS must be a DIRECT function literal. A bare `=>`/`function` ANYWHERE in the RHS is too
        // loose: `const list = items.map(x => …)` assigns an ARRAY and `const memo = useMemo(() => …, [])`
        // assigns a value — the arrow is a nested CALLBACK, not the assigned value. Reading those as
        // functions is what tagged a JSX sub-block (a `.map(...)` over markup) as a bogus "function".
        guard Self.rhsIsDirectFunction(rhs) else { return nil }
        return identifier(in: line, after: String(kw.dropLast()), terminator: "=")
    }

    /// True when the assignment RHS is itself a function literal — an arrow (`(…) =>` / `x =>`), an
    /// `async` arrow, or a `function` expression — rather than an expression that merely contains a nested
    /// arrow callback. Single-line heuristic, matching the rest of the JS/TS extractor.
    private static func rhsIsDirectFunction(_ rhs: Substring) -> Bool {
        let s = rhs.drop(while: { $0 == " " || $0 == "\t" })
        if hasKeywordPrefix(s, "function") { return true }
        if hasKeywordPrefix(s, "async") {
            let after = s.dropFirst("async".count).drop(while: { $0 == " " || $0 == "\t" })
            return after.hasPrefix("(") || hasKeywordPrefix(after, "function") || startsWithBareParamArrow(after)
        }
        if s.hasPrefix("(") { return rhs.contains("=>") }   // `(params) => …` — require the arrow on this line
        return startsWithBareParamArrow(s)                  // `x => …`
    }

    /// `IDENT =>` — a single-parameter arrow with no parens (e.g. `x => x * 2`).
    private static func startsWithBareParamArrow(_ s: Substring) -> Bool {
        var ident = String()
        for ch in s {
            if ch.isLetter || ch.isNumber || ch == "_" || ch == "$" { ident.append(ch) } else { break }
        }
        guard !ident.isEmpty else { return false }
        let after = s.dropFirst(ident.count).drop(while: { $0 == " " || $0 == "\t" })
        return after.hasPrefix("=>")
    }

    /// `s` begins with `kw` as a whole word (the next char isn't an identifier char) — so `function`
    /// matches the keyword but `functionName(` (a call) does not.
    private static func hasKeywordPrefix(_ s: Substring, _ kw: String) -> Bool {
        guard s.hasPrefix(kw) else { return false }
        guard let after = s.dropFirst(kw.count).first else { return true }   // keyword is the whole RHS
        return !(after.isLetter || after.isNumber || after == "_" || after == "$")
    }

    /// Best-effort class-method detection: an indented line of the form
    /// `NAME(...) {` (optionally `async`/`*` prefixed) that is not a control-flow
    /// keyword or a bare function call.
    private static func jstsMethodName(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        // Must be indented (inside a class/object) and open a body on this line.
        guard indentWidth(line) > 0, sanitizedBraceLine(line).contains("{") else { return nil }

        var s = Substring(trimmed)
        // Strip leading modifiers/markers commonly preceding a method name.
        for prefix in ["async ", "static ", "get ", "set ", "*"] {
            if s.hasPrefix(prefix) { s = s.dropFirst(prefix.count).drop(while: { $0 == " " }) }
        }
        // Read the candidate name.
        var name = String()
        for ch in s {
            if ch.isLetter || ch.isNumber || ch == "_" || ch == "$" { name.append(ch) } else { break }
        }
        guard !name.isEmpty else { return nil }
        let rest = s.dropFirst(name.count).drop(while: { $0 == " " })
        guard rest.first == "(" else { return nil }
        // Exclude control-flow keywords that look like calls.
        let keywords: Set<String> = ["if", "for", "while", "switch", "catch", "return",
                                     "function", "do", "else", "with"]
        if keywords.contains(name) { return nil }
        return name
    }

    private static func jstsKind(name: String, jsx: Bool, isGenerator: Bool) -> FunctionKind {
        if name == "main" { return .entry }
        if isGenerator { return .generator }
        // React component heuristic: uppercase-initial name in a JSX/TSX file.
        if jsx, let first = name.first, first.isUppercase { return .component }
        if matchesPrefixPattern(name, prefixes: ["on", "handle"], requireUppercaseAfter: true) { return .event }
        // `use*` intentionally stays impure (hooks are not factories).
        if matchesPrefixPattern(name, prefixes: ["make", "create", "build", "new"], requireUppercaseAfter: true) {
            return .factory
        }
        return .impure
    }

    // MARK: - Python

    private static func extractPython(path: String, content: String) -> [FunctionSymbol] {
        let lines = content.components(separatedBy: "\n")
        var symbols: [FunctionSymbol] = []

        for (idx, raw) in lines.enumerated() {
            // Detect `def NAME(` and `async def NAME(`, capturing the def's indent.
            let stripped = raw.drop(while: { $0 == " " || $0 == "\t" })
            let isAsyncDef = stripped.hasPrefix("async def ") || stripped.hasPrefix("async\tdef")
            let isDef = stripped.hasPrefix("def ") || stripped.hasPrefix("def\t")
            guard isAsyncDef || isDef else { continue }

            // The name follows `def` in both the sync and `async def` forms.
            guard let name = identifier(in: raw, after: "def", terminator: "(") else { continue }

            let defIndent = indentWidth(raw)
            let end = pythonBlockEnd(lines: lines, defIndex: idx, defIndent: defIndent)
            let body = bodyText(lines: lines, startIndex: idx, endLine1Based: end)
            let kind = pythonKind(name: name, body: body)
            let isExported = (defIndent == 0)   // top-level defs treated as exported
            symbols.append(FunctionSymbol(name: name, filePath: path, startLine: idx + 1,
                                          endLine: end, kind: kind,
                                          isAsync: isAsyncDef, isExported: isExported))
        }
        return symbols
    }

    /// The block ends at the line before the next non-blank line whose indentation
    /// is ≤ the def's indentation. Blank lines are skipped. Returns a 1-based end.
    private static func pythonBlockEnd(lines: [String], defIndex: Int, defIndent: Int) -> Int {
        var lastContent = defIndex   // at least the def line itself
        var i = defIndex + 1
        while i < lines.count {
            let line = lines[i]
            if isBlank(line) { i += 1; continue }
            if indentWidth(line) <= defIndent {
                break   // dedent → block finished at the previous content line
            }
            lastContent = i
            i += 1
        }
        return lastContent + 1
    }

    private static func pythonKind(name: String, body: String) -> FunctionKind {
        if name == "main" || body.contains("if __name__") { return .entry }
        if body.contains("yield ") { return .generator }
        if matchesPrefixPattern(name, prefixes: ["on", "handle"], requireUppercaseAfter: false) { return .event }
        if matchesPrefixPattern(name, prefixes: ["make", "create", "build", "new"], requireUppercaseAfter: false) {
            return .factory
        }
        return .impure
    }
}
