import Foundation
import ParserKit

// Dev-only harness: runs ParserKit over every source file under a directory and reports coverage,
// performance, and robustness — plus parseable `ANOMALY` lines for anything worth investigating
// (out-of-bounds spans, invalid Swift decl spans, zero-token backed files, diagnostics on
// real-world code, slow files). Not a product target.   Usage:  swift run -c release Bench <dir>

guard CommandLine.arguments.count >= 2 else {
    FileHandle.standardError.write(Data("usage: Bench <dir> | Bench --dump <file>\n".utf8)); exit(2)
}

// --dump <file>: print each token as `kind <TAB> «text»` plus diagnostics, for reviewing
// classification correctness on a real file.
if CommandLine.arguments[1] == "--dump", CommandLine.arguments.count >= 3 {
    let file = CommandLine.arguments[2]
    guard let data = FileManager.default.contents(atPath: file),
          let text = String(data: data, encoding: .utf8) else { exit(1) }
    let ns = text as NSString
    let r = ParserKit.highlight(text: text, language: Language.detect(path: file))
    print("# \(file)  (\(Language.detect(path: file).rawValue))  tokens=\(r.tokens.count) diags=\(r.diagnostics.count)")
    for t in r.tokens.sorted(by: { $0.range.location < $1.range.location }) {
        let frag = ns.substring(with: t.range).replacingOccurrences(of: "\n", with: "⏎")
        print("\("\(t.kind)".padding(toLength: 11, withPad: " ", startingAt: 0))\t«\(frag)»")
    }
    for d in r.diagnostics { print("DIAG L\(d.line): \(d.message)") }
    exit(0)
}

let root = CommandLine.arguments[1]
let label = (root as NSString).lastPathComponent

let exts: Set<String> = [
    "swift", "js", "mjs", "cjs", "jsx", "ts", "mts", "cts", "tsx", "py", "pyi", "kt", "kts",
    "cs", "csx", "c", "cpp", "cc", "cxx", "c++", "hpp", "hh", "hxx", "h", "ipp", "tpp", "inl",
    "rs", "java", "go", "php", "phtml", "rb", "rake", "gemspec",
    "json", "md", "markdown", "toml", "ini", "cfg", "properties", "yaml", "yml",
    "sh", "bash", "zsh", "css", "scss", "less", "html", "htm", "xml", "svg", "vue",
]
let fm = FileManager.default

var files: [String] = []
if let walker = fm.enumerator(atPath: root) {
    for case let rel as String in walker where exts.contains((rel as NSString).pathExtension.lowercased()) {
        if rel.contains("/.git/") || rel.contains("node_modules/") { continue }
        files.append(root + "/" + rel)
    }
}

struct Stat { var files = 0; var tokens = 0; var diags = 0; var bytes = 0; var ms = 0.0; var filesWithDiags = 0 }
var byLang: [Language: Stat] = [:]
var anomalies: [String] = []
func anomaly(_ type: String, _ path: String, _ detail: String) {
    anomalies.append("ANOMALY\t\(type)\t\(path)\t\(detail)")
}

for path in files {
    guard let data = fm.contents(atPath: path), data.count < 4_000_000,
          let text = String(data: data, encoding: .utf8) else { continue }
    let lang = Language.detect(path: path)
    let nsLen = (text as NSString).length
    let lineCount = text.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }

    let t0 = Date()
    let result = ParserKit.highlight(text: text, language: lang)
    let ms = Date().timeIntervalSince(t0) * 1000

    var st = byLang[lang] ?? Stat()
    st.files += 1; st.tokens += result.tokens.count; st.diags += result.diagnostics.count
    st.bytes += data.count; st.ms += ms
    if !result.diagnostics.isEmpty { st.filesWithDiags += 1 }
    byLang[lang] = st

    // Robustness: token spans in bounds.
    for tk in result.tokens where tk.range.location < 0 || tk.range.length < 0 || NSMaxRange(tk.range) > nsLen {
        anomaly("OOB", path, "\(tk.range) len \(nsLen)")
    }
    // Robustness: token spans non-overlapping when sorted.
    do {
        var prevEnd = 0
        for tk in result.tokens.sorted(by: { $0.range.location < $1.range.location }) {
            if tk.range.location < prevEnd { anomaly("SPAN", path, "overlap \(tk.range) prevEnd \(prevEnd)") }
            prevEnd = max(prevEnd, NSMaxRange(tk.range))
        }
    }
    // A backed language with real content but zero tokens is a clear highlighter gap.
    if result.tokens.isEmpty, nsLen > 120, lang != .json, lang != .markdown, lang != .plain {
        anomaly("ZEROCOV", path, "\(nsLen) chars, 0 tokens")
    }
    // Diagnostics on real-world code: likely a real error, but worth confirming it isn't a false positive.
    if !result.diagnostics.isEmpty {
        anomaly("DIAG", path, "\(result.diagnostics.count): \(result.diagnostics.first!.message) @L\(result.diagnostics.first!.line)")
    }
    // Slow files (perf outliers).
    if ms > 60 { anomaly("SLOW", path, "\(String(format: "%.0f", ms)) ms, \(data.count) bytes") }

    // Board path: validate Swift decl spans (now drives the 3D glyphs).
    if lang == .swift {
        for d in ParserKit.swiftDecls(text) {
            if d.startLine < 1 || d.endLine < d.startLine || d.endLine > lineCount {
                anomaly("SPAN", path, "\(d.name) L\(d.startLine)-\(d.endLine) of \(lineCount)")
            }
        }
    }
}

func f1(_ d: Double) -> String { String(format: "%.1f", d) }
var total = Stat()
print("=== \(label) ===")
for (lang, st) in byLang.sorted(by: { $0.value.files > $1.value.files }) {
    let mb = Double(st.bytes) / 1_048_576
    print("  \(lang.rawValue.padding(toLength: 11, withPad: " ", startingAt: 0)) files \(st.files)  tokens \(st.tokens)  diagFiles \(st.filesWithDiags)  \(f1(mb))MB  \(f1(st.ms > 0 ? mb/(st.ms/1000) : 0))MB/s")
    total.files += st.files; total.tokens += st.tokens; total.diags += st.diags
    total.bytes += st.bytes; total.ms += st.ms; total.filesWithDiags += st.filesWithDiags
}
let counts = Dictionary(grouping: anomalies) { $0.split(separator: "\t")[1] }.mapValues { $0.count }
print("  TOTAL files \(total.files)  tokens \(total.tokens)  diagFiles \(total.filesWithDiags)  \(f1(Double(total.bytes)/1_048_576))MB  wall \(f1(total.ms))ms")
print("  anomalies: \(counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
for a in anomalies.prefix(60) { print(a) }
