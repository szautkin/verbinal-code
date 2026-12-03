import Foundation

/// The committable file-MARK state — sprays + per-file style overrides (colour/shape) — the second
/// shard of the in-repo metadata (`marks.json` beside `overlay.json`). Same rules as the overlay:
/// deterministic bytes, repo-wins on load, dual-write, echo-guarded.
struct RepoMarks: Codable, Equatable {
    var sprays: [String: SprayTag] = [:]
    var fileStyles: [String: PrimitiveStyle] = [:]   // file/dir keys of legend.instanceOverrides (never functions)
    var version: Int = 1

    static let schemaVersion = 1
    static let empty = RepoMarks()
    var isEmpty: Bool { sprays.isEmpty && fileStyles.isEmpty }

    enum CodingKeys: String, CodingKey { case sprays, fileStyles, version }
    init() {}
    init(sprays: [String: SprayTag] = [:], fileStyles: [String: PrimitiveStyle] = [:], version: Int = 1) {
        self.sprays = sprays; self.fileStyles = fileStyles; self.version = version
    }
    // Tolerant decode (mirrors SceneOverlay): a marks file missing newer keys loads with defaults
    // instead of failing (which would silently drop the user's marks); version clamps to this build.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sprays = try c.decodeIfPresent([String: SprayTag].self, forKey: .sprays) ?? [:]
        fileStyles = try c.decodeIfPresent([String: PrimitiveStyle].self, forKey: .fileStyles) ?? [:]
        version = min(try c.decodeIfPresent(Int.self, forKey: .version) ?? 1, Self.schemaVersion)
    }
}

