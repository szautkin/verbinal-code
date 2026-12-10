import Foundation

/// On-disk schema version for the per-project MetaRepo. Bumped when a shard's shape changes in a way a
/// reader must branch on; individual shards still decode tolerantly so a version skew never drops data.
enum MetaSchema { static let current = 1 }

// MARK: - Compression

/// Framed zlib for the heavy *derived* shards (the analysis snapshot). A 1-byte marker makes the bytes
/// self-describing — a shard written raw (if compression ever failed) still round-trips — so the reader
/// never has to guess whether the payload is compressed.
enum MetaCompression {
    static func compress(_ data: Data) -> Data {
        if let c = try? (data as NSData).compressed(using: .zlib) as Data {
            var out = Data([0x01]); out.append(c); return out
        }
        var out = Data([0x00]); out.append(data); return out
    }
    static func decompress(_ data: Data) -> Data? {
        guard let marker = data.first else { return nil }
        let body = Data(data.dropFirst())
        switch marker {
        case 0x01: return (try? (body as NSData).decompressed(using: .zlib) as Data)
        case 0x00: return body
        default:   return nil
        }
    }
}

// MARK: - Shards

/// The persisted pieces of a project's MetaRepo. The split is load-bearing: **derived** shards are a cache
/// (re-computable from source — losing one just forces a re-analysis), while **authored** shards hold the
/// user's / agent's irreplaceable work and are written *preciously* (a `.bak` is kept before each
/// overwrite, and a corrupt read falls back to it).
enum Shard: CaseIterable {
    case snapshot   // derived: the analyzed representation (files + functions + edges)
    case overlay    // authored: groups
    case legend     // authored: shape / color / material mapping
    case sprays     // authored: graffiti tags
    case notes      // authored: note-comments attached to code nodes
    case madeBy     // authored-by-whom: what an assistant made (session, agent, when, why) — agent transparency L2

    var filename: String {
        switch self {
        case .snapshot: return "analysis.json.gz"
        case .overlay:  return "overlay.json"
        case .legend:   return "legend.json"
        case .sprays:   return "sprays.json"
        case .notes:    return "notes.json"
        case .madeBy:   return "made-by.json"
        }
    }
    /// Only the bulky snapshot is gzipped; the small authored shards stay human-readable / diffable.
    var compressed: Bool { self == .snapshot }
    /// Authored shards are irreplaceable → keep a `.bak` and recover from it. The snapshot is a cache.
    var precious: Bool { self != .snapshot }
}

// MARK: - Project handle

/// Lightweight, self-describing handle for one project (one opened repository). Stored both in the shared
/// `index.json` (root → project lookup) and as `project.json` inside the project dir, so a project folder is
/// self-contained. `id` names the on-disk folder; `repoRoot` is the absolute git toplevel.
struct ProjectMeta: Codable, Equatable, Identifiable, Sendable {
    let id: String            // UUID — the on-disk folder name
    var name: String          // display name (defaults to the repo folder name)
    var repoRoot: String      // absolute git toplevel
    var createdAt: Date
    var lastOpenedAt: Date
    var schema: Int

    init(id: String, name: String, repoRoot: String, createdAt: Date, lastOpenedAt: Date,
         schema: Int = MetaSchema.current) {
        self.id = id; self.name = name; self.repoRoot = repoRoot
        self.createdAt = createdAt; self.lastOpenedAt = lastOpenedAt; self.schema = schema
    }

    enum CodingKeys: String, CodingKey { case id, name, repoRoot, createdAt, lastOpenedAt, schema }
    // Tolerant decode: an index entry is precious (it's the list of the user's projects), so a newer build's
    // extra keys or an older build's missing `schema` must never drop a project off the list.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        repoRoot = try c.decode(String.self, forKey: .repoRoot)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? (repoRoot as NSString).lastPathComponent
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        lastOpenedAt = try c.decodeIfPresent(Date.self, forKey: .lastOpenedAt) ?? createdAt
        schema = try c.decodeIfPresent(Int.self, forKey: .schema) ?? 1
    }
}

// MARK: - Store

/// Abstracts where/how a project's MetaRepo persists, so the JSON-file backing here can later be swapped
/// (e.g. SQLite for very large repos) without touching the app. Every method is best-effort + tolerant: a
/// missing/corrupt shard returns nil rather than throwing, because the app must never fail to open a repo
/// over a bad cache file (derived data is rebuilt; authored data falls back to its `.bak`).
protocol MetaRepoStore: Sendable {
    func listProjects() -> [ProjectMeta]
    func project(forRepoRoot root: String) -> ProjectMeta?
    func createOrActivate(repoRoot: String, name: String, now: Date) -> ProjectMeta
    func deleteProject(id: String)
    func loadData(_ shard: Shard, project id: String) -> Data?
    func loadBackupData(_ shard: Shard, project id: String) -> Data?
    func saveData(_ data: Data, _ shard: Shard, project id: String)
}

