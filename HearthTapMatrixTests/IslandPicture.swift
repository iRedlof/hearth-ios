import UIKit

/// The open Dynamic Island as it is drawn: its black shape and its keys, measured in a picture of the screen.
///
/// Why (2026-12-24, testIsland02 and 05): SpringBoard's snapshot gives the Island's keys counted from the Island's own corner, so
/// every tap fell about 14 pt up and left of its point, and a tap made once the Island had closed fell on the widget under it. Where
/// the Island and its keys are is therefore measured in the picture, never added as a fixed number.
enum IslandPicture {
    /// The part of the screen the open Island is measured in (points from the top).
    static let height: CGFloat = 260
    /// How far a key may be drawn from where it is read.
    static let slack: CGFloat = 2
    private static let black: UInt8 = 4

    typealias Picture = TapMatrix.CardPicture

    private static func isBlack(_ p: Picture, _ x: Int, _ y: Int) -> Bool {
        guard x >= 0, y >= 0, x < p.width, y < p.height else { return false }
        let i = (y * p.width + x) * 4
        return max(p.pixels[i], p.pixels[i + 1], p.pixels[i + 2]) <= black
    }

    /// The start of the first black run at least `run` pixels long along `line`.
    private static func firstBlack(_ line: [Int], run: Int, _ at: (Int) -> Bool) -> Int? {
        var start: Int?, n = 0
        for v in line {
            guard at(v) else { n = 0; start = nil; continue }
            if start == nil { start = v }
            n += 1
            if n >= run { return start }
        }
        return nil
    }

    /// The open Island's frame on the screen; nil: it isn't open. Closed it is too low to be black 60 pt under its top; an app or
    /// a black screen reaches the screen's edge, and the Island doesn't.
    static func shape(in p: Picture) -> CGRect? {
        let k = p.scale, px = { (v: CGFloat) in Int((v * k).rounded()) }, middle = p.width / 2
        guard k > 0, p.height >= px(height),
              let top = firstBlack(Array(0..<px(40)), run: px(4), { isBlack(p, middle, $0) }) else { return nil }
        let row = top + px(60)
        guard let left = firstBlack(Array(0..<p.width / 4), run: px(10), { isBlack(p, $0, row) }),
              let right = firstBlack((p.width * 3 / 4..<p.width).reversed(), run: px(10), { isBlack(p, $0, row) }),
              let bottom = firstBlack((row + 1..<px(height - 10)).reversed(), run: px(4), { isBlack(p, middle, $0) }) else { return nil }
        let f = CGRect(x: CGFloat(left) / k, y: CGFloat(top) / k, width: CGFloat(right + 1 - left) / k, height: CGFloat(bottom + 1 - top) / k)
        let width = CGFloat(p.width) / k
        guard f.minX >= 4, f.minY >= 4, abs(f.minX - (width - f.maxX)) <= 1.5, f.width >= width * 0.85, f.height >= 100, bottom < px(height - 10) - 1 else { return nil }
        return f
    }

    /// The box drawn around a key read at `key` (screen points); nil: nothing is drawn there. A key's fill is never black, the Island is.
    static func box(of key: CGRect, in p: Picture) -> CGRect? {
        let k = p.scale, y = Int(key.midY * k), left = Int((key.minX + 14) * k), right = Int((key.maxX - 14) * k)
        guard key.width >= 40, left < right, !isBlack(p, left, y), !isBlack(p, right, y) else { return nil }
        // One key, not two with a gap between them.
        guard firstBlack(Array(left...right), run: Int(2 * k), { isBlack(p, $0, y) }) == nil else { return nil }
        var x0 = left, x1 = right, y0 = y, y1 = y
        while x0 > 0, !isBlack(p, x0 - 1, y) { x0 -= 1 }
        while x1 < p.width - 1, !isBlack(p, x1 + 1, y) { x1 += 1 }
        while y0 > 0, !isBlack(p, left, y0 - 1) { y0 -= 1 }
        while y1 < p.height - 1, !isBlack(p, left, y1 + 1) { y1 += 1 }
        return CGRect(x: CGFloat(x0) / k, y: CGFloat(y0) / k, width: CGFloat(x1 + 1 - x0) / k, height: CGFloat(y1 + 1 - y0) / k)
    }

