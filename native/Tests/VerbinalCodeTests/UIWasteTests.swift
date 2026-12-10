// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import Metal
import simd
import TestSupport
@testable import VerbinalCode

/// Optimization plan Phase A — the UI stops doing work nobody sees (dev_info/optimization-plan-2026-12.md).
final class LabelTextureTests: XCTestCase {
    /// A1: labels are painted on the build queue now — the paint must be the same pixels there as on the main thread.
    func testALabelPaintedOffTheMainThreadIsTheSamePixels() throws {
        let main = try XCTUnwrap(SprayTextureCache.renderImage(text: "SIMD", colorIndex: SprayTextureCache.packageColorIndex))
        var off: CGImage?
        let done = expectation(description: "painted")
        DispatchQueue.global(qos: .userInitiated).async {
            off = SprayTextureCache.renderImage(text: "SIMD", colorIndex: SprayTextureCache.packageColorIndex)
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        let a = try XCTUnwrap(main.dataProvider?.data as Data?), b = try XCTUnwrap(off?.dataProvider?.data as Data?)
        XCTAssertEqual(a, b, "the same label, the same pixels, whichever thread paints it")
        let capMain = try XCTUnwrap(SprayTextureCache.renderCaptionImage(text: "third_party", muted: true))
        var capOff: CGImage?
        let done2 = expectation(description: "caption")
        DispatchQueue.global().async { capOff = SprayTextureCache.renderCaptionImage(text: "third_party", muted: true); done2.fulfill() }
        wait(for: [done2], timeout: 10)
        XCTAssertEqual(capMain.dataProvider?.data as Data?, capOff?.dataProvider?.data as Data?)
    }

    /// A1: warmed on the build queue, applied on the main actor as lookups only — and a board's whole label set fits
    /// (Chromium's 151 package names thrashed the old 96-entry cap, re-painting on every rebuild).
    func testWarmedLabelsAreHitsAndABoardsSetFits() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let cache = SprayTextureCache(device: device)
        let names = (0..<160).map { "P\($0)" }
        let labels = names.map { PackageLabel(center: .zero, half: 1, text: $0) }
            + [PackageLabel(center: .zero, half: 4, text: "base", faceUp: true, muted: true)]
        let warmed = expectation(description: "warmed")
        DispatchQueue.global(qos: .userInitiated).async { cache.warm(labels); warmed.fulfill() }
        wait(for: [warmed], timeout: 60)
        let first = names.map { cache.texture(text: $0, colorIndex: SprayTextureCache.packageColorIndex) }
        let again = names.map { cache.texture(text: $0, colorIndex: SprayTextureCache.packageColorIndex) }
        XCTAssertTrue(zip(first, again).allSatisfy { $0 === $1 }, "every name is a hit — the same texture, not a re-paint")
        XCTAssertNotNil(cache.captionTexture(text: "base", muted: true))
        XCTAssertGreaterThanOrEqual(SprayTextureCache.byteBudget, 160 * 512 * 512 * 4, "the budget holds a big board's labels")
    }
}

@MainActor
final class FileLookupTests: XCTestCase {
    private func model() -> AppModel {
        AppModel(defaults: ephemeralDefaults("file-lookup"), autoLoadOnInit: false, liveWatcher: false)
    }

    /// A3: the pinned file card and the pin check find a file by its path without scanning every file.
    func testAFileIsFoundByPathAndTheIndexFollowsTheFileList() {
        let m = model()
        m.repo = RepoModel(root: "/v", files: (0..<1000).map { FileEntry(path: "src/f\($0).swift", loc: $0, bytes: 10) })
        XCTAssertEqual(m.fileEntry("src/f417.swift")?.loc, 417)
        XCTAssertNil(m.fileEntry("src/nope.swift"))
        m.repo = RepoModel(root: "/v", files: [FileEntry(path: "src/new.swift", loc: 9, bytes: 1)])
        XCTAssertNil(m.fileEntry("src/f417.swift"), "a new file list, a new index")
        XCTAssertEqual(m.fileEntry("src/new.swift")?.loc, 9)
    }

