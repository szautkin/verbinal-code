import Foundation

/// A language-agnostic concrete-syntax-tree node — the unified view the differential test harness
/// compares and the future pure-Swift `ParserEngine` produces. Minimal contract for now; the flat
/// value-type storage and the S-expression serializer arrive with the engine (Phase 3). The
/// SwiftSyntax backend (Phase 1) produces tokens/diagnostics directly and does not need this yet.
public protocol CSTNode {
    var typeName: String { get }          // tree-sitter node name / SwiftSyntax kind
    var fieldName: String? { get }        // field/role under the parent, if any
    var byteRange: Range<UInt32> { get }  // canonical UTF-8 byte offsets
    var isNamed: Bool { get }
    var isError: Bool { get }
    var isMissing: Bool { get }
    var isExtra: Bool { get }             // comments / trivia
    var namedChildren: [CSTNode] { get }
}
