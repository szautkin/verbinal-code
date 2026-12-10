import Foundation

// Codable on these so the call/import/effect graph round-trips through the persisted MetaRepo snapshot
// (kept per file by MetaRepo/AnalysisStore as `FileRecord`). They are derived data, so plain synthesized Codable is the right choice.

/// A directed call relationship between two functions, keyed by their stable IDs.
struct CallEdge: Hashable, Codable, Sendable {
    let fromID: String
    let toID: String
}

/// A single import declaration found in a source file.
/// `isExternal` distinguishes third-party/standard modules from local/relative ones.
struct ImportSpec: Hashable, Codable, Sendable {
    let module: String
    let isExternal: Bool
}

/// The category of side-effecting boundary a function touches.
enum ExternalChannel: String, Codable, Sendable {
    case userEvent
    case network
    case storage
    case console
    case timer
}

/// A function's interaction with an external channel.
struct ExternalRef: Hashable, Codable, Sendable {
    let functionID: String
    let channel: ExternalChannel
    /// Reserved: true when the function reaches out (e.g. network write), false when it receives
    /// (e.g. a user-event handler). Not yet consumed — beams render the same in both directions;
    /// kept for a future directional look (arrowheads / hue).
    let outbound: Bool
}
