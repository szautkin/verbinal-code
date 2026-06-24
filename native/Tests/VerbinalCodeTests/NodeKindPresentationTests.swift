import XCTest
import SwiftUI
@testable import VerbinalCode

/// Pins the shared `NodeKind` presentation vocabulary (glyph + tint) that the Selection list routes
/// through — the single source SelectionPanel now reads instead of its old inline switches. Guards the
/// glyph names + the function/file/module hues against drift.
final class NodeKindPresentationTests: XCTestCase {

    func testGlyphNamePerKind() {
        XCTAssertEqual(NodeKind.folder.glyphName, "folder")
        XCTAssertEqual(NodeKind.file.glyphName, "doc")
        XCTAssertEqual(NodeKind.function.glyphName, "function")
        XCTAssertEqual(NodeKind.module.glyphName, "shippingbox")
        XCTAssertEqual(NodeKind.channel.glyphName, "antenna.radiowaves.left.and.right")
    }

    func testTintColorPerKind() {
        // The three hued kinds carry their semantic colour; folder/channel read secondary.
        XCTAssertEqual(NodeKind.function.tintColor, Color.blue)
        XCTAssertEqual(NodeKind.file.tintColor, Color.orange)
        XCTAssertEqual(NodeKind.module.tintColor, Color.purple)
        XCTAssertEqual(NodeKind.folder.tintColor, Color.secondary)
        XCTAssertEqual(NodeKind.channel.tintColor, Color.secondary)
    }
}
