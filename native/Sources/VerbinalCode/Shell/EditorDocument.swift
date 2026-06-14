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

    private(set) var text = ""                         // mirrors the NSTextView string
    private var diskText = ""                           // last-known on-disk content (post-format)
    private var url: URL?

    enum SaveOutcome: Equatable { case saved, noChange, noFile, externalConflict, failed(String) }

    // MARK: load / close

    func load(path: String, root: String) {
        let url = URL(fileURLWithPath: root + "/" + path)
        let loaded = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        self.path = path
        self.url = url
        text = loaded
        diskText = loaded
        isDirty = false
        diagnostics = []
        bufferVersion += 1
    }

    func close() {
        path = nil; url = nil; text = ""; diskText = ""; isDirty = false; diagnostics = []
        bufferVersion += 1
    }

    // MARK: editing

    /// Called by the editor's coordinator on every change. Dirty is measured against the saved disk
    /// text, so undoing back to the saved state correctly clears the flag.
    func markEdited(_ newText: String) {
        text = newText
        isDirty = (newText != diskText)
    }

    func setDiagnostics(_ d: [Diagnostic]) { diagnostics = d }

    /// Ask the editor to scroll to (and select) the first diagnostic — wired to the status badge.
    func revealFirstDiagnostic() { if !diagnostics.isEmpty { revealRequest += 1 } }

    // MARK: save / external change

    func save() -> SaveOutcome {
        guard let url else { return .noFile }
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

    func reloadFromDisk() {
        guard let url, let onDisk = try? String(contentsOf: url, encoding: .utf8) else { return }
        text = onDisk
        diskText = onDisk
        isDirty = false
        diagnostics = []
        bufferVersion += 1
    }
}
