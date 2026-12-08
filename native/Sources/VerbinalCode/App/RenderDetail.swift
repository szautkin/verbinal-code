// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// How CodeWorld draws the repository — the person's one choice between fidelity and frame rate, made with the pair of
/// buttons under the projection globe (a cathedral and a house) or `set_render_detail`.
///
/// Both modes draw through the same game-engine renderer: the GPU culls what no view can see and picks each building's
/// level of detail by its size on screen, so neither mode pays for what is off screen. They differ in what they ask of it.
enum RenderDetail: String, CaseIterable, Identifiable, Sendable {
    /// Every file is its own building at any repository size; full light — soft shadows, contact occlusion, the floor's
    /// reflection — at the display's full resolution.
    case detailed
    /// Large islands start as one shape per folder (open one to see its files), lighter light (no contact occlusion, no
    /// floor reflection) and a scene drawn at a lower resolution and scaled up — for huge repositories on modest Macs.
    case optimized

    var id: String { rawValue }

    var title: String { self == .detailed ? "Detailed" : "Optimized" }

    /// One line for the tooltip and the MCP reply: what the person gets, not how.
    var summary: String {
        switch self {
        case .detailed: return "every file is its own building, with full light and shadows"
        case .optimized: return "big folders as simple shapes and lighter effects, for speed on huge repositories"
        }
    }

    /// The scene's render resolution as a fraction of the display's (the composite scales it up).
    var renderScale: Float { self == .detailed ? 1.0 : 0.7 }
    /// Screen-space contact occlusion and the floor's planar reflection.
    var screenSpaceEffects: Bool { self == .detailed }
    /// Bounding radius on screen, in pixels, above which a building is drawn with its detailed mesh and shading.
    var detailPx: Float { self == .detailed ? 10 : 28 }

    static func parse(_ raw: String) -> RenderDetail? {
        switch raw.lowercased().trimmingCharacters(in: .whitespaces) {
        case "detailed", "detail", "full", "quality", "cathedral": return .detailed
        case "optimized", "optimised", "fast", "performance", "simple", "house", "home": return .optimized
        default: return nil
        }
    }
}