    /// Why a key isn't drawn where it is read (each of its four edges within `slack`); nil: it is.
    static func fault(key: CGRect, in p: Picture) -> String? {
        guard let drawn = box(of: key, in: p) else { return "nothing is drawn at \(words(key))" }
        let off = [drawn.minX - key.minX, drawn.minY - key.minY, drawn.maxX - key.maxX, drawn.maxY - key.maxY]
        return off.allSatisfy { abs($0) <= slack } ? nil : "read at \(words(key)), drawn at \(words(drawn))"
    }

    /// Whether anything is drawn inside `text` (the Island behind it is black).
    static func inked(_ text: CGRect, in p: Picture) -> Bool {
        let k = p.scale
        for y in stride(from: Int(text.minY * k), to: Int(text.maxY * k), by: 1) {
            for x in stride(from: Int(text.minX * k), to: Int(text.maxX * k), by: 1) where x >= 0 && y >= 0 && x < p.width && y < p.height && !isBlack(p, x, y) { return true }
        }
        return false
    }

    /// What to add to the frames as they are read: the Island's measured corner, or nothing if they already count from the screen's.
    /// Taken only if every key is then drawn where it is read (no keys: something is drawn in every text). nil: neither fits.
    static func shift(keys: [CGRect], texts: [CGRect], island: CGRect, in p: Picture) -> CGPoint? {
        [island.origin, .zero].first { by in
            let moved = { (f: CGRect) in f.offsetBy(dx: by.x, dy: by.y) }
            return keys.isEmpty ? texts.allSatisfy { island.contains(moved($0)) && inked(moved($0), in: p) } : keys.allSatisfy { fault(key: moved($0), in: p) == nil }
        }
    }

    /// Why no tap may be made at `at` now; nil: the Island is open, and each key that matters is drawn within `slack` of where it
    /// was read. On a key that is this key; beside every key (a text, blank space, 3 pt from an edge) it is all of them.
    static func tapFault(at: CGPoint, keys: [(label: String, frame: CGRect)], in p: Picture?) -> String? {
        guard let p else { return "no picture of the screen before the tap" }
        guard let island = shape(in: p) else { return "the Island isn't open in the picture before the tap" }
        guard island.contains(at) else { return "the point \(Int(at.x)),\(Int(at.y)) isn't on the open Island \(words(island))" }
        let own = keys.filter { $0.frame.contains(at) }
        for key in own.isEmpty ? keys : own {
            if let why = fault(key: key.frame, in: p) { return "'\(key.label)' \(why)" }
        }
        return nil
    }

    private static func words(_ f: CGRect) -> String { String(format: "%.1f,%.1f %.1fx%.1f", f.minX, f.minY, f.width, f.height) }

