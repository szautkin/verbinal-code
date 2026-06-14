import Foundation

/// Source languages the parser/highlighter understands. `detect(path:)` maps by file extension —
/// the single place language is decided (the app's per-extension switches consolidate onto this).
public enum Language: String, Sendable, Hashable, CaseIterable {
    case swift
    case javascript
    case typescript
    case jsx
    case tsx
    case python
    case java
    case go
    case kotlin
    case c
    case json
    case markdown
    case plain

    /// JS/TS family (share a lexer grammar / scanner).
    public var isJSFamily: Bool {
        switch self {
        case .javascript, .typescript, .jsx, .tsx: return true
        default: return false
        }
    }

    public static func detect(path: String) -> Language {
        switch (path as NSString).pathExtension.lowercased() {
        case "swift":               return .swift
        case "js", "mjs", "cjs":    return .javascript
        case "jsx":                 return .jsx
        case "ts", "mts", "cts":    return .typescript
        case "tsx":                 return .tsx
        case "py", "pyi":           return .python
        case "java":                return .java
        case "go":                  return .go
        case "kt", "kts":           return .kotlin
        case "c", "h":              return .c
        case "json":                return .json
        case "md", "markdown":      return .markdown
        default:                    return .plain
        }
    }
}
