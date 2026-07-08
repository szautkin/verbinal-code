import XCTest
@testable import VerbinalCode

/// Device-free unit tests for the shadow-map gate decision (`Renderer.shouldRenderShadow`).
///
/// The shadow pass is gated SEPARATELY from the SSAO/reflection passes because it depends on
/// different inputs: it is view-INDEPENDENT in the fixed-light modes (`.studio`/`.flat`) but
/// view-DEPENDENT in `.headlight` (where the key dir rides the camera). The shipped optimization
/// is "skip the shadow re-render on a pure studio/flat orbit, but re-render it on a headlight orbit".
/// The snapshot tests render every pass, so this decision had no coverage — these lock it in
/// without needing a Metal device.
final class ShadowGateTests: XCTestCase {

    /// A pure camera move (pose-only change, nothing else dirty) in a fixed-light mode must NOT
    /// re-render the shadow map — that's the studio-orbit GPU saving.
    func testStudioPoseOnlyChangeSkipsShadow() {
        XCTAssertFalse(Renderer.shouldRenderShadow(lightMode: .studio, auxDirty: false, revealing: false,
                                                   hasPeople: false, poseChanged: true))
    }

    func testFlatPoseOnlyChangeSkipsShadow() {
        XCTAssertFalse(Renderer.shouldRenderShadow(lightMode: .flat, auxDirty: false, revealing: false,
                                                   hasPeople: false, poseChanged: true))
    }

    /// In `.headlight` the key light rides the camera, so a pure orbit MUST re-render the shadow.
    func testHeadlightPoseOnlyChangeRendersShadow() {
        XCTAssertTrue(Renderer.shouldRenderShadow(lightMode: .headlight, auxDirty: false, revealing: false,
                                                  hasPeople: false, poseChanged: true))
    }

    /// `auxDirty` (geometry/scene/light/drag/resize) re-renders the shadow in every SHADOWED mode.
    /// `.flat` is the exception by design: nothing samples the map there (solids scale the key to 0,
    /// the baseplate scales the ground shadow by lightColor.w == 0), so flat NEVER spends a shadow
    /// pass — leaving flat re-renders via the lightMode didSet → auxDirty.
    func testAuxDirtyRendersShadowInEveryShadowedMode() {
        for mode in LightMode.allCases where mode != .flat {
            XCTAssertTrue(Renderer.shouldRenderShadow(lightMode: mode, auxDirty: true, revealing: false,
                                                      hasPeople: false, poseChanged: false),
                          "auxDirty must force a shadow re-render in \(mode)")
        }
    }

    /// Flat mode never renders the shadow map, whatever else is dirty — the whole pass is skipped.
    func testFlatNeverRendersShadow() {
        XCTAssertFalse(Renderer.shouldRenderShadow(lightMode: .flat, auxDirty: true, revealing: true,
                                                   hasPeople: true, poseChanged: true))
    }

    /// During the reveal animation the shadow must re-render every frame, regardless of mode/pose.
    func testRevealingRendersShadow() {
        XCTAssertTrue(Renderer.shouldRenderShadow(lightMode: .studio, auxDirty: false, revealing: true,
                                                  hasPeople: false, poseChanged: false))
    }

    /// Walking devnions move every frame, so their shadow must re-render — even on an otherwise
    /// static studio frame.
    func testHasPeopleRendersShadow() {
        XCTAssertTrue(Renderer.shouldRenderShadow(lightMode: .studio, auxDirty: false, revealing: false,
                                                  hasPeople: true, poseChanged: false))
    }

    /// The fully-static studio frame (nothing dirty, no pose change) is the one case that skips the
    /// shadow pass — the idle-state saving the gate exists for.
    func testFullyStaticStudioFrameSkipsShadow() {
        XCTAssertFalse(Renderer.shouldRenderShadow(lightMode: .studio, auxDirty: false, revealing: false,
                                                   hasPeople: false, poseChanged: false))
    }
}
