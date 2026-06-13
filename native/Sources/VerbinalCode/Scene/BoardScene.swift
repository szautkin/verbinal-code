import Foundation
import simd

// Builds the three-strata board:
//  • SURFACE  (y ≥ 0): functions as shaped/colored glyphs grouped in file regions; call-flow
//                       arcs between functions (the app flow).
//  • UNDERGROUND (y < 0): per-file package imports as markers + orange risers under each file.
//  • SKY      (y > top): channel anchors (user-event / network / storage / console / timer);
//                       entry/event functions and external-call sinks beam up to them.
// Every element (function, file, import, channel) is pickable so it has a hover card.
// Look-defining constants come from `Glossary`.
enum BoardScene {

    static func build(repo: RepoModel,
                      functionsByFile: [String: [FunctionSymbol]],
                      importsByFile: [String: [ImportSpec]],
                      callEdges: [CallEdge],
                      externalRefs: [ExternalRef]) -> BuiltBoard {

        let s = Glossary.boardSize
        let boardRect = Rect(x: -s / 2, z: -s / 2, w: s, d: s)
        let (fileCells, dirRegions) = TreemapLayout.compute(files: repo.files, rect: boardRect)

        var byClass: [ShapeClass: [GPUInstance]] = [:]
        var picks: [PickEntry] = []
        var fileRegions: [Rect] = []
        var segments: [LineSeg] = []
        var positions: [String: SIMD3<Float>] = [:]   // function id → top-centre (edge endpoint)

        func emit(_ shape: ShapeClass, _ inst: GPUInstance,
                  _ mn: SIMD3<Float>, _ mx: SIMD3<Float>, _ target: HoverTarget) {
            let local = byClass[shape]?.count ?? 0
            byClass[shape, default: []].append(inst)
            picks.append(PickEntry(shape: shape, local: local, mn: mn, mx: mx, target: target))
        }

        // ── Surface: functions + file slabs, and underground imports per file ──────────────
        for (file, fileRect) in fileCells {
            let funcs = (functionsByFile[file.path] ?? [])
                .sorted { $0.loc != $1.loc ? $0.loc > $1.loc : $0.startLine < $1.startLine }

            if funcs.isEmpty {
                let (inst, mn, mx) = slab(in: fileRect)
                emit(.prism, inst, mn, mx, .file(file.path))
            } else {
                fileRegions.append(fileRect)
                let inner = fileRect.inset(by: min(0.08, fileRect.w * 0.06))
                if inner.w > 0.001 && inner.d > 0.001 {
                    let rects = TreemapLayout.squarifyRects(funcs.map { Double($0.loc) }, in: inner)
                    for (k, fn) in funcs.enumerated() {
                        let style = glyphStyle(for: fn.kind)
                        let h = funcHeight(fn.loc)
                        let (inst, mn, mx) = shapeInstance(in: rects[k], height: h, shape: style.shape, color: style.color)
                        emit(style.shape, inst, mn, mx, .function(fn))
                        positions[fn.id] = SIMD3<Float>(rects[k].centerX, h + 0.15, rects[k].centerZ)
                    }
                }
            }

            emitImports(file: file, fileRect: fileRect, importsByFile: importsByFile, emit: emit, segments: &segments)
        }

        // ── Sky: channel anchors + beams from functions to the outside world ───────────────
        let usedChannels = Set(externalRefs.map { $0.channel })
        var anchorPos: [ExternalChannel: SIMD3<Float>] = [:]
        for ch in usedChannels {
            let p = Glossary.skyAnchorPosition(ch)
            anchorPos[ch] = p
            let c = Glossary.channelColor(ch)
            let inst = GPUInstance(model: translationMatrix(p - SIMD3<Float>(0, 1.1, 0))
                                       * scaleMatrix(SIMD3<Float>(1.3, 2.2, 1.3)),
                                   color: SIMD4<Float>(c.x, c.y, c.z, 1))
            emit(.capsule, inst,
                 SIMD3<Float>(p.x - 0.7, p.y - 1.1, p.z - 0.7),
                 SIMD3<Float>(p.x + 0.7, p.y + 1.1, p.z + 0.7),
                 .channel(ch))
        }
        for ref in externalRefs {
            guard let from = positions[ref.functionID], let to = anchorPos[ref.channel] else { continue }
            segments.append(LineSeg(a: from, b: to - SIMD3<Float>(0, 1.1, 0), color: Glossary.channelColor(ref.channel) * 1.1))
        }

        // ── Surface: call-flow arcs between functions ──────────────────────────────────────
        for e in callEdges {
            guard let a = positions[e.fromID], let b = positions[e.toID] else { continue }
            segments.append(contentsOf: arc(a, b, color: Glossary.flowColor))
        }

        #if DEBUG
        FileHandle.standardError.write(Data("[verbinal] picks=\(picks.count) classes=\(byClass.count) segs=\(segments.count) sky=\(usedChannels.count)\n".utf8))
        #endif
        return BuiltBoard(instancesByClass: byClass,
                          picks: picks,
                          fileRegions: fileRegions,
                          dirRegions: dirRegions.filter { $0.2 <= 1 }.map { $0.1 },
                          segments: segments)
    }

