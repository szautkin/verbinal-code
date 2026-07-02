import Foundation

/// The **committable** half of persistence: the authored `SceneOverlay` (slabs, pins, groups, plate
/// layout, dir skips) stored INSIDE the repository at `.verbinal-code/overlay.json`, so a team can
/// commit and share the CodeWorld layout. The app-container project shard remains the private cache /
/// fallback; this file, when present, is the source of truth on load (see `ProjectStore.loadOverlay`).
///
/// On/off is the file's existence — no separate flag to drift out of sync: enabling writes the file,
/// disabling deletes it (the folder too, when it holds nothing else the user put there... we only ever
/// remove OUR file and then the folder if empty).
///
/// Encoding is byte-deterministic (`.sortedKeys` + the model types' sorted-set encoders) and
/// pretty-printed, so consecutive saves of the same state are byte-identical and a real edit produces a
/// minimal, reviewable git diff.
///
/// Echo guard: the app both WRITES this file and WATCHES the repo it lives in, so every save comes back
/// as an FSEvents change. `lastSeen` remembers the bytes we last wrote or loaded per root;
/// `loadIfExternallyChanged` returns nil for our own echo and decodes only a genuinely foreign write
/// (git pull / checkout / a teammate's editor).
///
/// `@unchecked Sendable`: all mutable state (`lastSeen`) is behind `lock`; writes are serialised on `q`.
final class RepoOverlayStore: @unchecked Sendable {
    static let dirName = ".verbinal-code"
    static let fileName = "overlay.json"
    /// The repo-relative path of the overlay file — what `applyRepoChanges` matches change batches against.
    static let relPath = dirName + "/" + fileName

    private let q = DispatchQueue(label: "verbinal.repo-overlay.save", qos: .utility)
    private let lock = NSLock()
    private var lastSeen: [String: Data] = [:]   // root → bytes we last wrote or loaded

    static func url(root: String) -> URL {
        URL(fileURLWithPath: root, isDirectory: true)
            .appendingPathComponent(dirName, isDirectory: true)
            .appendingPathComponent(fileName)
    }

    /// Repo storage is ON exactly when the file exists.
    func isEnabled(root: String) -> Bool {
        FileManager.default.fileExists(atPath: Self.url(root: root).path)
    }

    /// Deterministic bytes for `overlay` — the ONE encoder for this file (tests assert byte-stability).
    static func encode(_ o: SceneOverlay) -> Data? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return try? enc.encode(o)
    }

    /// Load the repo's overlay (nil when absent/corrupt) and remember its bytes for the echo guard.
    func load(root: String) -> SceneOverlay? {
        guard let data = try? Data(contentsOf: Self.url(root: root)),
              let o = try? JSONDecoder().decode(SceneOverlay.self, from: data) else { return nil }
        lock.lock(); lastSeen[root] = data; lock.unlock()
        return o
    }

    /// Re-read after a watcher event on `relPath`. nil = our own write echoing back (or unchanged /
    /// deleted / unreadable); a decoded overlay = a genuinely external edit to adopt.
    func loadIfExternallyChanged(root: String) -> SceneOverlay? {
        guard let data = try? Data(contentsOf: Self.url(root: root)) else { return nil }
        lock.lock(); let same = (lastSeen[root] == data); lock.unlock()
        if same { return nil }
        guard let o = try? JSONDecoder().decode(SceneOverlay.self, from: data) else { return nil }
        lock.lock(); lastSeen[root] = data; lock.unlock()
        return o
    }

    /// Write `overlay` into the repo, synchronously (enable-toggle + quit-flush paths). Creates
    /// `.verbinal-code/`; atomic write; skips the disk write when the bytes wouldn't change.
    @discardableResult
    func save(_ o: SceneOverlay, root: String) -> Bool {
        guard let data = Self.encode(o) else { return false }
        lock.lock(); let same = (lastSeen[root] == data); lock.unlock()
        if same, isEnabled(root: root) { return true }
        let url = Self.url(root: root)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch { return false }
        lock.lock(); lastSeen[root] = data; lock.unlock()
        return true
    }

    /// The debounced-editor-save path: encode + write off the main actor, serialised so writes never
    /// interleave (same pattern as `ProjectStore.saveOverlayAsync`).
    func saveAsync(_ o: SceneOverlay, root: String) {
        q.async { [weak self] in self?.save(o, root: root) }
    }

    /// Turn repo storage OFF: delete our file (and the `.verbinal-code` folder if that left it empty).
    func remove(root: String) {
        let url = Self.url(root: root)
        try? FileManager.default.removeItem(at: url)
        let dir = url.deletingLastPathComponent()
        if let left = try? FileManager.default.contentsOfDirectory(atPath: dir.path), left.isEmpty {
            try? FileManager.default.removeItem(at: dir)
        }
        lock.lock(); lastSeen[root] = nil; lock.unlock()
    }
}
