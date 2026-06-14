# 06 · Pure-Swift parsers + the editor (supersedes the "tree-sitter in the app" lines)

## The reversal

Docs 01/03 originally put **swift-tree-sitter + C grammars in the app** for syntax/structure.
That decision is **reversed**: the shipped app is **pure Swift**, and **tree-sitter lives only in
the test target** as a differential validation oracle. It is never linked into the product
(enforced by an `nm` scan in `.githooks/pre-push`). This was driven by reviving the editor vision
(deferred in doc 04) and the choice to own a pure-Swift parsing library.

## Architecture — `native/ParserKit/` (a local SwiftPM package the app depends on)

| Target | Ships? | Role |
|---|---|---|
| `SyntaxCore` | ✅ | `TokenKind`/`TokenSpan`/`Diagnostic`/`HighlightResult`, `Language`, `CSTNode`, `SwiftDecl`. No deps. |
| `SwiftSyntaxAdapter` | ✅ | Swift highlighting + diagnostics + accurate decl spans, via **swift-syntax** (pinned 603.x). |
| `ParserKit` (umbrella) | ✅ | `highlight(text:language:)`; dispatches per language. Also `swiftDecls` (board). |
| — `LexerHighlighter` | ✅ | Pure-Swift tokenizer for JS/TS/JSX/TSX/Python (no diagnostics). |
| — `JSONParser` | ✅ | Complete pure-Swift JSON parser → tokens **+ structural diagnostics**. |
| `Oracle` | 🚫 test-only | swift-tree-sitter + grammar C; the differential oracle. |
| `Bench` | 🚫 dev-only | `swift run Bench <dir>` / `--dump <file>` over real repos. |

The app links only the ✅ products. `swift-tree-sitter` is *resolved* (cloned) by the app but never
compiled or linked — verified: `nm` on the executable shows zero tree-sitter symbols.

## What's built (this is the editor's engine today)

- **Editor**: editable `NSTextView` (`CodeEditorView`) — save/undo/dirty/external-guard, line-number
  gutter, find, current-line highlight; debounced off-main highlighting composed under the function
  spotlight; error squiggles + gutter dots + tooltips from diagnostics.
- **Swift**: full SwiftSyntax tokens (keywords/types/functions/members/attributes/strings/comments)
  + live parse diagnostics. The board's function spans also run through SwiftSyntax (fixes the
  brace-desync bug; M5 of doc 05 — done for Swift).
- **JS/TS/Python**: lexer highlighting — decorators, member access, SCREAMING_CASE constants,
  Python string prefixes, JS/TS regex literals. **JS/TS also get delimiter-balance diagnostics**
  (unbalanced `()[]{}`) — a safe subset of error detection, validated false-positive-free on ~1,000
  real files (brackets in strings/comments/regex/templates don't count). Python is excluded (its
  PEP 701/750 f-strings defeat the flat string scan). Full diagnostics await the per-language parsers.
- **JSON**: complete parser → highlighting **+ diagnostics**, validated as a strict superset of
  tree-sitter (`ConformanceTests`). This proves the parser→CST→diagnostics→editor pipeline + the
  oracle end-to-end on the simplest language.
- Validated on **~6,000 files across 12 open repos** (swift-nio, TCA, zod, type-fest, django, black,
  …): zero out-of-bounds, zero invalid spans; an adversarial audit found+fixed 11 mis-classifications.

## What remains (the long road)

Per-language **pure-Swift parsers** for JS/TS/Python that emit a CST with error nodes — to get
diagnostics (squiggles) + structural highlighting (JSX, template/f-string interpolation) for those
languages, matching Swift's. They are **validated by the now-working conformance harness** against
tree-sitter (build the parser, diff against the oracle on a corpus, fix disagreements). This is the
genuinely large piece — either hand-written recursive-descent per language, or the table-driven
engine consuming tree-sitter's generated tables. The architecture, seam, oracle, and invariant are
all in place; adding a language is now a self-contained, test-driven exercise (JSON is the template).
