import XCTest
@testable import VerbinalCode

/// The Note / NoteBook model: Codable round-trip, tolerant decode (a note never lost to a schema bump),
/// per-target lookup, and persistence through the precious `notes` shard.
final class NoteTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1000)
    private let t1 = Date(timeIntervalSince1970: 2000)

    func testNoteBookCodableRoundTrip() throws {
        let book = NoteBook(notes: [
            Note(id: "note:1", target: "file:a.swift", body: "hi", author: "user", createdAt: t0, updatedAt: t0),
            Note(id: "note:2", target: "fn:a.swift#f#0", body: "todo", author: "agent", createdAt: t1, updatedAt: t1),
        ])
        let data = try JSONEncoder().encode(book)
        XCTAssertEqual(try JSONDecoder().decode(NoteBook.self, from: data), book)
    }

    func testNotesForTargetFiltersAndSortsOldestFirst() {
        let book = NoteBook(notes: [
            Note(id: "note:b", target: "file:a.swift", body: "second", createdAt: t1),
            Note(id: "note:a", target: "file:a.swift", body: "first", createdAt: t0),
            Note(id: "note:c", target: "file:other.swift", body: "elsewhere", createdAt: t0),
        ])
        XCTAssertEqual(book.notes(for: "file:a.swift").map(\.body), ["first", "second"],
                       "filtered to the target, oldest first")
        XCTAssertEqual(book.notes(for: "file:none").count, 0)
    }

    func testTolerantDecodeFillsDefaults() throws {
        // A note persisted before author/updatedAt existed (only id/target/body) still loads.
        let json = #"{"notes":[{"id":"note:x","target":"file:a.swift","body":"legacy"}]}"#
        let book = try JSONDecoder().decode(NoteBook.self, from: Data(json.utf8))
        let n = try XCTUnwrap(book.notes.first)
        XCTAssertEqual(n.author, "user")   // defaulted
        XCTAssertEqual(n.body, "legacy")
        XCTAssertEqual(book.version, 1)
        XCTAssertEqual(n.createdAt, Date(timeIntervalSince1970: 0), "missing createdAt defaults to the epoch")
        XCTAssertEqual(n.updatedAt, n.createdAt, "missing updatedAt defaults to createdAt")
    }

    func testNotesRoundTripThroughPreciousShard() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("VerbinalNotes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileMetaRepoStore(root: root)
        let p = store.createOrActivate(repoRoot: "/r/notes", name: "n", now: t0)
        let book = NoteBook(notes: [Note(id: "note:1", target: "file:a.swift", body: "persist me",
                                         createdAt: t0, updatedAt: t0)])
        store.save(book, .notes, project: p.id)
        XCTAssertEqual(store.load(NoteBook.self, .notes, project: p.id), book)
        // notes.json is authored → plain (not gzipped) and precious (a .bak appears on a 2nd write).
        let dir = root.appendingPathComponent(p.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("notes.json").path))
        store.save(NoteBook(notes: []), .notes, project: p.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("notes.json.bak").path),
                      "authored shard keeps a .bak")
    }
}
