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

    // Line range (1-based, inclusive) to spotlight — only when the selected function is in the
    // file currently open in the editor.
    private var highlightLines: ClosedRange<Int>? {
        guard let fn = model.selectedFunction, fn.filePath == document.path else { return nil }
        return fn.startLine...max(fn.startLine, fn.endLine)
    }

    // Drive the editor to the selection. The DECISION (close / no-op / save / discard / revert / load)
    // lives on the model; the view supplies only the unsaved-changes alert PRESENTATION, shown lazily
    // (the model calls it just on the dirty-switch path).
    private func syncSelection() {
        model.syncEditor { promptUnsaved(for: document.path ?? "") }
    }

    private func promptUnsaved(for path: String) -> AppModel.EditorUnsavedChoice {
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
        let errorCount = document.diagnostics.lazy.filter { $0.severity == .error }.count
        let warningCount = document.diagnostics.count - errorCount
        let fn = model.selectedFunction.flatMap { $0.filePath == document.path ? "\($0.name)  ·  L\($0.startLine)–\($0.endLine)" : nil }
        return CodeHeaderLine(path: document.path, isDirty: document.isDirty, function: fn,
                              caret: document.path == nil ? nil : document.caret.map { ($0.line, $0.col) }) {
            if errorCount > 0 {
                diagBadge(icon: "xmark.circle.fill", count: errorCount, color: .red, noun: "error")
            }
            if warningCount > 0 {
                diagBadge(icon: "exclamationmark.triangle.fill", count: warningCount, color: .orange, noun: "warning")
            }
        } trailing: {
            jumpBar
        }
    }

    /// The function JUMP-BAR: every symbol of the open file (already extracted by the analyzer, with
    /// line ranges) → selecting one drives the existing spotlight + center-scroll.
    @ViewBuilder private var jumpBar: some View {
        if let path = document.path,
           let fns = model.functionsByFile[path], !fns.isEmpty {
            Menu {
                ForEach(fns.sorted { $0.startLine < $1.startLine }, id: \.id) { fn in
                    Button("\(fn.name)  ·  L\(fn.startLine)") {
                        model.selectedFunction = fn
                        model.selectedFocusID = fn.id
                    }
                }
            } label: {
                Label("\(fns.count)", systemImage: "function")
                    .font(.cadCaption)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help("Jump to a function in this file (\(fns.count))")
        }
    }

    private func diagBadge(icon: String, count: Int, color: Color, noun: String) -> some View {
        Button { document.revealFirstDiagnostic() } label: {
            HStack(spacing: 3) {
                Image(systemName: icon)
                Text("\(count)")
            }
            .font(.cadLabel)
            .foregroundStyle(color)
        }
        .buttonStyle(.plain)
        .help("\(count) \(noun)\(count == 1 ? "" : "s") · click to jump")
    }

    private var placeholder: some View {
        VStack {
            Spacer()
            Text("Select a file to view its source")
                .font(.cadBody)
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The code header's one line (QA2-01): the file, its state, the caret, the jump bar — laid out so the readouts never
/// fold. Every readout keeps its natural width on ONE line; when room runs out, the selected function's label gives
/// way first, then the path's folder; the file name never does (QA-12). Pass 1 put the path first by priority and
/// the caret readout, free to wrap, folded into a one-character column (`L / n / 1 …`) eight lines tall.
struct CodeHeaderLine<Badges: View, Trailing: View>: View {
    let path: String?
    var isDirty = false
    var function: String?               // "name  ·  L12–40" when the selected function is in this file
    var caret: (line: Int, col: Int)?
    @ViewBuilder var badges: Badges
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .font(.panelBody)
                .foregroundStyle(.secondary)
                .fixedSize()
            if let path {
                PathTitle(path: path)   // its name is fixed; only its folder truncates
            } else {
                Text("No file selected").font(.cadBody).foregroundStyle(.tertiary).lineLimit(1)
            }
            if isDirty {
                Circle().fill(.orange).frame(width: 6, height: 6).help("Unsaved changes")
            }
            badges.fixedSize()
            Spacer(minLength: 8)
            if let function {
                Text(function)
                    .font(.cadCaption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)   // the first to give way
                    .help(function)
            }
            if let caret {
                Text(verbatim: "Ln \(caret.line), Col \(caret.col)")   // a line number, not a quantity: no "1,204"
                    .font(.cadCaption)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()   // status: always whole, always one line
            }
            trailing.fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}
