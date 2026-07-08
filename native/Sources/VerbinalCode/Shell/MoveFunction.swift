import Foundation

/// Move a FUNCTION's source block from one file to another — the CodeWorld-native refactor: the
/// world renders functions as citizens of islands, and this lets one emigrate. TEXTUAL and
/// consent-oriented, stated plainly: the block moves verbatim — imports the function needs and
/// references to it are the caller's to reconcile (the analyzer re-runs after the move, so the
/// world and call graph update immediately). Both rewrites are planned together and applied
/// atomically per file.
enum MoveFunction {
    /// Where the block lands in the target: after line N (0 = the very top), or the end of file.
    enum Position: Equatable { case end, afterLine(Int) }

    struct Plan: Equatable {
        let functionName: String
        let sourcePath: String
        let targetPath: String
        let movedText: String        // the extracted block, normalized to end in exactly one \n
        let newSourceText: String
        let newTargetText: String
        let targetInsertLine: Int    // 1-based first line of the block in the NEW target
    }
    enum Failure: Error, Equatable {
        case samePath, badRange
        var message: String {
            switch self {
            case .samePath: return "source and target are the same file"
            case .badRange: return "the function's line range doesn't match the source file (stale analysis? re-analyze)"
            }
        }
    }

    static func plan(name: String, lines: ClosedRange<Int>,
                     sourcePath: String, sourceText: String,
                     targetPath: String, targetText: String,
                     at position: Position) -> Result<Plan, Failure> {
        guard sourcePath != targetPath else { return .failure(.samePath) }
        let sourceLines = sourceText.components(separatedBy: "\n")
        // Analysis can lag the live buffer: a shifted range would excise a NEIGHBOR's lines. The
        // claimed first line must still hold the function's own name, and the range must fit.
        guard lines.upperBound <= sourceLines.count,
              !IndentEngine.occurrences(of: name, in: sourceLines[lines.lowerBound - 1],
                                        excluded: [], cap: 1).isEmpty
        else { return .failure(.badRange) }
        // Decorators travel WITH the function — leaving `@route` behind re-aims it at whatever
        // follows (or leaves a SyntaxError at EOF).
        var first = lines.lowerBound
        while first > 1, sourceLines[first - 2].trimmingCharacters(in: .whitespaces).hasPrefix("@") {
            first -= 1
        }
        let lines = first...lines.upperBound
        guard let block = IndentEngine.rangeOfLines(lines, in: sourceText),
              IndentEngine.lineCol(text: sourceText, caret: block.location).line == lines.lowerBound
        else { return .failure(.badRange) }

        let ns = sourceText as NSString
        var moved = ns.substring(with: block)
        // Strip trailing blank lines (LF or CRLF) and end in exactly one newline — `hasSuffix("\n")`
        // is FALSE for a "\r\n"-terminated block (CRLF is one grapheme), so the old strip doubled it.
        let mns = moved as NSString
        var mEnd = mns.length
        while mEnd > 0, mns.character(at: mEnd - 1) == 0x0A || mns.character(at: mEnd - 1) == 0x0D { mEnd -= 1 }
        moved = mns.substring(to: mEnd) + "\n"                       // the block travels tight, one terminator

        // Remove from the source, collapsing the seam to at most ONE blank line (a clean excision,
        // not a crater of blank lines where the function lived).
        let remainder = NSMutableString(string: sourceText)
        remainder.replaceCharacters(in: block, with: "")
        collapseSeam(remainder, around: block.location)

        // Insert into the target with one-blank-line separation on the populated side(s).
        let target = NSMutableString(string: targetText)
        if target.length > 0, target.character(at: target.length - 1) != 0x0A { target.append("\n") }   // CRLF-safe (utf16 last unit)
        let insertAt: Int
        switch position {
        case .end:
            insertAt = target.length
        case .afterLine(let n) where n <= 0:
            insertAt = 0
        case .afterLine(let n):
            let upper = IndentEngine.rangeOfLines(1...n, in: target as String)
            insertAt = upper.map(NSMaxRange) ?? target.length
        }
        var piece = moved
        if insertAt > 0, target.character(at: insertAt - 1) == 0x0A,
           insertAt < 2 || target.character(at: insertAt - 2) != 0x0A { piece = "\n" + piece }
        if insertAt < target.length, target.character(at: insertAt) != 0x0A { piece += "\n" }
        target.insert(piece, at: insertAt)

        let firstLine = IndentEngine.lineCol(text: target as String,
                                             caret: insertAt + (piece.hasPrefix("\n") ? 1 : 0)).line
        return .success(Plan(functionName: name, sourcePath: sourcePath, targetPath: targetPath,
                             movedText: moved, newSourceText: remainder as String,
                             newTargetText: target as String, targetInsertLine: firstLine))
    }

    /// After deleting the block at `at`, tidy the newline run straddling the seam: at most one blank
    /// line mid-file, NO blank lines left at the very top, and a single final newline at the very end.
    private static func collapseSeam(_ s: NSMutableString, around at: Int) {
        var lo = min(at, s.length)
        while lo > 0, s.character(at: lo - 1) == 0x0A { lo -= 1 }
        var hi = min(at, s.length)
        while hi < s.length, s.character(at: hi) == 0x0A { hi += 1 }
        let run = NSRange(location: lo, length: hi - lo)
        let keep = lo == 0 ? "" : (hi == s.length ? "\n" : "\n\n")   // top / end / mid-file
        if run.length > (keep as NSString).length {
            s.replaceCharacters(in: run, with: keep)
        }
    }
}
