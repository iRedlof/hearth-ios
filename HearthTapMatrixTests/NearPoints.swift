import CoreGraphics

/// QA-177: where the near-key rules tap (docs/tap-matrix/plan.md, "Near a key"). A reading beside a key
/// is tapped at its point CLOSEST to the key, never at its centre, and the space around a key at set
/// distances. Pure geometry in screen points, tested by `selfTest` (testSelfNear).
enum NearPoints {
    /// On the Lock Screen's card: every clock, 3 pt beyond its sides too, and the strip 2 and 6 pt over the key row (its keys
    /// start 8 pt under `keys`' top).
    static func dense(clocks: [CGRect], keys: CGRect) -> [(String, String, CGPoint)] {
        var out: [(String, String, CGPoint)] = []
        for (i, clock) in clocks.enumerated() {
            for y in stride(from: clock.minY + 1, through: clock.maxY, by: 6) {
                for x in stride(from: clock.minX - 3, through: clock.maxX + 3, by: 7) {
                    out.append(("LA-ALL-TEXT", "clock \(i) at \(Int(x)),\(Int(y))", CGPoint(x: x, y: y)))
                }
            }
        }
        for up: CGFloat in [2, 6] {
            for x in stride(from: keys.minX + 4, through: keys.maxX - 4, by: 12) {
                out.append(("LA-ALL-EDGE", "\(Int(up)) over the keys at \(Int(x))", CGPoint(x: x, y: keys.minY + 8 - up)))
            }
        }
        return out
    }

    /// Points over a whole tile: just inside its right or lower edge every 3 pt, or its inside every 11 by 14.
    static func over(_ tile: CGRect, _ what: String) -> [CGPoint] {
        let across = stride(from: tile.minX + 1, through: tile.maxX - 1, by: 3), down = stride(from: tile.minY + 1, through: tile.maxY - 1, by: 3)
        switch what {
        case "right": return down.map { CGPoint(x: tile.maxX - 0.7, y: $0) }
        case "below": return across.map { CGPoint(x: $0, y: tile.maxY - 0.7) }
        case "inside": return stride(from: tile.minY + 6, to: tile.maxY, by: 11).flatMap { y in stride(from: tile.minX + 5, to: tile.maxX, by: 14).map { CGPoint(x: $0, y: y) } }
        default: return []
        }
    }

    enum Side: String, CaseIterable { case above, below, left, right }

    /// How far inside its own edge a point is, so a rounded frame never puts it outside.
    static let inset: CGFloat = 1
    /// How far inside a key's edge its edge taps land.
    static let edgeInset: CGFloat = 2

    struct Point: Equatable {
        let name: String
        let at: CGPoint
    }

