import Foundation
import Combine

/// A UserDefaults-backed stored property on an `@MainActor ObservableObject` (`AppModel`) that, on write:
///  1) persists the new value under `key` to the model's injected `UserDefaults`,
///  2) fires the enclosing object's `objectWillChange` (so SwiftUI re-renders — the role `@Published`
///     played for these props), and
///  3) runs an optional `onSet` hook on the enclosing instance (the old setters' `sceneVersion += 1`
///     or camera/MCP/watch side-effects).
///
/// Centralizes the key string (previously duplicated between the init default-read and the setter) and
/// the read-with-default. Implemented with the `static subscript(_enclosingInstance:...)` pattern — the
/// supported way for a wrapper to reach the enclosing ObservableObject's `objectWillChange`.
///
/// Source of truth is UserDefaults: the wrapper holds no cached value, so a get always reads the live
/// store (seeded with the coded default when the key is absent). This is behaviour-identical to the old
/// `@Published … = UserDefaults…` mirror — those props were seeded once at init and mutated only through
/// their setter, and nothing external mutates these keys — while removing the seed-from-init duplication.
@propertyWrapper
struct Persisted<Value> {
    /// Read the raw stored value (typed). Defaults follow the existing reads: `object(forKey:) as? Bool`
    /// for Bool, the `object(forKey:) != nil ? float(forKey:) : default` shape for Float (so an unset key
    /// keeps the coded default rather than collapsing to 0), and `Value(rawValue:)` for String enums.
    private let get: (UserDefaults) -> Value
    private let set: (UserDefaults, Value) -> Void
    /// True when the STORED value already equals a candidate — lets the setter skip a same-value write
    /// (no spurious objectWillChange → SwiftUI update → onSet rebuild). All convenience inits are over
    /// Equatable types, so this is always populated.
    private let equals: (UserDefaults, Value) -> Bool
    /// Optional post-write hook run on the enclosing model (after persist + objectWillChange).
    private let onSet: ((AppModel) -> Void)?

    // The wrapper is only ever read/written through the enclosing-instance subscript below; these are
    // required by the language but must not be used directly on an instance-stored wrapper.
    @available(*, unavailable, message: "@Persisted is only usable on AppModel")
    var wrappedValue: Value { get { fatalError() } set { fatalError() } }

    // @MainActor: the wrapper is only ever used on the @MainActor `AppModel`, and every read/write happens
    // on the main actor (SwiftUI body + the model's setters). Isolating the subscript lets it touch the
    // model's main-actor-isolated `defaults` without a concurrency warning.
    @MainActor
    static subscript(
        _enclosingInstance instance: AppModel,
        wrapped wrappedKeyPath: ReferenceWritableKeyPath<AppModel, Value>,
        storage storageKeyPath: ReferenceWritableKeyPath<AppModel, Persisted<Value>>
    ) -> Value {
        get {
            let w = instance[keyPath: storageKeyPath]
            return w.get(instance.defaults)
        }
        set {
            let w = instance[keyPath: storageKeyPath]
            if w.equals(instance.defaults, newValue) { return }   // same value → no publish/persist/onSet churn
            instance.objectWillChange.send()          // was: @Published's implicit will-change
            w.set(instance.defaults, newValue)         // persist under the single canonical key
            w.onSet?(instance)                         // sceneVersion bump / camera / MCP / watch
        }
    }

    // Convenience initializers per stored type so call sites read cleanly.
    init(wrappedValue: Value, _ key: String, onSet: ((AppModel) -> Void)? = nil)
        where Value == Bool {
        self.onSet = onSet
        self.get = { ($0.object(forKey: key) as? Bool) ?? wrappedValue }
        self.set = { $0.set($1, forKey: key) }
        self.equals = { (($0.object(forKey: key) as? Bool) ?? wrappedValue) == $1 }
    }
    init(wrappedValue: Value, _ key: String, onSet: ((AppModel) -> Void)? = nil)
        where Value == Float {
        self.onSet = onSet
        // Read-side sanitization: a corrupted/wrong-typed value must fall back to the CODED default,
        // not 0 (float(forKey:) returns 0 for a String — keyIntensity 0 = a near-black board with no
        // visible cause), and a persisted NaN/inf must never reach the render uniforms.
        self.get = {
            guard let n = $0.object(forKey: key) as? NSNumber else { return wrappedValue }
            let f = n.floatValue
            return f.isFinite ? f : wrappedValue
        }
        self.set = { $0.set($1, forKey: key) }
        self.equals = { d, nv in
            guard let n = d.object(forKey: key) as? NSNumber else { return wrappedValue == nv }
            let f = n.floatValue
            return (f.isFinite ? f : wrappedValue) == nv
        }
    }
    init(wrappedValue: Value, _ key: String, onSet: ((AppModel) -> Void)? = nil)
        where Value == Int {
        self.onSet = onSet
        // Same read-side sanitization as Float: an absent OR wrong-typed key falls back to the CODED
        // default rather than to `integer(forKey:)`'s 0 — for a file limit, 0 means "no cap", so a
        // corrupted value collapsing to 0 would silently turn a giant repo into a whole-repo load.
        self.get = { ($0.object(forKey: key) as? NSNumber).map(\.intValue) ?? wrappedValue }
        self.set = { $0.set($1, forKey: key) }
        self.equals = { d, nv in ((d.object(forKey: key) as? NSNumber).map(\.intValue) ?? wrappedValue) == nv }
    }
    /// RawRepresentable<String> enums (NoiseDisplay / PlateShape / BackgroundStyle / MaterialFinish / LightMode).
    init(wrappedValue: Value, _ key: String, onSet: ((AppModel) -> Void)? = nil)
        where Value: RawRepresentable, Value.RawValue == String {
        self.onSet = onSet
        self.get = { Value(rawValue: $0.string(forKey: key) ?? "") ?? wrappedValue }
        self.set = { $0.set($1.rawValue, forKey: key) }
        self.equals = { (Value(rawValue: $0.string(forKey: key) ?? "") ?? wrappedValue) == $1 }
    }
}
