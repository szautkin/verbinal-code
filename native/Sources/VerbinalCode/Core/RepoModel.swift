import Foundation

// Pure data model (no Metal/SwiftUI). The board renders from this.
// Codable/Equatable so it round-trips through the persisted MetaRepo snapshot (see MetaRepo/RepoSnapshot).
struct FileEntry: Codable, Equatable, Sendable {
    let path: String     // repo-relative, "/"-separated
    let loc: Int         // line count (0 for binary/over-cap)
    let bytes: Int
}

struct RepoModel {
    let root: String     // absolute path to repo toplevel
    let files: [FileEntry]
}
