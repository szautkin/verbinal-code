import SwiftUI
import simd

// A user "spray" tag on a file box: a few initials in a chosen color (graffiti-style),
// rendered as a painted decal on the box's top face. Persisted per repo.
struct SprayTag: Codable, Equatable {
    var text: String
    var colorIndex: Int
}

// Graffiti palette — the single RGB source of truth (shared by the SwiftUI swatches and the
// Metal texture generator). Linear-ish sRGB components.
let sprayRGB: [SIMD3<Float>] = [
    SIMD3<Float>(0.95, 0.25, 0.25),   // red
    SIMD3<Float>(0.98, 0.60, 0.15),   // orange
    SIMD3<Float>(0.97, 0.87, 0.20),   // yellow
    SIMD3<Float>(0.35, 0.85, 0.40),   // green
    SIMD3<Float>(0.30, 0.80, 0.95),   // cyan
    SIMD3<Float>(0.95, 0.45, 0.85),   // pink
    SIMD3<Float>(0.96, 0.96, 0.96),   // white
]

func sprayRGBclamped(_ index: Int) -> SIMD3<Float> { sprayRGB[max(0, min(index, sprayRGB.count - 1))] }
func sprayColor(_ index: Int) -> Color {
    let c = sprayRGBclamped(index)
    return Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
}

// The "Spray" section at the bottom of the file card: round color swatches on top, then a
// full-width initials field. Editing sprays live (the decal on the box updates as you type).
struct SpraySection: View {
    @ObservedObject var model: AppModel
    let path: String
    @State private var text = ""
    @State private var colorIndex = 0

    private var defaultInitials: String {
        String((path.split(separator: "/").last ?? "").prefix(2)).uppercased()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().overlay(Color.white.opacity(0.08))
            HStack {
                Text("SPRAY").font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(.secondary)
                Spacer()
                if model.sprays[path] != nil {
                    Button { model.setSpray(path, nil); text = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 11))
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Clear spray")
                }
            }
            // Round colors on top.
            HStack(spacing: 10) {
                ForEach(sprayRGB.indices, id: \.self) { i in
                    Circle()
                        .fill(sprayColor(i))
                        .frame(width: 18, height: 18)
                        .overlay(Circle().stroke(.white.opacity(colorIndex == i ? 0.95 : 0.25),
                                                 lineWidth: colorIndex == i ? 2.5 : 1))
                        .contentShape(Circle())
                        .onTapGesture { colorIndex = i; spray() }
                }
            }
            // Full-width initials field below.
            TextField(defaultInitials, text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .frame(maxWidth: .infinity)
                .onChange(of: text) { _, v in
                    if v.count > 3 { text = String(v.prefix(3)) }
                    spray()
                }
        }
        .onAppear {
            if let t = model.sprays[path] { text = t.text; colorIndex = t.colorIndex }
        }
    }

    private func spray() {
        let initials = text.trimmingCharacters(in: .whitespaces)
        if initials.isEmpty {
            model.setSpray(path, nil)
        } else {
            model.setSpray(path, SprayTag(text: initials, colorIndex: colorIndex))
        }
    }
}
