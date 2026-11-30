import Foundation

/// The persisted *derived representation* of a repo — everything the board needs to compose a scene
/// without re-parsing source. Stored gzipped as the project's `analysis.json.gz` and applied as a warm
/// paint on reopen; always either superseded by a fresh analysis (when the tree changed) or topped up with
/// the source-line cache (when it didn't), so it is a cache, never the source of truth.
///
/// Note it deliberately omits `contentsByFile` (the full source text): that is large and trivially
/// re-readable, so persisting it would bloat the snapshot for no gain. On a warm reopen the line cache is
/// refilled by a cheap read pass (no re-parse) — see `AppModel.analyze`.
struct RepoSnapshot: Codable, Equatable, Sendable {
    /// Bumped whenever the ANALYSIS LOGIC changes (function/import extractor, construct/kind classifier,
    /// call-graph, I/O scan) so derived data a PRIOR build computed is recomputed instead of served stale
    /// from this cache. Distinct from the MetaRepo storage `schema` (which governs decode tolerance, not
    /// freshness). A snapshot from an older analyzer fails `isValid` → a fresh analyze runs. BUMP THIS in the
    /// same commit as any change to how functions/imports/edges are derived.
    ///   2: JS/TS — a nested arrow callback (`const x = a.map(i => …)`) is no longer mis-read as a function.
    ///   3: JS/TS — function END line found by matching the body's own delimiter ({…} / (…) / bare arrow),
    ///      so JSX paren-bodies and destructured params no longer truncate the span.
    ///   4: JS/TS — a function is a `.component` only if it's PascalCase AND actually returns JSX (a
    ///      PascalCase utility that returns a value is no longer mis-tagged a component).
    ///   5: JS/TS — declarations are detected on the string/comment-MASKED line, so the word `function` inside
    ///      a prose string (e.g. a metadata description) no longer invents a phantom function.
    ///   6: JS/TS/Py — `function NAME(` / `def NAME(` require the `(` to actually follow the name, so the
    ///      keyword in JSX TEXT (not a string, so unmasked — e.g. "…every function sized by…") is not a decl.
    ///   7: Rust — `.rs` files get `fn` glyphs, `use`/`extern crate` foundations, and I/O sky channels
    ///      (`println!`, fs, net, sleep). Prior snapshots left Rust as file boxes only.
    ///   8: Rust — `use foo::` is internal when this file declared `mod foo` (sibling `pub use` re-exports
    ///      like `pub use auth_service::Auth` are not crates.io packages).
    ///   9: Rust — import scan blanks strings (crate paths are never quoted) and requires a real `use`
    ///      tail (`::` `{` `*` `;` `as`), so prose like `use close_fits_tab (` is not a package.
    ///  10: C/C++/ObjC — `#include` / `#import` become import edges (angle = library, quote = project file);
    ///      and a cross-file call past `CallGraph.maxCrossFileFanOut` same-named definitions emits no edge.
    ///      A v9 snapshot has no C imports and uncapped call edges.
    static let analyzerVersion = 10

    var schema: Int = MetaSchema.current
    var analyzer: Int = RepoSnapshot.analyzerVersion
    var files: [FileEntry]
    var functionsByFile: [String: [FunctionSymbol]]
    var importsByFile: [String: [ImportSpec]]
    var callEdges: [CallEdge]
    var externalRefs: [ExternalRef]

    /// Valid as a warm paint iff the working tree's file set + per-file sizes are byte-identical to when it
    /// was captured (a cheap, git-free fingerprint). A near-miss — e.g. an uncommitted edit that preserves
    /// line- and byte-count — is healed by the live watcher on the next save, so this only governs whether
    /// the *instant* paint is trustworthy enough to show before the source-line cache is rebuilt.
    func isValid(for repo: RepoModel) -> Bool {
        guard analyzer == RepoSnapshot.analyzerVersion else { return false }   // computed by an older analyzer → recompute
        guard files.count == repo.files.count else { return false }
        func fingerprint(_ fs: [FileEntry]) -> Set<String> {
            Set(fs.map { "\($0.path)|\($0.loc)|\($0.bytes)" })
        }
        return fingerprint(files) == fingerprint(repo.files)
    }
}
