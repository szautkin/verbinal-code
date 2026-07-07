import XCTest
@testable import VerbinalCode

/// The shared board-toggle table (the SSOT that ended the toolbar/menu/context-menu label drift). Each
/// toggle's get/set must actually read + write the model property it claims — a miswired entry (get on
/// one flag, set on another) would silently desync the three surfaces.
@MainActor
final class BoardToggleTests: XCTestCase {
    private func model() -> AppModel {
        AppModel(defaults: UserDefaults(suiteName: "toggle-\(UUID().uuidString)")!)
    }

    func testEveryToggleGetSetRoundTripsOnTheModel() {
        let toggles: [BoardToggle] = [.islands, .plates, .galaxy, .threeD, .paradigmHue, .people, .watch]
        for t in toggles {
            let m = model()
            let start = t.get(m)
            t.set(m, !start)
            XCTAssertEqual(t.get(m), !start, "\(t.id): set(!x) then get must observe the flip (get+set target the same property)")
            t.set(m, start)
            XCTAssertEqual(t.get(m), start, "\(t.id): set back restores the original value")
        }
    }

    func testLabelsAreDistinctAndNonEmpty() {
        let toggles: [BoardToggle] = [.islands, .plates, .galaxy, .threeD, .paradigmHue, .people, .watch]
        let labels = toggles.map(\.label)
        XCTAssertEqual(Set(labels).count, labels.count, "each toggle has a unique full label")
        XCTAssertEqual(Set(toggles.map(\.id)).count, toggles.count, "unique ids")
        for t in toggles {
            XCTAssertFalse(t.label.isEmpty); XCTAssertFalse(t.short.isEmpty)
        }
    }

    func testKnownWiring() {
        let m = model()
        BoardToggle.plates.set(m, false); XCTAssertFalse(m.platesEnabled)
        BoardToggle.plates.set(m, true);  XCTAssertTrue(m.platesEnabled)
        BoardToggle.galaxy.set(m, true);  XCTAssertTrue(m.galaxyMode)
        BoardToggle.people.set(m, true);  XCTAssertTrue(m.showPeople)
    }
}
