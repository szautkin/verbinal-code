// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// What identifies a file's content without reading it: its size, modification time (ns) and inode, from the `lstat`
/// the listing already does. A zero mtime means "not stamped" (a hand-made file list): never a hit, never kept.
struct FileStamp: Equatable, Sendable {
    var size: Int64
    var mtime: Int64
    var inode: Int64
    init(size: Int64, mtime: Int64, inode: Int64) { self.size = size; self.mtime = mtime; self.inode = inode }
    init(_ f: FileEntry) { self.init(size: Int64(f.bytes), mtime: f.mtime, inode: f.inode) }
    var isStamped: Bool { mtime != 0 }
}

/// Per project, per file: the stamp it was last seen at, its line count, and the record its analysis made — kept in
/// SQLite in the project's folder (optimization plan B1). An open, an island read and a save all ask it first and parse
/// only what changed. A cache, never the source of truth: a row that doesn't match (stamp, analysis version) is
/// re-derived, a damaged one too.
///
/// Thread-safe. The stamp index lives in memory (a lock); the database is used from one serial queue — reads wait for
/// it, writes don't.
final class AnalysisStore: @unchecked Sendable {
    struct Entry: Equatable, Sendable {
        var stamp: FileStamp
        var version: Int64    // what derived the record (`AnalysisVersion.of`), 0: none kept
        var loc: Int          // -1: not counted exactly
        var hasRecord: Bool { version != 0 }
    }
    static let schema = 1

    private let db: SQLiteDB
    private let queue = DispatchQueue(label: "verbinal.analysis-store", qos: .utility)
    private let lock = NSLock()
    private var index: [String: Entry] = [:]