    /// The picture with the tap's point and the frames of the keys as they were read.
    @MainActor static func marked(_ p: Picture, at: CGPoint, keys: [CGRect]) -> Data? {
        guard let image = p.image else { return nil }
        let size = CGSize(width: CGFloat(p.width) / p.scale, height: CGFloat(p.height) / p.scale)
        let format = UIGraphicsImageRendererFormat(); format.scale = p.scale
        let framed = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIImage(cgImage: image, scale: p.scale, orientation: .up).draw(at: .zero)
            UIColor.systemGreen.setStroke()
            context.cgContext.setLineWidth(0.5)
            keys.forEach { context.cgContext.stroke($0) }
        }
        return TapMatrix.marked(framed, at: at)
    }

    // MARK: - Self-test

    /// A screen with the open Island at (14, 14) and two keys, as measured in the pictures of 2026-12-24.
    @MainActor static func example(island: CGRect? = CGRect(x: 14, y: 14, width: 374, height: 160), keys: [CGRect] = exampleKeys, screen: UIColor = .init(red: 0.1, green: 0.1, blue: 0.2, alpha: 1)) -> Picture? {
        let size = CGSize(width: 402, height: height), format = UIGraphicsImageRendererFormat()
        format.scale = 3; format.opaque = true; format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            screen.setFill(); context.fill(CGRect(origin: .zero, size: size))
            UIColor.black.setFill()
            UIBezierPath(roundedRect: island ?? CGRect(x: 111, y: 14, width: 180, height: 37), cornerRadius: island == nil ? 18 : 44).fill()
            guard island != nil else { return }
            UIColor(white: 0.12, alpha: 1).setFill()
            keys.forEach { UIBezierPath(roundedRect: $0, cornerRadius: 8).fill() }
            UIColor.white.setFill(); context.fill(CGRect(x: 60, y: 36, width: 70, height: 10))   // a line of text
        }
        guard let cg = image.cgImage else { return nil }
        return TapMatrix.picture(cg, scale: 3, origin: .zero, countdowns: [], working: [])
    }
    static let exampleKeys = [CGRect(x: 48, y: 125, width: 150, height: 34), CGRect(x: 204, y: 125, width: 150, height: 34)]

    @MainActor static func selfTest() -> String? {
        guard let open = example(), let closed = example(island: nil), let dark = example(screen: .black), let one = example(keys: [exampleKeys[0]]) else { return "no picture was drawn" }
        guard let island = shape(in: open), abs(island.minX - 14) < 0.7, abs(island.minY - 14) < 0.7, abs(island.maxX - 388) < 0.7, abs(island.maxY - 174) < 0.7 else {
            return "the open Island wasn't measured: \(String(describing: shape(in: open)))"
        }
        if let f = shape(in: closed) { return "a closed Island was taken for an open one: \(f)" }
        if let f = shape(in: dark) { return "a black screen was taken for the Island: \(f)" }
        let local = exampleKeys.map { $0.offsetBy(dx: -14, dy: -14) }, text = CGRect(x: 60, y: 34, width: 70, height: 14)
        let shift = Self.shift(keys: local, texts: [], island: island, in: open)
        guard let shift, abs(shift.x - 14) < 0.7, abs(shift.y - 14) < 0.7 else { return "keys counted from the Island's corner weren't moved to the screen's" }
        guard Self.shift(keys: exampleKeys, texts: [], island: island, in: open) == .zero else { return "keys already counted from the screen's corner were moved" }
        guard Self.shift(keys: local.map { $0.offsetBy(dx: 5, dy: 0) }, texts: [], island: island, in: open) == nil else { return "keys drawn 5 pt from where they are read passed" }
        guard Self.shift(keys: [], texts: [text.offsetBy(dx: -14, dy: -14)], island: island, in: open).map({ $0.x > 13 }) == true else { return "a text alone didn't give the Island's corner" }
        guard Self.shift(keys: [], texts: [text.offsetBy(dx: 90, dy: 30)], island: island, in: open) == nil else { return "a text that isn't drawn passed" }
        for (dx, dy) in [(1.5, 0.0), (0, 1.5), (-1.5, -1.5)] where fault(key: exampleKeys[0].offsetBy(dx: dx, dy: dy), in: open) != nil { return "a key within 2 pt failed" }
        for (dx, dy) in [(3.0, 0.0), (0, 3), (-3, 0), (0, -3), (-14, -14)] where fault(key: exampleKeys[0].offsetBy(dx: dx, dy: dy), in: open) == nil { return "a key \(dx),\(dy) pt off passed" }
        guard fault(key: CGRect(x: 48, y: 125, width: 306, height: 34), in: open) != nil else { return "two keys passed as one" }
        let keys = zip(["Accept now", "Snooze"], exampleKeys).map { (label: $0, frame: $1) }, blank = CGPoint(x: 200, y: 80), snooze = CGPoint(x: 279, y: 142)
        guard tapFault(at: blank, keys: keys, in: open) == nil, tapFault(at: snooze, keys: keys, in: open) == nil else { return "a tap on the open Island was refused" }
        guard tapFault(at: blank, keys: keys, in: closed) != nil, tapFault(at: blank, keys: keys, in: nil) != nil else { return "a tap on a closed or unseen Island was allowed" }
        guard tapFault(at: CGPoint(x: 200, y: 200), keys: keys, in: open) != nil else { return "a tap under the Island was allowed" }
        guard tapFault(at: snooze, keys: keys, in: one) != nil, tapFault(at: blank, keys: keys, in: one) != nil else { return "a tap with a key gone was allowed" }
        guard tapFault(at: CGPoint(x: 120, y: 142), keys: keys, in: one) == nil else { return "a key drawn in its place was refused for the one beside it" }
        guard marked(open, at: blank, keys: exampleKeys) != nil else { return "the tap's picture can't be drawn" }
        return nil
    }
}
