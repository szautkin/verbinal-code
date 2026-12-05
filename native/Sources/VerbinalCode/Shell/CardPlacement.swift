import SwiftUI

/// Pure placement solver for the floating cards (pinned island/file cards + the hover cursor card).
///
/// QA4-04: a card hung far below its island on a long tether, under the walk-through bar, and cut off. Now:
/// - **bounds are a hard limit** — the board's safe area, on both axes;
/// - **chrome is never covered** — the status column, the key, the walk-through bar, the minimap, at their real frames
///   (a slot that would sit on one is nudged clear of it first);
/// - **near first** — every point of distance from the anchor costs, so covering a little of another island beats
///   crossing the board; its OWN island costs more to cover than another's; the anchor itself is never covered;
/// - below, then above, then the sides (a card too tall for below flips); a held slot has hysteresis, so the card
///   doesn't hop as the camera drifts. Unit-tested.
enum CardPlacement {
    /// Keep the previous slot unless a rival beats it by more than this (about 120 pt of distance).
    static let stickiness: CGFloat = 3000
    /// What each thing costs: a point of distance from the anchor; a square point of another island covered; of the
    /// card's own island covered. Chrome and the anchor are effectively forbidden.
    /// (Its own island's box is coarse — a projected bounding box, empty corners and all — and fills the view when the
    /// island is in focus, so covering some of it must not send the card across the board.)
    static let perPoint: CGFloat = 25, perOtherIsland: CGFloat = 0.03, perOwnIsland: CGFloat = 0.06
    static let chromeCost: CGFloat = 1e8, anchorCost: CGFloat = 1e7

    static func best(anchor: CGPoint, card: CGSize, viewport: CGSize, bounds: CGRect? = nil,
                     chrome: [CGRect] = [], own: CGRect? = nil, avoid: [CGRect] = [], preferSlot: Int? = nil,
                     gap: CGFloat = 18, margin: CGFloat = 10) -> (center: CGPoint, slot: Int) {
        guard viewport.width > 1, viewport.height > 1 else { return (anchor, 0) }
        let area = bounds ?? CGRect(origin: .zero, size: viewport).insetBy(dx: margin, dy: margin)
        let hw = card.width / 2, hh = card.height / 2
        func clamp(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(max(p.x, area.minX + hw), max(area.maxX - hw, area.minX + hw)),
                    y: min(max(p.y, area.minY + hh), max(area.maxY - hh, area.minY + hh)))
        }
        func rect(_ c: CGPoint) -> CGRect { CGRect(x: c.x - hw, y: c.y - hh, width: card.width, height: card.height) }
        // Directions, in order of preference: below, above, right, left, then the diagonals.
        let dirs: [(CGFloat, CGFloat)] = [(0, 1), (0, -1), (1, 0), (-1, 0), (1, 1), (-1, 1), (1, -1), (-1, -1)]
        var raw: [CGPoint] = []
        for far in [CGFloat(0), 120] {   // hugging the anchor, then a step further out
            for (x, y) in dirs { raw.append(CGPoint(x: anchor.x + x * (gap + hw + far), y: anchor.y + y * (gap + hh + far))) }
        }
        raw += [CGPoint(x: area.minX + hw, y: anchor.y), CGPoint(x: area.maxX - hw, y: anchor.y),   // the edges, last
                CGPoint(x: anchor.x, y: area.minY + hh), CGPoint(x: anchor.x, y: area.maxY - hh)]
        // Each slot clamped into the safe area — and, where it would sit on chrome, nudged clear of it (above, below or
        // beside the piece it hits, whichever is nearest and still inside).
        var candidates: [(center: CGPoint, slot: Int)] = []
        for (i, p) in raw.enumerated() {
            let c = clamp(p)
            candidates.append((c, i * 10))
            guard let hit = chrome.first(where: { rect(c).intersects($0) }) else { continue }
            let nudges = [CGPoint(x: c.x, y: hit.minY - hh - 6), CGPoint(x: c.x, y: hit.maxY + hh + 6),
                          CGPoint(x: hit.minX - hw - 6, y: c.y), CGPoint(x: hit.maxX + hw + 6, y: c.y)]
            for (k, n) in nudges.enumerated() { candidates.append((clamp(n), i * 10 + k + 1)) }
        }
        func covered(_ r: CGRect, _ a: CGRect) -> CGFloat {
            let ix = r.intersection(a)
            return ix.isNull ? 0 : ix.width * ix.height
        }
        func score(_ c: (center: CGPoint, slot: Int)) -> CGFloat {
            let r = rect(c.center)
            var s = CGFloat(c.slot / 10) * 4   // a whisper of preference by direction
            if r.insetBy(dx: -6, dy: -6).contains(anchor) { s += anchorCost }
            for ch in chrome { s += covered(r, ch) * chromeCost }
            if let own { s += covered(r, own) * perOwnIsland }
            for a in avoid where a != own { s += covered(r, a) * perOtherIsland }
            let dx = max(r.minX - anchor.x, 0, anchor.x - r.maxX), dy = max(r.minY - anchor.y, 0, anchor.y - r.maxY)
            return s + (dx * dx + dy * dy).squareRoot() * perPoint
        }
        let scores = candidates.map(score)
        var best = scores.indices.min(by: { scores[$0] < scores[$1] }) ?? 0
        if let p = preferSlot, let held = candidates.firstIndex(where: { $0.slot == p }),
           scores[held] - scores[best] <= stickiness {                  // hysteresis: the old slot holds on
            best = held
        }
        return candidates[best]
    }
}