    init?(url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // The retired whole-repo snapshot (gzipped JSON, all-or-nothing): this replaces it — its file goes.
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent().appendingPathComponent("analysis.json.gz"))
        guard let db = SQLiteDB(path: url.path) else { return nil }
        self.db = db
        db.exec("CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v INTEGER) WITHOUT ROWID")
        var schema: Int64 = 0
        if let s = db.prepare("SELECT v FROM meta WHERE k = 'schema'"), s.step() { schema = s.int(0) }
        if schema != Self.schema {   // another layout: start over (it is a cache)
            db.exec("DROP TABLE IF EXISTS files")
            db.exec("INSERT OR REPLACE INTO meta(k, v) VALUES('schema', \(Self.schema))")
        }
        db.exec("""
            CREATE TABLE IF NOT EXISTS files(path TEXT PRIMARY KEY, size INTEGER NOT NULL, mtime INTEGER NOT NULL,
              inode INTEGER NOT NULL, version INTEGER NOT NULL, loc INTEGER NOT NULL, record BLOB) WITHOUT ROWID
            """)
        if let s = db.prepare("SELECT path, size, mtime, inode, version, loc FROM files") {
            while s.step() {
                index[s.text(0)] = Entry(stamp: FileStamp(size: s.int(1), mtime: s.int(2), inode: s.int(3)),
                                         version: s.int(4), loc: Int(s.int(5)))
            }
        }
    }

    /// How many files it knows.
    var count: Int { lock.lock(); defer { lock.unlock() }; return index.count }

    func entry(_ path: String) -> Entry? { lock.lock(); defer { lock.unlock() }; return index[path] }

    /// The line count kept for `path` at `stamp`, if it was counted exactly then.
    func loc(_ path: String, at stamp: FileStamp) -> Int? {
        guard stamp.isStamped, let e = entry(path), e.stamp == stamp, e.loc >= 0 else { return nil }
        return e.loc
    }

    /// Whether `path`'s record is current: same stamp, same analysis version.
    func isCurrent(_ path: String, at stamp: FileStamp) -> Bool {
        guard stamp.isStamped, let e = entry(path) else { return false }
        return e.stamp == stamp && e.version == AnalysisVersion.of(path)
    }

    /// The kept records of `paths`, encoded (absent: none kept).
    func records(_ paths: [String]) -> [String: Data] {
        guard !paths.isEmpty else { return [:] }
        return queue.sync {
            var out: [String: Data] = [:]
            out.reserveCapacity(paths.count)
            let chunk = 900   // under SQLite's oldest bound-parameter limit (999)
            var start = 0
            while start < paths.count {
                let part = paths[start..<min(paths.count, start + chunk)]
                let marks = Array(repeating: "?", count: part.count).joined(separator: ",")
                if let s = db.prepare("SELECT path, record FROM files WHERE path IN (\(marks))") {
                    for (i, p) in part.enumerated() { s.bind(Int32(i + 1), p) }
                    while s.step() { if let d = s.blob(1) { out[s.text(0)] = d } }
                }
                start += chunk
            }
            return out
        }
    }

    struct Row: Sendable {
        let path: String
        let stamp: FileStamp
        let version: Int64
        let loc: Int
        let record: Data?
    }

    /// Keep these rows — the index at once, the database in one transaction on the store's queue.
    func put(_ rows: [Row]) {
        let rows = rows.filter { $0.stamp.isStamped }
        guard !rows.isEmpty else { return }
        lock.lock()
        for r in rows { index[r.path] = Entry(stamp: r.stamp, version: r.version, loc: r.loc) }
        lock.unlock()
        queue.async { [db] in
            db.exec("BEGIN")
            if let s = db.prepare("""
                INSERT INTO files(path, size, mtime, inode, version, loc, record) VALUES(?,?,?,?,?,?,?)
                ON CONFLICT(path) DO UPDATE SET size=excluded.size, mtime=excluded.mtime, inode=excluded.inode,
                  version=excluded.version, loc=excluded.loc, record=excluded.record
                """) {
                for r in rows {
                    s.bind(1, r.path); s.bind(2, r.stamp.size); s.bind(3, r.stamp.mtime); s.bind(4, r.stamp.inode)
                    s.bind(5, r.version); s.bind(6, Int64(r.loc)); s.bind(7, r.record)
                    s.run(); s.reset()
                }
            }
            db.exec("COMMIT")
        }
    }

    /// Forget every file the listing no longer has.
    func forget(keeping present: Set<String>) {
        lock.lock(); let gone = index.keys.filter { !present.contains($0) }; lock.unlock()
        remove(gone)
    }

    /// Keep the exact line counts of files no extractor reads (docs, data): the next listing counts none of them again.
    func keepLineCounts(_ files: [FileEntry]) {
        let rows = files.compactMap { f -> Row? in
            guard !(FunctionExtractor.handles(path: f.path) || ImportExtractor.handles(path: f.path)) else { return nil }
            let stamp = FileStamp(f)
            if let e = entry(f.path), e.stamp == stamp, e.loc == f.loc { return nil }
            return Row(path: f.path, stamp: stamp, version: 0, loc: f.loc, record: nil)
        }
        put(rows)
    }

    /// Forget files that are gone.
    func remove(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        lock.lock(); for p in paths { index[p] = nil }; lock.unlock()
        queue.async { [db] in
            db.exec("BEGIN")
            if let s = db.prepare("DELETE FROM files WHERE path = ?") {
                for p in paths { s.bind(1, p); s.run(); s.reset() }
            }
            db.exec("COMMIT")
        }
    }

    /// Everything kept so far is on disk (tests, and before a project closes).
    func flush() { queue.sync {} }
}

/// The records of a set of files: kept ones from the store, the rest derived from source (in parallel) and kept.
enum FileRecords {
    struct Result: Sendable {
        var records: [(path: String, record: FileRecord)] = []   // in `files` order
        var read = 0       // files whose source had to be read
        var kept = 0       // files answered by the store
    }

