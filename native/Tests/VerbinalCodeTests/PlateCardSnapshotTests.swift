import XCTest
import SwiftUI
import AppKit
@testable import VerbinalCode

/// Renders the PlateCard (the in-world billboard texture source) to a PNG so the card art can be eyeballed
/// in isolation — independent of the 3-D scene compositing (HDR/bloom/blend). Writes /tmp/platecard*.png.
final class PlateCardSnapshotTests: XCTestCase {

    @MainActor
    private func writeCard(_ base: Base, _ partition: BasePartition, to path: String) throws {
        let card = PlateCard(base: base, partition: partition, flat: true).fixedSize()
        let r = ImageRenderer(content: card)
        r.scale = 2
        r.isOpaque = false
        let cg = try XCTUnwrap(r.cgImage, "ImageRenderer produced no image")
        let rep = NSBitmapImageRep(cgImage: cg)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path))
        print("[platecard] wrote \(path)  \(cg.width)x\(cg.height)  alphaInfo=\(cg.alphaInfo.rawValue)")
    }

    @MainActor
    func testRenderPlateCardArt() throws {
        guard ProcessInfo.processInfo.environment["CARD_SNAPSHOT"] == "1" else {
            throw XCTSkip("art-review snapshot — set CARD_SNAPSHOT=1 to write /tmp/platecard*.png")
        }
        let hub = Base(id: "base:src/store", name: "store", rootPath: "src/store",
                       files: Array(repeating: "x", count: 118), loc: 35817, isHub: true, origin: .hub)
        let comp = Base(id: "base:src/components", name: "components", rootPath: "src/components",
                        files: [], loc: 73781, isHub: false, origin: .splitFromParent("src"))
        let pages = Base(id: "base:src/pages", name: "pages", rootPath: "src/pages",
                         files: [], loc: 8239, isHub: false, origin: .splitFromParent("src"))
        let hooks = Base(id: "base:src/hooks", name: "hooks", rootPath: "src/hooks",
                         files: [], loc: 7497, isHub: false, origin: .splitFromParent("src"))
        let links = [BaseLink(from: "base:src/components", to: "base:src/store", weight: 42),
                     BaseLink(from: "base:src/pages", to: "base:src/store", weight: 11),
                     BaseLink(from: "base:src/hooks", to: "base:src/store", weight: 7)]
        let p = BasePartition(bases: [hub, comp, pages, hooks], links: links, baseByFile: [:])
        try writeCard(hub, p, to: "/tmp/platecard.png")          // a hub, with inbound deps
        try writeCard(comp, p, to: "/tmp/platecard-plain.png")   // a non-hub, no links
    }
}
