import Foundation
import simd

// Single source of truth for the look-defining constants the board renders from — the
// numbers that decision #14 (04-risks-and-spec-sharing.md §3) says must not be scattered
// across renderer/scene code. Backing this with `glossary/*.json` (so the future web
// renderer reads the same values) is the next step; centralizing here makes that mechanical.
// Carve-outs that deliberately live elsewhere: function-kind shape/hue mapping (FunctionGlyph.swift)
// and the APWA/MSL colors baked into shader strings (Render/*Pass.swift, Shaders.swift).
enum Glossary {
    // Board + strata
    static let boardSize: Float = 24
    static let undergroundDepth: Float = 6      // y of the import-marker plane
    static let skyHeight: Float = 9             // y of the sky channel anchors

    // Function glyphs (surface)
    static let heightPerLOC: Float = 0.02
    static let minFuncHeight: Float = 0.2
    static let maxFuncHeight: Float = 5.0
    static let funcGap: Float = 0.16

    // File slabs (files with no functions)
    static let slabGap: Float = 0.12
    static let slabHeight: Float = 0.22

    // File-level boxes (file view): height ∝ LOC, chunky so vertical stripes read.
    static let fileHeightPerLOC: Float = 0.01
    static let minFileHeight: Float = 1.4
    static let maxFileHeight: Float = 8.0
    static let fileBoxGap: Float = 0.14
    // Inner inset used to seat function glyphs / stripes inside a file cell.
    static let fileInsetMax: Float = 0.08
    static let fileInsetFrac: Float = 0.06

    // Spray / package-name paint decals.
    static let decalLift: Float = 0.03         // file spray sits this far above the box top face
    static let packageLabelDrop: Float = 0.04  // package label sits this far below the resistor cap
    static let sprayDecalScale: Float = 0.9    // file spray quad as a fraction of the face
    static let packageLabelSize: Float = 1.15  // FIXED base world size for every library label (× user labelScale)

    // Underground packages (one resistor per package, with a color-band code)
    static let packageHeight: Float = 1.4
    static let resistorBandCount = 4                  // color-code bands per resistor
    static let resistorRadiusFrac: Float = 0.32       // resistor radius as a fraction of its cell
    static let minResistorRadius: Float = 0.05        // floor so tiny-cell packages stay visible
    static let importExternalColor = SIMD3<Float>(0.85, 0.50, 0.20)   // APWA orange (external link)
    static let importInternalColor = SIMD3<Float>(0.45, 0.52, 0.60)   // internal link

    // Standard resistor color code (digit → band color). Each package's name hashes to a
    // 4-band pattern so different libs are distinguishable at a glance.
    static let resistorPalette: [SIMD3<Float>] = [
        SIMD3<Float>(0.10, 0.10, 0.10),  // 0 black
        SIMD3<Float>(0.40, 0.26, 0.13),  // 1 brown
        SIMD3<Float>(0.80, 0.16, 0.16),  // 2 red
        SIMD3<Float>(0.90, 0.50, 0.16),  // 3 orange
        SIMD3<Float>(0.90, 0.85, 0.25),  // 4 yellow
        SIMD3<Float>(0.25, 0.70, 0.32),  // 5 green
        SIMD3<Float>(0.22, 0.42, 0.85),  // 6 blue
        SIMD3<Float>(0.60, 0.32, 0.80),  // 7 violet
        SIMD3<Float>(0.55, 0.55, 0.55),  // 8 grey
        SIMD3<Float>(0.92, 0.92, 0.92),  // 9 white
    ]

