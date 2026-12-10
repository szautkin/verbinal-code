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
        case container = -4               // high-level architectural district header (Frontend, Backend, Data): always named first
        case flow = -3                    // what travels along a code-flow hop: named next during walkthroughs
        case island = -2                  // an island's name pill (B1, QA3-02): what the board is made of
        case district = -1                // a big folder inside an island, named as you zoom in (a map's district names)
        case channel = 0, package, file   // also the order of precedence when two labels would overlap
        static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }
    let id: String
    let text: String
    let kind: Kind
    let point: SIMD3<Float>   // where the label hangs: just above the object
    let size: Float           // the object's world size — a label shows once the object is big enough on screen
    let weight: Float         // importance within its kind (importers, links): the bigger names win a tight spot
    var tint: SIMD3<Float>? = nil   // an island's colour: the pill's dot
    var detail: String? = nil       // an island's numbers, after its name ("15 files · 5.4k LOC")
    var alert = false               // the island breaks a dependency rule: a red dot
    var rim: Float? = nil           // an island: `point` is its plate's top centre, and the pill hangs this far out from it,
                                    // on the side nearest the viewer — under the island as the person sees it, at any angle
    var allowStagger = false        // blueprint pills try local vertical/horizontal fallback slots before culling so 100% stay legible
}

enum BoardLabels {
    /// While a walk-through step has the spotlight, only the names of what it is about stay — a name over a faded
    /// glyph would pull the eye back to what the step dims (pass-2 capture: Timer, Storage, Console / Log at full
    /// strength over a dimmed board). Packages and channels are never part of a step's files, so they go too.
    /// Island pills stay: they orient the person (the overlay draws those outside the step fainter).
    /// While an island is dissected, only its own names: its pill, and what lies over its footprint (its pieces too).
    /// …and inside a focused `district`, only the names in it (a district's, a file's), the island's pill above them.
    /// `stageDistrict`: a district is the stage — only the names inside it stay (the island's pill, packages and channels
    /// fold away with its plate).
    static func onStage(_ anchors: [BoardLabelAnchor], island: String?, footprint: Rect?, district: String? = nil,
                        stageDistrict: String? = nil) -> [BoardLabelAnchor] {
        guard let island else { return anchors }
        return anchors.filter { a in
            switch a.kind {
            case .container, .flow: return true
            case .island: return stageDistrict == nil && (a.id.hasPrefix("island:") ? String(a.id.dropFirst(7)) : a.id) == island
            default:
                if let s = stageDistrict {
                    if a.id.hasPrefix("dir:") { let p = a.id.dropFirst(4); if !(p == s || p.hasPrefix(s + "/")) { return false } }
                    else if a.id.hasPrefix("file:") { if !a.id.dropFirst(5).hasPrefix(s + "/") { return false } }
                    else { return false }
                }
                if let d = district {
                    if a.id.hasPrefix("dir:") { let p = a.id.dropFirst(4); return p == d || p.hasPrefix(d + "/") }
                    if a.id.hasPrefix("file:") { return a.id.dropFirst(5).hasPrefix(d + "/") }
                }
                guard let f = footprint else { return false }
                return a.point.x >= f.x - 2 && a.point.x <= f.x + f.w + 2 && a.point.z >= f.z - 2 && a.point.z <= f.z + f.d + 2
            }
        }
    }

    static func spotlit(_ anchors: [BoardLabelAnchor], files: Set<String>?) -> [BoardLabelAnchor] {
        guard let files else { return anchors }
        return anchors.filter { $0.kind == .container || $0.kind == .flow || $0.kind == .island || ($0.kind == .file && files.contains(String($0.id.dropFirst(5)))) }
    }

    /// How big an object must look (points) before its name is worth the room.
    static func minScreenSize(_ kind: BoardLabelAnchor.Kind) -> CGFloat {
        switch kind { case .container: 0; case .flow: 0; case .island: 30; case .district: 120; case .channel: 14; case .package: 22; case .file: 46 }
    }

    /// What an island's pill says, from the model (its name as the person sees it, its numbers, its colour, whether
    /// it breaks a rule) — the board only says where it is.
    struct IslandInfo: Equatable {
        var name: String
        var files: Int
        var loc: Int
        var color: SIMD3<Float>
        var breaks = false
        var statusDetail: String? = nil   // overrides "0 files · 0 LOC" on planned/building blueprint ghosts
    }

