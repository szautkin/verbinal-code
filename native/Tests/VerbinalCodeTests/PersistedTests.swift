import XCTest
import Combine
@testable import VerbinalCode

/// The `@Persisted` property wrapper: a write must (a) fire the enclosing AppModel's `objectWillChange`
/// exactly once (the role `@Published` played, so SwiftUI still re-renders), (b) persist through to the
/// model's `UserDefaults` under the EXACT legacy key (users' saved settings survive), and (c) run its
/// `onSet` hook — `sceneVersion += 1` for the rebuild-style prefs, nothing for the bare-objectWillChange
/// ones. Runs against the shared AppModel (whose `defaults` is `.standard`), saving + restoring every
/// pref and key it touches.
@MainActor
final class PersistedTests: XCTestCase {
    private let m = AppModel.shared
    private var bag: Set<AnyCancellable> = []

    override func tearDown() { bag.removeAll(); super.tearDown() }

    /// Subscribe to objectWillChange, run `body`, return how many will-change events fired during it.
    private func willChanges(during body: () -> Void) -> Int {
        var count = 0
        m.objectWillChange.sink { count += 1 }.store(in: &bag)
        body()
        bag.removeAll()
        return count
    }

    // Bool, sceneVersion-bumping (the most common shape) — VerbinalPlates.
    func testBoolSetterPersistsBumpsAndNotifiesOnce() {
        let savedVal = m.platesEnabled
        let savedKey = UserDefaults.standard.object(forKey: "VerbinalPlates")
        defer {
            m.setPlatesEnabled(savedVal)
            if let savedKey { UserDefaults.standard.set(savedKey, forKey: "VerbinalPlates") }
            else { UserDefaults.standard.removeObject(forKey: "VerbinalPlates") }
        }

        m.setPlatesEnabled(false)   // known starting point (no assertions on this line)
        let v0 = m.sceneVersion
        let fired = willChanges { m.setPlatesEnabled(true) }

        // Two will-changes: the wrapper's own send (the @Published role for `platesEnabled`) + the one the
        // onSet's `sceneVersion += 1` fires (sceneVersion is @Published). This matches the OLD setter, which
        // also notified twice (`platesEnabled = on` as @Published, then `sceneVersion += 1` as @Published).
        XCTAssertEqual(fired, 2, "wrapper's objectWillChange + the @Published sceneVersion bump")
        XCTAssertEqual(m.sceneVersion, v0 + 1, "onSet bumped sceneVersion (board rebuild)")
        XCTAssertTrue(UserDefaults.standard.bool(forKey: "VerbinalPlates"), "persisted under the exact legacy key")
        XCTAssertTrue(m.platesEnabled, "the getter reads the new value back from UserDefaults")
    }

    // Float, sceneVersion-bumping — VerbinalGlow. A value the default (0.5) is NOT, so the read-back is real.
    func testFloatSetterPersistsBumpsAndNotifiesOnce() {
        let savedVal = m.glowLevel
        let savedKey = UserDefaults.standard.object(forKey: "VerbinalGlow")
        defer {
            m.setGlowLevel(savedVal)
            if let savedKey { UserDefaults.standard.set(savedKey, forKey: "VerbinalGlow") }
            else { UserDefaults.standard.removeObject(forKey: "VerbinalGlow") }
        }

        let v0 = m.sceneVersion
        let fired = willChanges { m.setGlowLevel(0.123) }

        XCTAssertEqual(fired, 2, "wrapper's objectWillChange + the @Published sceneVersion bump")
        XCTAssertEqual(m.sceneVersion, v0 + 1, "onSet bumped sceneVersion")
        XCTAssertEqual(UserDefaults.standard.float(forKey: "VerbinalGlow"), 0.123, accuracy: 1e-6,
                       "persisted under the exact legacy key")
        XCTAssertEqual(m.glowLevel, 0.123, accuracy: 1e-6, "getter reads the new value back")
    }

    // RawRepresentable<String> enum, sceneVersion-bumping — VerbinalPlateShape persists the rawValue.
    func testEnumSetterPersistsRawValue() {
        let savedVal = m.plateShape
        let savedKey = UserDefaults.standard.object(forKey: "VerbinalPlateShape")
        defer {
            m.setPlateShape(savedVal)
            if let savedKey { UserDefaults.standard.set(savedKey, forKey: "VerbinalPlateShape") }
            else { UserDefaults.standard.removeObject(forKey: "VerbinalPlateShape") }
        }

        let v0 = m.sceneVersion
        let fired = willChanges { m.setPlateShape(.octagon) }

        XCTAssertEqual(fired, 2, "wrapper's objectWillChange + the @Published sceneVersion bump")
        XCTAssertEqual(m.sceneVersion, v0 + 1)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "VerbinalPlateShape"), PlateShape.octagon.rawValue,
                       "persists the enum rawValue under the exact legacy key")
        XCTAssertEqual(m.plateShape, .octagon)
    }

    // Bare-objectWillChange style — VerbinalShowPeople: notifies + persists, but does NOT bump sceneVersion
    // (it had no onSet; the board picks up showPeople on the next rebuild, not via a forced one).
    func testBareNotifyStyleDoesNotBumpSceneVersion() {
        let savedVal = m.showPeople
        let savedKey = UserDefaults.standard.object(forKey: "VerbinalShowPeople")
        defer {
            m.setShowPeople(savedVal)
            if let savedKey { UserDefaults.standard.set(savedKey, forKey: "VerbinalShowPeople") }
            else { UserDefaults.standard.removeObject(forKey: "VerbinalShowPeople") }
        }

        m.setShowPeople(true)   // known starting point
        let v0 = m.sceneVersion
        let fired = willChanges { m.setShowPeople(false) }

        XCTAssertEqual(fired, 1, "still fires objectWillChange (what setShowPeople did)")
        XCTAssertEqual(m.sceneVersion, v0, "no onSet → sceneVersion unchanged")
        XCTAssertFalse(UserDefaults.standard.bool(forKey: "VerbinalShowPeople"), "persisted under the legacy key")
        XCTAssertFalse(m.showPeople)
    }
}