    static func resistorBands(_ module: String) -> [SIMD3<Float>] {
        var h: UInt64 = 1469598103934665603
        for b in module.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }   // FNV-1a (stable)
        var bands: [SIMD3<Float>] = []
        for _ in 0..<4 { bands.append(resistorPalette[Int(h % 10)]); h /= 10 }
        return bands
    }

    /// A package's single signature color (its primary resistor band) — used for the vertical
    /// dependency stripes on file boxes so a file's stripe matches its underground resistor.
    static func packageColor(_ module: String) -> SIMD3<Float> {
        resistorBands(module).first ?? SIMD3<Float>(0.6, 0.6, 0.6)
    }

    /// Short label for the package name decal: keep short names whole, otherwise build initials
    /// from camelCase/separator segments (URLSession → URLS) or just clip. Always ≤ 5 chars.
    static func abbreviatePackage(_ s: String) -> String {
        if s.count <= 5 { return s.uppercased() }
        var segs = s.split(whereSeparator: { "._-/ ".contains($0) }).map(String.init)
        if segs.count == 1 {   // split camelCase runs (FooBar → Foo, Bar)
            var cur = ""; var out: [String] = []
            for ch in s {
                if ch.isUppercase, !cur.isEmpty { out.append(cur); cur = "" }
                cur.append(ch)
            }
            if !cur.isEmpty { out.append(cur) }
            segs = out
        }
        if segs.count > 1 {
            let initials = segs.map { String($0.prefix(1)) }.joined().uppercased()
            if initials.count >= 2 { return String(initials.prefix(5)) }
        }
        return String(s.prefix(5)).uppercased()
    }

    // File-level view: tint each file box by its district (`districtKey(ofFile:)`).
    static let districtPalette: [SIMD3<Float>] = [
        SIMD3<Float>(0.40, 0.52, 0.74), SIMD3<Float>(0.62, 0.66, 0.72), SIMD3<Float>(0.45, 0.66, 0.62),
        SIMD3<Float>(0.72, 0.60, 0.46), SIMD3<Float>(0.58, 0.52, 0.70), SIMD3<Float>(0.70, 0.55, 0.55),
        SIMD3<Float>(0.52, 0.62, 0.48),
    ]
    /// The district a file is tinted by: its folder two levels deep (`third_party/blink`), so the neighbourhoods inside
    /// a big island each wear their own colour — tinting by the top folder painted a 254,893-file island one flat grey.
    /// A file one level deep takes its top folder; a file at the root, its own name (as before).
    static func districtKey(ofFile path: String) -> Substring {
        guard let first = path.firstIndex(of: "/") else { return Substring(path) }
        let rest = path[path.index(after: first)...]
        guard let second = rest.firstIndex(of: "/") else { return path[..<first] }
        return path[..<second]
    }
    static func fileDistrictColor(_ path: String) -> SIMD3<Float> { districtColor(String(districtKey(ofFile: path))) }

    /// The same, but a DOMINANT district (one holding most of its parent — Chromium's third_party/blink is 83% of
    /// third_party, and blink/web_tests 89% of blink) is split deeper, level by level while it stays dominant, so the
    /// neighbourhoods inside it differ too.
    static func districtKey(ofFile path: String, splitting dominant: Set<Substring>) -> Substring {
        var key = districtKey(ofFile: path)
        guard !dominant.isEmpty else { return key }
        var depth = 2
        while depth < maxTintDepth, dominant.contains(key) {
            let rest = path[path.index(after: key.endIndex)...]
            guard let next = rest.firstIndex(of: "/") else { break }
            key = path[..<next]; depth += 1
        }
        return key
    }
    static let maxTintDepth = 5

    /// The districts (two levels deep or more) that hold more than half of their parent folder and over 1,000 files —
    /// the ones whose files take their colour one level deeper. Only on a board of 2,000+ files. Cached for the last
    /// file list (it counts every file's folders: a quarter-second on 500k, once, not per rebuild).
    static func dominantDistricts(_ files: [FileEntry]) -> Set<Substring> {
        guard files.count >= 2_000 else { return [] }
        let stamp = files.withUnsafeBufferPointer { ($0.baseAddress.map { Int(bitPattern: $0) } ?? 0, $0.count) }
        dominantCache.lock.lock()
        if let c = dominantCache.last, c.stamp == stamp, c.first == files.first?.path, c.lastPath == files.last?.path {
            dominantCache.lock.unlock(); return c.set
        }
        dominantCache.lock.unlock()
        var count: [Substring: Int] = [:]
        for f in files {
            let p = f.path
            var i = p.startIndex, depth = 0
            while i < p.endIndex, depth < maxTintDepth {
                if p[i] == "/" { count[p[..<i], default: 0] += 1; depth += 1 }
                i = p.index(after: i)
            }
        }
        var out = Set<Substring>()
        for (k, n) in count where n >= 1_000 {
            guard let slash = k.lastIndex(of: "/"), let parent = count[k[..<slash]] else { continue }   // depth ≥ 2 only
            if n * 2 > parent { out.insert(k) }
        }
        dominantCache.lock.lock()
        dominantCache.last = (stamp, files.first?.path, files.last?.path, out)
        dominantCache.lock.unlock()
        return out
    }
    private final class DominantCache: @unchecked Sendable {
        let lock = NSLock()
        var last: (stamp: (Int, Int), first: String?, lastPath: String?, set: Set<Substring>)?
    }
    private static let dominantCache = DominantCache()

    static func districtColor(_ name: String) -> SIMD3<Float> {
        var h: UInt64 = 1469598103934665603
        for b in name.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return districtPalette[Int(h % UInt64(districtPalette.count))]
    }

    // Call-flow arcs are gradient: DARK at the call site (caller) → LIGHT at the definition (callee).
    // `from` colors the caller end (arc start), `to` colors the callee/definition end (arc end).
    static let flowFrom = SIMD3<Float>(0.12, 0.30, 0.55)  // caller / call site (dark)
    static let flowTo   = SIMD3<Float>(0.55, 1.05, 1.40)  // callee / definition (HDR → the tip blooms: energy flow)
    static let selFrom  = SIMD3<Float>(0.42, 0.26, 0.06)  // selected: call site (dark)
    static let selTo    = SIMD3<Float>(1.0, 0.88, 0.50)   // selected: definition (light)

    // Sky channels
    static func channelColor(_ ch: ExternalChannel) -> SIMD3<Float> {
        switch ch {
        case .userEvent: return SIMD3<Float>(0.86, 0.34, 0.34)
        case .network:   return SIMD3<Float>(0.30, 0.52, 0.82)
        case .storage:   return SIMD3<Float>(0.88, 0.62, 0.30)
        case .console:   return SIMD3<Float>(0.40, 0.74, 0.52)
        case .timer:     return SIMD3<Float>(0.64, 0.42, 0.82)
        }
    }

    static func skyAnchorPosition(_ ch: ExternalChannel) -> SIMD3<Float> {
        switch ch {
        case .userEvent: return SIMD3<Float>(-9, skyHeight, -3)
        case .network:   return SIMD3<Float>(-3, skyHeight, -9)
        case .storage:   return SIMD3<Float>(3, skyHeight, -9)
        case .console:   return SIMD3<Float>(9, skyHeight, -3)
        case .timer:     return SIMD3<Float>(8, skyHeight, 6)
        }
    }
}