    /// The shortest distance between two frames; 0 when they touch or overlap.
    static func gap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let dx = max(0, max(a.minX - b.maxX, b.minX - a.maxX))
        let dy = max(0, max(a.minY - b.maxY, b.minY - a.maxY))
        return (dx * dx + dy * dy).squareRoot()
    }

    /// The keys whose edge is nearest to `at`, a tie naming each: the only ones a tap in the space between
    /// two ordinary tiles could ever be for (coordinator, 2026-12-22). Indices into `keys`.
    static func nearestKeys(to at: CGPoint, in keys: [CGRect], tie: CGFloat = 0.5) -> [Int] {
        let gaps = keys.map { gap(CGRect(origin: at, size: .zero), $0) }
        guard let least = gaps.min() else { return [] }
        return gaps.indices.filter { gaps[$0] <= least + tie }
    }

    /// Where a reading is from a key: "above", "below", or "beside" (its middle is at the key's height).
    static func place(of reading: CGRect, from key: CGRect) -> String {
        if reading.midY < key.minY { return "above" }
        return reading.midY > key.maxY ? "below" : "beside"
    }

    /// The reading's own point closest to the key's middle.
    static func nearest(in reading: CGRect, to key: CGRect) -> CGPoint {
        func clamp(_ v: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            low > high ? (low + high) / 2 : min(max(v, low), high)
        }
        return CGPoint(x: clamp(key.midX, reading.minX + inset, reading.maxX - inset),
                       y: clamp(key.midY, reading.minY + inset, reading.maxY - inset))
    }

    /// Points along the reading's side that faces the key, no further than `reach` from it: `most` at the most, about
    /// `spacing` apart, both ends always. What iOS gives to a key depends on the exact point (2026-12-23: on the Alarm
    /// card's stamp x 283.7 unlocked and x 274 didn't), so the closest point alone doesn't show that a text is safe.
    static func facing(in reading: CGRect, to key: CGRect, reach: CGFloat, most: Int, spacing: CGFloat = 10) -> [CGPoint] {
        let near = nearest(in: reading, to: key), beside = place(of: reading, from: key) == "beside"
        let low = beside ? max(reading.minY + inset, key.minY - reach) : max(reading.minX + inset, key.minX - reach)
        let high = beside ? min(reading.maxY - inset, key.maxY + reach) : min(reading.maxX - inset, key.maxX + reach)
        guard high > low else { return [near] }
        let count = min(max(2, most), max(2, Int(((high - low) / spacing).rounded()) + 1))
        return (0..<count).map { n in
            let along = low + (high - low) * CGFloat(n) / CGFloat(count - 1)
            return beside ? CGPoint(x: near.x, y: along) : CGPoint(x: along, y: near.y)
        }
    }

    /// The (reading, key) pairs to tap: every one within `limit`; when none is that close, the closest one,
    /// so a check never passes by having had nothing to tap. Indices into `pairs`.
    static func chosen(_ pairs: [(CGRect, CGRect)], limit: CGFloat) -> [Int] {
        let near = pairs.indices.filter { gap(pairs[$0].0, pairs[$0].1) <= limit }
        if !near.isEmpty { return near }
        return pairs.indices.min { gap(pairs[$0].0, pairs[$0].1) < gap(pairs[$1].0, pairs[$1].1) }.map { [$0] } ?? []
    }

    /// Points `distances` outside the key, from the middle of each side: only those on the card and off
    /// every other control (`others`), whose own effect they would have.
    static func sweep(key: CGRect, sides: [Side], distances: [CGFloat], card: CGRect, others: [CGRect]) -> [Point] {
        sides.flatMap { side in
            distances.compactMap { d in
                let at = point(key, side, outside: d)
                guard card.insetBy(dx: 2, dy: 2).contains(at),
                      !others.contains(where: { $0.insetBy(dx: -inset, dy: -inset).contains(at) }) else { return nil }
                return Point(name: "\(Int(d)) pt \(side.rawValue)", at: at)
            }
        }
    }

    /// Points just inside each of the key's edges, and its centre when asked: each must work.
    static func edges(key: CGRect, sides: [Side], centre: Bool, inset: CGFloat = edgeInset) -> [Point] {
        (centre ? [Point(name: "centre", at: CGPoint(x: key.midX, y: key.midY))] : [])
            + sides.map { Point(name: "\($0.rawValue) edge", at: point(key, $0, outside: -inset)) }
    }

    private static func point(_ key: CGRect, _ side: Side, outside d: CGFloat) -> CGPoint {
        switch side {
        case .above: CGPoint(x: key.midX, y: key.minY - d)
        case .below: CGPoint(x: key.midX, y: key.maxY + d)
        case .left: CGPoint(x: key.minX - d, y: key.midY)
        case .right: CGPoint(x: key.maxX + d, y: key.midY)
        }
    }

    /// nil when the geometry is right. The first case is QA-177's own picture (68° above "+").
    static func selfTest() -> String? {
        let plus = CGRect(x: 114, y: 65, width: 44, height: 44), reading = CGRect(x: 144, y: 50, width: 18, height: 12)
        guard gap(reading, plus) == 3, place(of: reading, from: plus) == "above" else { return "68° isn't 3 pt above +" }
        guard nearest(in: reading, to: plus) == CGPoint(x: 145, y: 61) else { return "68°'s nearest point isn't its lower left" }
        let row = CGRect(x: 0, y: 70, width: 100, height: 12)
        guard place(of: row, from: plus) == "beside", nearest(in: row, to: plus) == CGPoint(x: 99, y: 81) else {
            return "a line beside a key isn't tapped at its end"
        }
        // The Alarm card's time over Unlock's area: five points along its bottom, x 283.7 (which unlocked) among them.
        let time = CGRect(x: 262.7, y: 21.7, width: 42, height: 13), door = CGRect(x: 277.3, y: 39, width: 59.3, height: 37.7)
        let along = facing(in: time, to: door, reach: 15, most: 6)
        guard along.count == 5, along.allSatisfy({ abs($0.y - 33.7) < 0.01 }), abs(along[2].x - 283.7) < 0.01, abs(along[4].x - 303.7) < 0.01 else {
            return "the stamp's side facing Unlock isn't tapped along its length: \(along)"
        }
        let dense = facing(in: time, to: door, reach: 15, most: 15, spacing: 3).map(\.x)
        guard dense.count == 14, zip(dense, dense.dropFirst()).allSatisfy({ $1 - $0 < 3.2 }) else { return "a strip 3 pt wide could be missed: \(dense)" }
        let wide = CGRect(x: 0, y: 40, width: 300, height: 12)
        guard facing(in: wide, to: plus, reach: 15, most: 3).map(\.x) == [99, 136, 173], facing(in: row, to: plus, reach: 15, most: 3).map(\.x) == [99, 99] else {
            return "a text's far end is tapped, or a line beside a key not at its end"
        }
        let far = CGRect(x: 0, y: 0, width: 10, height: 10)
        guard chosen([(far, plus), (reading, plus)], limit: 15) == [1] else { return "a far reading was chosen beside a near one" }
        guard chosen([(far, plus)], limit: 15) == [0], chosen([], limit: 15).isEmpty else {
            return "with nothing near, the closest reading must be tapped"
        }
        let card = CGRect(x: 0, y: 0, width: 164, height: 164), next = CGRect(x: 114, y: 111, width: 44, height: 44)
        let swept = sweep(key: plus, sides: [.above, .below, .right], distances: [3, 7], card: card, others: [next])
        guard swept.map(\.name) == ["3 pt above", "7 pt above", "3 pt right"] else {
            return "the sweep left the card or landed on the next key: \(swept.map(\.name))"
        }
        // Favourites' grid: 6 pt between tiles. 3 pt out is a tie, 2 pt out is its own tile's side.
        let tiles = [CGRect(x: 0, y: 0, width: 94, height: 60), CGRect(x: 100, y: 0, width: 94, height: 60), CGRect(x: 0, y: 66, width: 94, height: 60)]
        guard nearestKeys(to: CGPoint(x: 97, y: 30), in: tiles) == [0, 1], nearestKeys(to: CGPoint(x: 96, y: 30), in: tiles) == [0],
              nearestKeys(to: CGPoint(x: 47, y: 64), in: tiles) == [2], nearestKeys(to: .zero, in: []).isEmpty else {
            return "a point between two tiles doesn't name the nearest, or both at a tie"
        }
        let edge = edges(key: plus, sides: [.left], centre: true)
        guard edge == [Point(name: "centre", at: CGPoint(x: 136, y: 87)), Point(name: "left edge", at: CGPoint(x: 116, y: 87))] else {
            return "a key's edge taps aren't inside it"
        }
        return nil
    }
}
