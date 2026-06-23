import SwiftUI

/// The "Legend" tab: edit how each code primitive (function / file / module / package) is rendered —
/// 3D shape, color, material (roughness/metalness), height. Per-category here; per-instance overrides
/// come from the board's shape-edit mode. Persisted per repo (AppModel.legend).
struct LegendPanel: View {
    @ObservedObject var model: AppModel

    private var topDirs: [String] {
        guard let repo = model.repo else { return [] }
        var seen = Set<String>(); var out: [String] = []
        for f in repo.files where f.path.contains("/") {
            let d = String(f.path.prefix(while: { $0 != "/" }))
            if seen.insert(d).inserted { out.append(d) }
        }
        return out.sorted()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("How each code primitive is drawn. Edits apply to the whole category and are saved per repo. Click a shape on the board (Edit mode) to override just one.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 10)

                ForEach(PrimitiveCategory.allCases, id: \.self) { cat in
                    categoryEditor(cat)
                    Divider().padding(.vertical, 8)
                }
                functionTypesSection
                Divider().padding(.vertical, 8)
                modulesSection
                Button(role: .destructive) { model.resetLegend() } label: {
                    Label("Reset legend to defaults", systemImage: "arrow.uturn.backward")
                }
                .controlSize(.small)
                .padding(.top, 6)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(red: 0.11, green: 0.12, blue: 0.14))
    }

    @ViewBuilder private func categoryEditor(_ cat: PrimitiveCategory) -> some View {
        let style = model.legend.categories[cat]
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(cat.label).font(.system(size: 12, weight: .semibold, design: .monospaced))
                Spacer()
                Toggle("", isOn: Binding(
                    get: { style != nil },
                    set: { on in
                        if on {
                            let m = BoardLegend.builtinMaterial(cat)
                            model.setCategoryStyle(cat, PrimitiveStyle(roughness: m.roughness, metalness: m.metalness, heightScale: 1))
                        } else { model.clearCategoryStyle(cat) }
                    }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                    .help("Customize this category")
            }
            if let s = style {
                Picker("Shape", selection: Binding(
                    get: { s.shape },
                    set: { var n = s; n.shape = $0; model.setCategoryStyle(cat, n) })) {
                        Text("Default").tag(ShapeClass?.none)
                        ForEach(ShapeClass.allCases, id: \.self) { Text($0.label).tag(ShapeClass?.some($0)) }
                    }
                    .pickerStyle(.menu).controlSize(.small)

                HStack(spacing: 8) {
                    Toggle("Color", isOn: Binding(
                        get: { s.color != nil },
                        set: { on in var n = s; n.color = on ? SIMD3(0.55, 0.6, 0.7) : nil; model.setCategoryStyle(cat, n) }))
                        .controlSize(.mini).font(.system(size: 11))
                    if let col = s.color {
                        ColorPicker("", selection: Binding(
                            get: { col.swiftColor },
                            set: { var n = s; n.color = $0.simd3; model.setCategoryStyle(cat, n) }))
                            .labelsHidden()
                    }
                    Spacer()
                }
                matSlider("Roughness", cat, \.roughness, BoardLegend.builtinMaterial(cat).roughness, 0...1)
                matSlider("Metalness", cat, \.metalness, BoardLegend.builtinMaterial(cat).metalness, 0...1)
                matSlider("Height", cat, \.heightScale, 1.0, 0.3...2.5)
            }
        }
    }

    // Slider that previews live (mutates the legend directly) and rebuilds the board on release.
    @ViewBuilder private func matSlider(_ label: String, _ cat: PrimitiveCategory,
                                        _ key: WritableKeyPath<PrimitiveStyle, Float?>, _ deflt: Float,
                                        _ range: ClosedRange<Float>) -> some View {
        let current = model.legend.categories[cat]?[keyPath: key] ?? deflt
        HStack(spacing: 6) {
            Text(label).font(.system(size: 10)).frame(width: 64, alignment: .leading)
            Slider(value: Binding(
                get: { Double(model.legend.categories[cat]?[keyPath: key] ?? deflt) },
                set: { model.legend.categories[cat]?[keyPath: key] = Float($0) }),
                   in: Double(range.lowerBound)...Double(range.upperBound),
                   onEditingChanged: { editing in if !editing { model.commitLegend() } })
            Text(String(format: "%.2f", current)).font(.system(size: 9, design: .monospaced)).frame(width: 32)
        }
    }

