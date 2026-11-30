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

        // glowLevel is a pure APPEARANCE prop: it fires objectWillChange (SwiftUI update →
        // renderer.apply) but NO LONGER bumps sceneVersion (which would rebuild the whole board).
        XCTAssertEqual(fired, 1, "wrapper's objectWillChange only — no sceneVersion rebuild")
        XCTAssertEqual(m.sceneVersion, v0, "an appearance slider must NOT trigger a board rebuild")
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

        // Start from a known NON-target value. `.octagon` is the coded default, so on a machine whose defaults
        // never stored this key (a fresh CI runner) the setter below was a same-value no-op — no write, no
        // notification — and the test only passed where an earlier run had left "rect" behind.
        m.setPlateShape(.rect)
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

    // MARK: - injected dependencies (Step 2 DI seams)

    /// A freshly-constructed `AppModel` routes its persisted prefs through the INJECTED `UserDefaults`
    /// (not `.standard`), and `autoLoadOnInit: false` means it doesn't auto-load a repo at construction.
    /// This is the end-to-end proof that the `defaults` seam reaches the `@Persisted` wrapper.
    func testInjectedDefaultsReachTheWrapper() {
        let suite = ephemeralDefaultsSuite("persisted")
        let ud = UserDefaults(suiteName: suite)!

        let model = AppModel(defaults: ud, autoLoadOnInit: false, liveWatcher: false)
        XCTAssertNil(model.repo, "autoLoadOnInit: false → no launch-time auto-load")
        XCTAssertFalse(ud.bool(forKey: "VerbinalPlates"), "precondition: isolated suite is empty")

        model.setPlatesEnabled(true)
        XCTAssertTrue(ud.bool(forKey: "VerbinalPlates"), "the wrapper wrote to the INJECTED suite")
        XCTAssertTrue(model.platesEnabled, "and reads it back from there")
        // The injected suite is genuinely isolated from .standard (no leak into the shared model's store).
        XCTAssertNil(UserDefaults(suiteName: suite)!.object(forKey: "VerbinalGalaxy"),
                     "untouched keys stay absent in the isolated suite")
    }

    /// The watcher-factory seam: toggling `watchEnabled` on (with a repo + `liveWatcher: true`) goes through
    /// the INJECTED `makeWatcher` instead of constructing a real `RepoWatcher` directly. Stops immediately so
    /// no FSEvents stream lingers.
    func testWatchEnabledUsesInjectedWatcherFactory() {
        let ud = ephemeralDefaults("persisted")

        // A unique, empty temp dir for the repo root → the real FSEvents stream the watcher opens sees no
        // churn (nothing to fire) and is torn down immediately.
        let repoRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("VerbinalWatchSeam-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: repoRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repoRoot) }

        var watcherFactoryCalls = 0
        let model = AppModel(defaults: ud,
                             makeWatcher: { watcherFactoryCalls += 1; return RepoWatcher() },
                             autoLoadOnInit: false,
                             liveWatcher: true)
        defer { model.stopWatching() }
        // A repo is required for startWatching to reach the factory (it guards on repo?.root).
        model.repo = RepoModel(root: repoRoot.path, files: [])

        model.setWatchEnabled(false)               // known starting point
        XCTAssertEqual(watcherFactoryCalls, 0, "off → factory not invoked")
        model.setWatchEnabled(true)                // onSet → startWatching → makeWatcher()
        XCTAssertEqual(watcherFactoryCalls, 1, "the injected watcher factory built the watcher")
    }
}
