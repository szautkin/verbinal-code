import XCTest
import simd
@testable import VerbinalCode

// Glossary holds the look-defining constants and the deterministic encodings the renderer (and
// the future web renderer) depend on. These pin the underground resistor color code and the
// package-name abbreviation so a change to either is caught, not shipped silently.
final class GlossaryTests: XCTestCase {

    func testResistorBandsAreDeterministicAndValid() {
        XCTAssertEqual(Glossary.resistorBands("Foundation"), Glossary.resistorBands("Foundation"),
                       "same module → same bands")
        let bands = Glossary.resistorBands("Foundation")
        XCTAssertEqual(bands.count, 4)
        for band in bands {
            XCTAssertTrue(Glossary.resistorPalette.contains(band), "every band is a palette color")
        }
        XCTAssertNotEqual(Glossary.resistorBands("Foundation"), Glossary.resistorBands("SwiftUI"),
                          "different modules get distinguishable bands")
    }

    // Golden: pins the FNV-1a hash → first-four-base-10-digits → palette mapping so the color code
    // stays stable across runs and renderers.
    func testResistorBandsGolden() {
        var h: UInt64 = 1469598103934665603
        for byte in "Foundation".utf8 { h = (h ^ UInt64(byte)) &* 1099511628211 }
        var expected: [SIMD3<Float>] = []
        for _ in 0..<4 { expected.append(Glossary.resistorPalette[Int(h % 10)]); h /= 10 }
        XCTAssertEqual(Glossary.resistorBands("Foundation"), expected)
    }

    func testAbbreviatePackage() {
        XCTAssertEqual(Glossary.abbreviatePackage("UIKit"), "UIKIT")        // ≤5 → whole, uppercased
        XCTAssertEqual(Glossary.abbreviatePackage("Foundation"), "FOUND")  // single run → clip to 5
        XCTAssertEqual(Glossary.abbreviatePackage("URLSession"), "URLS")   // camelCase initials, clipped
        XCTAssertEqual(Glossary.abbreviatePackage("SwiftUI"), "SUI")       // camelCase initials
        XCTAssertEqual(Glossary.abbreviatePackage("react-dom"), "RD")      // separator initials
        XCTAssertLessThanOrEqual(Glossary.abbreviatePackage("a-very-long-package-name").count, 5)
    }
}
