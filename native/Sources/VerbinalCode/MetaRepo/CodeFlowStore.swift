// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// Saved walk-throughs (CF-05): `.verbinal-code/flows/<slug>.json` in the repository, beside the committable layout —
/// so a team commits "Onboarding tour" or "How a request flows" once, and anyone replays it in the app without an
/// assistant. Byte-deterministic (sorted keys), so saving the same flow twice is no diff. Written through the same
/// confined writer as every other repo write.
enum CodeFlowStore {
    static let folder = ".verbinal-code/flows"

    /// A file name from a title: lowercase letters and digits, words joined by dashes ("How a request flows" → "how-a-request-flows").
    static func slug(_ title: String) -> String {
        let words = title.lowercased().split { !($0.isLetter || $0.isNumber) || !$0.isASCII }
        let s = words.joined(separator: "-")
        return s.isEmpty ? "flow" : String(s.prefix(64))
    }

    static func path(slug: String) -> String { "\(folder)/\(slug).json" }

    static func encode(_ spec: CodeFlowSpec) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(spec) + Data("\n".utf8)
    }

    /// Saves `spec` as `<slug>.json`; returns the repo-relative path written.
    @discardableResult
    static func save(_ spec: CodeFlowSpec, slug: String? = nil, root: String) throws -> String {
        let p = path(slug: slug.map(Self.slug) ?? Self.slug(spec.title))
        try RepoPaths.write(try encode(spec), to: p, root: root)
        return p
    }

    /// One saved file: its flow when it is a good one, else what is wrong with it. `json` is the file as written.
    struct Entry {
        let slug: String
        let spec: CodeFlowSpec?
        let json: [String: Any]?
        let problem: String?
    }

    /// Every saved flow, by slug (sorted) — the broken ones too, each with its problem, so a file never just vanishes
    /// from the list (Norman: an error you can see is one you can fix).
    static func list(root: String) -> [Entry] {
        let dir = URL(fileURLWithPath: root).appendingPathComponent(folder)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }.sorted().map { name in
            let slug = String(name.dropLast(5))
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)),
                  let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                return Entry(slug: slug, spec: nil, json: nil, problem: "not a JSON object")
            }
            let problems = CodeFlowSpec.problems(in: raw)
            let spec = problems.isEmpty ? try? JSONDecoder().decode(CodeFlowSpec.self, from: data) : nil
            return Entry(slug: slug, spec: spec, json: raw, problem: problems.isEmpty ? nil : problems.joined(separator: "; "))
        }
    }

    static func load(slug: String, root: String) -> CodeFlowSpec? { list(root: root).first { $0.slug == slug }?.spec }
}
