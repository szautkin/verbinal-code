import Foundation

/// A Swift function-like declaration with an ACCURATE span from SwiftSyntax. `header` is the
/// reconstructed signature (attributes + modifiers + name + signature) so a caller's existing
/// kind heuristics classify it exactly as before — only spans and coverage improve over a
/// line/brace heuristic.
public struct SwiftDecl: Sendable, Hashable {
    public enum Role: Sendable, Hashable { case function, initializer, computedProperty }
    public let name: String
    public let startLine: Int   // 1-based
    public let endLine: Int     // 1-based
    public let header: String
    public let role: Role

    public init(name: String, startLine: Int, endLine: Int, header: String, role: Role) {
        self.name = name
        self.startLine = startLine
        self.endLine = endLine
        self.header = header
        self.role = role
    }
}