    /// One pill per island on the board, at its plate's front rim at the island's OWN height (B1, QA3-02: a name printed
    /// on the water in front of a raised island hung in the air over the island below). Hidden islands have no plate,
    /// so no pill.
    static func islandAnchors(from board: BuiltBoard, info: [String: IslandInfo],
                              allowedKeys: Set<String>? = nil) -> [BoardLabelAnchor] {
        board.plateBounds.keys.sorted { (-(info[$0]?.files ?? 0), $0) < (-(info[$1]?.files ?? 0), $1) }.compactMap { key in   // bigger first
            if let allowedKeys, !allowedKeys.contains(key), !key.hasPrefix(Slab.keyPrefix + "bp-") { return nil }
            guard let r = board.plateBounds[key], let c = board.plateCenters[key], let i = info[key] else { return nil }
            let top = c.y - 1.5   // plateCenters sit 1.5 above the plate's top
            let detail: String? = i.statusDetail.map { $0.isEmpty ? nil : $0 } ?? numbers(files: i.files, loc: i.loc)
            let isBlueprint = key.hasPrefix(Slab.keyPrefix + "bp-")
            return BoardLabelAnchor(id: "island:" + key, text: i.name, kind: .island,
                                    point: SIMD3(c.x, top + 0.3, c.z), size: max(r.w, r.d), weight: Float(i.files),
                                    tint: i.color, detail: detail, alert: i.breaks,
                                    rim: max(r.w, r.d) / 2, allowStagger: isBlueprint)
        }
    }

    /// "15 files · 5.4k LOC".
    static func numbers(files: Int, loc: Int) -> String {
        let l = loc >= 1000 ? String(format: "%.1fk", Double(loc) / 1000) : "\(loc)"
        return "\(files) file\(files == 1 ? "" : "s") · \(l) LOC"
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
        // every frame, so a 50,000-file board must not hand it 50,000. Chosen without labelling or sorting the whole
        // board (a 500,000-file one spent 200 ms of main actor on that): the top `maxFileCandidates` by links, ties by path.
        out += topFiles(board.fileFaces, degree: degree, limit: maxFileCandidates).map { path in
            let face = board.fileFaces[path]!
            return BoardLabelAnchor(id: "file:" + path, text: (path as NSString).lastPathComponent, kind: .file,
                                    point: face.center + SIMD3(0, 0.25, 0), size: 2 * max(face.halfX, face.halfZ),
                                    weight: Float(degree[path] ?? 0))
        }
        return out.sorted { ($0.kind, -$0.weight, $0.id) < ($1.kind, -$1.weight, $1.id) }
    }

    // MARK: districts — the folders inside an island, named by zoom like a map

    static let maxDistricts = 400
    /// How deep districts are named — the same depth the district tint splits a dominant folder to.
    static let maxDistrictDepth = Glossary.maxTintDepth
    /// A folder is named only if it holds at least this many files…
    static let minDistrictFiles = 30
    /// …and fewer than this share of its parent's (a pass-through folder like `src/` under `pkg/` says nothing new).
    static let passThroughShare = 0.95

    /// One anchor per big folder two or more levels deep (`third_party/blink`, `third_party/blink/renderer`), hung over
    /// the middle of its buildings and sized by their extent — so the overlay names it once it is big on screen (120 pt):
    /// the island first, its districts as you come closer, its files closer still. Folders that are islands themselves
    /// (`islandRoots`) are already named. Pure, and cheap enough per file for the board build queue (not the main actor).
    /// An exploded island's pieces (Dissect ▸ Explode), each named over its own plate — whatever the island's size: the
    /// pieces are what the person asked to see apart.
    static func pieceAnchors(_ pieces: [DissectPiece]) -> [BoardLabelAnchor] {
        pieces.map { p in
            BoardLabelAnchor(id: "dir:" + p.key, text: p.name, kind: .district, point: SIMD3(p.center.x, p.top + 0.4, p.center.y),
                             size: 2 * p.radius, weight: Float(p.files), detail: "\(p.files.formatted()) files")
        }
    }

