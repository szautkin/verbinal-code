import SwiftUI

/// The Search tab: project-wide literal text search (⇧⌘F lands here focused), and the shared results
/// surface for reference queries (Find Callers fills the same list under a header label). Rows jump
/// to the hit in the Code tab with the match selected.
struct SearchPanel: View {
    @ObservedObject var model: AppModel
    @FocusState private var fieldFocused: Bool
    @State private var debounce: DispatchWorkItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if model.pendingRename != nil {   // the previewed rename waits for an explicit go
                HStack(spacing: 8) {
                    Image(systemName: "pencil.line").foregroundStyle(.orange)
                    Text("Preview — nothing changed yet.").font(.cadCaption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { model.cancelPendingRename() }.controlSize(.small)
                    Button("Apply Rename") { _ = model.applyPendingRename() }
                        .controlSize(.small).buttonStyle(.borderedProminent)
                }
                .padding(.horizontal, 10).padding(.bottom, 6)
            }
            Divider()
            if model.repo == nil {
                empty("Open a repo to search it.")
            } else if model.searchResults.files.isEmpty {
                empty(model.searchBusy ? "Searching…"
                      : model.searchQuery.trimmingCharacters(in: .whitespaces).count >= 2 || model.searchLabel != nil
                        ? "No matches." : "Type to search every file in the repo.")
            } else {
                results
            }
        }
        .onChange(of: model.searchFocusRequest) { _, _ in fieldFocused = true }
        .onAppear { if model.searchResults.files.isEmpty { fieldFocused = true } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.panelBody).foregroundStyle(.secondary)
                TextField("Search in project…", text: $model.searchQuery)
                    .textFieldStyle(.roundedBorder)
                    .font(.cadBody)
                    .focused($fieldFocused)
                    .onSubmit { model.runProjectSearch(model.searchQuery) }
                    .onChange(of: model.searchQuery) { _, q in
                        debounce?.cancel()
                        let work = DispatchWorkItem { model.runProjectSearch(q) }
                        debounce = work
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
                    }
                if model.searchBusy { ProgressView().controlSize(.small) }
            }
            HStack(spacing: 6) {
                if let label = model.searchLabel {
                    Text(label).font(.cadCaption).foregroundStyle(.secondary)
                } else if !model.searchResults.files.isEmpty {
                    Text("\(model.searchResults.totalHits) match\(model.searchResults.totalHits == 1 ? "" : "es") in \(model.searchResults.files.count) file\(model.searchResults.files.count == 1 ? "" : "s")")
                        .font(.cadCaption).foregroundStyle(.secondary)
                }
                if model.searchResults.truncated {
                    Text("· first \(model.searchResults.totalHits) shown — narrow the query")
                        .font(.cadCaption).foregroundStyle(.tertiary)
                }
                Spacer()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var results: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2, pinnedViews: []) {
                ForEach(model.searchResults.files, id: \.path) { file in
                    HStack(spacing: 5) {
                        Image(systemName: "doc.text").font(.cadCaption).foregroundStyle(.secondary)
                        Text(file.path)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .lineLimit(1).truncationMode(.middle)
                        Text("\(file.hits.count)").font(.cadCaption).foregroundStyle(.tertiary)
                    }
                    .padding(.top, 8).padding(.horizontal, 10)
                    ForEach(file.hits, id: \.line) { hit in
                        Button { model.openSearchHit(path: file.path, hit: hit) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("\(hit.line)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 36, alignment: .trailing)
                                Text(hit.lineText)
                                    .font(.system(size: 11, design: .monospaced))
                                    .lineLimit(1)
                            }
                            .padding(.vertical, 2).padding(.horizontal, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.bottom, 10)
        }
    }

    private func empty(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text).font(.cadBody).foregroundStyle(.tertiary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
