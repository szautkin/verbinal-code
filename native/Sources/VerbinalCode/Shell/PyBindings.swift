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

        // Parameters: the def line's parenthesized list (may span lines; scan until the ':').
        if let open = body.firstIndex(of: "(") {
            var depth = 0
            var end = open
            for idx in body.indices[open...] {
                let c = body[idx]
                if c == "(" { depth += 1 }
                else if c == ")" { depth -= 1; if depth == 0 { end = idx; break } }
            }
            let params = body[body.index(after: open)..<end].split(separator: ",")
            for p in params {
                var head = p.trimmingCharacters(in: .whitespaces)
                head = head.trimmingCharacters(in: CharacterSet(charactersIn: "*"))   // *args / **kwargs
                let bare = head.prefix { $0.isLetter || $0.isNumber || $0 == "_" }    // strip `: type` / `= default`
                if bare == name { return true }
            }
        }

        for raw in lines.dropFirst() {   // the def line itself was handled above
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("#") { continue }
            if bindsViaAssignment(t, name) { return true }
            if bindsViaFor(t, name) { return true }
            if bindsViaAs(t, name) { return true }
            if t.hasPrefix("def \(name)(") || t == "class \(name)" || t.hasPrefix("class \(name)(")
                || t.hasPrefix("class \(name):") { return true }
        }
        return false
    }

    /// `name` appears as a bare word LEFT of a top-level assignment `=` (incl. `+=` etc. and
    /// annotated `x: int = …`), and not as an attribute (`self.name = …` binds nothing local).
    private static func bindsViaAssignment(_ line: String, _ name: String) -> Bool {
        for kw in ["if ", "elif ", "while ", "return ", "yield ", "assert ", "lambda "] where line.hasPrefix(kw) { return false }
        let ns = line as NSString
        var eq = -1
        var i = 0
        while i < ns.length {   // first '=' that isn't ==, !=, <=, >= (aug-assign's x= tail is fine)
            let c = ns.character(at: i)
            if c == 0x3D {   // '='
                let prev: unichar = i > 0 ? ns.character(at: i - 1) : 0
                let next: unichar = i + 1 < ns.length ? ns.character(at: i + 1) : 0
                if prev != 0x21, prev != 0x3C, prev != 0x3E, next != 0x3D, prev != 0x3D { eq = i; break }
                if prev == 0x3D || next == 0x3D { i += 1 }   // skip the second '=' of a comparison
            }
            i += 1
        }
        guard eq > 0 else { return false }
        let lhs = ns.substring(to: eq)
        return wholeWord(name, in: lhs, notAfterDot: true)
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
