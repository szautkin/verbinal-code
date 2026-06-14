# Vendored grammar — tree-sitter-java

Test-only differential oracle. NOT linked into the app (enforced by the pre-push `nm` scan).

- Upstream: https://github.com/tree-sitter/tree-sitter-java
- Version: v0.23.5
- Revision: 94703d5a6bed02b98e438d7cad1136c01a60ba2c
- Files: src/parser.c, src/tree_sitter/*.h, bindings/swift/.../java.h (no external scanner)

Vendored for consistency with the other grammars (version-pinned, no SPM manifest surprises).
To update: re-copy from the matching upstream tag and bump above.
