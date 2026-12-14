import SwiftUI

/// The day's last habit: every card comes apart into its own squares, they
/// gather into one mandala of squares, hold, and drop back where they came
/// from. ContentView dissolves and re-forms the real cards underneath.
struct Finale {
    /// `days`: the last 28, oldest first.
    struct Card { let id: UUID; let progress: Double; let days: [Bool] }

    /// A spot on the mandala's grid, in squares from the centre.
    struct Spot: Equatable { let x: Int; let y: Int }

    /// One week of one habit: a square ring of the mandala.
    struct Ring: Equatable {
        let card: Int
        /// Seven days, oldest first.
        let done: [Bool]
        let progress: Double
    }

    let cards: [Card]
    /// Oldest week in the centre, newest at the edge.
    let rings: [Ring]
    /// Where each card's 28 squares go, in the card's own order (cell 0 is today).
    let targets: [[Spot]]
    let start = Date()

    static let gather = 0.95
    static let hold = 2.0
    static let fall = 0.75
    static var total: Double { gather + hold + fall }
    /// Past this the squares get too small to read.
    static let maxRings = 20

    init(cards: [Card]) {
        self.cards = cards
        let rings = (0..<4).flatMap { week in
            cards.indices.map { c in
                Ring(card: c, done: Array(cards[c].days[(week * 7)..<(week * 7 + 7)]), progress: cards[c].progress)
            }
        }
        self.rings = Array(rings.filter { $0.done.contains(true) }.suffix(Self.maxRings))

        // Done squares land on their own habit's lit squares, the rest on unlit ones
        var lit = [[Spot]](repeating: [], count: cards.count)
        var unlit: [Spot] = []
        for k in self.rings.indices {
            for spot in Self.ring(k + 1) {
                if Self.isLit(spot, ring: k + 1, done: self.rings[k].done) {
                    lit[self.rings[k].card].append(spot)
                } else {
                    unlit.append(spot)
                }
            }
        }
        let anyLit = lit.flatMap { $0 }
        targets = cards.indices.map { c in
            let days = cards[c].days
            let doneCount = days.filter { $0 }.count
            var done = 0, open = 0
            return (0..<days.count).map { cell in
                let isDone = days[days.count - 1 - cell]
                let pool = isDone ? (lit[c].isEmpty ? anyLit : lit[c]) : unlit
                let n = isDone ? done : open
                let of = isDone ? doneCount : days.count - doneCount
                if isDone { done += 1 } else { open += 1 }
                guard !pool.isEmpty else { return Spot(x: 0, y: 0) }
                return pool[n * pool.count / max(1, of)]
            }
        }
    }

    /// The squares `r` steps out from the centre, as a square ring.
    static func ring(_ r: Int) -> [Spot] {
        guard r > 0 else { return [Spot(x: 0, y: 0)] }
        var out: [Spot] = []
        for x in -r...r { out.append(Spot(x: x, y: -r)); out.append(Spot(x: x, y: r)) }
        for y in (-r + 1)..<r { out.append(Spot(x: -r, y: y)); out.append(Spot(x: r, y: y)) }
        return out
    }

    /// The week runs from the middle of each side to the corner and back,
    /// mirrored eight ways. Odd rings run the other way, so rings interlock.
    static func isLit(_ spot: Spot, ring r: Int, done: [Bool]) -> Bool {
        let along = min(abs(spot.x), abs(spot.y))   // 0 mid-side ... r at the corner
        var lo = along * 7 / (r + 1)
        var hi = max(lo + 1, (along + 1) * 7 / (r + 1))
        if r % 2 == 1 { (lo, hi) = (7 - hi, 7 - lo) }
        let count = done[lo..<hi].filter { $0 }.count
        return count * 2 >= hi - lo
    }
}

/// Where each card is on screen. A plain class: frames change on every
/// scroll and nothing should redraw for it.
final class CardFrames {
    var frames: [UUID: CGRect] = [:]
}

