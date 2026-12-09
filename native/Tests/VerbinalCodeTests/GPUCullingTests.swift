// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import Metal
import simd
@testable import VerbinalCode

/// GPU-driven culling draws only what a view can see — and changes nothing on screen. Rendered on the GPU and measured.
@MainActor
final class GPUCullingTests: XCTestCase {
    /// A 40 × 40 city of boxes, 1 unit apart, heights varied, on a 50-unit square.
    private func city() -> BuiltBoard {
        var insts: [GPUInstance] = []
        var picks: [PickEntry] = []
        for gx in 0..<40 { for gz in 0..<40 {
            let x = Float(gx) * 1.25 - 25, z = Float(gz) * 1.25 - 25
            let h = 0.5 + Float((gx * 7 + gz * 13) % 9) * 0.4
            let c = SIMD4<Float>(0.3 + Float(gx % 5) * 0.1, 0.45, 0.6 - Float(gz % 4) * 0.08, 1)
            insts.append(GPUInstance(model: translationMatrix(SIMD3(x, 0, z)) * scaleMatrix(SIMD3(0.9, h, 0.9)), color: c, roughness: 0.5))
            picks.append(PickEntry(shape: .prism, local: insts.count - 1, count: 1,
                                   mn: SIMD3(x - 0.45, 0, z - 0.45), mx: SIMD3(x + 0.45, h, z + 0.45), target: .file("f\(gx)_\(gz)")))
        } }
        return BuiltBoard(instancesByClass: [.prism: insts], picks: picks, fileRegions: [], dirRegions: [])
    }

    private func pixels(_ renderer: Renderer, _ device: MTLDevice, w: Int = 480, h: Int = 320) throws -> [UInt8] {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return bytes
    }

    private func setUpRenderer() throws -> (Renderer, Camera, MTLDevice) {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        renderer.peopleEnabled = false
        renderer.setScene(city(), animate: false)
        return (renderer, camera, device)
    }

    func testCullingChangesNothingOnScreen() throws {
        let (renderer, camera, device) = try setUpRenderer()
        renderer.lodMeshes = false     // every list draws the detailed mesh, as the un-culled path does
        renderer.cullMinPx = 0         // and nothing is dropped for size: only what is truly outside a view
        for (dist, az) in [(Float(70), Float(0.7)), (12, 2.1), (5, 4.0)] {
            camera.target = SIMD3(-8, 0.5, 6); camera.distance = dist; camera.targetDistance = dist; camera.azimuth = az; camera.elevation = 0.45
            renderer.gpuCulling = true
            let culled = try pixels(renderer, device)
            renderer.gpuCulling = false
            let all = try pixels(renderer, device)
            var differing = 0
            for i in stride(from: 0, to: culled.count, by: 4) where abs(Int(culled[i]) - Int(all[i])) + abs(Int(culled[i + 1]) - Int(all[i + 1])) + abs(Int(culled[i + 2]) - Int(all[i + 2])) > 3 {
                differing += 1
            }
            XCTAssertEqual(differing, 0, "culled and un-culled frames match at distance \(dist)")
        }
    }

    func testSkippingTheFarBoxesBackFacesChangesNoPixel() throws {
        let (renderer, camera, device) = try setUpRenderer()
        for (dist, el) in [(Float(90), Float(0.6)), (40, 0.25), (60, 1.3)] {
            camera.target = SIMD3(0, 0, 0); camera.distance = dist; camera.targetDistance = dist; camera.azimuth = 0.9; camera.elevation = el
            renderer.cullFarBackFaces = true
            let culled = try pixels(renderer, device)
            XCTAssertGreaterThan(renderer.cullCounts()[.far] ?? 0, 100, "the view draws far boxes")
            renderer.cullFarBackFaces = false
            let both = try pixels(renderer, device)
            var differing = 0, maxd = 0
            for i in stride(from: 0, to: culled.count, by: 4) {
                let d = abs(Int(culled[i]) - Int(both[i])) + abs(Int(culled[i + 1]) - Int(both[i + 1])) + abs(Int(culled[i + 2]) - Int(both[i + 2]))
                if d > 0 { differing += 1; maxd = max(maxd, d) }
            }
            // A closed box's back faces are never seen; at most a silhouette-edge MSAA sample lands differently.
            XCTAssertLessThan(differing, 40, "back faces are never seen (distance \(dist), elevation \(el))")
            XCTAssertLessThan(maxd, 60, "and an edge sample differs by a shade, not a colour")
        }
    }

