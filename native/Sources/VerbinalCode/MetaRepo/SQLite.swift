// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation
import SQLite3

/// A small SQLite handle: open (WAL, so a reader never waits on the writer), run, prepare. Not thread-safe by itself —
/// `AnalysisStore` owns one per project and uses it from its own serial queue.
final class SQLiteDB {
    private(set) var handle: OpaquePointer?

    init?(path: String) {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK
        else { if let db { sqlite3_close(db) }; return nil }
        handle = db
        exec("PRAGMA journal_mode=WAL")
        exec("PRAGMA synchronous=NORMAL")   // a cache: losing the last transaction on a power cut costs a re-parse
        exec("PRAGMA temp_store=MEMORY")
    }
    deinit { if let handle { sqlite3_close(handle) } }

    @discardableResult func exec(_ sql: String) -> Bool {
        sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK
    }

    func prepare(_ sql: String) -> Statement? {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &s, nil) == SQLITE_OK, let s else { return nil }
        return Statement(s)
    }

    /// One compiled statement: bind, step, read columns, reset.
    final class Statement {
        let raw: OpaquePointer
        init(_ raw: OpaquePointer) { self.raw = raw }
        deinit { sqlite3_finalize(raw) }

        private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        func bind(_ i: Int32, _ v: Int64) { sqlite3_bind_int64(raw, i, v) }
        func bind(_ i: Int32, _ v: String) { sqlite3_bind_text(raw, i, v, -1, Self.transient) }
        func bind(_ i: Int32, _ v: Data?) {
            guard let v else { sqlite3_bind_null(raw, i); return }
            v.withUnsafeBytes { p in _ = sqlite3_bind_blob(raw, i, p.baseAddress, Int32(v.count), Self.transient) }
        }
        /// true while there is a row to read.
        func step() -> Bool { sqlite3_step(raw) == SQLITE_ROW }
        /// Run to completion (an insert, a delete).
        @discardableResult func run() -> Bool { let r = sqlite3_step(raw); return r == SQLITE_DONE || r == SQLITE_ROW }
        func reset() { sqlite3_reset(raw); sqlite3_clear_bindings(raw) }
        func int(_ c: Int32) -> Int64 { sqlite3_column_int64(raw, c) }
        func text(_ c: Int32) -> String { sqlite3_column_text(raw, c).map { String(cString: $0) } ?? "" }
        func blob(_ c: Int32) -> Data? {
            guard let p = sqlite3_column_blob(raw, c) else { return nil }
            return Data(bytes: p, count: Int(sqlite3_column_bytes(raw, c)))
        }
    }
}
