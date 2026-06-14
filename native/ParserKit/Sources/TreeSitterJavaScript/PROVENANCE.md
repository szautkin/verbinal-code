# Vendored grammar — tree-sitter-javascript

Test-only differential oracle. NOT linked into the app (enforced by the pre-push `nm` scan).

- Upstream: https://github.com/tree-sitter/tree-sitter-javascript
- Version: v0.25.0
- Revision: 44c892e0be055ac465d5eeddae6d3e194424e7de
- Files: src/parser.c, src/scanner.c, src/tree_sitter/*.h, bindings/swift/.../javascript.h

Vendored for the same reason as the Python grammar: upstream's SwiftPM manifest gates scanner.c
behind a relative-path `FileManager.fileExists` that fails under Swift-6.3 SwiftPM, leaving the
external scanner unlinked. To update: re-copy from the matching upstream tag and bump above.
