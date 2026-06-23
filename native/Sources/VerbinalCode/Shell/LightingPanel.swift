import SwiftUI

/// User control over EVERY scene light — the user explicitly asked to drive the lights themselves rather
/// than have them auto-set. Mode (headlight / studio / flat), the key light's POSITION (azimuth + elevation,
/// for studio) and brightness, the ambient/fill level, and the emissive GLOW (beacons + devnion screens —
/// set it to 0 to kill all bloom). All live + persisted via AppModel.
struct LightingPanel: View {
    @ObservedObject var model: AppModel

    private func slider(_ title: String, _ value: Float, _ range: ClosedRange<Float>, _ unit: String = "",
                        _ set: @escaping (Float) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.system(size: 11, weight: .medium))
                Spacer()
                Text(String(format: unit == "°" ? "%.0f%@" : "%.2f%@", value, unit))
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { Double(value) }, set: { set(Float($0)) }),
                   in: Double(range.lowerBound)...Double(range.upperBound))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Lighting").font(.system(size: 12, weight: .semibold))

            Picker("Mode", selection: Binding(get: { model.lightMode }, set: { model.setLightMode($0) })) {
                ForEach(LightMode.allCases, id: \.self) { Text($0.short).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()

            Group {
                slider("Key brightness", model.keyIntensity, 0...7) { model.setKeyIntensity($0) }
                slider("Key azimuth", model.keyAzimuthDeg, 0...360, "°") { model.setKeyAzimuth($0) }
                slider("Key elevation", model.keyElevationDeg, 5...88, "°") { model.setKeyElevation($0) }
            }
            .disabled(model.lightMode != .studio)
            .opacity(model.lightMode == .studio ? 1 : 0.45)
            if model.lightMode == .headlight {
                Text("Headlight follows the camera — the lit face is always toward you. Switch to Studio to place the key by hand.")
                    .font(.system(size: 9)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if model.lightMode == .flat {
                Text("Flat: directional light off — even, shadowless, everything visible.")
                    .font(.system(size: 9)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            Divider()
            slider("Ambient / fill", model.ambientLevel, 0...3) { model.setAmbientLevel($0) }
            slider("Glow", model.glowLevel, 0...1.5) { model.setGlowLevel($0) }
            Text("Glow = beacons + devnion screens. Set to 0 to remove all bloom / light blobs.")
                .font(.system(size: 9)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            Divider()
            slider("Label size", model.labelScale, 0.5...3.0, "×") { model.setLabelScale($0) }

            HStack {
                Spacer()
                Button("Reset") { model.resetLights() }.controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 280)
    }
}
