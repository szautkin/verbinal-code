import Foundation

/// FILE-LOCAL Python binding resolution — bindings slice #1, the foundation typed completion and
/// extract-function will build on. Given a FUNCTION's source block (signature line included),
/// decide whether `name` is BOUND LOCALLY there, per Python's actual rule: parameters, assignment
/// targets (plain, tuple, annotated, augmented — aug-assign marks a name local too), `for`/`with
/// … as`/`except … as` targets, and nested `def`/`class` names are local — unless a `global` or
/// `nonlocal` declaration opts the name out. A line-scan approximation of CPython's symtable for
/// the forms that matter in practice (comments/strings can fool it in pathological code — rename
/// callers additionally protect string/comment tokens via ParserKit). false ⇒ the name is free
/// (module scope) and a rename must stay repo-wide.
enum PyBindings {
    static func isLocal(_ name: String, inFunction body: String) -> Bool {
        guard !name.isEmpty else { return false }
        let lines = body.components(separatedBy: "\n")

        // A global/nonlocal declaration anywhere in the function wins outright.
        for raw in lines {
            let t = raw.trimmingCharacters(in: .whitespaces)
            for kw in ["global ", "nonlocal "] where t.hasPrefix(kw) {
                let names = t.dropFirst(kw.count).split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                if names.contains(name) { return false }
            }
        }

        if parameterNames(inFunction: body).contains(name) { return true }

        var skipDeeperThan: Int?   // inside a NESTED def, bindings belong to the nested scope, not ours
        for raw in lines.dropFirst() {   // the def line itself was handled above
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("#") { continue }
            let indent = raw.prefix { $0 == " " || $0 == "\t" }.count
            if let bar = skipDeeperThan {
                if indent > bar { continue }
                skipDeeperThan = nil
            }
            if bindsViaAssignment(t, name) { return true }
            if bindsViaFor(t, name) { return true }
            if bindsViaAs(t, name) { return true }
            if t.hasPrefix("def \(name)(") || t == "class \(name)" || t.hasPrefix("class \(name)(")
                || t.hasPrefix("class \(name):") { return true }
            if t.hasPrefix("def ") { skipDeeperThan = indent }   // the nested def NAME binds here; its body doesn't
        }
        return false
    }

    /// `name` appears as a bare word LEFT of a top-level assignment `=` (incl. `+=` etc. and
    /// annotated `x: int = …`), and not as an attribute (`self.name = …` binds nothing local).
    private static func bindsViaAssignment(_ line: String, _ name: String) -> Bool {
        guard let eq = topLevelAssign(line) else { return false }
        let lhs = (line as NSString).substring(to: eq)
        // A subscript/attribute target (d[k] = … / obj.x = …) binds NO local — d and obj are reads.
        // identifiers(bareOnly:) drops names followed by [ . ( ; use it as the single source of truth.
        return identifiers(in: lhs, skippingAttributes: true, bareOnly: true).contains(name)
    }

    /// `for name in …` / `for a, name in …` — the target list before ` in `.
    private static func bindsViaFor(_ line: String, _ name: String) -> Bool {
        guard line.hasPrefix("for "), let inRange = line.range(of: " in ") else { return false }
        let targets = String(line[line.index(line.startIndex, offsetBy: 4)..<inRange.lowerBound])
        return wholeWord(name, in: targets, notAfterDot: true)
    }

    /// `with … as name:` / `except … as name:` — every ` as X` clause on the line.
    private static func bindsViaAs(_ line: String, _ name: String) -> Bool {
        guard line.hasPrefix("with ") || line.hasPrefix("except ") || line.hasPrefix("except:") else { return false }
        var search = line[...]
        while let asRange = search.range(of: " as ") {
            let after = search[asRange.upperBound...]
            let bound = after.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            if bound == name { return true }
            search = after
        }
        return false
    }

    /// The def line's parameter names (annotations/defaults/*args/**kw stripped) — the first
    /// parenthesized list of the function block (which may span lines).
    static func parameterNames(inFunction body: String) -> [String] {
        guard let open = body.firstIndex(of: "(") else { return [] }
        var depth = 0
        var end = open
        for idx in body.indices[open...] {
            let c = body[idx]
            if c == "(" { depth += 1 }
            else if c == ")" { depth -= 1; if depth == 0 { end = idx; break } }
        }
        return body[body.index(after: open)..<end].split(separator: ",").compactMap { p in
            var head = p.trimmingCharacters(in: .whitespaces)
            head = head.trimmingCharacters(in: CharacterSet(charactersIn: "*"))
            let bare = head.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            return bare.isEmpty ? nil : String(bare)
        }
    }

    // MARK: dataflow primitives (bindings slice #2 — extract-function's brain)

    static let keywords: Set<String> = [
        "False", "None", "True", "and", "as", "assert", "async", "await", "break", "class",
        "continue", "def", "del", "elif", "else", "except", "finally", "for", "from", "global",
        "if", "import", "in", "is", "lambda", "nonlocal", "not", "or", "pass", "raise",
        "return", "try", "while", "with", "yield",
    ]

