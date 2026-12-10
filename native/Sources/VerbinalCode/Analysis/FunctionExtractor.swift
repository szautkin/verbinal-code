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
        case .rust:         syms = extractRust(path: relPath, content: content)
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
        case rust
        case none
    }

    /// Whether this file's functions are extractable at all. Derived from the SAME `language(forPath:)`
    /// switch `extract` dispatches on, so adding a language widens it automatically — the analyzer uses it
    /// to decide whether a file is worth reading, and a stale duplicate list here would silently stop a
    /// newly-supported language from ever being read.
    static func handles(path: String) -> Bool {
        if case .none = language(forPath: path) { return false }
        return true
    }

    /// Source code in a language this extractor does not read (C/C++, Objective-C, Java, Kotlin, Go, C#, Ruby…): its
    /// functions are UNKNOWN, not absent — the board keeps such a file a building in the function view rather than the
    /// flat "no functions" tile it gives docs and data (Chromium's C++ read as a grey plain).
    static func isUnreadSource(_ path: String) -> Bool {
        unreadSourceExtensions.contains(fileExtension(path).lowercased())
    }
    /// The language a source file is in, by name, when its functions aren't read (nil when they are, or it isn't source).
    static func unreadLanguage(_ path: String) -> String? {
        let ext = fileExtension(path).lowercased()
        guard unreadSourceExtensions.contains(ext) else { return nil }
        switch ext {
        case "c", "h", "cc", "cpp", "cxx", "c++", "hh", "hpp", "hxx", "h++", "ipp", "inl", "inc": return "C/C++"
        case "m", "mm": return "Objective-C"
        case "java": return "Java"
        case "kt", "kts": return "Kotlin"
        case "go": return "Go"
        case "cs": return "C#"
        case "rb": return "Ruby"
        case "php": return "PHP"
        case "sh", "bash", "zsh": return "shell"
        default: return ext
        }
    }
    private static let unreadSourceExtensions: Set<String> = [
        "c", "h", "cc", "cpp", "cxx", "c++", "hh", "hpp", "hxx", "h++", "ipp", "inl", "inc", "m", "mm",
        "java", "kt", "kts", "scala", "groovy", "go", "cs", "fs", "rb", "php", "pl", "pm", "lua", "dart",
        "zig", "nim", "ex", "exs", "erl", "hs", "ml", "clj", "jl", "r", "sh", "bash", "zsh", "ps1", "vb", "pas", "d",
    ]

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
        case "rs":
            return .rust
        default:
            // Deliberate scope: Swift / JS-TS / Python / Rust get function extraction. Go, Java,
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
        var idx = rest.startIndex
        while idx < rest.endIndex, rest[idx] == " " || rest[idx] == "\t" { idx = rest.index(after: idx) }
        var name = String()
        while idx < rest.endIndex {
            let ch = rest[idx]
            if IdentifierText.isIdentChar(ch) { name.append(ch); idx = rest.index(after: idx) }
            else { break }
        }
        guard !name.isEmpty else { return nil }
        // For a CALL-style declaration (`function NAME(` / `def NAME(`) the `(` — or a generic `<…>` — MUST
        // actually follow the name. Without this check the keyword sitting in PROSE or JSX TEXT (which the
        // mask does NOT blank) is misread as a declaration: e.g. the hero copy "…every file and function
        // sized by its code…" yielded a phantom `function sized`. The `=` terminator (const/let/var) is
        // deliberately exempt — a typed `const NAME: T =` legitimately has `:` next, and that caller
        // separately requires the right-hand side to be a function literal.
        if terminator == "(" {
            var j = idx
            while j < rest.endIndex, rest[j] == " " || rest[j] == "\t" { j = rest.index(after: j) }
            guard j < rest.endIndex, rest[j] == "(" || rest[j] == "<" else { return nil }
        }
        return name
    }

    private static func matchesPrefixPattern(_ name: String, prefixes: [String], requireUppercaseAfter: Bool) -> Bool {
        IdentifierText.matchesPrefix(name, anyOf: prefixes, requireUppercaseAfter: requireUppercaseAfter)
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
        if matchesPrefixPattern(name, prefixes: RoleLexicon.handlerVerbs, requireUppercaseAfter: true)
            || header.contains("@objc") || header.contains("@IBAction") {
            return .event
        }
        if matchesPrefixPattern(name, prefixes: RoleLexicon.factoryVerbs, requireUppercaseAfter: true) {
            return .factory
        }
        return .impure
    }

    // MARK: - JavaScript / TypeScript — body-aware span finding

    /// A per-line "code mask": every character that is inside a string / template / line- or block-comment is
    /// replaced with a space (positions + line count preserved), so a brace/paren/`=>` scan sees only code.
    /// Tracks `'` `"` strings (which don't span lines), backtick templates and `/* */` blocks (which do), and
    /// `//` line comments. Template `${…}` interpolations are kept as string content — their braces are
    /// balanced, so blanking them never unbalances a body match. (Regex literals are NOT special-cased.)
    /// Flags select the language's comment/string styles. Defaults are the JS/TS set (C-style `//` `/* */`
    /// + `'`/`"`/backtick), so existing callers are unchanged; `maskedLines(_:path:)` picks per extension.
    /// `rustLiterals` adds Rust's multiline `"…"`, `'a` lifetimes vs `'x'` chars, and `r#"…"#` / `b"` / `c"`
    /// raw/byte strings — required so a `}` inside a raw string cannot desync a `fn` body span.
    /// `cppRawStrings` adds C++ `R"delim( … )delim"`, which spans lines and can hold verbatim source —
    /// including a line that looks exactly like an `#include`. Those spans are blanked even when
    /// `blankStrings` is false, because the C import scan must KEEP ordinary string text (the include's
    /// spec is quoted) while still never reading a raw string's contents as code.
    static func codeMask(_ lines: [String], slashComments: Bool = true,
                         hashComments: Bool = false, tripleStrings: Bool = false,
                         rawStrings: Bool = false, blankStrings: Bool = true,
                         rustLiterals: Bool = false, cppRawStrings: Bool = false) -> [[Character]] {
        var inStr = false, esc = false, q: Character = "\"", blockDepth = 0
        var inTriple = false, tq: Character = "\"", tEsc = false
        var rawHashes = 0   // Swift raw string #"…"# : count of leading # (0 = not in a raw string)
        var rustRawHashes = -1   // Rust r#"…"# hash count while inside; -1 = not in a raw string
        var cppRawDelim: [Character]?   // C++ R"delim(…)delim" delimiter while inside; nil = not in one
        var out: [[Character]] = []
        out.reserveCapacity(lines.count)
        for line in lines {
            var row = Array(line)
            var prev: Character = "\0"
            var i = 0
            while i < row.count {
                let ch = row[i]
                if inTriple {                                                   // """ / ''' span lines
                    if tEsc { tEsc = false; if blankStrings { row[i] = " " }; prev = ch; i += 1; continue }
                    if ch == "\\" { tEsc = true; if blankStrings { row[i] = " " }; prev = ch; i += 1; continue }
                    if ch == tq && i + 2 < row.count && row[i + 1] == tq && row[i + 2] == tq {
                        if blankStrings { row[i] = " "; row[i + 1] = " "; row[i + 2] = " " }; inTriple = false; prev = "\0"; i += 3; continue
                    }
                    if blankStrings { row[i] = " " }; prev = ch; i += 1; continue
                }
                if blockDepth > 0 {
                    if prev == "/" && ch == "*" { blockDepth += 1; row[i] = " "; prev = "\0"; i += 1; continue }   // nested open
                    let ended = (prev == "*" && ch == "/")
                    row[i] = " "; prev = ended ? "\0" : ch; i += 1
                    if ended { blockDepth -= 1 }
                    continue
                }
                if rawHashes > 0 {                                              // Swift raw string #"…"#
                    if ch == "\"", i + rawHashes < row.count, (1...rawHashes).allSatisfy({ row[i + $0] == "#" }) {
                        for k in 0...rawHashes { row[i + k] = " " }; rawHashes = 0; prev = "\0"; i += rawHashes + 1; continue
                    }
                    row[i] = " "; prev = ch; i += 1; continue
                }
                if rustRawHashes >= 0 {                                      // Rust r#"…"# / r"…" (spans lines)
                    if ch == "\"" {
                        var m = 0
                        while m < rustRawHashes, i + 1 + m < row.count, row[i + 1 + m] == "#" { m += 1 }
                        if m == rustRawHashes {
                            if blankStrings { row[i] = " "; for k in 0..<m { row[i + 1 + k] = " " } }
                            rustRawHashes = -1; prev = "\0"; i += 1 + m; continue
                        }
                    }
                    if blankStrings { row[i] = " " }; prev = ch; i += 1; continue
                }
                if let delim = cppRawDelim {                                 // C++ R"delim(…)delim" (spans lines)
                    if ch == ")", cppRawStringCloses(row, at: i, delim: delim) {
                        let len = delim.count + 2                            // ')' + delim + '"'
                        for k in 0..<len { row[i + k] = " " }
                        cppRawDelim = nil; prev = "\0"; i += len; continue
                    }
                    row[i] = " "; prev = ch; i += 1; continue                // blanked regardless of blankStrings
                }
                if inStr {
                    if esc { esc = false } else if ch == "\\" { esc = true } else if ch == q { inStr = false }
                    if blankStrings { row[i] = " " }   // keep the whole string (delimiters + content) when blankStrings=false
                    prev = ch; i += 1; continue
                }
                if slashComments && ch == "/" && i + 1 < row.count && row[i + 1] == "/" {   // // line comment → EOL
                    while i < row.count { row[i] = " "; i += 1 }
                    break
                }
                if hashComments && ch == "#" {                                  // python # line comment → EOL
                    while i < row.count { row[i] = " "; i += 1 }
                    break
                }
                if slashComments && ch == "/" && i + 1 < row.count && row[i + 1] == "*" {    // /* block comment open
                    blockDepth = 1; row[i] = " "; row[i + 1] = " "; prev = "\0"; i += 2; continue
                }
                if rawStrings, ch == "#" {   // Swift raw string open: one-or-more # then a quote (#"…"# / ##"…"##)
                    var h = 0; while i + h < row.count && row[i + h] == "#" { h += 1 }
                    if i + h < row.count && row[i + h] == "\"" {
                        rawHashes = h
                        for k in 0...h { row[i + k] = " " }; prev = "\0"; i += h + 1; continue
                    }
                }
                if tripleStrings && (ch == "\"" || ch == "'") && i + 2 < row.count
                    && row[i + 1] == ch && row[i + 2] == ch {                    // """ / ''' open
                    inTriple = true; tq = ch; if blankStrings { row[i] = " "; row[i + 1] = " "; row[i + 2] = " " }; prev = "\0"; i += 3; continue
                }
                if rustLiterals, !IdentifierText.isIdentChar(prev), let raw = rustRawStringOpen(row, at: i) {
                    if blankStrings { for k in 0..<raw.length { row[i + k] = " " } }
                    rustRawHashes = raw.hashes; prev = "\0"; i += raw.length; continue
                }
                if rustLiterals && ch == "'" && isRustLifetime(row, at: i) {
                    prev = ch; i += 1; continue                               // leave `'a` as code — not a char
                }
                if rustLiterals && (ch == "\"" || ch == "'") {                // Rust: no backtick strings
                    inStr = true; q = ch; if blankStrings { row[i] = " " }; prev = ch; i += 1; continue
                }
                if cppRawStrings, !IdentifierText.isIdentChar(prev), let raw = cppRawStringOpen(row, at: i) {
                    for k in 0..<raw.length { row[i + k] = " " }
                    cppRawDelim = raw.delim; prev = "\0"; i += raw.length; continue
                }
                if !rustLiterals && (ch == "\"" || ch == "'" || ch == "`") {   // string / template open
                    inStr = true; q = ch; if blankStrings { row[i] = " " }; prev = ch; i += 1; continue
                }
                prev = ch; i += 1
            }
            // JS/TS: ' and " do not cross newlines (backticks do). Rust: " spans lines; chars do not.
            if inStr {
                if rustLiterals && q == "\"" { /* keep */ }
                else if q == "`" { /* keep */ }
                else { inStr = false; esc = false }
            }
            out.append(row)
        }
        return out
    }

    /// Rust raw-string opener at `i`: `r`/`br`/`cr` + `#*` + `"`. Returns the hash count and the consumed
    /// length (prefix + hashes + opening quote). `r#ident` with no `"` is a raw identifier, not a string.
    private static func rustRawStringOpen(_ row: [Character], at i: Int) -> (hashes: Int, length: Int)? {
        func match(_ prefix: [Character]) -> (hashes: Int, length: Int)? {
            guard i + prefix.count <= row.count else { return nil }
            for k in 0..<prefix.count where row[i + k] != prefix[k] { return nil }
            var j = i + prefix.count
            var hashes = 0
            while j < row.count && row[j] == "#" { hashes += 1; j += 1 }
            guard j < row.count, row[j] == "\"" else { return nil }
            return (hashes, j - i + 1)
        }
        return match(["c", "r"]) ?? match(["b", "r"]) ?? match(["r"])
    }

    /// C++ raw-string opener at `i`: an optional encoding prefix (`L` / `u8` / `u` / `U`) + `R"` + the
    /// delimiter + `(`. Returns the delimiter and the consumed length. Per [lex.string] the delimiter is at
    /// most 16 characters and excludes whitespace, `(`, `)` and `\` — rejecting those keeps a stray `R"` in
    /// ordinary text from swallowing the rest of the file.
    private static func cppRawStringOpen(_ row: [Character], at i: Int) -> (delim: [Character], length: Int)? {
        var j = i
        if j < row.count, row[j] == "L" || row[j] == "u" || row[j] == "U" {   // encoding prefix
            if row[j] == "u", j + 1 < row.count, row[j + 1] == "8" { j += 2 } else { j += 1 }
        }
        guard j + 1 < row.count, row[j] == "R", row[j + 1] == "\"" else { return nil }
        j += 2
        var delim: [Character] = []
        while j < row.count, row[j] != "(" {
            let ch = row[j]
            guard delim.count < 16, ch != " ", ch != "\t", ch != ")", ch != "\\" else { return nil }
            delim.append(ch); j += 1
        }
        guard j < row.count else { return nil }   // no `(` on this line → not a raw string
        return (delim, j - i + 1)
    }

    /// Whether the `)` at `i` begins this raw string's terminator — `)` + the exact delimiter + `"`.
    private static func cppRawStringCloses(_ row: [Character], at i: Int, delim: [Character]) -> Bool {
        let quote = i + delim.count + 1
        guard quote < row.count, row[quote] == "\"" else { return false }
        for (k, c) in delim.enumerated() where row[i + 1 + k] != c { return false }
        return true
    }

    /// `'a` / `'static` / `'outer:` is a lifetime/label, not a char. `'x'` / `'{'` is a char (the ident-start
    /// byte is immediately closed by `'`). Same disambiguation as ParserKit's RustHighlighter.
    private static func isRustLifetime(_ row: [Character], at i: Int) -> Bool {
        guard i + 1 < row.count else { return false }
        let n = row[i + 1]
        let isLifeStart = n == "_"
            || (n >= "a" && n <= "z")
            || (n >= "A" && n <= "Z")
        guard isLifeStart else { return false }
        let closedByTick = i + 2 < row.count && row[i + 2] == "'"
        return !closedByTick
    }

    /// Source with strings + comments blanked to spaces (line/column structure + length preserved) for the
    /// effect/call-edge BODY scans, so a token inside a string or comment ("https://…", `runTask()`,
    /// `# fetch(`) can't manufacture a false call edge or external effect. Comment/string styles are picked
    /// per file extension. Imports must NOT use this — their specifiers live in quotes.
    static func maskedLines(_ lines: [String], path: String) -> [String] {
        switch fileExtension(path).lowercased() {
        case "py":
            return codeMask(lines, slashComments: false, hashComments: true, tripleStrings: true).map { String($0) }
        case "swift":
            return codeMask(lines, tripleStrings: true, rawStrings: true).map { String($0) }   // Swift: """ + #"…"# raw strings
        case "rs":
            return codeMask(lines, rustLiterals: true).map { String($0) }
        default:
            return codeMask(lines).map { String($0) }                            // js/ts/jsx/… → C-style + backtick
        }
    }

    /// 1-based end line of the function/arrow whose header sits on `headerIndex`, found by matching the body's
    /// OWN delimiter rather than blindly counting `{}`:
    ///   • function / method → skip the parameter list `(…)` (incl. destructured `{…}` params), then match the
    ///     body `{…}`;
    ///   • arrow `=> {…}` → match the block braces; `=> (…)` → match the parens (JSX `{…}` inside is ignored);
    ///   • arrow `=> expr` → a single-expression body ends on that line.
    static func jstsFunctionEnd(mask: [[Character]], headerIndex: Int, isArrow: Bool) -> Int {
        if isArrow {
            guard let arrow = findArrowAtDepthZero(mask, fromLine: headerIndex) else { return headerIndex + 1 }
            guard let body = firstSignificant(mask, fromLine: arrow.line, fromCol: arrow.col + 2) else { return arrow.line + 1 }
            let ch = mask[body.line][body.col]
            if ch == "{" { return matchClose(mask, fromLine: body.line, fromCol: body.col, open: "{", close: "}").line + 1 }
            if ch == "(" { return matchClose(mask, fromLine: body.line, fromCol: body.col, open: "(", close: ")").line + 1 }
            return body.line + 1   // bare single-expression body
        }
        guard let p = firstChar(mask, fromLine: headerIndex, fromCol: 0, target: "(") else { return headerIndex + 1 }
        let afterParams = matchClose(mask, fromLine: p.line, fromCol: p.col, open: "(", close: ")")
        guard let b = firstChar(mask, fromLine: afterParams.line, fromCol: afterParams.col, target: "{") else { return afterParams.line + 1 }
        return matchClose(mask, fromLine: b.line, fromCol: b.col, open: "{", close: "}").line + 1
    }

    /// From an `open` delimiter AT (fromLine, fromCol), the position just after its matching `close`.
    private static func matchClose(_ mask: [[Character]], fromLine: Int, fromCol: Int,
                                   open: Character, close: Character) -> (line: Int, col: Int) {
        var depth = 0, line = fromLine, col = fromCol
        while line < mask.count {
            let row = mask[line]
            while col < row.count {
                let ch = row[col]
                if ch == open { depth += 1 } else if ch == close { depth -= 1; if depth == 0 { return (line, col + 1) } }
                col += 1
            }
            line += 1; col = 0
        }
        return (mask.count - 1, 0)
    }

    private static func firstChar(_ mask: [[Character]], fromLine: Int, fromCol: Int, target: Character) -> (line: Int, col: Int)? {
        var line = fromLine, col = fromCol
        while line < mask.count {
            let row = mask[line]
            while col < row.count { if row[col] == target { return (line, col) }; col += 1 }
            line += 1; col = 0
        }
        return nil
    }

    private static func firstSignificant(_ mask: [[Character]], fromLine: Int, fromCol: Int) -> (line: Int, col: Int)? {
        var line = fromLine, col = fromCol
        while line < mask.count {
            let row = mask[line]
            while col < row.count { let ch = row[col]; if ch != " " && ch != "\t" { return (line, col) }; col += 1 }
            line += 1; col = 0
        }
        return nil
    }

    /// The body arrow `=>` — the first one at bracket-depth 0 from `fromLine` (so a `=>` inside a parameter's
    /// function TYPE, e.g. `(cb: () => void) => …`, is skipped; the assignment `=` is not a `=>`).
    private static func findArrowAtDepthZero(_ mask: [[Character]], fromLine: Int) -> (line: Int, col: Int)? {
        var depth = 0, line = fromLine, col = 0
        while line < mask.count {
            let row = mask[line]
            while col < row.count {
                switch row[col] {
                case "(", "[", "{": depth += 1
                case ")", "]", "}": depth -= 1
                case "=" where depth == 0 && col + 1 < row.count && row[col + 1] == ">": return (line, col)
                default: break
                }
                col += 1
            }
            line += 1; col = 0
        }
        return nil
    }

    // MARK: - JavaScript / TypeScript

    private static func extractJSTS(path: String, content: String, jsx: Bool) -> [FunctionSymbol] {
        let lines = content.components(separatedBy: "\n")
        let mask = codeMask(lines)   // strings/comments blanked once → body matching ignores braces inside them
        // Declaration detection runs on the MASKED line, never the raw one: otherwise the word `function` in a
        // prose string — e.g. a metadata `description: '…files and functions on the surface…'` — matches the
        // `function NAME(` probe and invents a function `s` (from "function·s") spanning down to the next real
        // brace block. Masking the strings first makes that line blank, so only real code declares functions.
        let maskedLines = mask.map { String($0) }
        var symbols: [FunctionSymbol] = []

        for idx in lines.indices {
            let line = maskedLines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            var decl: (name: String, isGenerator: Bool, isArrow: Bool)? = nil

            // `function NAME(` or `function* NAME(` — a brace-bodied declaration.
            if let r = line.range(of: "function"), isWordBoundaryBefore(line, r.lowerBound) {
                let afterKw = line[r.upperBound...]
                let isGen = afterKw.drop(while: { $0 == " " || $0 == "\t" }).first == "*"
                let kw = isGen ? "function*" : "function"
                if let name = identifier(in: line, after: kw, terminator: "(") {
                    decl = (name, isGen, false)
                }
            }

            // `const/let/var NAME = <function literal>` — arrow OR function expression. The RHS may sit on this
            // line OR WRAP to following lines (`const h =` ⏎ `async () => {…}`, `const wrap = (` ⏎ params ⏎ `) =>
            // …`). One mask/position-based scan handles both: it requires the RHS to BEGIN a DIRECT function
            // literal, so a value that merely contains a nested arrow (an object/array/ternary/call/member-chain)
            // is never a function — zero false positives. See `jstsAssignedFunctionName`.
            var continuationIsAsync = false
            if decl == nil, let assigned = jstsAssignedFunctionName(mask, rawLine: lines[idx], lineIndex: idx) {
                decl = (assigned.name, false, assigned.isArrow)
                continuationIsAsync = assigned.isAsync
            }

            // Class methods: `NAME(...) {` (best-effort; excludes keywords/calls) — brace-bodied.
            if decl == nil, let name = jstsMethodName(line) {
                decl = (name, false, false)
            }

            guard let d = decl else { continue }

            // End by matching the body's OWN delimiter ({…} block / (…) parenthesised arrow / bare expr), so a
            // JSX `{…}` inside a `=> (…)` body — or a destructured `({…})` parameter — no longer truncates it.
            let end = jstsFunctionEnd(mask: mask, headerIndex: idx, isArrow: d.isArrow)
            let body = bodyText(lines: maskedLines, startIndex: idx, endLine1Based: end)
            let isGenerator = d.isGenerator || body.contains("yield ")
            // `async` may sit on the header line (single-line decl) OR on the wrapped continuation (`const h =` ⏎
            // `async () => …`); take it from whichever the declaration actually came from.
            let isAsync = line.contains("async") || continuationIsAsync
            let isExported = line.contains("export")
            let returnsJSX = jsx && bodyReturnsJSX(mask: mask, from: idx, toLine1Based: end)
            let kind = jstsKind(name: d.name, jsx: jsx, isGenerator: isGenerator, returnsJSX: returnsJSX)
            symbols.append(FunctionSymbol(name: d.name, filePath: path, startLine: idx + 1,
                                          endLine: end, kind: kind, isAsync: isAsync, isExported: isExported))
        }
        return symbols
    }

    /// Matches `const/let/var NAME = <function literal>` where the literal is `(…) =>`, `x =>`, `async (…) =>`,
    /// or `function`. The literal may sit on this line OR WRAP to following lines. Returns NAME + whether it is
    /// an ARROW (vs a `function` expression — the body-end finder needs that) + whether it is `async`.
    ///
    /// FP-free contract — the RHS must BEGIN a DIRECT function literal:
    ///   • `function` / `async function`     → function expression
    ///   • `async (…) =>` | `async IDENT =>` → arrow
    ///   • `(…) =>` (matching `)` then `=>`) → arrow
    ///   • `IDENT =>`                        → arrow
    /// Anything else — an object `{…}`, array `[…]`, ternary, a call `foo(…)`, a member chain `xs.map(…)`, an
    /// IIFE `(() => …)()`, a parenthesised expression `(a+b)*c`, or a bare value — is NOT a function. This is the
    /// guard that stops a `.map(...)`/`useMemo(...)` value (whose nested arrow is a CALLBACK) from being read as
    /// a function. The arrow's `=>` must be on the SAME line as the `)`/IDENT it follows (a newline there is a JS
    /// syntax error), keeping the multi-line scan tight.
    ///
    /// Crossing the newline to a wrapped RHS is gated on the RAW header line being whitespace-only after `=`:
    /// otherwise a string/template RHS that the mask BLANKED (`const t = ` + a `\`…\`` → all spaces) would look
    /// "empty" and the scan would wrongly attribute the NEXT real declaration to this `const`.
    private static func jstsAssignedFunctionName(_ mask: [[Character]], rawLine: String, lineIndex: Int)
        -> (name: String, isArrow: Bool, isAsync: Bool)? {
        let line = String(mask[lineIndex])
        var keyword: String? = nil
        for kw in ["const ", "let ", "var "] where line.range(of: kw).map({ isWordBoundaryBefore(line, $0.lowerBound) }) == true {
            keyword = kw
            break
        }
        guard let kw = keyword, let eq = line.range(of: "=") else { return nil }
        guard let name = identifier(in: line, after: String(kw.dropLast()), terminator: "=") else { return nil }

        // First significant token of the RHS in the MASK (skips whitespace + blank lines + blanked strings).
        let eqCol = line.distance(from: line.startIndex, to: eq.lowerBound)
        guard let start = firstSignificant(mask, fromLine: lineIndex, fromCol: eqCol + 1) else { return nil }
        // If that token is on a LATER line, the header line's RAW RHS must be whitespace-only — a non-blank raw
        // RHS means the value lives here (e.g. a blanked string/template) and the next line is a NEW statement.
        if start.line != lineIndex {
            let rawAfterEq = rawLine.range(of: "=").map { rawLine[$0.upperBound...] } ?? Substring(rawLine)
            guard rawAfterEq.allSatisfy({ $0 == " " || $0 == "\t" }) else { return nil }
        }
        guard let kind = rhsFunctionKindAt(mask, line: start.line, col: start.col) else { return nil }
        return (name, kind.isArrow, kind.isAsync)
    }

    /// Classifies the function-literal kind that BEGINS at (line, col) in the mask, or nil if that position does
    /// not start a direct function literal (see `jstsAssignedFunctionName` for the grammar + FP contract).
    private static func rhsFunctionKindAt(_ mask: [[Character]], line: Int, col: Int) -> (isArrow: Bool, isAsync: Bool)? {
        let word = wordAt(mask, line: line, col: col)
        if word == "function" { return (false, false) }
        if word == "async" {
            // Past `async`, the next significant token must itself start a function literal.
            let afterCol = col + word.count
            guard let p = firstSignificant(mask, fromLine: line, fromCol: afterCol) else { return nil }
            let w2 = wordAt(mask, line: p.line, col: p.col)
            if w2 == "function" { return (false, true) }
            if mask[p.line][p.col] == "(" && parenIsArrowHead(mask, line: p.line, col: p.col) { return (true, true) }
            if identArrowSameLine(mask, line: p.line, col: p.col) { return (true, true) }
            return nil
        }
        if mask[line][col] == "(" && parenIsArrowHead(mask, line: line, col: col) { return (true, false) }
        if identArrowSameLine(mask, line: line, col: col) { return (true, false) }
        return nil
    }

    /// The identifier/keyword word at (line, col) — a maximal run of `[A-Za-z0-9_$]`. Empty if (line, col) is
    /// not an identifier char. (Identifiers never span lines, so a single row suffices.)
    private static func wordAt(_ mask: [[Character]], line: Int, col: Int) -> String {
        let row = mask[line]
        guard col < row.count else { return "" }
        var i = col, out = String()
        while i < row.count {
            let ch = row[i]
            if IdentifierText.isIdentChar(ch) { out.append(ch); i += 1 } else { break }
        }
        return out
    }

    /// A `(` at (line, col) whose matching `)` is immediately followed (same line, spaces only) by `=>` — i.e.
    /// the parameter list of an arrow, NOT a parenthesised expression / call argument list. Matching across
    /// lines (wrapped params) is fine; the `=>` adjacency to `)` is required on `)`'s own line (JS forbids a
    /// newline there).
    private static func parenIsArrowHead(_ mask: [[Character]], line: Int, col: Int) -> Bool {
        let close = matchClose(mask, fromLine: line, fromCol: col, open: "(", close: ")")
        // `matchClose` returns the position JUST AFTER the `)`. Scan spaces on that row to the `=>`.
        guard close.line < mask.count else { return false }
        let row = mask[close.line]
        var i = close.col
        while i < row.count, row[i] == " " || row[i] == "\t" { i += 1 }
        return i + 1 < row.count && row[i] == "=" && row[i + 1] == ">"
    }

    /// A bare-parameter arrow head `IDENT =>` starting at (line, col): an identifier immediately followed (same
    /// line, spaces only) by `=>`. A member access `x.y`, a call `x(`, or anything else is not.
    private static func identArrowSameLine(_ mask: [[Character]], line: Int, col: Int) -> Bool {
        let ident = wordAt(mask, line: line, col: col)
        guard !ident.isEmpty else { return false }
        let row = mask[line]
        var i = col + ident.count
        while i < row.count, row[i] == " " || row[i] == "\t" { i += 1 }
        return i + 1 < row.count && row[i] == "=" && row[i + 1] == ">"
    }

    /// Best-effort class-method detection: an indented line of the form
    /// `NAME(...) {` (optionally `async`/`*` prefixed) that is not a control-flow
    /// keyword or a bare function call. `line` is the ALREADY-MASKED line (strings/comments blanked
    /// to spaces by `codeMask`), so the `{` test reads only real code — no separate per-line masker.
    private static func jstsMethodName(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        // Must be indented (inside a class/object) and open a body on this line.
        guard indentWidth(line) > 0, line.contains("{") else { return nil }

        var s = Substring(trimmed)
        // Strip leading modifiers/markers commonly preceding a method name.
        for prefix in ["async ", "static ", "get ", "set ", "*"] {
            if s.hasPrefix(prefix) { s = s.dropFirst(prefix.count).drop(while: { $0 == " " }) }
        }
        // Read the candidate name.
        var name = String()
        for ch in s {
            if IdentifierText.isIdentChar(ch) { name.append(ch) } else { break }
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

    private static func jstsKind(name: String, jsx: Bool, isGenerator: Bool, returnsJSX: Bool) -> FunctionKind {
        if name == "main" { return .entry }
        if isGenerator { return .generator }
        // React component: a PascalCase function in a JSX/TSX file that ACTUALLY returns JSX. The added
        // returns-JSX check stops a PascalCase utility/factory that returns a value/object (e.g. a
        // `function HttpClient()`) from being mis-tagged a component.
        if jsx, returnsJSX, let first = name.first, first.isUppercase { return .component }
        if matchesPrefixPattern(name, prefixes: RoleLexicon.handlerVerbs, requireUppercaseAfter: true) { return .event }
        // `use*` intentionally stays impure (hooks are not factories).
        if matchesPrefixPattern(name, prefixes: RoleLexicon.factoryVerbs, requireUppercaseAfter: true) {
            return .factory
        }
        return .impure
    }

    /// Does the function body (mask lines `[from, end)`) contain JSX? A closing `</…>` or self-closing `… />`
    /// tag is the reliable signal (and the mask has already blanked strings/comments so `"</"` in a string or
    /// a `a < b` comparison can't false-positive). Distinguishes a real component from a same-named utility.
    private static func bodyReturnsJSX(mask: [[Character]], from: Int, toLine1Based end: Int) -> Bool {
        let hi = min(mask.count, end)
        var i = from
        while i < hi {
            let row = mask[i]
            var c = 0
            while c + 1 < row.count {
                if (row[c] == "<" && row[c + 1] == "/") || (row[c] == "/" && row[c + 1] == ">") { return true }
                c += 1
            }
            i += 1
        }
        return false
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
        if matchesPrefixPattern(name, prefixes: RoleLexicon.handlerVerbs, requireUppercaseAfter: false) { return .event }
        if matchesPrefixPattern(name, prefixes: RoleLexicon.factoryVerbs, requireUppercaseAfter: false) {
            return .factory
        }
        return .impure
    }

    // MARK: - Rust

    private static func extractRust(path: String, content: String) -> [FunctionSymbol] {
        let lines = content.components(separatedBy: "\n")
        let mask = codeMask(lines, rustLiterals: true)
        let maskedLines = mask.map { String($0) }
        var symbols: [FunctionSymbol] = []

        for idx in lines.indices {
            guard let name = rustFnName(maskedLines[idx]) else { continue }
            guard let end = rustFunctionEnd(mask: mask, headerIndex: idx) else { continue }
            var header = maskedLines[idx]
            if idx > 0 {
                let prev = maskedLines[idx - 1].trimmingCharacters(in: .whitespaces)
                if !prev.isEmpty { header = prev + " " + header }
            }
            let kind = rustKind(name: name)
            symbols.append(FunctionSymbol(name: name, filePath: path, startLine: idx + 1,
                                           endLine: end, kind: kind,
                                           isAsync: tokenPresent(header, "async"),
                                           isExported: tokenPresent(header, "pub")))
        }
        return symbols
    }

    /// Whole-word `fn NAME` (optional `r#` raw ident). `fn(` with no name is a function-pointer type, not a decl.
    private static func rustFnName(_ line: String) -> String? {
        var search = line.startIndex
        while search < line.endIndex {
            guard let r = line.range(of: "fn", range: search..<line.endIndex) else { return nil }
            search = r.upperBound
            guard isWordBoundaryBefore(line, r.lowerBound) else { continue }
            if r.upperBound < line.endIndex, IdentifierText.isIdentChar(line[r.upperBound]) { continue }
            var idx = r.upperBound
            while idx < line.endIndex, line[idx] == " " || line[idx] == "\t" { idx = line.index(after: idx) }
            // Optional raw ident `r#match`.
            if idx < line.endIndex, line[idx] == "r" {
                let afterR = line.index(after: idx)
                if afterR < line.endIndex, line[afterR] == "#" {
                    idx = line.index(after: afterR)
                }
            }
            var name = String()
            while idx < line.endIndex {
                let ch = line[idx]
                if IdentifierText.isIdentChar(ch) { name.append(ch); idx = line.index(after: idx) }
                else { break }
            }
            if !name.isEmpty { return name }
        }
        return nil
    }

    /// 1-based end line of the `{…}` body, or nil if the item is a `;` signature (trait/extern, no body).
    /// Starts at the `fn` keyword so a same-line `impl Foo { fn bar() {} }` does not grab the impl's `{`.
    /// `->` is skipped so the `>` is not treated as an angle-bracket close.
    private static func rustFunctionEnd(mask: [[Character]], headerIndex: Int) -> Int? {
        guard headerIndex < mask.count else { return nil }
        let header = String(mask[headerIndex])
        guard let fnRange = rustFnKeywordRange(header) else { return nil }
        var depth = 0
        var line = headerIndex
        var col = header.distance(from: header.startIndex, to: fnRange.upperBound)
        while line < mask.count {
            let row = mask[line]
            while col < row.count {
                let ch = row[col]
                if ch == "-", col + 1 < row.count, row[col + 1] == ">" {
                    col += 2; continue
                }
                switch ch {
                case "(", "[", "<": depth += 1
                case ")", "]", ">": if depth > 0 { depth -= 1 }
                case "{" where depth == 0:
                    return matchClose(mask, fromLine: line, fromCol: col, open: "{", close: "}").line + 1
                case ";" where depth == 0:
                    return nil
                default: break
                }
                col += 1
            }
            line += 1; col = 0
        }
        return nil
    }

    private static func rustFnKeywordRange(_ line: String) -> Range<String.Index>? {
        var search = line.startIndex
        while search < line.endIndex {
            guard let r = line.range(of: "fn", range: search..<line.endIndex) else { return nil }
            search = r.upperBound
            guard isWordBoundaryBefore(line, r.lowerBound) else { continue }
            if r.upperBound < line.endIndex, IdentifierText.isIdentChar(line[r.upperBound]) { continue }
            return r
        }
        return nil
    }

    private static func rustKind(name: String) -> FunctionKind {
        if name == "main" { return .entry }
        if matchesPrefixPattern(name, prefixes: RoleLexicon.handlerVerbs, requireUppercaseAfter: false) { return .event }
        if matchesPrefixPattern(name, prefixes: RoleLexicon.factoryVerbs, requireUppercaseAfter: false) {
            return .factory
        }
        return .impure
    }
}
