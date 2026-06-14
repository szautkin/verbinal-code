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
    case cpp
    case rust
    case csharp
    case json
    case toml
    case ini
    case dockerfile
    case yaml
    case shell
    case css
    case html
    case php
    case ruby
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
        // Filename-based (no extension) first.
        switch (path as NSString).lastPathComponent.lowercased() {
        case "dockerfile", "containerfile":     return .dockerfile
        case ".editorconfig", ".gitconfig":     return .ini
        case ".bashrc", ".zshrc", ".bash_profile", ".profile":  return .shell
        default: break
        }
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
        case "c":                   return .c
        // `.h` is ambiguous C/C++; default to C++ (a superset — handles raw strings that C-mode
        // would mis-scan in the many projects that put C++ in .h headers, e.g. protobuf).
        case "cpp", "cc", "cxx", "c++", "hpp", "hh", "hxx", "h", "ipp", "tpp", "inl", "cppm", "ixx":
            return .cpp
        case "rs":                  return .rust
        case "cs", "csx":           return .csharp
        case "json":                return .json
        case "toml":                return .toml
        case "ini", "cfg", "properties", "editorconfig", "gitconfig":  return .ini
        case "dockerfile":          return .dockerfile
        case "yaml", "yml":         return .yaml
        case "sh", "bash", "zsh", "ksh":  return .shell
        case "css", "scss", "less":       return .css
        case "html", "htm", "xhtml", "xml", "svg", "vue", "xaml":  return .html
        case "php", "phtml":        return .php
        case "rb", "rake", "gemspec", "ru":  return .ruby
        case "md", "markdown":      return .markdown
        default:                    return .plain
        }
    }
}
