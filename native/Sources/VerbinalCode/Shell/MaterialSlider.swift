import SwiftUI

/// One labeled slider used across the editor panels. A faithful superset of the three copy-pasted
/// slider builders it replaces, so each call site keeps its exact binding, format, label/readout widths,
/// and onEditingChanged semantics.
///
/// `.inline` = Legend / Shape rows (label · slider · readout on one line; commit on release).
/// `.stacked` = Lighting panel (label + readout above the slider; live, no release commit).
struct MaterialSlider: View {
    enum Layout { case inline, stacked }

    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var layout: Layout = .inline
    var labelWidth: CGFloat = 64
    var readoutWidth: CGFloat = 32
    var format: String = "%.2f"
    var onEditingChanged: ((Bool) -> Void)? = nil

    var body: some View {
        switch layout {
        case .inline:
            HStack(spacing: 6) {
                Text(title).font(.system(size: 10)).frame(width: labelWidth, alignment: .leading)
                Slider(value: $value, in: range, onEditingChanged: { onEditingChanged?($0) })
                Text(String(format: format, value)).font(.system(size: 9, design: .monospaced)).frame(width: readoutWidth)
            }
        case .stacked:
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(title).font(.panelControlLabel)
                    Spacer()
                    Text(String(format: format, value)).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                }
                Slider(value: $value, in: range, onEditingChanged: { onEditingChanged?($0) })
            }
        }
    }
}
