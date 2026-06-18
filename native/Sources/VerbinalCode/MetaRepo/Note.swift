import Foundation

/// A persistent note-comment attached to a code node (a canonical NodeID — `file:` / `fn:` / `dir:` /
/// `pkg:` / `ch:`). Authored data: notes live in the project's `notes.json` shard, are irreplaceable, and
/// so decode tolerantly and are written preciously (atomic + `.bak`) like the other authored shards.
struct Note: Codable, Equatable, Identifiable, Sendable {
    let id: String            // "note:<uuid>"
    var target: String        // canonical NodeID this note annotates
    var body: String
    var author: String        // "user" | "agent" | a name
    var createdAt: Date
    var updatedAt: Date

    init(id: String = "note:\(UUID().uuidString)", target: String, body: String,
         author: String = "user", createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id; self.target = target; self.body = body
        self.author = author; self.createdAt = createdAt; self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey { case id, target, body, author, createdAt, updatedAt }
    // Tolerant decode so a future field never drops a persisted note (only id/target are required).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        target = try c.decode(String.self, forKey: .target)
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        author = try c.decodeIfPresent(String.self, forKey: .author) ?? "user"
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }
}

/// All notes in a project, with cheap lookup by target. Versioned + tolerant-decoding so the shard can
/// grow without invalidating older files.
struct NoteBook: Codable, Equatable, Sendable {
    var notes: [Note] = []
    var version: Int = 1

    static let `default` = NoteBook()

    init() {}
    init(notes: [Note]) { self.notes = notes }

    enum CodingKeys: String, CodingKey { case notes, version }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        notes = try c.decodeIfPresent([Note].self, forKey: .notes) ?? []
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
    }

    /// Notes on one node, oldest first.
    func notes(for target: String) -> [Note] {
        notes.filter { $0.target == target }.sorted { $0.createdAt < $1.createdAt }
    }
}