    /// A6: Functions can't change files in a language whose functions aren't read — it says so, once per place.
    func testSwitchingToFunctionsSaysWhyCAndJavaStayBuildings() {
        let m = model()
        m.repo = RepoModel(root: "/v", files: (0..<30).map { FileEntry(path: "net/f\($0)." + ($0 < 20 ? "cc" : $0 < 25 ? "java" : "py"), loc: 50, bytes: 500) }
                           + [FileEntry(path: "net/README.md", loc: 5, bytes: 50)])
        guard let u = m.unreadSource(island: nil) else { return XCTFail("a small repo is counted at once") }
        XCTAssertEqual(u.unread, 25)
        XCTAssertEqual(u.source, 30, "the markdown is not source")
        XCTAssertEqual(u.languages, ["C/C++", "Java"])
        XCTAssertTrue(u.isMostly)
        if m.viewMode == .function { m.toggleViewMode() }
        m.mcpInfo = nil
        m.toggleViewMode()   // → Functions
        XCTAssertTrue(m.mcpInfo?.contains("C/C++, Java files stand as buildings in both views") == true, m.mcpInfo ?? "nil")
        m.toggleViewMode(); m.mcpInfo = nil; m.toggleViewMode()
        XCTAssertNil(m.mcpInfo, "once per place, not on every switch")
    }

    /// A big repo counts off the main actor (a toggle walked every path there: 263 ms on Chromium); the notice still
    /// comes, when the count lands.
    func testABigRepoIsCountedOffTheMainActorAndStillSaysSo() async throws {
        let m = model()
        let n = AppModel.aggregateAboveFiles + 1
        m.repo = RepoModel(root: "/v", files: (0..<n).map { FileEntry(path: "base/f\($0).cc", loc: 10, bytes: 100) })
        if m.viewMode == .function { m.toggleViewMode() }
        XCTAssertNil(m.unreadSource(island: nil), "asked: being counted, not counted here")
        m.mcpInfo = nil
        m.toggleViewMode()   // → Functions: the notice waits for the count
        for _ in 0..<200 where m.mcpInfo == nil { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(m.mcpInfo?.contains("C/C++ files stand as buildings in both views") == true, m.mcpInfo ?? "nil")
        XCTAssertEqual(m.unreadSource(island: nil)?.unread, n)
    }

    func testAReadLanguageSaysNothing() {
        let m = model()
        m.repo = RepoModel(root: "/v", files: (0..<10).map { FileEntry(path: "app/f\($0).swift", loc: 50, bytes: 500) })
        XCTAssertEqual(m.unreadSource(island: nil)?.isMostly, false)
        if m.viewMode == .function { m.toggleViewMode() }
        m.mcpInfo = nil
        m.toggleViewMode()
        XCTAssertNil(m.mcpInfo)
    }
}

/// A7: dissect hides the rest of the world from the pointer by the stage's index — no per-pick set to build.
final class PickerStageTests: XCTestCase {
    func testOnlyTheStagesPicksAnswer() {
        let a = PickEntry(shape: .prism, local: 0, count: 1, mn: SIMD3(-1, 0, -1), mx: SIMD3(1, 2, 1), target: .file("a.swift"))
        let b = PickEntry(shape: .prism, local: 1, count: 1, mn: SIMD3(9, 0, -1), mx: SIMD3(11, 2, 1), target: .file("b.swift"))
        var picker = ScenePicker(picks: [a, b])
        let down = SIMD3<Float>(0, -1, 0)
        func hit(_ x: Float) -> String? { picker.pick(origin: SIMD3(x, 10, 0), dir: down).map(NodeID.of) }
        XCTAssertEqual(hit(10), NodeID.file("b.swift"))
        picker.stage = ([1, 2], 1)   // island 1 is the stage; b stands on island 2
        XCTAssertNil(hit(10), "off the stage: out of reach")
        XCTAssertEqual(hit(0), NodeID.file("a.swift"))
        picker.stage = nil
        XCTAssertEqual(hit(10), NodeID.file("b.swift"))
    }
}
