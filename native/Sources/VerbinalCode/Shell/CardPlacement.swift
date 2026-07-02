import SwiftUI

/// Pure placement solver for the floating cards (pinned island/file cards + the hover cursor card):
/// given the anchor's screen point, the card's MEASURED size, and the viewport, pick the `.position`
/// CENTER that — in preference order above ▸ below ▸ right ▸ left — fits inside the viewport and does
/// NOT cover the anchor (the shape the card is about). Every candidate is clamped to the viewport
/// first, so "above but shifted sideways" wins over "centred but half off-screen"; if the card is so
/// big that every candidate covers the anchor, the least-covering one is used. Unit-tested.
enum CardPlacement {
    static func best(anchor: CGPoint, card: CGSize, viewport: CGSize,
                     gap: CGFloat = 26, margin: CGFloat = 10) -> CGPoint {
        guard viewport.width > 1, viewport.height > 1 else { return anchor }
        func clamp(_ p: CGPoint) -> CGPoint {
            let hw = card.width / 2 + margin, hh = card.height / 2 + margin
            return CGPoint(x: min(max(p.x, hw), max(viewport.width - hw, hw)),
                           y: min(max(p.y, hh), max(viewport.height - hh, hh)))
        }
        let candidates = [
            CGPoint(x: anchor.x, y: anchor.y - gap - card.height / 2),   // above (reads as a callout)
            CGPoint(x: anchor.x, y: anchor.y + gap + card.height / 2),   // below (anchor near the top edge)
            CGPoint(x: anchor.x + gap + card.width / 2, y: anchor.y),    // right
            CGPoint(x: anchor.x - gap - card.width / 2, y: anchor.y),    // left
        ].map(clamp)
        func covers(_ center: CGPoint) -> Bool {
            abs(anchor.x - center.x) < card.width / 2 + 6 && abs(anchor.y - center.y) < card.height / 2 + 6
        }
        if let free = candidates.first(where: { !covers($0) }) { return free }
        // A huge card in a tiny viewport: nothing avoids the anchor — take the farthest-away candidate.
        return candidates.max(by: {
            hypot($0.x - anchor.x, $0.y - anchor.y) < hypot($1.x - anchor.x, $1.y - anchor.y)
        }) ?? candidates[0]
    }
}

/// Measures its card content and positions it via `CardPlacement` — the shared chrome that keeps every
/// floating card fully on screen and off the shape it annotates. The optional tether draws from the
/// anchor toward the card so it still reads as anchored in 3-D even when the solver pushed it aside.
struct PlacedCard<Card: View>: View {
    let anchor: CGPoint
    let viewport: CGSize
    var tether: Color? = nil      // nil → no tether (the cursor hover card)
    @ViewBuilder let card: () -> Card

    @State private var size = CGSize(width: 260, height: 300)   // pre-measure guess; corrected on first layout

    var body: some View {
        let center = CardPlacement.best(anchor: anchor, card: size, viewport: viewport)
        ZStack(alignment: .topLeading) {
            if let tint = tether {
                TetherLine(from: anchor, to: center, tint: tint)
            }
            card()
                .background(GeometryReader { g in
                    Color.clear
                        .onAppear { size = g.size }
                        .onChange(of: g.size) { _, s in size = s }
                })
                .position(center)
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
                                                           y: from.y == to.y ? 0.5 : (from.y < to.y ? 0 : 1))),
                        lineWidth: 1.5)
            Circle().fill(tint).frame(width: 7, height: 7)
                .shadow(color: tint.opacity(0.9), radius: 6)
                .position(from)
        }
        .allowsHitTesting(false)
    }
}