    // MARK: surface helpers

    private static func funcHeight(_ loc: Int) -> Float {
        min(max(Float(loc) * Glossary.heightPerLOC, Glossary.minFuncHeight), Glossary.maxFuncHeight)
    }

    private static func shapeInstance(in rect: Rect, height: Float, shape: ShapeClass,
                                      color: SIMD3<Float>) -> (GPUInstance, SIMD3<Float>, SIMD3<Float>) {
        let gap = Glossary.funcGap
        let baseW = rect.w * (1 - gap), baseD = rect.d * (1 - gap)
        var sx = baseW, sz = baseD
        switch shape {
        case .cylinder, .frustum, .capsule: let m = min(baseW, baseD); sx = m; sz = m
        case .panel: sz = min(baseD, 0.18)
        default: break
        }
        let model = translationMatrix(SIMD3<Float>(rect.centerX, 0, rect.centerZ))
                  * scaleMatrix(SIMD3<Float>(max(sx, 0.02), height, max(sz, 0.02)))
        return (GPUInstance(model: model, color: SIMD4<Float>(color.x, color.y, color.z, 1)),
                SIMD3<Float>(rect.x, 0, rect.z),
                SIMD3<Float>(rect.x + rect.w, height, rect.z + rect.d))
    }

    private static func slab(in rect: Rect) -> (GPUInstance, SIMD3<Float>, SIMD3<Float>) {
        let gap = Glossary.slabGap, h = Glossary.slabHeight
        let model = translationMatrix(SIMD3<Float>(rect.centerX, 0, rect.centerZ))
                  * scaleMatrix(SIMD3<Float>(rect.w * (1 - gap), h, rect.d * (1 - gap)))
        return (GPUInstance(model: model, color: SIMD4<Float>(fileSlabColor.x, fileSlabColor.y, fileSlabColor.z, 1)),
                SIMD3<Float>(rect.x, 0, rect.z), SIMD3<Float>(rect.x + rect.w, h, rect.z + rect.d))
    }

    // MARK: underground

    private static func emitImports(file: FileEntry, fileRect: Rect,
                                    importsByFile: [String: [ImportSpec]],
                                    emit: (ShapeClass, GPUInstance, SIMD3<Float>, SIMD3<Float>, HoverTarget) -> Void,
                                    segments: inout [LineSeg]) {
        let imports = importsByFile[file.path] ?? []
        if imports.isEmpty { return }
        let depth = Glossary.undergroundDepth
        let mh = Glossary.importMarkerHeight
        let cells = TreemapLayout.squarifyRects(Array(repeating: 1.0, count: imports.count),
                                                in: fileRect.inset(by: min(0.06, fileRect.w * 0.05)))
        let fileTop = SIMD3<Float>(fileRect.centerX, -0.05, fileRect.centerZ)
        for (i, imp) in imports.enumerated() {
            let c = cells[i]
            let mc = imp.isExternal ? Glossary.importExternalColor : Glossary.importInternalColor
            let inst = GPUInstance(model: translationMatrix(SIMD3<Float>(c.centerX, -depth, c.centerZ))
                                       * scaleMatrix(SIMD3<Float>(max(c.w * 0.7, 0.05), mh, max(c.d * 0.7, 0.05))),
                                   color: SIMD4<Float>(mc.x, mc.y, mc.z, 1))
            emit(.prism, inst,
                 SIMD3<Float>(c.x, -depth, c.z),
                 SIMD3<Float>(c.x + c.w, -depth + mh, c.z + c.d),
                 .importMarker(module: imp.module, external: imp.isExternal, file: file.path))
            segments.append(LineSeg(a: fileTop, b: SIMD3<Float>(c.centerX, -depth + mh, c.centerZ),
                                    color: Glossary.importExternalColor))
        }
    }

    // MARK: arcs

    private static func arc(_ a: SIMD3<Float>, _ b: SIMD3<Float>, color: SIMD3<Float>) -> [LineSeg] {
        let dist = simd_length(b - a)
        let lift = min(max(dist * 0.28, 0.6), 4.5)
        let ctrl = (a + b) * 0.5 + SIMD3<Float>(0, lift, 0)
        let steps = 12
        var pts: [SIMD3<Float>] = []
        pts.reserveCapacity(steps + 1)
        for i in 0...steps {
            let t = Float(i) / Float(steps)
            let u = 1 - t
            pts.append(u * u * a + 2 * u * t * ctrl + t * t * b)   // quadratic bézier
        }
        var segs: [LineSeg] = []
        for i in 0..<pts.count - 1 { segs.append(LineSeg(a: pts[i], b: pts[i + 1], color: color)) }
        return segs
    }
}
