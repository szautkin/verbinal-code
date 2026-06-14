import Foundation
import ParserKit

// Dev-only harness: runs ParserKit.highlight over every source file under a directory and reports
// coverage, performance, and robustness (out-of-bounds spans, crashes, files flagged with
// diagnostics). Not a product target.   Usage:  swift run Bench <dir>

guard CommandLine.arguments.count >= 2 else {
    FileHandle.standardError.write(Data("usage: Bench <dir>\n".utf8)); exit(2)
}
let root = CommandLine.arguments[1]
let verbose = CommandLine.arguments.contains("-v")

let exts: Set<String> = ["swift", "js", "mjs", "cjs", "jsx", "ts", "mts", "cts", "tsx", "py", "pyi"]
let fm = FileManager.default

var files: [String] = []
if let walker = fm.enumerator(atPath: root) {
    for case let rel as String in walker where exts.contains((rel as NSString).pathExtension.lowercased()) {
        if rel.contains("/.git/") { continue }
        files.append(root + "/" + rel)
    }
}

struct Stat { var files = 0; var tokens = 0; var diags = 0; var bytes = 0; var ms = 0.0; var filesWithDiags = 0 }
var byLang: [Language: Stat] = [:]
var oob = 0
var worstDiag: (path: String, count: Int, sample: String) = ("", 0, "")

for path in files {
    guard let data = fm.contents(atPath: path), data.count < 2_000_000,
          let text = String(data: data, encoding: .utf8) else { continue }
    let lang = Language.detect(path: path)
    let t0 = Date()
    let result = ParserKit.highlight(text: text, language: lang)
    let ms = Date().timeIntervalSince(t0) * 1000

    var st = byLang[lang] ?? Stat()
    st.files += 1; st.tokens += result.tokens.count; st.diags += result.diagnostics.count
    st.bytes += data.count; st.ms += ms
    if !result.diagnostics.isEmpty { st.filesWithDiags += 1 }
    byLang[lang] = st

    let len = (text as NSString).length
    for tk in result.tokens where tk.range.location < 0 || NSMaxRange(tk.range) > len {
        oob += 1
        if oob <= 5 { FileHandle.standardError.write(Data("OOB \(tk.range) len \(len) in \(path)\n".utf8)) }
    }
    if result.diagnostics.count > worstDiag.count {
        worstDiag = (path, result.diagnostics.count, result.diagnostics.first?.message ?? "")
    }
    if verbose && !result.diagnostics.isEmpty {
        print("  \(result.diagnostics.count) diag(s): \(path) — \(result.diagnostics.first?.message ?? "")")
    }
}

func fmt(_ d: Double) -> String { String(format: "%.1f", d) }

print("\n=== ParserKit bench: \(root) ===")
print(String(format: "%-12@ %7@ %9@ %8@ %10@ %8@ %9@",
             "lang" as NSString, "files" as NSString, "tokens" as NSString, "diags" as NSString,
             "files/diag" as NSString, "MB" as NSString, "MB/s" as NSString))
var total = Stat()
for (lang, st) in byLang.sorted(by: { $0.value.files > $1.value.files }) {
    let mb = Double(st.bytes) / 1_048_576
    let mbps = st.ms > 0 ? mb / (st.ms / 1000) : 0
    print(String(format: "%-12@ %7d %9d %8d %10d %8@ %9@",
                 lang.rawValue as NSString, st.files, st.tokens, st.diags, st.filesWithDiags,
                 fmt(mb) as NSString, fmt(mbps) as NSString))
    total.files += st.files; total.tokens += st.tokens; total.diags += st.diags
    total.bytes += st.bytes; total.ms += st.ms; total.filesWithDiags += st.filesWithDiags
}
let totMB = Double(total.bytes) / 1_048_576
print("---")
print(String(format: "%-12@ %7d %9d %8d %10d %8@ %9@",
             "total" as NSString, total.files, total.tokens, total.diags, total.filesWithDiags,
             fmt(totMB) as NSString, fmt(total.ms > 0 ? totMB / (total.ms / 1000) : 0) as NSString))
print("out-of-bounds spans: \(oob)   wall: \(fmt(total.ms)) ms")
if worstDiag.count > 0 {
    print("most diagnostics: \(worstDiag.count) in \(worstDiag.path)\n   e.g. \(worstDiag.sample)")
}
