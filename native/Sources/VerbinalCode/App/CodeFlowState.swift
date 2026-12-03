// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// A guided walk through how the code works (CF-03/04): numbered steps, each naming what to look at, what moves
/// between whom, and where to read the code. Shown inside a temporary view (`ViewLens`), so following it never
/// changes the person's saved layout. Codable as the shape `present_code_flow` takes and a saved flow is stored in.
struct CodeFlowSpec: Codable, Equatable, Sendable {
    struct LensSlab: Codable, Equatable, Sendable {
        var name: String
        var under: String?
        var query: String?
        var color: String?
        var shape: String?
    }
    struct Lens: Codable, Equatable, Sendable {
        var viewMode: String?          // "file" | "function"
        var links: String?             // "flowOnly" hides the board's links so the flow's own read alone
        var slabs: [LensSlab]?
        var gitGlow: Bool?             // show what is changing in git (e.g. "what my branch touches") — Exit restores the person's setting
    }
    struct Hop: Codable, Equatable, Sendable {
        var from: String
        var to: String
        var label: String?             // what travels, e.g. "SyntaxTree"
        var color: String?             // #RRGGBB
    }
    struct OpenCode: Codable, Equatable, Sendable {
        var path: String
        var line: Int?
    }
    struct Step: Codable, Equatable, Sendable {
        var title: String
        var caption: String?
        var focus: String?             // a node to frame: file:/fn:/dir:/slab:<name>/base:<dir>
        var highlight: [String]?
        var openCode: OpenCode?
        var flow: [Hop]?
    }
    var title: String
    var lens: Lens?
    var steps: [Step]
}

/// The walk-through as it is being shown: the spec and which step is up.
struct CodeFlowState: Equatable {
    var spec: CodeFlowSpec
    var index: Int = 0
    var playing = false

    var step: CodeFlowSpec.Step? { spec.steps.indices.contains(index) ? spec.steps[index] : nil }
    var canGoBack: Bool { index > 0 }
    var canGoOn: Bool { index + 1 < spec.steps.count }
}
