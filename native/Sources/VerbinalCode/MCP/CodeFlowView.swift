// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation
import simd

/// What a walk-through step's camera sees, from the board as it is now (QA3-05). The step's subject — the glyphs of
/// its files — is looked at; everything belonging to OTHER islands is what can be in the way: their plates,
/// buildings, the packages under them and the channels over them.
extension AppActions {
    /// The step's subject as points (each glyph's top centre) and the rest of the board as named boxes.
    func stepViewInputs(_ step: CodeFlowSpec.Step) -> (samples: [SIMD3<Float>], occluders: [StepView.Box])? {
        guard let proxy = m.boardRenderProxy else { return nil }
        let files = spotlightFiles(step)
        guard !files.isEmpty else { return nil }
        let boxes = proxy.pickBoxes()
        func isSubject(_ t: HoverTarget) -> Bool {
            switch t {
            case .file(let p): return files.contains(p)
            case .function(let f): return files.contains(f.filePath)
            default: return false
            }
        }
        var tops: [SIMD3<Float>] = []
        var subjectIslands = Set<String>()
        for b in boxes where isSubject(b.target) {
            tops.append(SIMD3((b.mn.x + b.mx.x) / 2, b.mx.y, (b.mn.z + b.mx.z) / 2))
            if let i = b.island { subjectIslands.insert(i) }
        }
        guard !tops.isEmpty else { return nil }
        // Under the spotlight, other islands' packages and channels fold away (C3): not in the way.
        let folding = m.foldsOtherIslands
        var occluders: [StepView.Box] = []
        for b in boxes {
            if let i = b.island, subjectIslands.contains(i) { continue }
            if folding, Renderer.folds(b.target, island: b.island, stepIslands: subjectIslands) { continue }
            let owner = b.island.map { m.islandDisplayName($0) }
            switch b.target {
            case .base:   // the pick is the plate's top; the plate itself is as thick as BoardScene makes it
                occluders.append(.init(min: b.mn - SIMD3(0, BoardScene.plateThickness, 0), max: b.mx, name: owner ?? "an island"))
            case .file, .function:
                occluders.append(.init(min: b.mn, max: b.mx, name: owner ?? "an island"))
            case .package:
                occluders.append(.init(min: b.mn, max: b.mx, name: owner.map { "\($0)'s packages" } ?? "packages"))
            case .channel(let c):
                occluders.append(.init(min: b.mn, max: b.mx, name: "the \(c.displayName) sky channel"))
            case .cluster(_, let p, _, _, _, _):
                occluders.append(.init(min: b.mn, max: b.mx, name: (p as NSString).lastPathComponent))
            case .district:   // a footprint on a dissected island (its pieces' plates are thin): never in the way
                break
            }
        }
        return (StepView.samples(tops), occluders)
    }

    /// The step on screen, seen from the camera as it is now.
    func stepViewNow() -> StepView.Report? {
        guard let step = m.codeFlow?.step, let cam = m.boardCamera, let input = stepViewInputs(step) else { return nil }
        let dir = StepView.Direction(azimuth: cam.azimuth, elevation: cam.elevation)
        return StepView.visibility(input.samples, back: StepView.back(dir), eye: cam.isOrthographic ? nil : cam.eye,
                                   occluders: input.occluders)
    }

    /// `get_current_view`'s walk-through part: which step, and how much of it the camera sees.
    func codeFlowViewJSON() -> [String: Any]? {
        guard let flow = m.codeFlow, let step = flow.step else { return nil }
        var d: [String: Any] = ["step": flow.index + 1, "of": flow.spec.steps.count, "title": step.title]
        if let r = stepViewNow() {
            var v: [String: Any] = ["visible": (Double(r.visible) * 100).rounded() / 100, "blockedBy": r.blockedBy]
            if let chosen = flow.view {   // where the step was framed from, and why (C2)
                v["azimuthDeg"] = Int((chosen.direction.azimuth * 180 / .pi).rounded())
                v["elevationDeg"] = Int((chosen.direction.elevation * 180 / .pi).rounded())
                v["from"] = chosen.own ? "the step's own camera" : "the walk-through's view, turned as little as it takes to see the step"
            }
            d["view"] = v
        }
        return d
    }
}
