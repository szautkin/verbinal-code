import Foundation
import simd

// Builds the board: directories → file regions → function shapes. Each function becomes an
// instance of its kind's shape class + color (the CAD glossary). Files with no detected
// functions render as a grey slab. Height ∝ LOC.
enum BoardScene {
    static let boardSize: Float = 24

    static func build(repo: RepoModel, functionsByFile: [String: [FunctionSymbol]]) -> BuiltBoard {
        let boardRect = Rect(x: -boardSize / 2, z: -boardSize / 2, w: boardSize, d: boardSize)
        let (fileCells, dirRegions) = TreemapLayout.compute(files: repo.files, rect: boardRect)

        var byClass: [ShapeClass: [GPUInstance]] = [:]
        var picks: [PickEntry] = []
        var fileRegions: [Rect] = []

        func emit(_ shape: ShapeClass, _ instance: GPUInstance,
                  mn: SIMD3<Float>, mx: SIMD3<Float>, target: HoverTarget) {
            let local = byClass[shape]?.count ?? 0
            byClass[shape, default: []].append(instance)
            picks.append(PickEntry(shape: shape, local: local, mn: mn, mx: mx, target: target))
        }

        for (file, fileRect) in fileCells {
            let funcs = (functionsByFile[file.path] ?? [])
                .sorted { $0.loc != $1.loc ? $0.loc > $1.loc : $0.startLine < $1.startLine }

            if funcs.isEmpty {
                let (inst, mn, mx) = slab(in: fileRect)
                emit(.prism, inst, mn: mn, mx: mx, target: HoverTarget(symbol: nil, filePath: file.path))
                continue
            }

            fileRegions.append(fileRect)
            let inner = fileRect.inset(by: min(0.08, fileRect.w * 0.06))
            if inner.w <= 0.001 || inner.d <= 0.001 { continue }
            let rects = TreemapLayout.squarifyRects(funcs.map { Double($0.loc) }, in: inner)

            for (k, fn) in funcs.enumerated() {
                let style = glyphStyle(for: fn.kind)
                let (inst, mn, mx) = shapeInstance(in: rects[k],
                                                   height: funcHeight(fn.loc),
                                                   shape: style.shape,
                                                   color: style.color)
                emit(style.shape, inst, mn: mn, mx: mx, target: HoverTarget(symbol: fn, filePath: fn.filePath))
            }
        }

        FileHandle.standardError.write(Data("[verbinal] picks=\(picks.count) classes=\(byClass.count) fileRegions=\(fileRegions.count)\n".utf8))
        return BuiltBoard(instancesByClass: byClass,
                          picks: picks,
                          fileRegions: fileRegions,
                          dirRegions: dirRegions.filter { $0.2 <= 1 }.map { $0.1 })
    }

    // MARK: helpers

    private static func funcHeight(_ loc: Int) -> Float {
        min(max(Float(loc) * 0.02, 0.2), 5.0)
    }

    private static func shapeInstance(in rect: Rect, height: Float, shape: ShapeClass,
                                      color: SIMD3<Float>) -> (GPUInstance, SIMD3<Float>, SIMD3<Float>) {
        let gap: Float = 0.16
        let baseW = rect.w * (1 - gap), baseD = rect.d * (1 - gap)
        var sx = baseW, sz = baseD
        switch shape {
        case .cylinder, .frustum, .capsule:        // radial — keep round
            let m = min(baseW, baseD); sx = m; sz = m
        case .panel:                                // a thin upright plate
            sz = min(baseD, 0.18)
        default:
            break
        }
        let model = translationMatrix(SIMD3<Float>(rect.centerX, 0, rect.centerZ))
                  * scaleMatrix(SIMD3<Float>(max(sx, 0.02), height, max(sz, 0.02)))
        // AABB = full cell footprint, so a click anywhere in the cell hits it.
        let mn = SIMD3<Float>(rect.x, 0, rect.z)
        let mx = SIMD3<Float>(rect.x + rect.w, height, rect.z + rect.d)
        return (GPUInstance(model: model, color: SIMD4<Float>(color.x, color.y, color.z, 1)), mn, mx)
    }

    private static func slab(in rect: Rect) -> (GPUInstance, SIMD3<Float>, SIMD3<Float>) {
        let gap: Float = 0.12
        let h: Float = 0.22
        let model = translationMatrix(SIMD3<Float>(rect.centerX, 0, rect.centerZ))
                  * scaleMatrix(SIMD3<Float>(rect.w * (1 - gap), h, rect.d * (1 - gap)))
        let mn = SIMD3<Float>(rect.x, 0, rect.z)
        let mx = SIMD3<Float>(rect.x + rect.w, h, rect.z + rect.d)
        return (GPUInstance(model: model, color: SIMD4<Float>(fileSlabColor.x, fileSlabColor.y, fileSlabColor.z, 1)), mn, mx)
    }
}
