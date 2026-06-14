# Vendored grammar — tree-sitter-python

Test-only differential oracle. NOT linked into the app (enforced by the pre-push `nm` scan).

- Upstream: https://github.com/tree-sitter/tree-sitter-python
- Version: 0.25.0
- Revision: 293fdc02038ee2bf0e2e206711b69c90ac0d413f
- Files: src/parser.c, src/scanner.c, src/tree_sitter/{parser,array,alloc}.h, bindings/swift/.../python.h

Vendored because upstream's SwiftPM manifest gates scanner.c behind a relative-path
`FileManager.fileExists(atPath: "src/scanner.c")` that fails under Swift 6.3 SwiftPM, leaving the
external scanner's symbols undefined at link time. Vendoring compiles both sources unconditionally.

To update: re-copy these files from the matching upstream tag and bump the version/revision above.
