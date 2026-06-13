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

// The renderable board: instances grouped by shape class (one draw call each), the pick
// table, and the file/dir region outlines.
struct BuiltBoard {
    var instancesByClass: [ShapeClass: [GPUInstance]]
    var picks: [PickEntry]
    var fileRegions: [Rect]
    var dirRegions: [Rect]

    static let empty = BuiltBoard(instancesByClass: [:], picks: [], fileRegions: [], dirRegions: [])
}
