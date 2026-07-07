import Foundation

/// Project-wide LITERAL text search over the open repo's files — the engine behind the Search tab,
/// ⇧⌘F, and the `search_text` MCP tool. Pure given (root, paths, query) → deterministic result; the
/// caller decides the thread. Caps keep any query harmless: oversize files are skipped (the editor's
/// own 2 MB bar), binaries are sniffed out by a NUL in the first KB, at most one hit is reported per
/// line (a minified line can't spam the list), and the scan stops at `maxHits` with a truncation flag.
enum ProjectSearch {
    struct Hit: Equatable {
        let line: Int          // 1-based
        let column: Int        // 1-based, UTF-16 units
        let lineText: String   // the hit's line, trimmed, capped
    }
    struct FileHits: Equatable {
        let path: String
        let hits: [Hit]
    }
    struct Result: Equatable {
        let files: [FileHits]
        let totalHits: Int
        let truncated: Bool
        static let empty = Result(files: [], totalHits: 0, truncated: false)
    }

    /// `maxScanBytes` bounds the I/O, not just the RESULTS: a no-match query used to read every
    /// file in the repo regardless (seconds of scanning; a full download on dataless iCloud when
    /// invoked synchronously by the MCP tool). Hitting the byte budget reports `truncated`.
    static func run(root: String, paths: [String], query: String,
                    caseSensitive: Bool = false, maxHits: Int = 500,
                    maxScanBytes: Int = 64_000_000,
                    isCancelled: () -> Bool = { false }) -> Result {
        guard !query.isEmpty else { return .empty }
        let opts: NSString.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        var files: [FileHits] = []
        var total = 0
        var scanned = 0
        for path in paths.sorted() {
            if isCancelled() { break }
            if total >= maxHits || scanned >= maxScanBytes {
                return Result(files: files, totalHits: total, truncated: true)
            }
            let url = URL(fileURLWithPath: root + "/" + path)
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size < EditorDocument.maxEditableBytes,
                  let data = try? Data(contentsOf: url), !data.prefix(1024).contains(0),
                  let text = String(data: data, encoding: .utf8) else { continue }
            scanned += data.count
            let ns = text as NSString
            var hits: [Hit] = []
            var at = 0
            while at < ns.length, total < maxHits {
                let r = ns.range(of: query, options: opts, range: NSRange(location: at, length: ns.length - at))
                guard r.location != NSNotFound else { break }
                let lineRange = ns.lineRange(for: NSRange(location: r.location, length: 0))
                let lineText = ns.substring(with: lineRange).trimmingCharacters(in: .whitespacesAndNewlines)
                let pos = IndentEngine.lineCol(text: text, caret: r.location)
                hits.append(Hit(line: pos.line, column: pos.col, lineText: String(lineText.prefix(200))))
                total += 1
                at = NSMaxRange(lineRange)   // one hit per LINE — jump to the line, ⌘F within it
            }
            if !hits.isEmpty { files.append(FileHits(path: path, hits: hits)) }
        }
        return Result(files: files, totalHits: total, truncated: total >= maxHits)
    }
}
