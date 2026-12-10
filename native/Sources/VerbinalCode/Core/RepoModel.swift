import Foundation

// Pure data model (no Metal/SwiftUI). The board renders from this.
// Codable/Equatable so it round-trips through Codable shards (its stamp — mtime, inode — never does).
struct FileEntry: Codable, Equatable, Sendable {
    let path: String     // repo-relative, "/"-separated
    let loc: Int         // line count (0 for binary/over-cap)
    let bytes: Int
    /// Where the listing saw it — modification time (ns) and inode — the stamp the analysis store keys on (`FileStamp`).
    /// Not part of what a file IS: left out of equality and of every saved form. 0: not stamped (a hand-made list).
    var mtime: Int64 = 0
    var inode: Int64 = 0

    private enum CodingKeys: String, CodingKey { case path, loc, bytes }
    static func == (a: FileEntry, b: FileEntry) -> Bool { a.path == b.path && a.loc == b.loc && a.bytes == b.bytes }
}

struct RepoModel {
    let root: String     // absolute path to repo toplevel
    let files: [FileEntry]
}
