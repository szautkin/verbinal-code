import SwiftUI

/// The CodeWorld controls reference — ONE source shown from the toolbar's Help item and the Help menu.
struct HelpSheet: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("CodeWorld — controls").font(.headline)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 7) {
                row("Orbit the scene", "drag — 360°, around the spot you grab  (⌥/right-drag = pan)")
                row("Inspect an island", "⌃-drag — orbit around ITS centre, see its files from all sides")
                row("Zoom", "scroll — dives onto the point under the cursor")
                row("Select", "click  ·  box-select: ⇧-drag")
                row("Select behind", "click the same spot again — walks the stack (…down to the island)")
                row("Add / remove", "⇧-click  /  ⇧-drag")
                row("Clear selection", "click empty space  ·  Esc")
                row("Relocate an island", "drag its plate")
                row("Move files → island", "select · drag the file onto an island (or right-click it)")
                row("Keyboard camera", "WASD/arrows pan · Q/E rotate · +/− zoom · F frame · P projection")
                row("Frame selection", "F flies to fit it  ·  F again (empty) = home")
                row("Back", "B — return to where you were before the last jump (island click, double-click, minimap, F)")
                row("Flick the view", "release a moving drag — it coasts")
                row("Open code", "double-click")
            }
            Text("Selected shapes get a cyan box marker; the Selection tab lists them. Group → a tinted region; arrange groups (incl. onion layout) by hand or via the AI agent tools.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            // The legal footer: who/what/under which license — with the AS-IS terms one hover away.
            Text("\(AppInfo.name) \(AppInfo.current.display)  ·  \(AppInfo.copyright)  ·  MPL-2.0")
                .font(.caption2).foregroundStyle(.secondary)
                .help(AppInfo.asIsNotice)
        }
        .padding(16).frame(width: 460)
    }

    /// What to do, and how: the how wraps beneath itself, left-aligned, so nothing is cut off with "…" (it was a
    /// right-aligned monospaced line truncated in every row but four).
    private func row(_ label: String, _ keys: String) -> some View {
        GridRow {
            Text(label).font(.system(size: 12, weight: .medium)).fixedSize()
            Text(keys).font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
