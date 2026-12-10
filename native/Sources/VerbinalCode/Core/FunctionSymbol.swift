import Foundation

enum FunctionKind: String, Codable, Sendable, CaseIterable {
    case pure, impure, event, component, generator, factory, entry
    var label: String { rawValue }
}

// Codable/Equatable so symbols round-trip through Codable shards; the analysis store keeps them in `FileRecord`'s binary form.
struct FunctionSymbol: Codable, Equatable, Sendable, Identifiable {
    let name: String
    let filePath: String      // repo-relative
    let startLine: Int        // 1-based
    let endLine: Int
    let kind: FunctionKind
    let isAsync: Bool
    let isExported: Bool
    /// Index among same-named functions in this file (0-based, document order) — assigned by
    /// `FunctionExtractor`. It disambiguates overloads WITHOUT embedding `startLine`, so the `id` is stable
    /// across line shifts: inserting a blank line above a function no longer changes its id, which lets the
    /// incremental call-graph splice's fast path fire on the most common edit (and keeps every edge id /
    /// NodeID / selection consistent — they all derive from this `id`).
    var occurrence: Int = 0
    var id: String { "\(filePath)#\(name)#\(occurrence)" }
    var loc: Int { max(1, endLine - startLine + 1) }
}