/// The **committable** half of persistence: the authored `SceneOverlay` (slabs, pins, groups, plate
/// layout, dir skips) stored INSIDE the repository at `.verbinal-code/overlay.json` — plus the file
/// MARKS at `marks.json` — so a team can commit and share the CodeWorld layout. The app-container
/// project shards remain the private cache / fallback; these files, when present, are the source of
/// truth on load (see `ProjectStore.loadOverlay` / `AppModel.loadAuthoredState`).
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
    static let marksFileName = "marks.json"
    /// Repo-relative paths — what `applyRepoChanges` matches change batches against.
    static let relPath = dirName + "/" + fileName
    static let marksRelPath = dirName + "/" + marksFileName

    private let q = DispatchQueue(label: "verbinal.repo-overlay.save", qos: .utility)
    private let lock = NSLock()
    private var lastSeen: [String: Data] = [:]   // "root|file" → bytes we last wrote or loaded

    static func url(root: String, file: String = fileName) -> URL {
        URL(fileURLWithPath: root, isDirectory: true)
            .appendingPathComponent(dirName, isDirectory: true)
            .appendingPathComponent(file)
    }

    /// Repo storage is ON exactly when the OVERLAY file exists (the one switch; marks ride along).
    func isEnabled(root: String) -> Bool {
        FileManager.default.fileExists(atPath: Self.url(root: root).path)
    }

    /// Deterministic bytes — the ONE encoder for every in-repo shard (tests assert byte-stability).
    static func encode<T: Encodable>(_ value: T) -> Data? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return try? enc.encode(value)
    }

    // MARK: generic shard plumbing (overlay + marks share it; the echo guard is per root+file)

    /// A hand-editable / repo-committed shard is untrusted input: cap it so a malicious or corrupt
    /// `.verbinal-code/*.json` can't OOM the app on load (decode-bomb / giant file).
    private static let maxShardBytes = 8_000_000

    private func loadShard<T: Decodable>(_ type: T.Type, root: String, file: String) -> T? {
        guard let data = try? Data(contentsOf: Self.url(root: root, file: file)),
              data.count <= Self.maxShardBytes,
              let v = try? JSONDecoder().decode(T.self, from: data) else { return nil }
        lock.lock(); lastSeen[root + "|" + file] = data; lock.unlock()
        return v
    }
    private func loadShardIfExternallyChanged<T: Decodable>(_ type: T.Type, root: String, file: String) -> T? {
        guard let data = try? Data(contentsOf: Self.url(root: root, file: file)), data.count <= Self.maxShardBytes else { return nil }
        lock.lock(); let same = (lastSeen[root + "|" + file] == data); lock.unlock()
        if same { return nil }
        guard let v = try? JSONDecoder().decode(T.self, from: data) else { return nil }
        lock.lock(); lastSeen[root + "|" + file] = data; lock.unlock()
        return v
    }
    /// SYNCHRONOUS writes hop onto the same serial queue the async saves use, so a queued debounced
    /// save can never land AFTER a newer sync write (the quit-flush would otherwise lose the very edit
    /// it exists to protect) and never resurrect a file `remove` just deleted.
    @discardableResult
    private func saveShard<T: Encodable>(_ value: T, root: String, file: String) -> Bool {
        q.sync { saveShardOnQueue(value, root: root, file: file) }
    }
    private func saveShardOnQueue<T: Encodable>(_ value: T, root: String, file: String) -> Bool {
        guard let data = Self.encode(value) else { return false }
        let url = Self.url(root: root, file: file)
        lock.lock(); let same = (lastSeen[root + "|" + file] == data); lock.unlock()
        if same, FileManager.default.fileExists(atPath: url.path) { return true }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch { return false }
        lock.lock(); lastSeen[root + "|" + file] = data; lock.unlock()
        return true
    }

    // MARK: overlay shard

    /// Load the repo's overlay (nil when absent/corrupt) and remember its bytes for the echo guard.
    func load(root: String) -> SceneOverlay? { loadShard(SceneOverlay.self, root: root, file: Self.fileName) }

    /// Re-read after a watcher event on `relPath`. nil = our own write echoing back (or unchanged /
    /// deleted / unreadable); a decoded overlay = a genuinely external edit to adopt.
    func loadIfExternallyChanged(root: String) -> SceneOverlay? {
        loadShardIfExternallyChanged(SceneOverlay.self, root: root, file: Self.fileName)
    }

    /// Peek ONLY the on-disk overlay's schema version (cheap) to decide whether writing over it would
    /// discard a newer build's fields.
    private struct VersionPeek: Decodable { var version: Int? }
    /// A shard on disk written by a NEWER schema than this build — writing over it would drop keys we
    /// can't decode, clobbering a teammate's committed fields.
    private func onDiskSchemaIsNewer(root: String, file: String, current: Int) -> Bool {
        guard let data = try? Data(contentsOf: Self.url(root: root, file: file)),
              data.count <= Self.maxShardBytes,
              let v = (try? JSONDecoder().decode(VersionPeek.self, from: data))?.version else { return false }
        return v > current
    }
    private func onDiskOverlaySchemaIsNewer(root: String) -> Bool {
        guard let data = try? Data(contentsOf: Self.url(root: root, file: Self.fileName)),
              data.count <= Self.maxShardBytes,
              let peek = try? JSONDecoder().decode(VersionPeek.self, from: data),
              let v = peek.version else { return false }
        return v > SceneOverlay.schemaVersion
    }

    /// Write `overlay` into the repo, synchronously (enable-toggle + quit-flush paths). Creates
    /// `.verbinal-code/`; atomic write; skips the disk write when the bytes wouldn't change — AND refuses
    /// to overwrite a file written by a NEWER schema (this build would drop keys it can't decode, clobbering
    /// a teammate's committed fields; the private app-container copy still keeps the user's local edits).
    /// Set by ProjectStore while a temporary view is up: the committable files are left as they are.
    var holdingWrites = false

    @discardableResult
    func save(_ o: SceneOverlay, root: String) -> Bool {
        if holdingWrites { return false }
        if onDiskOverlaySchemaIsNewer(root: root) { return false }
        return saveShard(o, root: root, file: Self.fileName)
    }

    /// The debounced-editor-save path: encode + write off the main actor, serialised so writes never
    /// interleave (same pattern as `ProjectStore.saveOverlayAsync`).
    func saveAsync(_ o: SceneOverlay, root: String) {
        if holdingWrites { return }
        q.async { [weak self] in
            guard let self, !self.onDiskOverlaySchemaIsNewer(root: root) else { return }
            _ = self.saveShardOnQueue(o, root: root, file: Self.fileName)
        }
    }

    // MARK: marks shard (sprays + per-file colour/shape) — same lifecycle, second file

    func loadMarks(root: String) -> RepoMarks? { loadShard(RepoMarks.self, root: root, file: Self.marksFileName) }
    func loadMarksIfExternallyChanged(root: String) -> RepoMarks? {
        loadShardIfExternallyChanged(RepoMarks.self, root: root, file: Self.marksFileName)
    }
    @discardableResult
    func saveMarks(_ m: RepoMarks, root: String) -> Bool {
        if holdingWrites { return false }
        if onDiskSchemaIsNewer(root: root, file: Self.marksFileName, current: RepoMarks.schemaVersion) { return false }
        return saveShard(m, root: root, file: Self.marksFileName)
    }
    func saveMarksAsync(_ m: RepoMarks, root: String) {
        if holdingWrites { return }
        q.async { [weak self] in
            guard let self, !self.onDiskSchemaIsNewer(root: root, file: Self.marksFileName, current: RepoMarks.schemaVersion) else { return }
            _ = self.saveShardOnQueue(m, root: root, file: Self.marksFileName)
        }
    }

    /// Turn repo storage OFF: delete our files (and the `.verbinal-code` folder if that left it empty).
    /// On the serial queue, so a still-queued debounced save can't recreate a file behind the toggle.
    func remove(root: String) {
        q.sync {
            for file in [Self.fileName, Self.marksFileName] {
                try? FileManager.default.removeItem(at: Self.url(root: root, file: file))
                lock.lock(); lastSeen[root + "|" + file] = nil; lock.unlock()
            }
            let dir = Self.url(root: root).deletingLastPathComponent()
            if let left = try? FileManager.default.contentsOfDirectory(atPath: dir.path), left.isEmpty {
                try? FileManager.default.removeItem(at: dir)
            }
        }
    }
}
