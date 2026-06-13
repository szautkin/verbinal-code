import Foundation

enum FunctionKind: String, Sendable {
    case pure, impure, event, component, generator, factory, entry
}

struct FunctionSymbol: Sendable, Identifiable {
    let name: String
    let filePath: String      // repo-relative
    let startLine: Int        // 1-based
    let endLine: Int
    let kind: FunctionKind
    let isAsync: Bool
    let isExported: Bool
    var id: String { "\(filePath)#\(name)#\(startLine)" }
    var loc: Int { max(1, endLine - startLine + 1) }
}
