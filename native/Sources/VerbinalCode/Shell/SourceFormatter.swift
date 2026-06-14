import Foundation

/// Save-time fix-ups — the language-agnostic baseline applied by `EditorDocument.save()`:
///   • trim trailing whitespace (spaces/tabs) from every line,
///   • collapse trailing blank lines and ensure exactly one final newline (none for an empty file).
/// Indentation is left intact (no reflow). `normalize` is idempotent.
enum SourceFormatter {
    static func normalize(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n").map(trimTrailing)
        while lines.count > 1, lines.last == "" { lines.removeLast() }
        let joined = lines.joined(separator: "\n")
        return joined.isEmpty ? "" : joined + "\n"
    }

    /// Drop trailing spaces/tabs (but not `\r`, so CRLF line endings survive).
    private static func trimTrailing(_ line: String) -> String {
        var end = line.endIndex
        while end > line.startIndex {
            let prev = line.index(before: end)
            let c = line[prev]
            if c == " " || c == "\t" { end = prev } else { break }
        }
        return String(line[line.startIndex..<end])
    }
}
