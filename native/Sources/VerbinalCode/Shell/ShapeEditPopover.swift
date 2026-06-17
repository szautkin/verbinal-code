import SwiftUI

/// Per-instance shape/appearance editor, shown when you click a shape in the board's Edit mode.
/// Edits `legend.instanceOverrides[id]`; can also push the values up to the whole category, or clear.
struct ShapeEditPopover: View {
    @ObservedObject var model: AppModel
    let id: String
    let category: PrimitiveCategory
    let name: String
    var onClose: () -> Void

    private var ov: PrimitiveStyle { model.legend.instanceOverrides[id] ?? PrimitiveStyle() }
    private func update(_ f: (inout PrimitiveStyle) -> Void) { var s = ov; f(&s); model.setInstanceOverride(id, s) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(name).font(.system(size: 12, weight: .semibold, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button(action: onClose) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain)
            }
            Text("Override · \(category.label)").font(.system(size: 9)).foregroundStyle(.secondary)

            Picker("Shape", selection: Binding(get: { ov.shape }, set: { v in update { $0.shape = v } })) {
                Text("Default").tag(ShapeClass?.none)
                ForEach(ShapeClass.allCases, id: \.self) { Text($0.label).tag(ShapeClass?.some($0)) }
            }.pickerStyle(.menu).controlSize(.small)

            HStack(spacing: 8) {
                Toggle("Color", isOn: Binding(get: { ov.color != nil },
                                              set: { on in update { $0.color = on ? SIMD3(0.6, 0.6, 0.72) : nil } }))
                    .controlSize(.mini).font(.system(size: 11))
                if let c = ov.color {
                    ColorPicker("", selection: Binding(get: { c.swiftColor }, set: { v in update { $0.color = v.simd3 } })).labelsHidden()
                }
                Spacer()
            }
            slider("Roughness", \.roughness, BoardLegend.builtinMaterial(category).roughness, 0...1)
            slider("Metalness", \.metalness, BoardLegend.builtinMaterial(category).metalness, 0...1)
            slider("Height", \.heightScale, 1.0, 0.3...2.5)

            HStack {
                Button("Apply to all \(category.label)") {
                    model.setCategoryStyle(category, ov); model.clearInstanceOverride(id); onClose()
                }.controlSize(.small)
                Spacer()
                Button("Clear") { model.clearInstanceOverride(id); onClose() }.controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 250)
        .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.12)))
    }

    @ViewBuilder private func slider(_ label: String, _ key: WritableKeyPath<PrimitiveStyle, Float?>,
                                     _ deflt: Float, _ range: ClosedRange<Float>) -> some View {
        let cur = model.legend.instanceOverrides[id]?[keyPath: key] ?? deflt
        HStack(spacing: 6) {
            Text(label).font(.system(size: 10)).frame(width: 62, alignment: .leading)
            Slider(value: Binding(
                get: { Double(model.legend.instanceOverrides[id]?[keyPath: key] ?? deflt) },
                set: { v in model.legend.instanceOverrides[id, default: PrimitiveStyle()][keyPath: key] = Float(v) }),
                   in: Double(range.lowerBound)...Double(range.upperBound),
                   onEditingChanged: { editing in if !editing { model.commitLegend() } })
            Text(String(format: "%.2f", cur)).font(.system(size: 9, design: .monospaced)).frame(width: 30)
        }
    }
}