/// Measures its card content and positions it via `CardPlacement` — the shared chrome that keeps every
/// floating card fully on screen and off the shape it annotates. The optional tether draws from the
/// anchor toward the card so it still reads as anchored in 3-D even when the solver pushed it aside.
struct PlacedCard<Card: View>: View {
    let anchor: CGPoint
    let viewport: CGSize
    var bounds: CGRect? = nil     // the board's safe area (A1); nil → the viewport less a margin
    var chrome: [CGRect] = []     // the board's own controls, never covered (status column, key, bar, minimap)
    var own: CGRect? = nil        // the island the card is about: covered only as a last resort
    var avoid: [CGRect] = []      // other islands: covered a little rather than crossing the board
    var roomHeight: CGFloat? = nil // the tallest the card may be: the free band between the board's top and bottom chrome
    var tether: Color? = nil      // nil → no tether (the cursor hover card)
    @ViewBuilder let card: () -> Card

    @State private var size: CGSize?                             // measured; nothing is shown until it is (A2)
    @State private var slotBox = SlotBox()                       // sticky slot memory (no re-render on write)
    final class SlotBox { var slot: Int? }

    private var area: CGRect { bounds ?? CGRect(origin: .zero, size: viewport).insetBy(dx: 10, dy: 10) }


    var body: some View {
        // The card leans in 3-D (HoloPanel's tilt and yaw), so it draws a few percent beyond its layout box: placed
        // with that room, its drawn edge stays inside the safe area too.
        let measured = (size ?? CGSize(width: 260, height: 300)).applying(CGAffineTransform(scaleX: 1.06, y: 1.06))
        let placed = CardPlacement.best(anchor: anchor, card: measured, viewport: viewport, bounds: area,
                                        chrome: chrome, own: own, avoid: avoid, preferSlot: slotBox.slot)
        let _ = (slotBox.slot = placed.slot)
        ZStack(alignment: .topLeading) {
            if let tint = tether, size != nil {
                TetherLine(from: anchor, to: placed.center, tint: tint)
            }
            card()
                // Never taller than the safe area (QA4-04: a 600-pt card in a short board ran off its bottom) — the
                // card is told the room there is, and a pinned card scrolls its lower part when it needs to.
                .environment(\.cardRoomHeight, max(min(roomHeight ?? area.height, area.height), 120))
                .background(GeometryReader { g in
                    Color.clear
                        .onAppear { size = g.size }
                        .onChange(of: g.size) { _, s in size = s }
                })
                .opacity(size == nil ? 0 : 1)   // placed at its measured size, never a guess (A2)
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

/// The height a floating card may take — the board's safe area (QA4-04). A card taller than this scrolls its lower part.
private struct CardRoomHeightKey: EnvironmentKey { static let defaultValue: CGFloat? = nil }
extension EnvironmentValues {
    var cardRoomHeight: CGFloat? {
        get { self[CardRoomHeightKey.self] }
        set { self[CardRoomHeightKey.self] = newValue }
    }
}