    /// Names THIS LINE binds (plain/tuple/annotated/augmented assignment targets, for/with-as/
    /// except-as targets, nested def/class names). The per-line half of `isLocal`.
    static func bindingTargets(ofLine raw: String) -> [String] {
        let t = raw.trimmingCharacters(in: .whitespaces)
        if t.isEmpty || t.hasPrefix("#") { return [] }
        var out: [String] = []
        if t.hasPrefix("def "), let open = t.firstIndex(of: "(") {
            out.append(String(t.dropFirst(4).prefix(upTo: open).prefix { $0.isLetter || $0.isNumber || $0 == "_" }))
        } else if t.hasPrefix("class ") {
            out.append(String(t.dropFirst(6).prefix { $0.isLetter || $0.isNumber || $0 == "_" }))
        } else if t.hasPrefix("for "), let inRange = t.range(of: " in ") {
            out += identifiers(in: String(t[t.index(t.startIndex, offsetBy: 4)..<inRange.lowerBound]))
        } else if t.hasPrefix("with ") || t.hasPrefix("except ") {
            var search = t[...]
            while let asRange = search.range(of: " as ") {
                let after = search[asRange.upperBound...]
                let bound = after.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
                if !bound.isEmpty { out.append(String(bound)) }
                search = after
            }
        } else if let eq = topLevelAssign(t) {
            let lhs = (t as NSString).substring(to: eq)   // UTF-16 offset → NSString split, always
            out += identifiers(in: lhs, skippingAttributes: true, bareOnly: true)   // self.total = … binds nothing
        }
        return out.filter { !$0.isEmpty && !keywords.contains($0) }
    }

    /// Names THIS LINE reads — every identifier except a PLAIN assignment's bare left-hand targets
    /// (an augmented `x += …` reads x too, so its LHS counts). Attribute tails (`obj.attr` → attr)
    /// are skipped; the receiver (`obj`) is a read.
    static func readNames(ofLine raw: String) -> [String] {
        let t = raw.trimmingCharacters(in: .whitespaces)
        if t.isEmpty || t.hasPrefix("#") { return [] }
        var lhsTargets: Set<String> = []
        var rhs = t
        if let eq = topLevelAssign(t) {
            let ns = t as NSString   // topLevelAssign returns UTF-16 offsets — split in NSString space
            let prev: unichar = eq > 0 ? ns.character(at: eq - 1) : 0
            let isAugmented = "+-*/%&|^@".utf16.contains(prev)
            if isAugmented {
                rhs = t              // aug-assign: the whole line reads (x += y reads x AND y)
            } else {
                lhsTargets = Set(identifiers(in: ns.substring(to: eq), skippingAttributes: true))
                rhs = ns.substring(from: eq + 1)
            }
        }
        let source = lhsTargets.isEmpty ? t : rhs
        return identifiers(in: source, skippingAttributes: true)
            .filter { !keywords.contains($0) && !lhsTargets.contains($0) }
    }

    /// The UTF-16 offset of the first TOP-LEVEL assignment '=' — depth 0 only (a kwarg's `x=1`
    /// inside `foo(x=1)` binds NOTHING), never ==/!=/<=/>=, and never past a `#` comment (an
    /// `# x = old` trailer isn't code). Returned offsets are NSString offsets; split with NSString.
    private static func topLevelAssign(_ line: String) -> Int? {
        for kw in ["if ", "elif ", "while ", "return ", "yield ", "assert ", "lambda "] where line.hasPrefix(kw) { return nil }
        let ns = line as NSString
        var depth = 0
        var i = 0
        while i < ns.length {
            let c = ns.character(at: i)
            switch c {
            case 0x23:                                     // '#' — everything after is commentary
                return nil
            case 0x28, 0x5B, 0x7B:                         // ( [ {
                depth += 1
            case 0x29, 0x5D, 0x7D:                         // ) ] }
                depth -= 1
            case 0x3D where depth == 0:                    // '='
                let prev: unichar = i > 0 ? ns.character(at: i - 1) : 0
                let next: unichar = i + 1 < ns.length ? ns.character(at: i + 1) : 0
                if prev == 0x3D || next == 0x3D || prev == 0x21 || prev == 0x3C || prev == 0x3E { i += 1 }
                else { return i }
            default:
                break
            }
            i += 1
        }
        return nil
    }