    /// The analyzer's way: sliced (`minPerSlice`) so `progress(done, of, kept)` advances over the files read, and nil
    /// when the task is cancelled (a newer load superseded it).
    /// - reuse: false re-derives every file (Reanalyze) — and still keeps what it made.
    /// - exactLOC: the files' line counts were counted (not estimated from size), so they are worth keeping.
    static func make(_ files: [FileEntry], root: String, store: AnalysisStore?, reuse: Bool = true, exactLOC: Bool = false,
                     minPerSlice: Int = 25,
                     progress: (@Sendable (_ done: Int, _ of: Int, _ kept: Int) async -> Void)? = nil) async -> Result? {
        let wanted = files.filter { FunctionExtractor.handles(path: $0.path) || ImportExtractor.handles(path: $0.path) }
        var (byPath, toRead) = kept(wanted, store: reuse ? store : nil)
        let keptCount = byPath.count
        let slices = max(1, min(Analyzer.progressSlices, toRead.count / max(1, minPerSlice)))
        let size = max(1, (toRead.count + slices - 1) / slices)
        var start = 0, rows: [AnalysisStore.Row] = []
        while start < toRead.count {
            if Task.isCancelled { return nil }
            let end = min(toRead.count, start + size)
            let slice = Array(toRead[start..<end])
            for (f, r) in read(slice, root: root) {
                byPath[f.path] = r
                rows.append(.init(path: f.path, stamp: FileStamp(f), version: AnalysisVersion.of(f.path),
                                  loc: exactLOC ? f.loc : -1, record: r.encoded()))
            }
            start = end
            await progress?(start, toRead.count, keptCount)
        }
        if Task.isCancelled { return nil }
        store?.put(rows)
        var out = Result(read: toRead.count, kept: keptCount)
        out.records = wanted.compactMap { f in byPath[f.path].map { (f.path, $0) } }
        return out
    }

    /// The on-demand way (an island, a district, a watcher batch): all at once, in parallel, kept.
    static func makeNow(_ files: [FileEntry], root: String, store: AnalysisStore?) -> Result {
        let wanted = files.filter { FunctionExtractor.handles(path: $0.path) || ImportExtractor.handles(path: $0.path) }
        var (byPath, toRead) = kept(wanted, store: store)
        let keptCount = byPath.count
        var rows: [AnalysisStore.Row] = []
        for (f, r) in read(toRead, root: root) {
            byPath[f.path] = r
            rows.append(.init(path: f.path, stamp: FileStamp(f), version: AnalysisVersion.of(f.path),
                              loc: store?.loc(f.path, at: FileStamp(f)) ?? -1, record: r.encoded()))
        }
        store?.put(rows)
        var out = Result(read: toRead.count, kept: keptCount)
        out.records = wanted.compactMap { f in byPath[f.path].map { (f.path, $0) } }
        return out
    }

    /// The files the store answers (decoded in parallel), and the ones to read. A record that won't decode is read.
    private static func kept(_ wanted: [FileEntry], store: AnalysisStore?) -> (byPath: [String: FileRecord], toRead: [FileEntry]) {
        guard let store else { return ([:], wanted) }
        var keptFiles: [FileEntry] = [], toRead: [FileEntry] = []
        for f in wanted { if store.isCurrent(f.path, at: FileStamp(f)) { keptFiles.append(f) } else { toRead.append(f) } }
        let blobs = store.records(keptFiles.map(\.path))
        let decoded: [FileRecord?] = ParallelMerge.map(keptFiles) { f in blobs[f.path].flatMap { FileRecord.decode($0, path: f.path) } }
        var byPath: [String: FileRecord] = [:]
        byPath.reserveCapacity(wanted.count)
        for (k, f) in keptFiles.enumerated() {
            if let r = decoded[k] { byPath[f.path] = r } else { toRead.append(f) }
        }
        return (byPath, toRead)
    }

    /// Read and derive, every core. A file that can't be read as source (too big, not UTF-8) keeps an EMPTY record at its
    /// stamp — what a fresh analysis makes of it too — so it isn't tried again on every open (30–46 of them on Chromium).
    private static func read(_ files: [FileEntry], root: String) -> [(FileEntry, FileRecord)] {
        let made: [FileRecord] = ParallelMerge.map(files) { f in
            SourceRead.content(fullPath: root + "/" + f.path, bytes: f.bytes).map { FileRecord.analyze(path: f.path, content: $0) }
                ?? FileRecord()
        }
        return Array(zip(files, made))
    }
}