    static func districtAnchors(from board: BuiltBoard, islandRoots: Set<String>, minFaces: Int = 2_000) -> [BoardLabelAnchor] {
        guard board.fileFaces.count >= minFaces else { return [] }
        struct Acc { var n = 0; var mnX = Float.greatestFiniteMagnitude, mxX = -Float.greatestFiniteMagnitude
                     var mnZ = Float.greatestFiniteMagnitude, mxZ = -Float.greatestFiniteMagnitude; var top: Float = 0 }
        var acc: [Substring: Acc] = [:]
        func add(_ key: Substring, _ f: FileFace) {
            var a = acc[key] ?? Acc()
            a.n += 1
            a.mnX = min(a.mnX, f.center.x - f.halfX); a.mxX = max(a.mxX, f.center.x + f.halfX)
            a.mnZ = min(a.mnZ, f.center.z - f.halfZ); a.mxZ = max(a.mxZ, f.center.z + f.halfZ)
            a.top += f.center.y
            acc[key] = a
        }
        var parentCount: [Substring: Int] = [:]
        for (path, face) in board.fileFaces {
            // The folder ends down to `maxDistrictDepth` (a file must sit INSIDE the folder): depth 1 is the island's own
            // folder (counted, not named); depth 2 and deeper are districts — as deep as the tint splits them (Glossary).
            var cuts: [String.Index] = []
            var i = path.startIndex
            while i < path.endIndex, cuts.count < maxDistrictDepth {
                if path[i] == "/" { cuts.append(i) }
                i = path.index(after: i)
            }
            if cuts.count >= 1 { parentCount[path[..<cuts[0]], default: 0] += 1 }
            for c in cuts.dropFirst() { add(path[..<c], face) }
        }
        func parent(_ k: Substring) -> Substring? { k.lastIndex(of: "/").map { k[..<$0] } }
        var out: [BoardLabelAnchor] = []
        for (key, a) in acc where a.n >= minDistrictFiles && !islandRoots.contains(String(key)) {
            if let p = parent(key) {
                let pn = acc[p]?.n ?? parentCount[p] ?? 0
                if pn > 0, Double(a.n) >= passThroughShare * Double(pn) { continue }
            }
            let name = key.split(separator: "/").last.map(String.init) ?? String(key)
            out.append(BoardLabelAnchor(id: "dir:" + key, text: name, kind: .district,
                                        point: SIMD3((a.mnX + a.mxX) / 2, a.top / Float(a.n) + 0.4, (a.mnZ + a.mxZ) / 2),
                                        size: max(a.mxX - a.mnX, a.mxZ - a.mnZ), weight: Float(a.n),
                                        detail: "\(a.n.formatted()) files"))
        }
        out.sort { (-$0.weight, $0.id) < (-$1.weight, $1.id) }
        return Array(out.prefix(maxDistricts))
    }

