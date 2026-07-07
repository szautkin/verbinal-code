import XCTest
import TestSupport
@testable import VerbinalCode

/// Shared scaffolding for the refactor suites (rename/move/extract/bindings) — one home for the
/// temp-dir repo model, the FunctionSymbol factory, and the Result-failure unwrapper that used to
/// be hand-rolled per file.
extension XCTestCase {
    /// A temp-dir repo with the given files, wrapped in a fresh AppModel (self-cleaning defaults).
    /// Callers `defer { try? FileManager.default.removeItem(atPath: root) }`.
    @MainActor
    func makeRepoModel(_ files: [String: String],
                       defaultsKey: String = "refactor") throws -> (model: AppModel, root: String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("refactor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, contents) in files {
            let url = dir.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try contents.write(to: url, atomically: true, encoding: .utf8)
        }
        let m = AppModel(defaults: ephemeralDefaults(defaultsKey))
        m.repo = RepoModel(root: dir.path, files: files.keys.sorted().map { FileEntry(path: $0, loc: 9, bytes: 90) })
        return (m, dir.path)
    }
}

/// The analyzer-symbol boilerplate every refactor test seeds.
func fnSymbol(_ name: String, path: String, lines: ClosedRange<Int>) -> FunctionSymbol {
    FunctionSymbol(name: name, filePath: path, startLine: lines.lowerBound, endLine: lines.upperBound,
                   kind: .impure, isAsync: false, isExported: false)
}

/// Unwrap a Result's failure for assertion (nil when it succeeded).
func unwrapFailure<S, F>(_ r: Result<S, F>) -> F? {
    if case .failure(let f) = r { return f }
    return nil
}
