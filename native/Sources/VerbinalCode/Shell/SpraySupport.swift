import SwiftUI
import simd

// A user "spray" tag on a file box: a few initials in a chosen color (graffiti-style),
// so files are recognizable at a glance. Persisted per repo path.
struct SprayTag: Codable, Equatable {
    var text: String
    var colorIndex: Int
}

// Graffiti palette to pick from.
let sprayColors: [Color] = [
    Color(red: 0.95, green: 0.25, blue: 0.25),   // red
    Color(red: 0.98, green: 0.60, blue: 0.15),   // orange
    Color(red: 0.97, green: 0.87, blue: 0.20),   // yellow
    Color(red: 0.35, green: 0.85, blue: 0.40),   // green
    Color(red: 0.30, green: 0.80, blue: 0.95),   // cyan
    Color(red: 0.95, green: 0.45, blue: 0.85),   // pink
    Color(red: 0.96, green: 0.96, blue: 0.96),   // white
]

func sprayColor(_ index: Int) -> Color { sprayColors[max(0, min(index, sprayColors.count - 1))] }

// Projects board world positions to screen points using the live camera, so spray tags can
// be drawn as SwiftUI overlays that track each box as the camera moves. Shared between the
// viewport (which sets camera + positions) and ContentView (which reads via a TimelineView).
final class BoardProbe {
    var camera: Camera?
    var filePositions: [String: SIMD3<Float>] = [:]

    func project(_ id: String, size: CGSize) -> CGPoint? {
        guard let cam = camera, let world = filePositions[id], size.width > 1, size.height > 1 else { return nil }
        let clip = cam.viewProjection(aspect: Float(size.width / size.height)) * SIMD4<Float>(world, 1)
        guard clip.w > 0 else { return nil }
        let nx = clip.x / clip.w, ny = clip.y / clip.w
        return CGPoint(x: (CGFloat(nx) * 0.5 + 0.5) * size.width,
                       y: (1 - (CGFloat(ny) * 0.5 + 0.5)) * size.height)
    }
}

// The graffiti label drawn on a box.
struct SprayLabel: View {
    let text: String
    let colorIndex: Int
    var body: some View {
        Text(text)
            .font(.system(size: 17, weight: .heavy, design: .rounded))
            .foregroundStyle(sprayColor(colorIndex))
            .shadow(color: .black.opacity(0.85), radius: 1)
            .shadow(color: .black.opacity(0.5), radius: 3)
            .rotationEffect(.degrees(-7))
    }
}

// The "Spray" section shown at the bottom of a file card: an initials field + color swatches.
struct SpraySection: View {
    @ObservedObject var model: AppModel
    let path: String
    @State private var text = ""

    private var defaultInitials: String {
        String((path.split(separator: "/").last ?? "").prefix(2)).uppercased()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().overlay(Color.white.opacity(0.08))
            HStack {
                Text("SPRAY").font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(.secondary)
                Spacer()
                if model.sprays[path] != nil {
                    Button { model.setSpray(path, nil) } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 11))
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Clear spray")
                }
            }
            HStack(spacing: 6) {
                TextField(defaultInitials, text: $text)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 52)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .onChange(of: text) { _, v in if v.count > 3 { text = String(v.prefix(3)) } }
                ForEach(sprayColors.indices, id: \.self) { i in
                    Circle()
                        .fill(sprayColors[i])
                        .frame(width: 16, height: 16)
                        .overlay(Circle().stroke(.white.opacity(model.sprays[path]?.colorIndex == i ? 0.95 : 0.25),
                                                 lineWidth: model.sprays[path]?.colorIndex == i ? 2 : 1))
                        .onTapGesture { spray(i) }
                }
            }
        }
        .onAppear { text = model.sprays[path]?.text ?? "" }
    }

    private func spray(_ colorIndex: Int) {
        let initials = text.trimmingCharacters(in: .whitespaces).isEmpty ? defaultInitials : text
        model.setSpray(path, SprayTag(text: initials, colorIndex: colorIndex))
    }
}
