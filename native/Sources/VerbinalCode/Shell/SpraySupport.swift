import SwiftUI
import simd

// A user "spray" tag on a file box: a few initials in a chosen color (graffiti-style),
// rendered as a painted decal on the box's top face. Persisted per repo.
struct SprayTag: Codable, Equatable {
    var text: String
    var colorIndex: Int
}

// Graffiti palette — the single RGB source of truth (shared by the SwiftUI swatches and the
// Metal texture generator). Linear-ish sRGB components. APPEND-ONLY: persisted `colorIndex` values
// (sprays shard + marks.json) index into this array, so existing entries must never move.
let sprayRGB: [SIMD3<Float>] = [
    SIMD3<Float>(0.95, 0.25, 0.25),   // red
    SIMD3<Float>(0.98, 0.60, 0.15),   // orange
    SIMD3<Float>(0.97, 0.87, 0.20),   // yellow
    SIMD3<Float>(0.35, 0.85, 0.40),   // green
    SIMD3<Float>(0.30, 0.80, 0.95),   // cyan
    SIMD3<Float>(0.95, 0.45, 0.85),   // pink
    SIMD3<Float>(0.96, 0.96, 0.96),   // white
    SIMD3<Float>(0.30, 0.45, 0.95),   // blue
    SIMD3<Float>(0.62, 0.40, 0.95),   // purple
    SIMD3<Float>(0.25, 0.85, 0.72),   // teal
    SIMD3<Float>(0.72, 0.52, 0.30),   // brown
    SIMD3<Float>(0.62, 0.66, 0.72),   // slate
]

/// Palette NAMES — the single source of truth for both the SwiftUI swatch labels and the MCP
/// `set_spray` / `mark_files` colour lookup. Lowercase (the persisted/agent convention); the panel
/// capitalises for display, the MCP handler matches `.lowercased()`. Index-aligned with `sprayRGB`
/// (a count-parity test guards it), so appending a colour only ever touches ONE place.
let sprayNames: [String] = [
    "red", "orange", "yellow", "green", "cyan", "pink",
    "white", "blue", "purple", "teal", "brown", "slate",
]

/// The shared swatch grid for the card sections (MARK / SPRAY): fixed cells, seven per row, so twelve
/// colours read as a tidy two-row block instead of one cramped strip.
let swatchGridColumns = Array(repeating: GridItem(.fixed(20), spacing: 7, alignment: .center), count: 7)

/// A COMPACT colour well for the cards — the raw `ColorPicker` renders as an oversized pill that jams
/// against its neighbours; this clips it to a small fixed swatch shape everywhere.
struct CompactColorWell: View {
    let color: Color
    let onPick: (Color) -> Void
    var help: String = "Colour"

    var body: some View {
        ColorPicker("", selection: Binding(get: { color },
                                           set: { c in DispatchQueue.main.async { onPick(c) } }))
            .labelsHidden()
            .frame(width: 22, height: 18)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .help(help)
    }
}

func sprayRGBclamped(_ index: Int) -> SIMD3<Float> { sprayRGB[max(0, min(index, sprayRGB.count - 1))] }
func sprayColor(_ index: Int) -> Color {
    let c = sprayRGBclamped(index)
    return Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
}

// The "Mark" section of the file card: quick per-FILE colour + shape overrides (the fast path to
// `legend.instanceOverrides[path]` — the same store the Edit-mode popover edits, no mode toggle needed).
// Colour reuses the spray palette plus a free ColorPicker; shape is the full glyph lexicon.
struct MarkSection: View {
    @ObservedObject var model: AppModel
    let path: String

