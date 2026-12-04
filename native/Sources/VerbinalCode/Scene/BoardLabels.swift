// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation
import simd

/// What the board names without being hovered (QA-06: the sky capsules, the package discs and the landmark files
/// had no name unless you hovered each one — recognition rather than recall, NN/g #6). Pure: anchors come from the
/// built board, placement from a projection the caller supplies, so both are tested without a window.
struct BoardLabelAnchor: Equatable {
    enum Kind: Int, Comparable {
        case flow = -1                    // what travels along a code-flow hop: always named first
        case channel = 0, package, file   // also the order of precedence when two labels would overlap
        static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }
    let id: String
    let text: String
    let kind: Kind
    let point: SIMD3<Float>   // where the label hangs: just above the object
    let size: Float           // the object's world size — a label shows once the object is big enough on screen
    let weight: Float         // importance within its kind (importers, links): the bigger names win a tight spot
}

enum BoardLabels {
    /// While a walk-through step has the spotlight, only the names of what it is about stay — a name over a faded
    /// glyph would pull the eye back to what the step dims (pass-2 capture: Timer, Storage, Console / Log at full
    /// strength over a dimmed board). Packages and channels are never part of a step's files, so they go too.
    static func spotlit(_ anchors: [BoardLabelAnchor], files: Set<String>?) -> [BoardLabelAnchor] {
        guard let files else { return anchors }
        return anchors.filter { $0.kind == .flow || ($0.kind == .file && files.contains(String($0.id.dropFirst(5)))) }
    }

    /// How big an object must look (points) before its name is worth the room.
    static func minScreenSize(_ kind: BoardLabelAnchor.Kind) -> CGFloat {
        switch kind { case .flow: 0; case .channel: 14; case .package: 22; case .file: 46 }
    }
    static let maxLabels = 40
    static let maxFileCandidates = 300

    /// One anchor per sky channel, per package, and per file (its top face, in either view).
    static func anchors(from board: BuiltBoard) -> [BoardLabelAnchor] {
        var out: [BoardLabelAnchor] = []
        var seen = Set<String>()
        for p in board.picks {
            let top = SIMD3<Float>((p.mn.x + p.mx.x) / 2, p.mx.y, (p.mn.z + p.mx.z) / 2)
            switch p.target {
            case .channel(let c):
                guard seen.insert("ch:" + c.rawValue).inserted else { continue }
                out.append(BoardLabelAnchor(id: "ch:" + c.rawValue, text: c.displayName, kind: .channel,
                                            point: top + SIMD3(0, 0.3, 0), size: p.mx.y - p.mn.y, weight: 1))
            case .package(let m, _, let importers):
                guard seen.insert("pkg:" + m).inserted else { continue }
                out.append(BoardLabelAnchor(id: "pkg:" + m, text: m, kind: .package, point: top,
                                            size: max(p.mx.x - p.mn.x, p.mx.z - p.mn.z), weight: Float(importers)))
            default: continue
            }
        }
        // Files: degree = the links touching the file or any of its functions (keys are paths or "path#fn").
        var degree: [String: Int] = [:]
        for (key, links) in board.linksBySelectable {
            let path = key.split(separator: "#", maxSplits: 1).first.map(String.init) ?? key
            degree[path, default: 0] += links.count
        }
        // Only the best-connected files are candidates — the landmarks; the overlay re-projects every candidate on
        // every frame, so a 50,000-file board must not hand it 50,000.
        let files = board.fileFaces.map { path, face in
            BoardLabelAnchor(id: "file:" + path, text: (path as NSString).lastPathComponent, kind: .file,
                             point: face.center + SIMD3(0, 0.25, 0), size: 2 * max(face.halfX, face.halfZ),
                             weight: Float(degree[path] ?? 0))
        }.sorted { (-$0.weight, $0.id) < (-$1.weight, $1.id) }
        out += files.prefix(maxFileCandidates)
        return out.sorted { ($0.kind, -$0.weight, $0.id) < ($1.kind, -$1.weight, $1.id) }
    }

    /// A plate's top face — it hides what hangs beneath it (the underground packages) from a camera above it.
    struct Plate: Equatable {
        let minX, maxX, minZ, maxZ, y: Float
    }

    static func plates(from board: BuiltBoard) -> [Plate] {
        board.plateBounds.keys.sorted().compactMap { key in
            guard let r = board.plateBounds[key], let c = board.plateCenters[key] else { return nil }
            return Plate(minX: r.x, maxX: r.x + r.w, minZ: r.z, maxZ: r.z + r.d, y: c.y - 1.5)   // plateCenters sit 1.5 above the top
        }
    }

    /// Whether a plate stands between the eye and `p` — the segment crosses a plate's top face inside its footprint.
    static func hidden(_ p: SIMD3<Float>, from eye: SIMD3<Float>, by plates: [Plate]) -> Bool {
        plates.contains { pl in
            guard (eye.y - pl.y) * (p.y - pl.y) < 0 else { return false }   // the plate's plane lies between them
            let t = (pl.y - eye.y) / (p.y - eye.y)
            let x = eye.x + (p.x - eye.x) * t, z = eye.z + (p.z - eye.z) * t
            return x >= pl.minX && x <= pl.maxX && z >= pl.minZ && z <= pl.maxZ
        }
    }

    struct Placed: Equatable {
        let anchor: BoardLabelAnchor
        let rect: CGRect   // view coordinates, y down
    }

    /// The labels to draw: on screen, big enough to name, kept clear of `avoid` and of each other — the first
    /// in precedence (channels, then packages, then files; heavier first) wins a contested spot. `project` maps a
    /// world point to the view (nil behind the camera); `pointsPerUnit` is the world→screen scale there.
    static func place(_ anchors: [BoardLabelAnchor], viewport: CGSize, avoid: [CGRect] = [], maxLabels: Int = maxLabels,
                      eye: SIMD3<Float>? = nil, plates: [Plate] = [],
                      project: (SIMD3<Float>) -> CGPoint?, pointsPerUnit: (SIMD3<Float>) -> CGFloat) -> [Placed] {
        let bounds = CGRect(origin: .zero, size: viewport).insetBy(dx: 4, dy: 4)
        var taken = avoid
        var out: [Placed] = []
        for a in anchors {
            guard out.count < maxLabels, let p = project(a.point) else { continue }
            guard CGFloat(a.size) * pointsPerUnit(a.point) >= minScreenSize(a.kind) else { continue }
            // Never name what the person can't see: a package hanging under an island, seen from above it.
            if a.kind == .package, let eye, hidden(a.point, from: eye, by: plates) { continue }
            let size = labelSize(a.text, kind: a.kind)
            let rect = CGRect(x: p.x - size.width / 2, y: p.y - size.height - 4, width: size.width, height: size.height)
            guard bounds.contains(rect), !taken.contains(where: { $0.intersects(rect.insetBy(dx: -3, dy: -2)) }) else { continue }
            taken.append(rect)
            out.append(Placed(anchor: a, rect: rect))
        }
        return out
    }

    /// The pill's size for `text` (11 pt rounded semibold; an icon for channels and packages).
    static func labelSize(_ text: String, kind: BoardLabelAnchor.Kind) -> CGSize {
        let icon: CGFloat = kind == .file ? 0 : 14   // flow, channel and package pills carry an icon
        return CGSize(width: CGFloat(text.count) * 6.6 + 16 + icon, height: 19)
    }
}
