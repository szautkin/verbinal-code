import Foundation

/// Shared identifier/word-boundary primitives + the role verb lexicons used by BOTH the function extractor
/// (header-string heuristics) and the construct classifier (token heuristics). Previously each file inlined
/// its own copy of "is this an identifier char", the leading-verb prefix matcher, and the make/handle verb
/// lists — so the same convention was encoded twice and could drift. This is the single source of truth.

/// Identifier-text predicates: what counts as an identifier character, and the leading-verb prefix matcher.
enum IdentifierText {
    /// A character that may appear inside a JS/TS/Swift/Python identifier (`$` included for JS/TS).
    @inline(__always) static func isIdentChar(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "_" || c == "$"
    }

    /// Does `name` begin with any of `prefixes` as a leading verb? With `requireUppercaseAfter`, the prefix
    /// must be followed by an uppercase letter — so camelCase `makeThing` matches but `maker` does not (the
    /// convention for Swift/JS/TS, where word breaks are capitals). Python passes `false` (snake_case names
    /// like `make_user` have no capital after the verb). Mirrors the old `matchesPrefixPattern`.
    static func matchesPrefix(_ name: String, anyOf prefixes: [String], requireUppercaseAfter: Bool) -> Bool {
        for p in prefixes where name.hasPrefix(p) {
            if !requireUppercaseAfter { return true }
            let idx = name.index(name.startIndex, offsetBy: p.count)
            if idx < name.endIndex, name[idx].isUppercase { return true }
        }
        return false
    }
}

/// The leading-verb lexicons that map a function NAME to an architectural role. Kept here so the function
/// extractor's kind classification and the construct classifier's role scoring agree on the same vocabulary
/// (the two `make/create/build/new` + `on/handle` lists used to be written out in both).
enum RoleLexicon {
    /// Factory verbs (`makeThing`, `createSession`, …). The construct classifier additionally treats `init`
    /// as a factory verb (Swift initializers); that extra term stays local to the classifier.
    static let factoryVerbs = ["make", "create", "build", "new"]
    /// Event/handler verbs (`onTap`, `handleClick`, …).
    static let handlerVerbs = ["on", "handle"]
}