    private var ov: PrimitiveStyle { model.legend.instanceOverrides[path] ?? PrimitiveStyle() }
    private func update(_ f: (inout PrimitiveStyle) -> Void) {
        var s = ov; f(&s)
        if s.isEmpty { model.clearInstanceOverride(path) } else { model.setInstanceOverride(path, s) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().overlay(Color.cardHairline)
            HStack {
                Text("MARK").font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(.secondary)
                Spacer()
                if !ov.isEmpty {
                    Button { model.clearInstanceOverride(path) } label: {
                        Image(systemName: "xmark.circle.fill").font(.panelBody)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Clear colour + shape marks")
                }
            }
            // Colour: the palette as a tidy grid of one-tap swatches, the free picker as the last cell.
            LazyVGrid(columns: swatchGridColumns, alignment: .leading, spacing: 7) {
                ForEach(sprayRGB.indices, id: \.self) { i in
                    Circle()
                        .fill(sprayColor(i))
                        .frame(width: 18, height: 18)
                        .overlay(Circle().stroke(.white.opacity(ov.color == sprayRGBclamped(i) ? 0.95 : 0.25),
                                                 lineWidth: ov.color == sprayRGBclamped(i) ? 2.5 : 1))
                        .contentShape(Circle())
                        .onTapGesture { update { $0.color = sprayRGBclamped(i) } }
                }
                CompactColorWell(color: (ov.color ?? SIMD3<Float>(0.7, 0.7, 0.7)).swiftColor,
                                 onPick: { c in update { $0.color = c.simd3 } },
                                 help: "Any colour")
            }
            // Shape: the box is the default; any other glyph makes the file a landmark (both view modes).
            HStack(spacing: 6) {
                Text("Shape").font(.cadCaption).foregroundStyle(.secondary)
                Picker("", selection: Binding(get: { ov.shape }, set: { v in update { $0.shape = v } })) {
                    Text("Box (default)").tag(ShapeClass?.none)
                    ForEach(ShapeClass.allCases.filter { $0 != .prism && $0 != .octagon }, id: \.self) {
                        Text($0.label).tag(ShapeClass?.some($0))
                    }
                }
                .labelsHidden().pickerStyle(.menu).controlSize(.small)
                Spacer(minLength: 0)
            }
        }
    }
}

// The "Spray" section at the bottom of the file card: round color swatches on top, then a
// full-width initials field. Editing sprays live (the decal on the box updates as you type).
struct SpraySection: View {
    @ObservedObject var model: AppModel
    let path: String
    @State private var text = ""
    @State private var colorIndex = 0
    @State private var sprayWork: DispatchWorkItem?

    private var defaultInitials: String {
        String((path.split(separator: "/").last ?? "").prefix(2)).uppercased()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().overlay(Color.cardHairline)
            HStack {
                Text("SPRAY").font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(.secondary)
                MadeByBadge(model: model, key: "spray:\(path)")
                Spacer()
                if model.sprays[path] != nil {
                    Button { model.setSpray(path, nil); text = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.panelBody)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Clear spray")
                }
            }
            // The palette grid on top (same layout as MARK's, so the card reads as one system).
            LazyVGrid(columns: swatchGridColumns, alignment: .leading, spacing: 7) {
                ForEach(sprayRGB.indices, id: \.self) { i in
                    Circle()
                        .fill(sprayColor(i))
                        .frame(width: 18, height: 18)
                        .overlay(Circle().stroke(.white.opacity(colorIndex == i ? 0.95 : 0.25),
                                                 lineWidth: colorIndex == i ? 2.5 : 1))
                        .contentShape(Circle())
                        .onTapGesture { colorIndex = i; debouncedSpray() }
                }
            }
            // Full-width initials field below.
            TextField(defaultInitials, text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .frame(maxWidth: .infinity)
                .onChange(of: text) { _, v in
                    if v.count > 3 { text = String(v.prefix(3)) }
                    debouncedSpray()
                }
        }
        .onAppear { seed(path) }
        // The single card keeps its identity when it switches files — re-seed the fields so they
        // don't show (or worse, persist) the previous file's tag.
        .onChange(of: path) { _, p in seed(p) }
    }

    private func seed(_ p: String) {
        if let t = model.sprays[p] { text = t.text; colorIndex = t.colorIndex }
        else { text = ""; colorIndex = 0 }
    }

    // Debounce the live paint so a fresh texture is built once you pause, not on every keystroke.
    private func debouncedSpray() {
        sprayWork?.cancel()
        let p = path, t = text, ci = colorIndex
        let work = DispatchWorkItem {
            let initials = t.trimmingCharacters(in: .whitespaces)
            model.setSpray(p, initials.isEmpty ? nil : SprayTag(text: initials, colorIndex: ci))
        }
        sprayWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }
}
