// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation
import simd

/// One piece of an exploded island: a district (a folder inside the island) lifted off it onto its own small plate.
struct DissectPiece: Equatable, Sendable {
    let island: String
    let key: String          // the district's folder (`third_party/blink`), or `…/·rest` for the small ones together
    let name: String         // what its label says (`blink`, `12 small folders`)
    let files: Int
    let center: SIMD2<Float>
    let radius: Float
    let top: Float           // its plate's top face (files stand on it)
}

/// Dissect ▸ Explode (plan Phase 4): an island taken apart into its districts — an exploded CAD view of the code. Each
/// district is re-packed into its own disc (the island's own packing, so a big district keeps its neighbourhoods) and
/// the discs are set out around the island: the biggest district stays in the middle when it is most of the island
/// (Chromium's third_party/blink), the others ring it, each in the direction it lay in. Layout only — nothing moves on
/// disk and nothing is kept; stepping out puts the island back together.
enum DissectLayout {
    /// At most this many pieces; the smallest districts beyond it travel together as one.
    static let maxPieces = 20
    /// How high the pieces float over the island's plate.
    static let lift: Float = 0.6

    /// Each file's district inside the island: the folder one level below what all the island's files share (descending
    /// while one folder holds them all). Files directly in the shared folder are a district of their own (`…/·files`).
    /// Past `maxPieces`, the smallest districts are folded into one `…/·rest`.
    static func districts(of paths: [String]) -> [String: String] {
        guard !paths.isEmpty else { return [:] }
        // The folders every file shares.
        var common = folders(of: paths[0])
        for p in paths.dropFirst() where !common.isEmpty {
            let f = folders(of: p)
            var n = 0
            while n < common.count, n < f.count, common[n] == f[n] { n += 1 }
            common.removeLast(common.count - n)
        }
        let prefix = common.joined(separator: "/")
        func district(_ path: String) -> String {
            let f = folders(of: path)
            if f.count > common.count { return (prefix.isEmpty ? "" : prefix + "/") + f[common.count] }
            return (prefix.isEmpty ? "" : prefix + "/") + "·files"
        }
        var of: [String: String] = [:]
        of.reserveCapacity(paths.count)
        var count: [String: Int] = [:]
        for p in paths { let d = district(p); of[p] = d; count[d, default: 0] += 1 }
        // One folder holding nearly all of it (native/Sources: VerbinalCode 261 of 262) would explode into one piece and
        // a speck: its own folders are the districts then, beside the small ones. (Chromium's blink, 83% of third_party,
        // stays one district — it is the hub its neighbours ring.)
        for _ in 0..<4 {
            guard let (big, n) = count.max(by: { $0.value < $1.value }), n * 10 >= paths.count * 9,
                  !big.hasSuffix("·files"), !big.hasSuffix("·rest") else { break }
            let depth = big.split(separator: "/").count
            var split: [String: Int] = [:]
            for (p, d) in of where d == big {
                let f = folders(of: p)
                let child = f.count > depth ? big + "/" + f[depth] : big + "/·files"
                of[p] = child; split[child, default: 0] += 1
            }
            count[big] = nil
            count.merge(split) { $0 + $1 }
            if split.count == 1, let only = split.keys.first, only.hasSuffix("·files") { break }
        }
        guard count.count > maxPieces else { return of }
        let keep = Set(count.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                           .prefix(maxPieces - 1).map(\.key))
        let rest = (prefix.isEmpty ? "" : prefix + "/") + "·rest"
        for (p, d) in of where !keep.contains(d) { of[p] = rest }
        return of
    }

    private static func folders(of path: String) -> [Substring] { Array(path.split(separator: "/").dropLast()) }

    /// What a piece's label says: its folder's own name; the leftovers say how many folders they hold.
    static func name(ofPiece key: String, folders: Int) -> String {
        if key.hasSuffix("/·rest") || key == "·rest" { return folders > 0 ? "\(folders) small folders" : "small folders" }
        if key.hasSuffix("/·files") || key == "·files" { return "loose files" }
        return key.split(separator: "/").last.map(String.init) ?? key
    }

    /// Where each piece goes. `pieces` are (key, radius, the direction it lay in from the island's centre — nil when it
    /// lay all over). The biggest piece stays at `center` when it holds at least 40% of the files; the rest ring it in
    /// the order of their directions, spaced so neighbours don't touch.
    static func arrange(_ pieces: [(key: String, radius: Float, files: Int, angle: Float?)], center: SIMD2<Float>,
                        gap: Float) -> [String: SIMD2<Float>] {
        guard !pieces.isEmpty else { return [:] }
        let total = max(1, pieces.reduce(0) { $0 + $1.files })
        let bySize = pieces.sorted { $0.files != $1.files ? $0.files > $1.files : $0.key < $1.key }
        var out: [String: SIMD2<Float>] = [:]
        var ring = bySize
        var inner: Float = 0
        if let hub = bySize.first, pieces.count == 1 || Float(hub.files) / Float(total) >= 0.4 {
            out[hub.key] = center
            inner = hub.radius
            ring.removeFirst()
        }
        guard !ring.isEmpty else { return out }
        // In the order they lay around the island (spatial memory); those with no direction keep their size order after.
        let ordered = ring.enumerated().sorted { a, b in
            switch (a.element.angle, b.element.angle) {
            case let (x?, y?): return x != y ? x < y : a.offset < b.offset
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
        let rMax = ordered.map(\.radius).max() ?? 0
        let arc = ordered.reduce(Float(0)) { $0 + 2 * $1.radius + gap }   // the ring's circumference, piece by piece
        let rho = max(inner + gap + rMax, arc / (2 * .pi))
        let start = ordered.first?.angle ?? 0
        var used: Float = 0
        for p in ordered {
            let mid = used + p.radius + gap / 2
            let a = start + mid / max(arc, 0.0001) * 2 * .pi
            out[p.key] = center + SIMD2(cos(a), sin(a)) * rho
            used += 2 * p.radius + gap
        }
        return out
    }
}
