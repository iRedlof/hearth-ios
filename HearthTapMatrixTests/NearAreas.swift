import CoreGraphics
import Foundation

/// QA-177: where a key of the medium Alarm and Thermostat takes taps, planned by the app's own functions
/// (`alarmKeyTouch`, `setpointKeyTouch`). iOS reports such a key at its drawn size but moved up by its area's growth,
/// so its reported frame is neither its drawing nor its area. Points are from the card's corner.
enum NearAreas {
    typealias Label = (text: String, isButton: Bool, frame: CGRect)

    /// The area of the key `key`; nil: a key that doesn't grow, whose reported frame is its area.
    /// Null: a key that grows, on a card where its place can't be told (its rule then fails).
    static func area(of key: Label, in labels: [Label], card: CGSize) -> CGRect? {
        func has(_ pattern: String, _ text: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        let header = PanelLayout.bodyTopPadding + PanelLayout.reloadButtonSize
        let keysTop = Double(card.height) - PanelLayout.bodyBottomPadding - PanelLayout.keyHeight
        let available = keysTop - header, r = key.frame
        func grown(_ g: KeyTouchGrowth, top: Double, height: Double, x: Double, width: Double) -> CGRect {
            CGRect(x: x - g.leading, y: top - g.top, width: g.leading + width + g.trailing, height: g.top + height + g.bottom)
        }
        let door = has("^(Unlock|Lock) Front Door$", key.text), garage = has("^(Open|Close|Stop) Garage$", key.text)
        if door || garage || has("^(Arm home|Arm away|Disarm, Disarm)$", key.text) {
            let rows = labels.contains { has("Garage", $0.text) } ? alarmDoorRowsLayout(availableHeight: available, textScale: 1) : nil
            let touch = alarmKeyTouch(available: available, rows: rows)
            guard door || garage else { return grown(touch.arm, top: keysTop, height: PanelLayout.keyHeight, x: r.minX, width: r.width) }
            guard let rows else {
                let height = AlarmSingleDoorKeyMetrics.keyHeight
                return grown(touch.door, top: header + (available - height) / 2, height: height, x: r.minX, width: r.width)
            }
            let first = header + (available - rows.contentHeight) / 2 + (rows.rowHeight - rows.buttonHeight) / 2
            return grown(garage ? touch.garage ?? .none : touch.door, top: first + (garage ? rows.rowHeight + rows.rowSpacing : 0),
                         height: rows.buttonHeight, x: r.minX, width: r.width)
        }
        guard has("^(Lower|Raise) (heat|cool) setpoint, ", key.text) else { return nil }
        let kinds = ["heat", "cool"].filter { k in labels.contains { has("^(Lower|Raise) \(k) setpoint, ", $0.text) } }
        // The value between − and + is no key, so it is reported where it is drawn: the keys stand `spacing` from its box.
        guard let index = kinds.firstIndex(where: { key.text.contains(" \($0) setpoint") }),
              let value = labels.filter({ !$0.isButton && has("^[0-9.]+°$", $0.text) && abs($0.frame.midX - r.midX) < 60 && abs($0.frame.midY - r.midY) < 20 })
                .min(by: { abs($0.frame.midX - r.midX) < abs($1.frame.midX - r.midX) }) else { return .null }
        let touch = setpointKeyTouch(available: available, rows: kinds.count, index: index), size = SetpointRowMetrics.keySize
        let well = max(0, min(SetpointRowMetrics.wellHeight, available - 2 * PanelLayout.middlePadding)), n = Double(kinds.count)
        let space = max(0, well - n * size) / (n + 1)
        let top = header + (available - n * size - (n - 1) * space) / 2 + Double(index) * (size + space)
        let half = max(SetpointRowMetrics.valueMinimumWidth, Double(value.frame.width)) / 2 + SetpointRowMetrics.spacing
        let lower = key.text.hasPrefix("Lower")
        return grown(lower ? touch.minus : touch.plus, top: top, height: size,
                     x: Double(value.frame.midX) + (lower ? -half - size : half), width: size)
    }

    /// nil when the areas are right. The numbers are written by hand from the card's picture and Apple's 44 pt, on an
    /// iPhone's 349.7 × 164.3 medium card, so the app's functions can't approve themselves: the door's key is drawn at
    /// 45.8–71.8, the garage's at 87.5–113.5, the arm keys at 124.3–158.3; 4 pt between two areas are nobody's.
    static func selfTest() -> String? {
        let card = CGSize(width: 349.667, height: 164.333)
        func key(_ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Label { (text, true, CGRect(x: x, y: y, width: w, height: h)) }
        func wrong(_ k: Label, _ labels: [Label], _ x: ClosedRange<CGFloat>, _ y: ClosedRange<CGFloat>) -> String? {
            guard let a = area(of: k, in: labels, card: card) else { return "\(k.text) has no area" }
            let off = [a.minX - x.lowerBound, a.maxX - x.upperBound, a.minY - y.lowerBound, a.maxY - y.upperBound].map(abs).max() ?? 0
            return off <= 0.1 ? nil : "\(k.text)'s area is \(a), by hand x \(x) y \(y)"
        }
        let unlock = key("Unlock Front Door", 277.3, 39, 52.3, 26), open = key("Open Garage", 277.3, 80.7, 52.3, 26)
        let home = key("Arm home", 142, 124.3, 94.3, 34), two = [unlock, open, home]
        let one = [key("Unlock Front Door", 277.3, 57.7, 52.3, 32), home]
        let value: Label = ("72°", false, CGRect(x: 280, y: 70, width: 30, height: 20))
        let disarm = key("Disarm, Disarm", 142, 124.3, 194.7, 34)   // spoken twice: QA-239
        let minus = key("Lower heat setpoint, now 72°", 233, 57.7, 31, 31), plus = key("Raise heat setpoint, now 72°", 313, 57.7, 31, 31)
        let steps = [minus, value, plus]
        if let why = wrong(unlock, two, 277.3...336.6, 39.0...76.7) ?? wrong(open, two, 277.3...336.6, 80.7...118.3)
            ?? wrong(home, two, 142...236.3, 122.3...164.3) ?? wrong(one[0], one, 277.3...336.6, 57.7...101.7)
            ?? wrong(home, one, 142...236.3, 120.3...164.3) ?? wrong(disarm, [unlock, open, disarm], 142...336.7, 122.3...164.3)
            ?? wrong(minus, steps, 233...277, 57.7...101.7) ?? wrong(plus, steps, 313...357, 57.7...101.7) { return why }
        guard area(of: minus, in: [minus, plus], card: card)?.isNull == true else { return "a − without its value was placed" }
        return area(of: key("Kitchen, On", 10, 50, 100, 50), in: two, card: card) == nil ? nil : "a Lights tile grew"
    }
}
