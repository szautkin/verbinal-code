import simd

// N0 placeholder content: a few CAD-graphite prisms of varying heights — a stepping
// stone to N2, where these become files (height = LOC) from a real RepoModel.
enum DemoScene {
    static func instances() -> [GPUInstance] {
        struct Spec { var x: Float; var z: Float; var w: Float; var d: Float; var h: Float; var c: SIMD3<Float> }
        let graphite = SIMD3<Float>(0.62, 0.66, 0.72)
        let blue = SIMD3<Float>(0.30, 0.52, 0.82)
        let specs: [Spec] = [
            Spec(x: -2.2, z: 0.0, w: 1.4, d: 1.4, h: 1.2, c: graphite),
            Spec(x:  0.0, z: 0.0, w: 1.4, d: 1.4, h: 2.6, c: blue),
            Spec(x:  2.2, z: 0.0, w: 1.4, d: 1.4, h: 1.7, c: graphite),
            Spec(x: -1.1, z: 2.2, w: 1.4, d: 1.4, h: 0.9, c: graphite),
            Spec(x:  1.1, z: 2.2, w: 1.4, d: 1.4, h: 2.0, c: graphite),
        ]
        return specs.map { s in
            let m = translationMatrix(SIMD3<Float>(s.x, 0, s.z))
                  * scaleMatrix(SIMD3<Float>(s.w, s.h, s.d))
            return GPUInstance(model: m, color: SIMD4<Float>(s.c.x, s.c.y, s.c.z, 1))
        }
    }
}
