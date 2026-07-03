# Code-editing features — review + plan (2026-07-03)

## Review — what exists (and is solid)

- NSTextView editor with native undo, ⌘F find bar (incremental), non-wrapping + h-scroll,
  line-number gutter with diagnostic dots, current-line highlight.
- Syntax highlighting via ParserKit (12+ languages), debounced 250ms, off-main, generation-guarded;
  error/warning squiggles + hover tooltips + header badges with jump-to-first-diagnostic.
- Function SPOTLIGHT (scrim + center-scroll) driven by board selection; header breadcrumb.
- EditorDocument: dirty-vs-disk tracking (undo back to saved clears the dot), external-conflict
  guard on ⌘S, reload-from-disk flow, unsaved-changes prompt on file switch, save-time normalize
  (trailing whitespace + exactly one final newline, CRLF-safe, idempotent), new Save As.
- MCP: open_file/read_file + gated apply_edit/save_file (VERBINAL_MCP_ALLOW_EDIT).

## Review — the gaps (what makes it not feel like an editor yet)

1. **No auto-indent** — Return starts every line at column 0 (NSTextView default). The single
   biggest papercut for actually typing code.
2. **Tab is a raw \t** — no file-inferred indent unit, no ⇧Tab outdent, no indent/outdent of a
   selection.
3. **No comment toggle (⌘/)** — the most-used editor command, absent.
4. **No line operations** — move line up/down, duplicate, delete.
5. **Find without REPLACE** — the find bar supports replace, but no menu items expose it.
6. **No go-to-line (⌘L)**, and no in-file **function jump-bar** even though functionsByFile already
   has every symbol + line range (cheap, very IDE).
7. Shortcut conflicts to resolve while adding these: Navigate ▸ Back is ⌘[ (Xcode gives ⌘[ to
   Shift Left) and Frame Selection is ⌥⌘F (the standard Find-and-Replace chord).
8. Noted, not planned: spotlight line-ranges go stale as you edit above a function (refresh on
   save/analyze); Save As saves a copy without retargeting; no auto-pair; no word wrap; no
   multiple cursors (out of scope).

## Plan

### E1 — Typing ergonomics (the daily drivers)
- `EditorTextView` (NSTextView subclass, replacing the vended one) + a pure **IndentEngine**:
  - **Return** = auto-indent: previous line's leading whitespace, +1 level after an opening
    `{ ( [` (and `:` for Python).
  - **Tab** = insert the file's inferred indent unit (tabs if the file uses tabs, else the
    detected space width, default 4); **⇧Tab** outdents; with a multi-line selection, Tab/⇧Tab
    shift the block.
  - **⌘/** toggle line comment, language-aware (`//` C-family/Swift/TS/Go/…, `#` Python/YAML/shell).
  - Menu: Shift Right **⌘]** / Shift Left **⌘[**; therefore Navigate ▸ Back moves to **⌃⌘←**
    (Xcode's) and Frame Selection to **⌘J** (jump), freeing **⌥⌘F** for **Find and Replace…**
    (+ Use Selection for Find **⌘E**).
- All logic in the pure IndentEngine (string in → string+selection out) — fully unit-tested;
  the subclass just routes `doCommand`/menu actions through it.

### E2 — Structure navigation
- **Function jump-bar** in the Code header: a popup of the open file's functions (already
  extracted, with line ranges) → selecting one drives the existing spotlight + center-scroll.
- **Go to Line… (⌘L)**: small sheet, clamps, centers.

### E3 — Line operations
- Move Line Up/Down (**⌥⌘[ / ⌥⌘]**), Duplicate Line (**⌘D**), Delete Line (**⌃⇧K**) — all as
  IndentEngine string transforms with correct selection restoration and single undo groups.

### E4 — Tests
- IndentEngine unit suite (indent inference, newline indent, comment toggle round-trip per
  language, block shift, line ops, selection math).
- Editor integration smokes ride the existing offscreen editor test harness.
