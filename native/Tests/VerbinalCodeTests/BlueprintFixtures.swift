import Foundation
import XCTest
@testable import VerbinalCode

/// The sign-up chain of the spec's sketch (△ → ▭ → ⌭ → ◇), corrected per the plan's R7, as every blueprint test's
/// shared input — and the golden files the compilers are checked against. Read from the source tree by path.
enum BlueprintFixtures {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/blueprint")

    static func signupData() throws -> Data { try Data(contentsOf: folder.appendingPathComponent("signup.json")) }
    static func signup() throws -> BlueprintGraph { try JSONDecoder().decode(BlueprintGraph.self, from: signupData()) }

    /// Golden check: `actual` must equal the file at `name` under Fixtures/blueprint. A missing file is written (and the
    /// test fails, asking for a review); `UPDATE_GOLDEN=1` rewrites every one.
    static func assertGolden(_ actual: Data, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let url = folder.appendingPathComponent(name)
        let update = ProcessInfo.processInfo.environment["UPDATE_GOLDEN"] == "1"
        guard !update, let expected = try? Data(contentsOf: url) else {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? actual.write(to: url)
            XCTFail("wrote golden \(name) — review it, then run again", file: file, line: line)
            return
        }
        if actual != expected {
            XCTFail("\(name) differs from its golden file:\n" + firstDifference(expected, actual), file: file, line: line)
        }
    }

    private static func firstDifference(_ a: Data, _ b: Data) -> String {
        let al = String(decoding: a, as: UTF8.self).components(separatedBy: "\n")
        let bl = String(decoding: b, as: UTF8.self).components(separatedBy: "\n")
        for i in 0..<max(al.count, bl.count) where (al.indices.contains(i) ? al[i] : nil) != (bl.indices.contains(i) ? bl[i] : nil) {
            return "line \(i + 1)\n  golden: \(al.indices.contains(i) ? al[i] : "<end>")\n  actual: \(bl.indices.contains(i) ? bl[i] : "<end>")"
        }
        return "(same lines, different bytes)"
    }
}
