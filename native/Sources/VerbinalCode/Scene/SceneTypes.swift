import simd

// What a click/hover resolves to: a function, or a file (slab) when the file has no
// detected functions.
struct HoverTarget {
    let symbol: FunctionSymbol?   // nil ⇒ file slab
    let filePath: String
}

// One pickable instance, in global pick order. `shape`+`local` locate it in its
// per-class instance buffer (for highlight); mn/mx are its world AABB (for ray-pick).
struct PickEntry {
    let shape: ShapeClass
    let local: Int
    let mn: SIMD3<Float>
    let mx: SIMD3<Float>
    let target: HoverTarget
}

// A 3D line segment with an RGB color — the unit the EdgePass renders as a camera-facing
// ribbon (call-flow arcs on the surface, import risers underground, event beams to the sky).
struct LineSeg {
    let a: SIMD3<Float>
    let b: SIMD3<Float>
    let color: SIMD3<Float>
}

// The renderable board: instances grouped by shape class (one draw call each), the pick
// table, the file/dir region outlines, and the strata connector segments.
struct BuiltBoard {
    var instancesByClass: [ShapeClass: [GPUInstance]]
    var picks: [PickEntry]
    var fileRegions: [Rect]
    var dirRegions: [Rect]
    var segments: [LineSeg] = []

    static let empty = BuiltBoard(instancesByClass: [:], picks: [], fileRegions: [], dirRegions: [])
}
