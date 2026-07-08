import SwiftUI

/// Pure placement solver for the floating cards (pinned island/file cards + the hover cursor card).
/// Eight candidate slots around the anchor are clamped into the viewport and SCORED by what they'd
/// cover: covering the anchor is a last resort, and every px² of overlap with an `avoid` rect (island
/// footprints, the toolbar strip, the minimap) costs — so the card lands over OPEN SEA next to the
/// shape, not on top of the island or the chrome. A `preferSlot` gets hysteresis so the card doesn't
/// hop between slots as the camera drifts. Unit-tested.
enum CardPlacement {
    /// Keep the previous slot unless a rival beats it by more than this much overlap (px²) — roughly
    /// a 90×90 patch. Prevents slot flapping during small camera moves.
    static let stickiness: CGFloat = 8000

    static func best(anchor: CGPoint, card: CGSize, viewport: CGSize,
                     avoid: [CGRect] = [], preferSlot: Int? = nil,
                     gap: CGFloat = 26, margin: CGFloat = 10) -> (center: CGPoint, slot: Int) {
        guard viewport.width > 1, viewport.height > 1 else { return (anchor, 0) }
        let hw = card.width / 2, hh = card.height / 2
        func clamp(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(max(p.x, hw + margin), max(viewport.width - hw - margin, hw + margin)),
                    y: min(max(p.y, hh + margin), max(viewport.height - hh - margin, hh + margin)))
        }
        let dx = gap + hw, dy = gap + hh
        let candidates: [CGPoint] = [
            // Ring 1 — hugging the anchor (preferred: the card reads as a callout on the shape)…
            CGPoint(x: anchor.x, y: anchor.y - dy),        // 0 above (the classic callout)
            CGPoint(x: anchor.x, y: anchor.y + dy),        // 1 below
            CGPoint(x: anchor.x + dx, y: anchor.y),        // 2 right
            CGPoint(x: anchor.x - dx, y: anchor.y),        // 3 left
            CGPoint(x: anchor.x + dx, y: anchor.y - dy),   // 4 up-right
            CGPoint(x: anchor.x - dx, y: anchor.y - dy),   // 5 up-left
            CGPoint(x: anchor.x + dx, y: anchor.y + dy),   // 6 down-right
            CGPoint(x: anchor.x - dx, y: anchor.y + dy),   // 7 down-left
            // …ring 2 — the viewport edges (a big island can occlude the WHOLE near ring; the open sea
            // is usually at an edge, and the tether keeps the card readable as anchored from afar).
            CGPoint(x: hw + margin, y: anchor.y),                       // 8 left edge
            CGPoint(x: viewport.width - hw - margin, y: anchor.y),      // 9 right edge
            CGPoint(x: anchor.x, y: hh + margin),                       // 10 top edge
            CGPoint(x: anchor.x, y: viewport.height - hh - margin),     // 11 bottom edge
        ].map(clamp)
        func rect(_ c: CGPoint) -> CGRect {
            CGRect(x: c.x - hw, y: c.y - hh, width: card.width, height: card.height)
        }
        func score(_ i: Int) -> CGFloat {
            let r = rect(candidates[i])
            var s = CGFloat(i) * 40                                     // mild preference: above ▸ below ▸ sides ▸ diagonals
            if r.insetBy(dx: -6, dy: -6).contains(anchor) { s += 1_000_000 }   // never cover the shape unless nothing else fits
            for a in avoid {
                let ix = r.intersection(a)
                if !ix.isNull { s += ix.width * ix.height }             // occlusion cost: islands + chrome
            }
            return s
        }
        let scores = (0..<candidates.count).map(score)
        var bestSlot = scores.indices.min(by: { scores[$0] < scores[$1] }) ?? 0
        if let p = preferSlot, candidates.indices.contains(p),
           scores[p] - scores[bestSlot] <= Self.stickiness {            // hysteresis: the old slot holds on
            bestSlot = p
        }
        return (candidates[bestSlot], bestSlot)
    }
}

/// Measures its card content and positions it via `CardPlacement` — the shared chrome that keeps every
/// floating card fully on screen and off the shape it annotates. The optional tether draws from the
/// anchor toward the card so it still reads as anchored in 3-D even when the solver pushed it aside.
struct PlacedCard<Card: View>: View {
    let anchor: CGPoint
    let viewport: CGSize
    var avoid: [CGRect] = []      // screen rects the card should stay off (island footprints, chrome)
    var tether: Color? = nil      // nil → no tether (the cursor hover card)
    @ViewBuilder let card: () -> Card

    @State private var size = CGSize(width: 260, height: 300)   // pre-measure guess; corrected on first layout
    @State private var slotBox = SlotBox()                       // sticky slot memory (no re-render on write)
    final class SlotBox { var slot: Int? }

    var body: some View {
        let placed = CardPlacement.best(anchor: anchor, card: size, viewport: viewport,
                                        avoid: avoid, preferSlot: slotBox.slot)
        let _ = (slotBox.slot = placed.slot)
        ZStack(alignment: .topLeading) {
            if let tint = tether {
                TetherLine(from: anchor, to: placed.center, tint: tint)
            }
            card()
                .background(GeometryReader { g in
                    Color.clear
                        .onAppear { size = g.size }
                        .onChange(of: g.size) { _, s in size = s }
                })
                .position(placed.center)
        }
    }
}

/// A glowing projection beam from the anchor toward its card — a bright node ON the anchor, a line that
/// fades as it travels. (The straight-up-only version left the beam pointing at nothing whenever the
/// placement solver moved the card sideways.)
struct TetherLine: View {
    let from: CGPoint
    let to: CGPoint
    let tint: Color

    var body: some View {
        ZStack {
            Path { p in p.move(to: from); p.addLine(to: to) }
                .stroke(LinearGradient(colors: [tint.opacity(0.8), tint.opacity(0.05)],
                                       startPoint: UnitPoint(x: from.x == to.x ? 0.5 : (from.x < to.x ? 0 : 1),
                                                             y: from.y == to.y ? 0.5 : (from.y < to.y ? 0 : 1)),
                                       endPoint: UnitPoint(x: from.x == to.x ? 0.5 : (from.x < to.x ? 1 : 0),
                                                           y: from.y == to.y ? 0.5 : (from.y < to.y ? 1 : 0))),   // INVERSE of startPoint.y — a vertical tether must gradient
                        lineWidth: 1.5)
            Circle().fill(tint).frame(width: 7, height: 7)
                .shadow(color: tint.opacity(0.9), radius: 6)
                .position(from)
        }
        .allowsHitTesting(false)
    }
}
