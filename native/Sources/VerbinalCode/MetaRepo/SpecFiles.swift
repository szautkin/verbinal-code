// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import CryptoKit
import Foundation

/// The compiled spec files (`spec/…`) and how they are written (R10). Each file starts with a header saying where it
/// came from and the hash of what follows it; so a file a person edited by hand is KNOWN (its body no longer matches its
/// hash) and is never overwritten unless asked — and a file the compiler no longer makes (a part removed) is removed,
/// but only while it is still exactly what the compiler wrote. A file without the header is never touched: it is not
/// the compiler's. No manifest: every file carries its own proof.
enum SpecFiles {
    static let folder = "spec"
    static let marker = "GENERATED FROM \(BlueprintStore.path)"
    static let advice = "Edit the blueprint (Verbinal Code, or its MCP tools), then compile_blueprint. A hand edit here is kept: the next compile leaves this file alone."

    static func hash(_ body: String) -> String {
        SHA256.hash(data: Data(body.utf8)).map { String(format: "%02x", $0) }.joined().prefix(12).description
    }

    /// The file: two header lines (where it came from + the body's hash; what to do instead of editing), then `body`.
    static func stamp(_ body: String, markdown: Bool) -> String {
        let h = hash(body)
        return markdown
            ? "<!-- \(marker) · sha256:\(h) -->\n<!-- \(advice) -->\n\n" + body
            : "-- \(marker) · sha256:\(h)\n-- \(advice)\n\n" + body
    }

    enum State: Equatable {
        case ours(edited: Bool)   // the compiler's file — as it wrote it, or edited by hand since
        case notOurs              // no header: someone else's file
    }

    static func state(of text: String) -> State {
        let lines = text.split(separator: "\n", maxSplits: 3, omittingEmptySubsequences: false)
        guard lines.count == 4, let first = lines.first,
              let range = first.range(of: "\(marker) · sha256:") else { return .notOurs }
        let claimed = first[range.upperBound...].prefix(12)
        let body = String(lines[3])
        return .ours(edited: hash(body) != String(claimed))
    }

    struct Report: Equatable {
        var written: [String] = []
        var unchanged: [String] = []
        var removed: [String] = []
        var keptEdited: [String] = []   // hand-edited: left as they are (pass overwrite to replace them)
        var keptNotOurs: [String] = []  // at a path the compiler wanted, but not its file
        var failed: [String] = []
    }

    /// Writes `files` (repo-relative path → full text) under `root`, protecting hand edits, and removes the compiler's
    /// own files it no longer makes. Confined to the repository by `RepoPaths`.
    static func write(_ files: [String: String], root: String, overwrite: Bool = false) -> Report {
        var r = Report()
        let fm = FileManager.default
        for (path, text) in files.sorted(by: { $0.key < $1.key }) {
            let full = (root as NSString).appendingPathComponent(path)
            if let existing = fm.contents(atPath: full).map({ String(decoding: $0, as: UTF8.self) }) {
                if existing == text { r.unchanged.append(path); continue }
                switch state(of: existing) {
                case .notOurs: r.keptNotOurs.append(path); continue
                case .ours(edited: true) where !overwrite: r.keptEdited.append(path); continue
                case .ours: break
                }
            }
            do { try RepoPaths.write(Data(text.utf8), to: path, root: root); r.written.append(path) }
            catch { r.failed.append("\(path) (\(error.localizedDescription))") }
        }
        // The compiler's own files it no longer makes.
        let base = URL(fileURLWithPath: root).appendingPathComponent(folder)
        if let en = fm.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey]) {
            var stale: [String] = []
            for case let url as URL in en where (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                let rel = folder + "/" + String(url.standardizedFileURL.path.dropFirst(base.standardizedFileURL.path.count + 1))
                if files[rel] == nil { stale.append(rel) }
            }
            for rel in stale.sorted() {
                guard let url = RepoPaths.confined(root: root, path: rel),
                      let text = fm.contents(atPath: url.path).map({ String(decoding: $0, as: UTF8.self) }) else { continue }
                switch state(of: text) {
                case .ours(edited: false):
                    do { try fm.removeItem(at: url); r.removed.append(rel) } catch { r.failed.append("\(rel) (\(error.localizedDescription))") }
                case .ours(edited: true): r.keptEdited.append(rel)
                case .notOurs: break
                }
            }
        }
        return r
    }
}
