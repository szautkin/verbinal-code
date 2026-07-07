import SwiftUI
import AppKit
import ParserKit

/// The authoritative editing buffer for the Code panel, owned by `AppModel`. It is the single
/// source of truth for save/dirty (the menu's ⌘S reaches it), survives tab switches, and guards
/// against clobbering changes made to the file on disk behind the editor's back.
///
/// `bufferVersion` bumps only when the buffer is REPLACED wholesale (load / reload / save-reformat)
/// — never on per-keystroke edits — so the editor knows when to re-sync its NSTextView without
/// fighting the typist on every `@Published` change.
@MainActor
final class EditorDocument: ObservableObject {
    @Published private(set) var path: String?          // repo-relative path of the open file
    @Published private(set) var isDirty = false
    @Published private(set) var bufferVersion = 0      // bumps on wholesale buffer replacement
    @Published private(set) var diagnostics: [Diagnostic] = []   // for the gutter / status
    @Published private(set) var revealRequest = 0                // bumps when the UI asks to jump to the first diagnostic
    @Published private(set) var caret: CaretPosition?            // 1-based Ln/Col for the header readout

    struct CaretPosition: Equatable { let line: Int; let col: Int }
    /// Equality-guarded so a same-place selection notification doesn't re-publish the header.
    func setCaret(line: Int, col: Int) {
        let next = CaretPosition(line: line, col: col)
        if caret != next { caret = next }
    }

    private(set) var text = ""                         // mirrors the NSTextView string
    private var diskText = ""                           // last-known on-disk content (post-format)
    private var url: URL?
    private(set) var isOversize = false                // loaded as a too-large placeholder → never savable

    /// Auto-save: after `autosaveDelay` of typing idle, write the RAW buffer to disk. Raw on purpose —
    /// running SourceFormatter here would eat the trailing space you just typed mid-thought; normalize
    /// stays an EXPLICIT-⌘S behavior. No bufferVersion bump (the buffer didn't change, only the disk),
    /// so the text view is never disturbed. An external-conflict autosave SKIPS silently (stays dirty;
    /// the explicit save path surfaces the conflict) — an idle timer must never alert-spam.
    var autosaveEnabled = true                          // mirrored from AppModel's persisted setting
    var autosaveDelay: TimeInterval = 1.5               // injectable for tests
    private var autosaveWork: DispatchWorkItem?

    enum SaveOutcome: Equatable { case saved, noChange, noFile, externalConflict, failed(String) }

    // MARK: load / close

    /// Files at or above this size aren't opened for editing — the load is synchronous on the main actor,
    /// so pulling a multi-MB (e.g. minified/generated/lockfile) blob in would beachball the UI. The board
    /// still shows the file; the Code panel shows a short placeholder instead.
    nonisolated static let maxEditableBytes = 2_000_000   // nonisolated: ProjectSearch shares this bar off-main

    func load(path: String, root: String) {
        autosaveWork?.cancel()   // a pending idle-save from the previous file is moot (and would no-op)
        let url = URL(fileURLWithPath: root + "/" + path)
        self.path = path
        self.url = url
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        isOversize = size >= Self.maxEditableBytes
        if isOversize {
            let kb = size / 1024
            text = "// This file is too large to open in the editor (\(kb) KB, limit \(Self.maxEditableBytes / 1024) KB).\n// Open it in your regular editor instead."
        } else {
            text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        }
        diskText = text
        isDirty = false
        diagnostics = []
        bufferVersion += 1
    }

    func close() {
        autosaveWork?.cancel()
        path = nil; url = nil; text = ""; diskText = ""; isDirty = false; isOversize = false; diagnostics = []
        caret = nil
        bufferVersion += 1
    }

    // MARK: editing

    /// Called by the editor's coordinator on every change. Dirty is measured against the saved disk
    /// text, so undoing back to the saved state correctly clears the flag.
    func markEdited(_ newText: String) {
        text = newText
        isDirty = (newText != diskText)
        autosaveWork?.cancel()
        guard autosaveEnabled, isDirty else { return }
        let work = DispatchWorkItem { [weak self] in self?.autosaveNow() }
        autosaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + autosaveDelay, execute: work)
    }

    /// The idle-timer save: raw buffer, atomic, conflict-silent. Internal so tests can fire it directly.
    func autosaveNow() {
        guard autosaveEnabled, isDirty, let url, !isOversize else { return }
        if let onDisk = try? String(contentsOf: url, encoding: .utf8), onDisk != diskText { return }
        guard (try? Data(text.utf8).write(to: url, options: .atomic)) != nil else { return }
        diskText = text
        isDirty = false
    }

    func setDiagnostics(_ d: [Diagnostic]) { diagnostics = d }

    /// What a bumped `revealRequest` should scroll to: a specific line (optionally selecting the
    /// first `match` occurrence on it — a search hit / a definition's name), or nil → the first
    /// diagnostic (the status badge's behavior).
    struct RevealTarget: Equatable { let line: Int; let match: String? }
    private(set) var revealTarget: RevealTarget?

    /// Ask the editor to scroll to (and select) the first diagnostic — wired to the status badge.
    func revealFirstDiagnostic() { if !diagnostics.isEmpty { revealTarget = nil; revealRequest += 1 } }

    /// Ask the editor to scroll to `line` (1-based; clamped past-EOF) once the buffer is in — set
    /// BEFORE or AFTER `load`, the coordinator consumes it against the loaded text. Search hits and
    /// jump-to-definition land here.
    func requestReveal(line: Int, match: String? = nil) {
        revealTarget = RevealTarget(line: line, match: match)
        revealRequest += 1
    }

    // MARK: save / external change

    func save() -> SaveOutcome {
        autosaveWork?.cancel()   // the explicit save supersedes any pending idle-save
        guard let url else { return .noFile }
        if isOversize { return .noChange }   // the buffer is a placeholder, not the file — never write it back
        if !isDirty { return .noChange }
        // Don't overwrite a file that changed on disk since we loaded it.
        if let onDisk = try? String(contentsOf: url, encoding: .utf8), onDisk != diskText {
            return .externalConflict
        }
        let formatted = SourceFormatter.normalize(text)
        do {
            try Data(formatted.utf8).write(to: url, options: .atomic)
        } catch {
            return .failed(error.localizedDescription)
        }
        let reformatted = (formatted != text)
        text = formatted
        diskText = formatted
        isDirty = false
        if reformatted { bufferVersion += 1 }   // tell the editor to re-sync the (now tidied) buffer
        return .saved
    }

    /// True if the open file changed on disk vs. what we last loaded/saved.
    func hasExternalChange() -> Bool {
        guard let url, let onDisk = try? String(contentsOf: url, encoding: .utf8) else { return false }
        return onDisk != diskText
    }

    /// Replace the WHOLE buffer programmatically (rename/refactors): the view resyncs via
    /// bufferVersion (same-file, so the caret keeps its clamped place); dirty is re-measured against
    /// disk. Distinct from markEdited (typing) — this is an external transformation of the buffer.
    func replaceEntireText(_ new: String) {
        text = new
        isDirty = (new != diskText)
        bufferVersion += 1
        if autosaveEnabled, isDirty { autosaveNow() }   // a refactor is a deliberate act — persist like one
    }

    func reloadFromDisk() {
        guard let url, let onDisk = try? String(contentsOf: url, encoding: .utf8) else { return }
        text = onDisk
        diskText = onDisk
        isDirty = false
        diagnostics = []
        bufferVersion += 1
    }
}
