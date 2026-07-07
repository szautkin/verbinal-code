import Foundation
import ParserKit

/// Scoped symbol rename — ⇧F6 and the `rename_symbol` MCP tool. Every WHOLE-WORD occurrence of
/// `name` outside string/comment tokens, across the repo, becomes `to`. "Scoped" honestly: the
/// analyzer doesn't resolve bindings yet, so two different symbols sharing a name rename together —
/// which is why the cross-file flow PREVIEWS in the Search tab and applies only on confirm, while a
/// same-file rename applies immediately as one undoable buffer edit. Strings and comments are
/// protected per file by ParserKit's own tokenization (a `"run"` literal survives renaming `run`).
enum RenameSymbol {
    struct FilePlan: Equatable {
        let path: String
        let occurrences: [NSRange]   // in the ORIGINAL text, ascending
        let newText: String
        let sourceStamp: Int         // stamp(planTimeText) — apply verifies nothing changed since
    }

    /// A same-process fingerprint of a file's plan-time text (Hasher is seeded per process, which is
    /// exactly the lifetime a pendingRename can have). Apply refuses when the stamp drifted.
    static func stamp(_ text: String) -> Int {
        var h = Hasher()
        h.combine(text)
        return h.finalize()
    }

    /// The one token-protected occurrence scan both rename paths share: whole-word matches of `name`
    /// outside string/comment tokens (per the file's own language).
    static func protectedOccurrences(of name: String, in text: String, path: String) -> [NSRange] {
        let tokens = ParserKit.highlight(text: text, language: Language.detect(path: path)).tokens
        let excluded = tokens.compactMap { ($0.kind == .string || $0.kind == .comment) ? $0.range : nil }
        return IndentEngine.occurrences(of: name, in: text, excluded: excluded, cap: 10_000)
    }
    struct Plan: Equatable {
        let name: String
        let to: String
        let files: [FilePlan]
        var totalOccurrences: Int { files.reduce(0) { $0 + $1.occurrences.count } }
    }
    enum Failure: Error, Equatable {
        case invalidIdentifier(String), sameName, nothingFound
        var message: String {
            switch self {
            case .invalidIdentifier(let s): return "“\(s)” is not a valid identifier"
            case .sameName:                 return "the new name is the same as the old one"
            case .nothingFound:             return "no occurrences found outside strings/comments"
            }
        }
    }

    static func isValidIdentifier(_ s: String) -> Bool {
        guard let f = s.utf16.first,
              (f >= 65 && f <= 90) || (f >= 97 && f <= 122) || f == 95 else { return false }
        return s.utf16.allSatisfy {
            ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 95
        }
    }

    /// Build the plan. `textFor` supplies file contents — the OPEN BUFFER's (possibly unsaved) text
    /// for the open file, disk for the rest; nil skips. Tokenization runs only on files that contain
    /// the name at all (cheap substring prefilter).
    static func plan(name: String, to: String, paths: [String],
                     textFor: (String) -> String?) -> Result<Plan, Failure> {
        guard isValidIdentifier(to) else { return .failure(.invalidIdentifier(to)) }
        guard isValidIdentifier(name) else { return .failure(.invalidIdentifier(name)) }
        guard name != to else { return .failure(.sameName) }
        var files: [FilePlan] = []
        for path in paths.sorted() {
            guard let text = textFor(path), text.contains(name) else { continue }
            let occ = protectedOccurrences(of: name, in: text, path: path)
            guard !occ.isEmpty else { continue }
            files.append(FilePlan(path: path, occurrences: occ, newText: apply(occ, to: to, in: text),
                                  sourceStamp: stamp(text)))
        }
        return files.isEmpty ? .failure(.nothingFound) : .success(Plan(name: name, to: to, files: files))
    }

    /// Replace ascending `occurrences` with `to` — back-to-front, so earlier ranges stay valid even
    /// when the replacement length differs.
    static func apply(_ occurrences: [NSRange], to: String, in text: String) -> String {
        let ns = NSMutableString(string: text)
        for r in occurrences.reversed() { ns.replaceCharacters(in: r, with: to) }
        return ns as String
    }
}