    /// The `limit` paths ranked first by (most links, then path) — what a full sort's prefix would be, found with one
    /// bounded insertion pass: linked files are few and sorted outright; the rest fill up by path order.
    static func topFiles(_ faces: [String: FileFace], degree: [String: Int], limit: Int) -> [String] {
        var linked: [(w: Int, path: String)] = []
        for (path, n) in degree where n > 0 && faces[path] != nil { linked.append((n, path)) }
        linked.sort { ($0.w, $1.path) > ($1.w, $0.path) }   // more links first; equal links → path ascending
        var out = linked.prefix(limit).map(\.path)
        let need = limit - out.count
        guard need > 0 else { return out }
        // The `need` smallest unlinked paths: a sorted window that only admits a path below its current largest.
        var window: [String] = []
        window.reserveCapacity(need + 1)
        for path in faces.keys where (degree[path] ?? 0) <= 0 {
            if window.count == need, let last = window.last, !(path < last) { continue }
            var lo = 0, hi = window.count
            while lo < hi { let mid = (lo + hi) / 2; if window[mid] < path { lo = mid + 1 } else { hi = mid } }
            window.insert(path, at: lo)
            if window.count > need { window.removeLast() }
        }
        out += window
        return out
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
            // An island's pill hangs on the rim nearest the viewer — or, when an island stacked over it covers that side,
            // the first side that is in sight (pass-3: the step's own islands, under another, had no name at all).
            var at = rimPoint(a, eye: eye)
            if a.kind == .island, let eye, hidden(at, from: eye, by: plates) {
                guard let seen = rimPoints(a, eye: eye).first(where: { !hidden($0, from: eye, by: plates) }) else { continue }
                at = seen
            }
            guard out.count < maxLabels, let p = project(at) else { continue }
            // Blueprint parts in the back row of a 3/4 architectural overview project slightly smaller (~24–28 pt)
            // than front-row parts (~35 pt), so use a lower threshold when `allowStagger` is set so back-row
            // components never lose their name despite wide-open space.
            let minSize: CGFloat = (a.allowStagger && a.kind == .island) ? 12 : minScreenSize(a.kind)
            guard CGFloat(a.size) * pointsPerUnit(at) >= minSize else { continue }
            // Never name what the person can't see: a package hanging under an island, seen from above it.
            if a.kind == .package, let eye, hidden(a.point, from: eye, by: plates) { continue }
            let size = labelSize(a.text, kind: a.kind, detail: a.detail)
            // Blueprint pills try a small ordered fan of clean local slots (below rim first so wire arcs stay open
            // above the silhouette) before ever culling — keeping every component legible while preserving strict
            // zero-overlap guarantees. Regular code-island pills keep their single classic above-rim slot.
            let candidates: [CGRect]
            if a.kind == .container {
                candidates = [
                    CGRect(x: p.x - size.width / 2, y: p.y - size.height - 8, width: size.width, height: size.height),
                    CGRect(x: p.x - size.width / 2, y: p.y + 8, width: size.width, height: size.height),
                    CGRect(x: p.x - size.width / 2, y: p.y - size.height - 34, width: size.width, height: size.height),
                    CGRect(x: p.x - size.width / 2, y: p.y + 34, width: size.width, height: size.height),
                    CGRect(x: p.x - size.width / 2, y: p.y - size.height - 60, width: size.width, height: size.height),
                ]
            } else if a.allowStagger, a.kind == .island {
                candidates = [
                    CGRect(x: p.x - size.width / 2, y: p.y + 8, width: size.width, height: size.height),
                    CGRect(x: p.x - size.width / 2, y: p.y - size.height - 6, width: size.width, height: size.height),
                    CGRect(x: p.x - size.width / 2, y: p.y + 30, width: size.width, height: size.height),
                    CGRect(x: p.x - size.width * 0.72, y: p.y + 8, width: size.width, height: size.height),
                    CGRect(x: p.x - size.width * 0.28, y: p.y + 8, width: size.width, height: size.height),
                    CGRect(x: p.x - size.width / 2, y: p.y - size.height - 28, width: size.width, height: size.height),
                    CGRect(x: p.x - size.width * 0.20, y: p.y - size.height - 6, width: size.width, height: size.height),
                    CGRect(x: p.x - size.width * 0.80, y: p.y - size.height - 6, width: size.width, height: size.height),
                    CGRect(x: p.x - size.width * 0.15, y: p.y - size.height - 28, width: size.width, height: size.height),
                ]
            } else if a.allowStagger, a.kind == .flow {
                candidates = [
                    CGRect(x: p.x - size.width / 2, y: p.y - size.height - 4, width: size.width, height: size.height),
                    CGRect(x: p.x - size.width / 2, y: p.y - size.height - 24, width: size.width, height: size.height),
                    CGRect(x: p.x - size.width / 2, y: p.y + 6, width: size.width, height: size.height),
                ]
            } else {
                candidates = [CGRect(x: p.x - size.width / 2, y: p.y - size.height - 4, width: size.width, height: size.height)]
            }
            var chosen: CGRect?
            for raw in candidates {
                var rect = raw
                // An island on screen keeps its name on screen: its pill slides in from the edge instead of being dropped
                // (the capture: a raised island half off the left edge had no name at all).
                if (a.kind == .island || a.kind == .container), bounds.contains(p), !bounds.contains(rect) {
                    rect.origin.x = min(max(rect.minX, bounds.minX), bounds.maxX - rect.width)
                    rect.origin.y = min(max(rect.minY, bounds.minY), bounds.maxY - rect.height)
                }
                if bounds.contains(rect), !taken.contains(where: { $0.intersects(rect.insetBy(dx: -3, dy: -2)) }) {
                    chosen = rect
                    break
                }
            }
            guard let rect = chosen else { continue }
            taken.append(rect)
            out.append(Placed(anchor: a, rect: rect))
        }
        return out
    }

    /// Where a label hangs as seen from `eye`: an island's pill on its rim nearest the viewer; any other at its point.
    static func rimPoint(_ a: BoardLabelAnchor, eye: SIMD3<Float>?) -> SIMD3<Float> {
        guard let rim = a.rim, let eye else { return a.point }
        var toward = SIMD3<Float>(eye.x - a.point.x, 0, eye.z - a.point.z)
        let len = simd_length(toward)
        guard len > 0.001 else { return a.point }   // looking straight down on it: its centre
        toward /= len
        return a.point + toward * rim
    }

    /// The rim's other sides, nearest the viewer first: an eighth of a turn either way, then a quarter, … the far side.
    static func rimPoints(_ a: BoardLabelAnchor, eye: SIMD3<Float>) -> [SIMD3<Float>] {
        guard let rim = a.rim else { return [a.point] }
        let toward = SIMD2<Float>(eye.x - a.point.x, eye.z - a.point.z)
        guard simd_length(toward) > 0.001 else { return [a.point] }
        let base = atan2(toward.y, toward.x)
        return [1, -1, 2, -2, 3, -3, 4].map { (k: Float) -> SIMD3<Float> in
            let ang = base + k * .pi / 4
            return a.point + SIMD3(cos(ang), 0, sin(ang)) * rim
        }
    }

    /// The pill's size for `text` (11 pt rounded semibold; an icon for channels and packages, a dot and the numbers
    /// for an island).
    static func labelSize(_ text: String, kind: BoardLabelAnchor.Kind, detail: String? = nil) -> CGSize {
        if kind == .container {
            let more = detail.map { CGFloat($0.count + 3) * 6.0 } ?? 0
            return CGSize(width: CGFloat(text.count) * 7.4 + 44 + more, height: 24)
        }
        let icon: CGFloat = kind == .file ? 0 : 14   // flow, channel, package and district pills carry an icon; an island its dot
        let more = detail.map { CGFloat($0.count + 3) * 6.2 } ?? 0
        return CGSize(width: CGFloat(text.count) * 6.6 + 16 + icon + more, height: 19)
    }
}
