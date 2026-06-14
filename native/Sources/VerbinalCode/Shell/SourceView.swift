import SwiftUI
import AppKit
import ParserKit

// "Code" tab: an editable source view of the selected file, backed by the shared `EditorDocument`.
// Loading follows the board/tree selection; switching away from a file with unsaved edits prompts.
// When a function is selected, the editor spotlights its line range and scrolls it to center.
struct SourceView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var document: EditorDocument

    init(model: AppModel) {
        self.model = model
        self.document = model.document
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if document.path != nil {
                CodeEditorView(document: document,
                               highlight: highlightLines,
                               language: Language.detect(path: document.path ?? ""))
            } else {
                placeholder
            }
        }
        .onAppear { syncSelection() }
        .onChange(of: model.selectedPath) { _, _ in syncSelection() }
    }

    // Repo-relative path of the currently-selected file, if it is a real file in the repo.
    private var currentFilePath: String? {
        guard let sel = model.selectedPath, let repo = model.repo,
              repo.files.contains(where: { $0.path == sel }) else { return nil }
        return sel
    }

    // Line range (1-based, inclusive) to spotlight — only when the selected function is in the
    // file currently open in the editor.
    private var highlightLines: ClosedRange<Int>? {
        guard let fn = model.selectedFunction, fn.filePath == document.path else { return nil }
        return fn.startLine...max(fn.startLine, fn.endLine)
    }

    // Load the selected file into the editor, guarding unsaved edits to the previous file.
    private func syncSelection() {
        guard let sel = currentFilePath, let repo = model.repo else {
            if document.path != nil { document.close() }
            return
        }
        if document.path == sel { return }
        if document.isDirty {
            switch promptUnsaved(for: document.path ?? "") {
            case .save:    _ = document.save()
            case .discard: break
            case .cancel:  model.selectedPath = document.path; return   // revert the selection
            }
        }
        document.load(path: sel, root: repo.root)
    }

    private enum UnsavedChoice { case save, discard, cancel }

    private func promptUnsaved(for path: String) -> UnsavedChoice {
        let alert = NSAlert()
        alert.messageText = "Unsaved changes in \(path.pathFileName)"
        alert.informativeText = "Save your edits before switching files?"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn:  return .save
        case .alertSecondButtonReturn: return .discard
        default:                       return .cancel
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(document.path ?? "No file selected")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(document.path == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .truncationMode(.middle)
            if document.isDirty {
                Circle().fill(.orange).frame(width: 6, height: 6).help("Unsaved changes")
            }
            let errorCount = document.diagnostics.lazy.filter { $0.severity == .error }.count
            let warningCount = document.diagnostics.count - errorCount
            if errorCount > 0 {
                diagBadge(icon: "xmark.circle.fill", count: errorCount, color: .red, noun: "error")
            }
            if warningCount > 0 {
                diagBadge(icon: "exclamationmark.triangle.fill", count: warningCount, color: .orange, noun: "warning")
            }
            Spacer()
            if let fn = model.selectedFunction, fn.filePath == document.path {
                Text("\(fn.name)  ·  L\(fn.startLine)–\(fn.endLine)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func diagBadge(icon: String, count: Int, color: Color, noun: String) -> some View {
        Button { document.revealFirstDiagnostic() } label: {
            HStack(spacing: 3) {
                Image(systemName: icon)
                Text("\(count)")
            }
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(color)
        }
        .buttonStyle(.plain)
        .help("\(count) \(noun)\(count == 1 ? "" : "s") · click to jump")
    }

    private var placeholder: some View {
        VStack {
            Spacer()
            Text("Select a file to view its source")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
