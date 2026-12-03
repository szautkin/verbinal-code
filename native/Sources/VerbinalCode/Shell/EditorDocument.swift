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
    private(set) var isUnreadable = false              // exists on disk but isn't UTF-8 → never savable
    private(set) var isReadOnly = false                // History time-travel: viewing a past commit's tree
    /// The buffer must never be written back to disk (a placeholder message, or a past commit's tree).
    var isPlaceholder: Bool { isOversize || isUnreadable || isReadOnly }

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

    func load(path: String, root: String, readOnly: Bool = false) {
        autosaveWork?.cancel()   // a pending idle-save from the previous file is moot (and would no-op)
        let url = URL(fileURLWithPath: root + "/" + path)
        self.path = path
        self.url = url
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        isOversize = size >= Self.maxEditableBytes
        isUnreadable = false
        isReadOnly = readOnly
        if isOversize {
            let kb = size / 1024
            text = "// This file is too large to open in the editor (\(kb) KB, limit \(Self.maxEditableBytes / 1024) KB).\n// Open it in your regular editor instead."
        } else if let decoded = try? String(contentsOf: url, encoding: .utf8) {
            text = decoded
        } else if FileManager.default.fileExists(atPath: url.path) {
            // Exists but won't decode (Latin-1, mixed encodings…). The old `?? ""` here was a data-loss
            // trap: an EMPTY buffer over a real file, one keystroke + autosave away from clobbering it.
            isUnreadable = true
            text = "// This file isn't valid UTF-8, so the editor won't open it (or ever write over it).\n// Open it in an encoding-aware editor instead."
        } else {
            text = ""   // not on disk yet — a legitimately empty start
        }
        diskText = text
        diskStamp = self.url.flatMap { statStamp($0) }
        isDirty = false
        diagnostics = []
        bufferVersion += 1
    }

    func close() {
        autosaveWork?.cancel()
        path = nil; url = nil; text = ""; diskText = ""; isDirty = false; isOversize = false; isUnreadable = false; isReadOnly = false; diagnostics = []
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
    /// Called after a successful in-process write to `path` (save / autosave). AppModel routes it to
    /// the analysis pipeline — a same-process atomic write emits no FSEvent (IgnoreSelf), so without
    /// this the board's functions/edges/diagnostics never refresh after an in-app edit.
    var onWroteToDisk: ((String) -> Void)?

    func autosaveNow() {
        guard autosaveEnabled, isDirty, let url, !isPlaceholder else { return }
        if hasExternalChange() { return }   // includes "disk no longer decodes" — never write blind
        guard (try? Data(text.utf8).write(to: url, options: .atomic)) != nil else { return }
        diskText = text
        diskStamp = statStamp(url)
        isDirty = false
        if let p = path { onWroteToDisk?(p) }
    }

    func setDiagnostics(_ d: [Diagnostic]) { diagnostics = d }

    /// What a bumped `revealRequest` should scroll to: a specific line (optionally selecting the
    /// first `match` occurrence on it — a search hit / a definition's name), or nil → the first
    /// diagnostic (the status badge's behavior). `path` names the file it is for: the editor holds the reveal until
    /// THAT file's text is in (QA2-05b: asked for before a file switch landed, it scrolled the old file, then the
    /// switch put the new one at its top).
    struct RevealTarget: Equatable { let line: Int; let match: String?; var path: String? = nil }
    private(set) var revealTarget: RevealTarget?

    /// Ask the editor to scroll to (and select) the first diagnostic — wired to the status badge.
    func revealFirstDiagnostic() { if !diagnostics.isEmpty { revealTarget = nil; revealRequest += 1 } }

    /// Ask the editor to scroll to `line` (1-based; clamped past-EOF) once the buffer is in — set
    /// BEFORE or AFTER `load`, the coordinator consumes it against the loaded text. Search hits and
    /// jump-to-definition land here.
    func requestReveal(line: Int, match: String? = nil, path: String? = nil) {
        revealTarget = RevealTarget(line: line, match: match, path: path)
        revealRequest += 1
    }

    // MARK: save / external change

    func save() -> SaveOutcome {
        autosaveWork?.cancel()   // the explicit save supersedes any pending idle-save
        guard let url else { return .noFile }
        if isPlaceholder { return .noChange }   // the buffer is a stand-in, not the file — never write it back
        if !isDirty { return .noChange }
        // Don't overwrite a file that changed on disk since we loaded it (or stopped decoding).
        if hasExternalChange() { return .externalConflict }
        let formatted = SourceFormatter.normalize(text)
        do {
            try Data(formatted.utf8).write(to: url, options: .atomic)
        } catch {
            return .failed(error.localizedDescription)
        }
        let reformatted = (formatted != text)
        text = formatted
        diskText = formatted
        diskStamp = statStamp(url)
        isDirty = false
        if reformatted { bufferVersion += 1 }   // tell the editor to re-sync the (now tidied) buffer
        if let p = path { onWroteToDisk?(p) }
        return .saved
    }

    /// True if the open file changed on disk vs. what we last loaded/saved. A file that EXISTS but
    /// no longer decodes as UTF-8 counts as changed — every write guard must treat "can't verify"
    /// as "don't write", never as "all clear".
    func hasExternalChange() -> Bool {
        guard let url else { return false }
        // STAT FIRST: this runs on every autosave tick and every ⌘S — re-reading the whole file on
        // the main actor each time beachballs on iCloud/SMB volumes. The full content compare only
        // runs when size or mtime moved (covers touch-without-change). Only trust the short-circuit
        // when we CAN stat (a nil stat can't confirm "unchanged"), so a same-second overwrite we can't
        // verify falls through to the authoritative content compare below.
        if let stamp = diskStamp, let now = statStamp(url), now == stamp { return false }
        guard let onDisk = try? String(contentsOf: url, encoding: .utf8) else {
            return FileManager.default.fileExists(atPath: url.path)
        }
        return onDisk != diskText
    }

    /// (size, mtime) of the file we last loaded/saved — the cheap first line of conflict detection.
    private var diskStamp: FileStamp?
    private struct FileStamp: Equatable { let size: Int; let mtime: Date }
    private func statStamp(_ url: URL) -> FileStamp? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (a[.size] as? NSNumber)?.intValue,
              let mtime = a[.modificationDate] as? Date else { return nil }
        return FileStamp(size: size, mtime: mtime)
    }

    /// Replace the WHOLE buffer programmatically (rename/refactors): the view resyncs via
    /// bufferVersion (same-file, so the caret keeps its clamped place); dirty is re-measured against
    /// disk. Distinct from markEdited (typing) — this is an external transformation of the buffer.
    func replaceEntireText(_ new: String) {
        guard !isPlaceholder else { return }   // refactors must never "transform" a stand-in message
        text = new
        isDirty = (new != diskText)
        bufferVersion += 1
        if autosaveEnabled, isDirty { autosaveNow() }   // a refactor is a deliberate act — persist like one
    }

    func reloadFromDisk() {
        guard let url, let onDisk = try? String(contentsOf: url, encoding: .utf8) else { return }
        text = onDisk
        diskText = onDisk
        diskStamp = statStamp(url)
        isDirty = false
        diagnostics = []
        bufferVersion += 1
    }
}