    /// Bare identifiers in `text`, in order (dupes kept). `skippingAttributes` drops `.tail` words
    /// (the receiver still reports); `bareOnly` additionally drops identifiers FOLLOWED by `.`/`[`/`(`
    /// — an assignment target must stand alone (`self.total = …` / `d[k] = …` bind no local).
    static func identifiers(in text: String, skippingAttributes: Bool = false,
                            bareOnly: Bool = false) -> [String] {
        let ns = text as NSString
        var out: [String] = []
        var i = 0
        var bracketDepth = 0   // for bareOnly: a name INSIDE [ ] on the LHS is a subscript INDEX (a read), not a target
        func isStart(_ c: unichar) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 }
        func isWord(_ c: unichar) -> Bool { isStart(c) || (c >= 48 && c <= 57) }
        while i < ns.length {
            let c0 = ns.character(at: i)
            if bareOnly, c0 == 0x5B || c0 == 0x28 { bracketDepth += 1; i += 1; continue }   // [ (
            if bareOnly, c0 == 0x5D || c0 == 0x29 { bracketDepth = max(0, bracketDepth - 1); i += 1; continue }   // ] )
            guard isStart(c0) else { i += 1; continue }
            let start = i
            while i < ns.length, isWord(ns.character(at: i)) { i += 1 }
            if skippingAttributes, start > 0, ns.character(at: start - 1) == 0x2E { continue }
            if bareOnly {
                if bracketDepth > 0 { continue }   // d[k] = … → k is an index, not a binding target
                if i < ns.length {
                    let next = ns.character(at: i)
                    if next == 0x2E || next == 0x5B || next == 0x28 { continue }   // d.x / d[…] / f(…) — d is a read
                }
            }
            out.append(ns.substring(with: NSRange(location: start, length: i - start)))
        }
        return out
    }

    // MARK: classes + receiver-type inference (bindings slice #3 — typed completion's brain)

    struct PyClass: Equatable {
        let name: String
        let lines: ClosedRange<Int>   // 1-based: the `class` line through its last member line
        let methods: [String]         // def names, file order
    }

    /// The file's class table by line scan: a `class Name…:` line owns everything indented deeper.
    /// Methods are the `def`s at the class's FIRST member indent only — a nested class's methods
    /// belong to the nested class (which gets its own entry), never to the outer one (they used to
    /// leak into the outer completion vocabulary).
    static func classes(in text: String) -> [PyClass] {
        let lines = text.components(separatedBy: "\n")
        var out: [PyClass] = []
        for (i, raw) in lines.enumerated() {
            let t = raw.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("class ") else { continue }
            let indent = raw.prefix { $0 == " " || $0 == "\t" }.count
            let name = String(t.dropFirst(6).prefix { $0.isLetter || $0.isNumber || $0 == "_" })
            var methods: [String] = []
            var memberIndent: Int?
            var last = i
            var j = i + 1
            while j < lines.count {
                let l = lines[j]
                let lt = l.trimmingCharacters(in: .whitespaces)
                if lt.isEmpty { j += 1; continue }
                let li = l.prefix { $0 == " " || $0 == "\t" }.count
                guard li > indent else { break }
                if memberIndent == nil { memberIndent = li }
                if lt.hasPrefix("def "), li == memberIndent {
                    methods.append(String(lt.dropFirst(4).prefix { $0.isLetter || $0.isNumber || $0 == "_" }))
                }
                last = j
                j += 1
            }
            out.append(PyClass(name: name, lines: (i + 1)...(last + 1), methods: methods))
        }
        return out
    }

    /// The TYPE of `recv` inside a function body, when honestly inferable: the LAST
    /// `recv = ClassName(...)` constructor call or `recv: ClassName` annotation whose class the file
    /// knows. nil ⇒ unknown (completion falls back to the observed member vocabulary).
    static func inferredType(of recv: String, inFunction body: String,
                             knownClasses: Set<String>) -> String? {
        var found: String?
        for raw in body.components(separatedBy: "\n") {
            let t = raw.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix(recv) else { continue }
            let after = t.dropFirst(recv.count).drop { $0 == " " }
            if after.first == ":" {   // annotation: recv: ClassName [= …]
                let ty = after.dropFirst().drop { $0 == " " }.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
                if knownClasses.contains(String(ty)) { found = String(ty) }
            } else if after.first == "=", after.dropFirst().first != "=" {   // recv = ClassName(…)
                let rhs = after.dropFirst().drop { $0 == " " }
                let ty = rhs.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
                if rhs.dropFirst(ty.count).first == "(", knownClasses.contains(String(ty)) { found = String(ty) }
            }
        }
        return found
    }

    private static func wholeWord(_ name: String, in text: String, notAfterDot: Bool) -> Bool {
        let ns = text as NSString
        var at = 0
        func isWord(_ c: unichar) -> Bool {
            (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95
        }
        while at < ns.length {
            let r = ns.range(of: name, options: [], range: NSRange(location: at, length: ns.length - at))
            guard r.location != NSNotFound else { return false }
            at = r.location + 1
            if r.location > 0 {
                let prev = ns.character(at: r.location - 1)
                if isWord(prev) { continue }
                if notAfterDot, prev == 0x2E { continue }   // an attribute, not a local binding
            }
            if NSMaxRange(r) < ns.length, isWord(ns.character(at: NSMaxRange(r))) { continue }
            return true
        }
        return false
    }
}