    @ViewBuilder private var modulesSection: some View {
        if !topDirs.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("3D module containers").font(.system(size: 11, weight: .semibold, design: .monospaced))
                Text("Promote a directory to a tinted platform under its files.")
                    .font(.system(size: 9)).foregroundStyle(.secondary)
                ForEach(topDirs, id: \.self) { dir in
                    Toggle(isOn: Binding(
                        get: { model.legend.promotedDirs.contains(dir) },
                        set: { model.setDirectoryPromoted(dir, $0) })) {
                            Text(dir).font(.system(size: 11, design: .monospaced))
                        }
                        .controlSize(.small)
                }
            }
            Divider().padding(.vertical, 8)
        }
    }

    // Function TYPES — a tier under the Functions category: per kind (colour families) + per construct role
    // (recovered architectural roles). Each row assigns just a shape + colour; material/height stay at the
    // category level. Collapsed by default so the panel stays light. Resolution: instance > construct > kind
    // > category > built-in.
    @ViewBuilder private var functionTypesSection: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 5) {
                Text("By KIND — the colour-coded families. Assign a shape and/or colour; blank = the built-in.")
                    .font(.system(size: 9)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(FunctionKind.allCases, id: \.self) { k in
                    let g = glyphStyle(for: k)
                    subStyleRow(k.label, builtinShape: g.shape, builtinColor: g.color,
                                style: model.legend.functionKindStyles[k]) { model.setFunctionKindStyle(k, $0) }
                }
                Divider().padding(.vertical, 4)
                Text("By CONSTRUCT ROLE — recovered roles (these drive a function's shape when the classifier is confident).")
                    .font(.system(size: 9)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(Construct.allCases.filter { $0 != .plain }, id: \.self) { c in
                    subStyleRow(c.label, builtinShape: c.shape, builtinColor: nil,
                                style: model.legend.constructStyles[c]) { model.setConstructStyle(c, $0) }
                }
            }
            .padding(.top, 4)
        } label: {
            Text("Function types").font(.system(size: 12, weight: .semibold, design: .monospaced))
        }
    }

    // One compact type row: a shape menu (Default = the built-in) + a colour well (a faint swatch of the
    // built-in hue toggles it on; ✗ clears back to inherit). `set(nil-or-empty)` drops the entry (AppModel).
    @ViewBuilder private func subStyleRow(_ title: String, builtinShape: ShapeClass, builtinColor: SIMD3<Float>?,
                                          style: PrimitiveStyle?, set: @escaping (PrimitiveStyle?) -> Void) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 10, design: .monospaced)).frame(width: 88, alignment: .leading).lineLimit(1)
            Picker("", selection: Binding(
                get: { style?.shape },
                set: { sh in var n = style ?? PrimitiveStyle(); n.shape = sh; set(n) })) {
                    Text("• \(builtinShape.label)").tag(ShapeClass?.none)
                    ForEach(ShapeClass.allCases, id: \.self) { Text($0.label).tag(ShapeClass?.some($0)) }
                }
                .labelsHidden().pickerStyle(.menu).controlSize(.mini).frame(width: 108)
            if let col = style?.color {
                ColorPicker("", selection: Binding(
                    get: { col.swiftColor },
                    set: { c in var n = style ?? PrimitiveStyle(); n.color = c.simd3; set(n) }))
                    .labelsHidden()
                Button { var n = style ?? PrimitiveStyle(); n.color = nil; set(n) } label: {
                    Image(systemName: "xmark.circle.fill")
                }.buttonStyle(.borderless).controlSize(.mini).help("Clear color → inherit")
            } else {
                Button {
                    var n = style ?? PrimitiveStyle(); n.color = builtinColor ?? SIMD3<Float>(0.6, 0.62, 0.7); set(n)
                } label: {
                    Circle().fill((builtinColor ?? SIMD3<Float>(0.5, 0.5, 0.55)).swiftColor)
                        .frame(width: 13, height: 13)
                        .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                        .opacity(builtinColor == nil ? 0.4 : 0.75)
                }.buttonStyle(.borderless).help("Assign a color")
            }
            Spacer(minLength: 0)
        }
    }
}

extension SIMD3 where Scalar == Float {
    var swiftColor: Color { Color(.sRGB, red: Double(x), green: Double(y), blue: Double(z)) }
}
extension Color {
    var simd3: SIMD3<Float> {
        let ns = NSColor(self).usingColorSpace(.sRGB) ?? NSColor.gray
        return SIMD3(Float(ns.redComponent), Float(ns.greenComponent), Float(ns.blueComponent))
    }
}
