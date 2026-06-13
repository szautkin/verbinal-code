import Foundation

/// A directed call relationship between two functions, keyed by their stable IDs.
struct CallEdge: Hashable, Sendable {
    let fromID: String
    let toID: String
}

/// A single import declaration found in a source file.
/// `isExternal` distinguishes third-party/standard modules from local/relative ones.
struct ImportSpec: Hashable, Sendable {
    let module: String
    let isExternal: Bool
}

/// The category of side-effecting boundary a function touches.
enum ExternalChannel: String, Sendable {
    case userEvent
    case network
    case storage
    case console
    case timer
}

/// A function's interaction with an external channel.
/// `outbound` is true when the function reaches out (e.g. network write),
/// false when it receives (e.g. a user event handler).
struct ExternalRef: Hashable, Sendable {
    let functionID: String
    let channel: ExternalChannel
    let outbound: Bool
}
