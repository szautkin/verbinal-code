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
| — `LexerHighlighter` | ✅ | Pure-Swift tokenizer for JS/TS/JSX/TSX (highlighting-only) + Java + Go (+ diagnostics). |
| — `PythonHighlighter` | ✅ | Pure-Swift Python tokenizer (PEP-701/750 brace-aware f/t-strings) **+ structural diagnostics**. |
| — `JSONParser` | ✅ | Complete pure-Swift JSON parser → tokens **+ structural diagnostics**. |
| — `KotlinHighlighter` | ✅ | Dedicated Kotlin highlighter (`${}` interpolation, nested comments, raw `"""`, backtick ids) **+ diagnostics**. |
| — `CHighlighter` | ✅ | Dedicated C / C++ highlighter (digit separators, bounded chars, preprocessor, C++ raw strings) **+ unterminated diagnostics**. |
| — `RustHighlighter` | ✅ | Dedicated Rust highlighter (lifetimes, raw strings + raw idents, nested comments) **+ full diagnostics**. |
| — `CSharpHighlighter` | ✅ | Dedicated C# highlighter (verbatim/interpolated/raw strings, `#` directives) **+ unterminated diagnostics**. |
| — `MarkdownHighlighter` | ✅ | Pure-Swift Markdown highlighter (blocks + inline spans; no diagnostics). |
| — config/markup | ✅ | Highlighting-only: TOML, INI, Dockerfile, YAML, Shell, CSS, HTML/XML (no diagnostics). |
| — `PhpHighlighter` / `RubyHighlighter` | ✅ | Highlighting-only (heredocs/percent-literals → no diagnostics). |
| `Oracle` | 🚫 test-only | swift-tree-sitter + grammar C (JSON via SPM; Python/JS/Java/Go/C/C++/Rust/C# vendored); the differential oracle. |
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
- **JS/TS** (incl. JSX/TSX): lexer **highlighting only** — decorators, member access,
  SCREAMING_CASE constants, regex literals. **No diagnostics.** A real-repo sweep over JSX/webpack/
  prisma/excalidraw showed that JSX text (apostrophes like `You've`; `<>`/arrow-body bracket balance)
  and template-literal interpolation (`${ \`nested\` }`) make a flat-lexer diagnostic
  false-positive-prone — trustworthy JS/TS diagnostics need a real parser, so we ship none
  (`JSConformanceTests` verifies highlighting works and that nothing is ever flagged).
- **Java**: lexer highlighting (keywords, types, annotations, SCREAMING_CASE) with the same safe
  diagnostics — delimiter-balance and **unterminated strings / char literals / text blocks (`"""`,
  escape-aware) / block comments**. Clean fit for the lexer approach (no regex/template/f-string
  traps). Validated against **vendored tree-sitter-java** (`JavaConformanceTests`).
- **Go**: lexer highlighting + the same safe diagnostics. The one Go-specific addition is a **raw
  backtick-string scanner** (`` `...` `` — multiline, no escapes, closes on the next backtick), so
  raw strings ending in `\`, or containing unbalanced delimiters / comment bytes, never false-flag.
  `/` is division (no regex scanning). Validated against **vendored tree-sitter-go**
  (`GoConformanceTests`) and FP-free across ~5,850 real Go files.
- **C**: a **dedicated `CHighlighter`** handling the constructs that break a flat lexer — C23 digit
  separators (`1'000`; the `'` is eaten by the number scanner, never opening a phantom char), a
  **bounded** char-literal scan (a stray `'` that doesn't close nearby is harmless), `#error`/
  `#warning` free-text, line-comment splices, and string line-continuations. Diagnostics are
  **unterminated strings/comments only** — **delimiter-balance is deliberately omitted**: the
  preprocessor routinely yields lexically-unbalanced braces in valid code (macros continuing another
  macro's `{`, `#if`/`#else`/`#endif` splitting a brace pair), which a flat checker can't tell from a
  real error (tree-sitter-c shares the blind spot). Validated against **vendored tree-sitter-c** and
  FP-free across ~2,940 real C files (redis/curl/git/jq) — the harness surfaced the preprocessor
  issue, which a hand corpus never would.
- **C++**: the same `CHighlighter` in `cpp` mode — C++ keyword set + **raw string literals**
  `R"delim(…)delim"` (bodies hold unbalanced delimiters, lone quotes, `\`, `*/`, even
  nested-looking raw strings; terminated only by `)delim"`). Digit separators and char literals are
  already handled by the C scanner. Same unterminated-only diagnostics (preprocessor → no delimiter-
  balance). Validated against **vendored tree-sitter-cpp** (whose scanner *does* work here, verified
  on classes/namespaces/templates) and FP-free across ~3,300 real C++ files (abseil/protobuf/fmt/
  json/leveldb/re2). `.h` headers route to C++ (a superset — handles the raw strings many projects
  put in `.h`).
- **C#**: a **dedicated `CSharpHighlighter`** for its four string forms — **verbatim** `@"…"`
  (literal `\`, `""` escape, multiline), **interpolated** `$"…{expr}…"` (brace-aware, recurses into
  nested strings like `$"{dict["k"]}"`), **verbatim interpolated** `$@"…"`, and **raw** `"""…"""`
  (C# 11). `#region`/`#error`/`#if` directive lines are skipped (their free-text labels hold
  apostrophes and braces that aren't code). Unterminated-only diagnostics (preprocessor → no
  delimiter-balance, like C). Validated against **vendored tree-sitter-c-sharp** and FP-free across
  ~3,170 real C# files (Newtonsoft.Json/serilog/Dapper/AutoMapper/PowerShell) — the harness caught a
  verbatim-string-misread-as-raw bug and the directive-label apostrophe FP.
- **Rust**: a **dedicated `RustHighlighter`**. Three Rust-specific traps, each handled: **lifetimes/
  labels** (`'a`, `'static`) disambiguated from char literals (`'` + ASCII-ident-not-closed-by-`'` is
  a lifetime; emoji char literals like `'🎈'` — UTF-16 surrogate pairs — are *not* mistaken for one);
  **raw strings** `r#"…"#`/`br#"…"#` (body literal, ends at `"`+matching `#` count) vs **raw
  identifiers** `r#match` (no `"` → a keyword-escaping identifier, not a string); **nested** `/* */`
  comments. Strings are multiline. With no preprocessor, Rust earns the **full** diagnostic set
  (delimiter-balance + unterminated string/raw/char/comment). Validated against **vendored
  tree-sitter-rust** and FP-free across ~3,370 real Rust files (ripgrep/tokio/serde/clippy) — the
  harness caught the raw-identifier and emoji-char-literal edge cases.
- **Kotlin**: too complex for the shared lexer, so a **dedicated `KotlinHighlighter`** (modeled on
  `PythonHighlighter`): `${…}`/`$id` string interpolation (brace-aware, recurses into nested
  strings), raw `"""` strings (no escapes; ≥3-quote close), **nested** `/* */` comments, backtick
  `` `identifiers` ``, char literals — plus the same delimiter-balance + unterminated diagnostics.
  **No tree-sitter oracle**: both Kotlin grammars mis-parse class bodies under this runtime (their
  external scanner misbehaves), so Kotlin is validated instead by its adversarial corpus
  (`KotlinHighlighterTests`, the review's defect-tripping cases) and a **Bench DIAG scan — zero
  false positives across ~2,700 real Kotlin files** (okhttp/kotlinx.coroutines/leakcanary/Exposed).
- **Python**: a dedicated `PythonHighlighter` with **brace-aware f/t-string scanning** (PEP-701
  same-quote nesting to any depth, `\{{`/`}}` brace pairs, PEP-750 t-strings, triple-quotes,
  prefixes), correct logical-line + line-continuation handling, and a **high-confidence, false-
  positive-free diagnostic subset**: delimiter-balance (now safe — f-string braces no longer leak),
  compound statements missing their `:` (only reserved compound keywords; `async`-as-identifier
  handled; `match`/`case` soft keywords excluded), and **unterminated strings**. Validated against
  **vendored tree-sitter-python** (`PythonConformanceTests`).
- **Robustness** (`FuzzRobustnessTests`): every language × pathological inputs (lone openers,
  unterminated everything, deep nesting, emoji/surrogates, huge tokens) must terminate with in-bounds,
  non-overlapping spans. It found + drove fixes for two crash classes (stack overflow on deeply-
  nested JSON / f-string-interpolation — now depth-capped) and OOB diagnostic ranges at EOF.
- **Soundness harness** (`RealRepoSoundnessTests`, env-gated): walks real repos and asserts every
  file we flag is also flagged by the matching tree-sitter oracle — the gold-standard false-positive
  check. A fresh diverse sweep of **381,172 files** (14 languages, agent-cloned) drove the JS/TS
  decision above to **zero false positives** (1 documented Roslyn `$$"""`-torture-test limitation
  allowlisted). Earlier curated runs: **zero across ~31,000 files** (Python: django/black/flask/requests; JS:
  jquery/express/lodash/moment/d3/ramda/Chart.js/axios; Java: gson/retrofit/junit5/mockito/guava;
  Go: terraform/etcd/cli/cobra/gin/prometheus/grpc-go; C: redis/curl/git/jq; C++: abseil/protobuf/
  fmt/json/leveldb/re2; Rust: ripgrep/tokio/serde/clippy; C#: Newtonsoft.Json/serilog/Dapper/
  AutoMapper/PowerShell); the only files we flag are genuinely broken fixtures the oracle agrees are
  errors. (Kotlin is validated separately — no working oracle — by its adversarial corpus + a Bench
  scan of ~2,700 files.)
- **JSON**: complete parser → highlighting **+ diagnostics**, validated as a strict superset of
  tree-sitter (`ConformanceTests`). This proves the parser→CST→diagnostics→editor pipeline + the
  oracle end-to-end on the simplest language.
- **Markdown**: line-oriented highlighter — headings, fenced code blocks, blockquotes, thematic
  breaks, list markers, and inline code/bold/italic/links — mapped onto existing `TokenKind`s. No
  diagnostics (Markdown has no syntax errors). Covers the docs/READMEs you open in a repo editor.
- **Config / markup / scripts** (highlighting-only, no diagnostics — these formats have no flat
  syntax-error notion, so they're FP-free by construction): **TOML**, **INI**/.editorconfig,
  **Dockerfile**, **YAML**, **Shell/bash**, **CSS**/SCSS/LESS, **HTML**/XML/SVG. So opening any
  common file in a repo gives sensible color. Validated by classification tests + a Bench no-OOB
  scan over thousands of real files (624 YAML, 1,571 shell, plus CSS/HTML/TOML).
- **PHP / Ruby** (highlighting-only — heredocs and Ruby percent-literals/regex make a flat
  delimiter-balance check false-positive-prone): PHP `<?php…?>` islands, `$vars`, comments, heredoc/
  nowdoc; Ruby `#`+`=begin/=end`, `"…#{…}"`/`%w[…]`/heredoc strings, `:symbols`, `@ivar`/`$global`.
  Bench-clean across ~5,500 real Ruby files (rails/brew) and ~13,600 PHP files (laravel/symfony).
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