    func testACloseUpDrawsOnlyWhatItSeesAndFarGlyphsUseThePlainMesh() throws {
        let (renderer, camera, device) = try setUpRenderer()
        // Whole city in view: everything is drawn by the camera, nearly all of it small → the plain mesh.
        camera.target = SIMD3(0, 0, 0); camera.distance = 90; camera.targetDistance = 90; camera.azimuth = 0.7; camera.elevation = 0.6
        _ = try pixels(renderer, device)
        let wide = renderer.cullCounts()
        XCTAssertEqual((wide[.near] ?? 0) + (wide[.far] ?? 0) + (wide[.speck] ?? 0), 1600, "the whole city is in view")
        XCTAssertGreaterThan(wide[.far] ?? 0, wide[.near] ?? 0, "seen from afar, most buildings are a few pixels: the plain mesh")

        // From very far, buildings under a pixel become specks — drawn, not dropped: the district keeps its grain.
        camera.distance = 900; camera.targetDistance = 900
        _ = try pixels(renderer, device)
        let tiny = renderer.cullCounts()
        XCTAssertGreaterThan(tiny[.speck] ?? 0, 1000, "sub-pixel buildings are specks (\(tiny))")
        XCTAssertEqual((tiny[.near] ?? 0) + (tiny[.far] ?? 0) + (tiny[.speck] ?? 0), 1600, "…and none is lost")
        camera.distance = 90; camera.targetDistance = 90
        XCTAssertGreaterThan((wide[.lightNear] ?? 0) + (wide[.lightFar] ?? 0), 1500, "every building casts a shadow")

        // Close up on one corner: only a small part of the city is drawn, and the near buildings get the detailed mesh.
        camera.target = SIMD3(-24, 0.5, -24); camera.distance = 6; camera.targetDistance = 6
        _ = try pixels(renderer, device)
        let close = renderer.cullCounts()
        let drawn = (close[.near] ?? 0) + (close[.far] ?? 0)
        XCTAssertLessThan(drawn, 400, "a close-up draws the buildings in front of it, not the city (\(drawn))")
        XCTAssertGreaterThan(close[.near] ?? 0, 0, "close buildings show their chamfered edges")
        print("[cull] wide near \(wide[.near] ?? 0) far \(wide[.far] ?? 0) light \(wide[.lightFar] ?? 0) · close near \(close[.near] ?? 0) far \(close[.far] ?? 0) mirror \(close[.mirror] ?? 0) light \(close[.lightNear] ?? 0)+\(close[.lightFar] ?? 0)")
    }

    /// A whole island selected (thousands of glyphs) is a haze over the region, not a rim per building that paints it
    /// solid cyan; a small selection keeps its crisp rim.
    func testABigSelectionIsAHazeNotAWallOfRims() throws {
        let (renderer, camera, device) = try setUpRenderer()
        camera.target = SIMD3(0, 0, 0); camera.distance = 60; camera.targetDistance = 60; camera.azimuth = 0.7; camera.elevation = 0.6
        let all = Set((0..<40).flatMap { gx in (0..<40).map { gz in NodeID.file("f\(gx)_\(gz)") } })
        let plain = try pixels(renderer, device)
        renderer.bulkSelectionGlyphs = 1_000
        renderer.setSelection(all)
        XCTAssertEqual(renderer.flagsForTest(pick: 0).map { $0 & 0xFF }, 7, "a big selection is written as the haze")
        let haze = try pixels(renderer, device)
        renderer.bulkSelectionGlyphs = 10_000
        renderer.setSelection([]); renderer.setSelection(all)
        XCTAssertEqual(renderer.flagsForTest(pick: 0).map { $0 & 0xFF }, 1)
        let rims = try pixels(renderer, device)
        func cyanShift(_ a: [UInt8]) -> Double {   // mean (g+b)/2 − r over the frame, against the unselected frame
            var sum = 0.0
            for i in stride(from: 0, to: a.count, by: 4) {
                sum += (Double(a[i]) + Double(a[i + 1])) / 2 - Double(a[i + 2]) - ((Double(plain[i]) + Double(plain[i + 1])) / 2 - Double(plain[i + 2]))
            }
            return sum / Double(a.count / 4)
        }
        XCTAssertGreaterThan(cyanShift(haze), 0.5, "the haze still says selected")
        XCTAssertLessThan(cyanShift(haze), cyanShift(rims) * 0.5, "…at well under half the rims' cyan")
        // Shrinking back under the line restores the rim on what stays selected.
        renderer.bulkSelectionGlyphs = 1_000
        renderer.setSelection(all)
        renderer.setSelection([NodeID.file("f0_0")])
        XCTAssertEqual(renderer.flagsForTest(pick: 0).map { $0 & 0xFF }, 1)
    }

    /// A world too big for one shadow map: close up, the shadow frustum covers what the camera sees (and what can cast
    /// into it), not the whole world — so the shadow pass draws a neighbourhood and its texels are spent where you look.
    func testABigWorldsShadowsFollowTheView() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        renderer.peopleEnabled = false
        renderer.lightMode = .studio
        var insts: [GPUInstance] = [], picks: [PickEntry] = []
        for gx in 0..<40 { for gz in 0..<40 {   // 300 × 300 units
            let x = Float(gx) * 7.5 - 150, z = Float(gz) * 7.5 - 150
            insts.append(GPUInstance(model: translationMatrix(SIMD3(x, 0, z)) * scaleMatrix(SIMD3(3, 4, 3)), color: SIMD4(0.6, 0.6, 0.65, 1)))
            picks.append(PickEntry(shape: .prism, local: insts.count - 1, count: 1, mn: SIMD3(x - 1.5, 0, z - 1.5), mx: SIMD3(x + 1.5, 4, z + 1.5),
                                   target: .file("f\(gx)_\(gz)")))
        } }
        renderer.setScene(BuiltBoard(instancesByClass: [.prism: insts], picks: picks, fileRegions: [], dirRegions: []), animate: false)
        XCTAssertTrue(renderer.shadowFitsView, "300 units is past one shadow map's reach")
        camera.target = SIMD3(-140, 0, -140); camera.distance = 25; camera.targetDistance = 25; camera.azimuth = 0.7; camera.elevation = 0.5
        _ = try pixels(renderer, device)
        let close = renderer.cullCounts()
        let casters = (close[.lightNear] ?? 0) + (close[.lightFar] ?? 0)
        XCTAssertLessThan(casters, 400, "close up, only the neighbourhood casts (\(casters) of 1,600)")
        XCTAssertGreaterThan(casters, 0)
        // A small scene keeps one static whole-scene shadow map.
        renderer.setScene(city(), animate: false)
        XCTAssertFalse(renderer.shadowFitsView)
        XCTAssertTrue(Renderer.shouldRenderShadow(lightMode: .studio, auxDirty: false, revealing: false, hasPeople: false,
                                                  poseChanged: true, viewFitted: true), "a fitted frustum follows the camera")
    }
}