extension MetaRepoStore {
    /// Where a project's analysis store lives (`AnalysisStore`): nil — none (a store with no folder on disk).
    func analysisStoreURL(project id: String) -> URL? { nil }

    /// Decode a shard, transparently decompressing and — for a *precious* shard whose primary file is
    /// missing/corrupt — recovering from its `.bak`.
    func load<T: Decodable>(_ type: T.Type, _ shard: Shard, project id: String) -> T? {
        func decode(_ data: Data?) -> T? {
            guard var d = data else { return nil }
            if shard.compressed { guard let u = MetaCompression.decompress(d) else { return nil }; d = u }
            return try? JSONDecoder().decode(T.self, from: d)
        }
        if let v = decode(loadData(shard, project: id)) { return v }
        if shard.precious, let v = decode(loadBackupData(shard, project: id)) { return v }
        return nil
    }
    func save<T: Encodable>(_ value: T, _ shard: Shard, project id: String) {
        guard var data = try? JSONEncoder().encode(value) else { return }
        if shard.compressed { data = MetaCompression.compress(data) }
        saveData(data, shard, project: id)
    }
}

/// JSON-file backing for `MetaRepoStore`, rooted at a `Projects/` directory. A value type holding only a
/// `URL`, so it is `Sendable` and the heavy snapshot read/write can run straight off the main actor.
struct FileMetaRepoStore: MetaRepoStore {
    let root: URL   // …/Projects

    private var indexURL: URL { root.appendingPathComponent("index.json") }
    private func projectDir(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
    /// The project's analysis store: beside its other shards (a cache — deleting it costs one re-parse).
    func analysisStoreURL(project id: String) -> URL? { projectDir(id).appendingPathComponent("analysis.sqlite") }
    private func shardURL(_ shard: Shard, _ id: String) -> URL {
        projectDir(id).appendingPathComponent(shard.filename)
    }

    // MARK: index / project lifecycle

    func listProjects() -> [ProjectMeta] {
        guard let data = try? Data(contentsOf: indexURL),
              let list = try? JSONDecoder().decode([ProjectMeta].self, from: data) else { return [] }
        return list
    }

    func project(forRepoRoot r: String) -> ProjectMeta? {
        listProjects().first { $0.repoRoot == r }
    }

    func createOrActivate(repoRoot: String, name: String, now: Date) -> ProjectMeta {
        var list = listProjects()
        if let i = list.firstIndex(where: { $0.repoRoot == repoRoot }) {
            list[i].lastOpenedAt = now
            writeIndex(list)
            writeProjectJSON(list[i])
            return list[i]
        }
        let meta = ProjectMeta(id: UUID().uuidString, name: name, repoRoot: repoRoot,
                               createdAt: now, lastOpenedAt: now)
        try? FileManager.default.createDirectory(at: projectDir(meta.id), withIntermediateDirectories: true)
        writeProjectJSON(meta)
        list.append(meta); writeIndex(list)
        return meta
    }

    func deleteProject(id: String) {
        var list = listProjects(); list.removeAll { $0.id == id }; writeIndex(list)
        try? FileManager.default.removeItem(at: projectDir(id))
    }

    private func writeIndex(_ list: [ProjectMeta]) {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }
    private func writeProjectJSON(_ meta: ProjectMeta) {
        guard let data = try? JSONEncoder().encode(meta) else { return }
        try? data.write(to: projectDir(meta.id).appendingPathComponent("project.json"), options: .atomic)
    }

    // MARK: raw shard bytes

    func loadData(_ shard: Shard, project id: String) -> Data? {
        try? Data(contentsOf: shardURL(shard, id))
    }
    func loadBackupData(_ shard: Shard, project id: String) -> Data? {
        try? Data(contentsOf: shardURL(shard, id).appendingPathExtension("bak"))
    }
    func saveData(_ data: Data, _ shard: Shard, project id: String) {
        let dir = projectDir(id)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = shardURL(shard, id)
        if shard.precious, FileManager.default.fileExists(atPath: url.path) {
            // Keep the last good authored shard as a `.bak` before overwriting (recovery on a bad write).
            let bak = url.appendingPathExtension("bak")
            try? FileManager.default.removeItem(at: bak)
            try? FileManager.default.copyItem(at: url, to: bak)
        }
        try? data.write(to: url, options: .atomic)   // temp-write + rename — never a torn file
    }
}