struct FinaleView: View {
    let finale: Finale
    let frames: CardFrames

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .global).origin
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height * 0.45)
            // Few rings are drawn large, like a card's own squares
            let pitch = geo.size.width * 0.96 / CGFloat(2 * max(finale.rings.count, 8) + 1)
            let reach = (CGFloat(finale.rings.count) + 0.5) * pitch
            TimelineView(.animation) { timeline in
                let t = timeline.date.timeIntervalSince(finale.start)
                let shown = Self.ramp(t, from: Finale.gather - 0.25, over: 0.4)
                    * (1 - Self.ramp(t, from: Finale.gather + Finale.hold - 0.25, over: 0.3))
                ZStack {
                    Color.black.opacity(0.55 * Self.ramp(t, from: 0.2, over: 0.5)
                                        * (1 - Self.ramp(t, from: Finale.gather + Finale.hold, over: 0.5)))
                    FinaleMandala(rings: finale.rings, pitch: pitch)
                        .equatable()
                        .frame(width: reach * 2, height: reach * 2)
                        .opacity(shown)
                        .position(center)
                    Text("ALL DONE TODAY")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .tracking(3)
                        .foregroundStyle(.white.opacity(0.85 * shown))
                        .position(x: center.x, y: center.y + reach + 34)
                    Canvas { context, _ in
                        drawSquares(context, t: t, shown: shown, origin: origin, center: center, pitch: pitch)
                    }
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func drawSquares(_ context: GraphicsContext, t: Double, shown: Double, origin: CGPoint, center: CGPoint, pitch: CGFloat) {
        var context = context
        var i = 0
        for (c, card) in finale.cards.enumerated() {
            guard let frame = frames.frames[card.id] else { continue }
            // The same grid the card draws: 7 across, 3pt apart, 12pt in
            let width = frame.width - 24
            let dot = floor((width - 18) / 7)
            let left = frame.minX + 12 + (width - dot * 7 - 18) / 2
            let top = frame.maxY - 12 - width / 1.78
            let color = HabitPalette.color(card.progress)
            for cell in 0..<HabitMath.gridDays {
                defer { i += 1 }
                let home = CGPoint(x: left + CGFloat(cell % 7) * (dot + 3) + dot / 2 - origin.x,
                                   y: top + CGFloat(cell / 7) * (dot + 3) + dot / 2 - origin.y)
                let spot = finale.targets[c][cell]
                let target = CGPoint(x: center.x + CGFloat(spot.x) * pitch, y: center.y + CGFloat(spot.y) * pitch)
                let chance = Self.chance(i)
                let done = card.days[HabitMath.gridDays - 1 - cell]  // cell 0 is today
                let went = Self.ease(Self.ramp(t, from: 0.15 + chance * 0.25, over: 0.55))
                // Dropped, not drawn back: it speeds up all the way down
                let fell = Self.ramp(t, from: Finale.gather + Finale.hold + chance * 0.15, over: 0.5)
                let back = fell * fell
                let away = went * (1 - back)

                let swing = sin(went * .pi) * 46 * (chance - 0.5) * (back > 0 ? 0 : 1)
                let at = CGPoint(x: home.x + (target.x - home.x) * away + swing,
                                 y: home.y + (target.y - home.y) * away - swing)
                let size = dot + (FinaleMandala.side(pitch) - dot) * away
                // In as the card breaks up, out as it re-forms
                // An open square is see-through: over the mandala's own it would show twice
                context.opacity = Self.ramp(t, from: 0.1, over: 0.2) * (1 - Self.ramp(fell, from: 0.85, over: 0.15))
                    * (done ? 1 : 1 - shown)
                context.fill(Path(roundedRect: CGRect(x: at.x - size / 2, y: at.y - size / 2, width: size, height: size), cornerRadius: 2),
                             with: .color(HabitPalette.cell(filled: done, isToday: false, notStarted: false, color: color)))
            }
        }
    }

    private static func ramp(_ t: Double, from start: Double, over length: Double) -> Double {
        max(0, min(1, (t - start) / length))
    }
    private static func ease(_ t: Double) -> Double { t * t * (3 - 2 * t) }
    private static func chance(_ i: Int) -> Double {
        let x = sin(Double(i) * 12.9898) * 43758.5453
        return x - floor(x)
    }
}

/// Flat squares on a grid, like a card's: one square ring for each week.
/// The centre square is today, in gold.
private struct FinaleMandala: View, Equatable {
    let rings: [Finale.Ring]
    let pitch: CGFloat

    /// A square's side, with the same share of gap as a card's grid.
    static func side(_ pitch: CGFloat) -> CGFloat { pitch * 0.84 }

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let side = Self.side(pitch)
            let corner = min(2, side * 0.2)
            func square(_ spot: Finale.Spot) -> Path {
                Path(roundedRect: CGRect(x: center.x + CGFloat(spot.x) * pitch - side / 2,
                                         y: center.y + CGFloat(spot.y) * pitch - side / 2,
                                         width: side, height: side), cornerRadius: corner)
            }
            context.fill(square(Finale.Spot(x: 0, y: 0)), with: .color(HabitPalette.gold))
            for (k, ring) in rings.enumerated() {
                let color = HabitPalette.color(ring.progress)
                var lit = Path(), unlit = Path()
                for spot in Finale.ring(k + 1) {
                    if Finale.isLit(spot, ring: k + 1, done: ring.done) {
                        lit.addPath(square(spot))
                    } else {
                        unlit.addPath(square(spot))
                    }
                }
                context.fill(unlit, with: .color(HabitPalette.cell(filled: false, isToday: false, notStarted: false, color: color)))
                context.fill(lit, with: .color(color))
            }
        }
        .drawingGroup()
    }
}
