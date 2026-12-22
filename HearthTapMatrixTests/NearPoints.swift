import CoreGraphics

/// QA-177: where the near-key rules tap (docs/tap-matrix/plan.md, "Near a key"). A reading beside a key
/// is tapped at its point CLOSEST to the key, never at its centre, and the space around a key at set
/// distances. Pure geometry in screen points, tested by `selfTest` (testSelfNear).
enum NearPoints {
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

    /// The readings to tap for one key: every one within `limit`; when none is that close, the closest
    /// one, so a check never passes by having had nothing to tap. Indices into `readings`.
    static func chosen(_ readings: [CGRect], key: CGRect, limit: CGFloat) -> [Int] {
        let near = readings.indices.filter { gap(readings[$0], key) <= limit }
        if !near.isEmpty { return near }
        return readings.indices.min { gap(readings[$0], key) < gap(readings[$1], key) }.map { [$0] } ?? []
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
    static func edges(key: CGRect, sides: [Side], centre: Bool) -> [Point] {
        (centre ? [Point(name: "centre", at: CGPoint(x: key.midX, y: key.midY))] : [])
            + sides.map { Point(name: "\($0.rawValue) edge", at: point(key, $0, outside: -edgeInset)) }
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
        let far = CGRect(x: 0, y: 0, width: 10, height: 10)
        guard chosen([far, reading], key: plus, limit: 15) == [1] else { return "a far reading was chosen beside a near one" }
        guard chosen([far], key: plus, limit: 15) == [0], chosen([], key: plus, limit: 15).isEmpty else {
            return "with nothing near, the closest reading must be tapped"
        }
        let card = CGRect(x: 0, y: 0, width: 164, height: 164), next = CGRect(x: 114, y: 111, width: 44, height: 44)
        let swept = sweep(key: plus, sides: [.above, .below, .right], distances: [3, 7], card: card, others: [next])
        guard swept.map(\.name) == ["3 pt above", "7 pt above", "3 pt right"] else {
            return "the sweep left the card or landed on the next key: \(swept.map(\.name))"
        }
        let edge = edges(key: plus, sides: [.left], centre: true)
        guard edge == [Point(name: "centre", at: CGPoint(x: 136, y: 87)), Point(name: "left edge", at: CGPoint(x: 116, y: 87))] else {
            return "a key's edge taps aren't inside it"
        }
        return nil
    }
}
