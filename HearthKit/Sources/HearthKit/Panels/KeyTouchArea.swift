import Foundation

/// QA-177: what a tap on a widget may reach, in one place for every card.
///
/// 1. A tap that is on no key does nothing. iOS gives a tap that lands on no control to a key up to about
///    12 pt away (measured on main), so every card lies on one inert control (`WidgetTapCatcher`,
///    ChargePoint's `CpWidgetTapCatcher`) that takes it.
/// 2. A key may take taps around its drawing (Apple: 44 pt), only in space that is empty: never over a
///    reading, never over another key, and never less than it draws.
/// 3. Between two keys that act on different safety devices `safetyGap` belongs to neither. No key
///    grows into the same space under the header, so a tap just under its ↻ reaches none. (A key drawn closer
///    keeps its drawing: on the smallest medium Thermostats the upper − / + starts 0.7 to 2 pt below the header.)
///
/// The areas are planned here in points, and drawn by `GrownKey` with no visible change.
public struct KeyTouchGrowth: Equatable, Sendable {
    /// How far the touch area reaches past the drawn key on each side.
    public var top, leading, bottom, trailing: Double

    public init(top: Double = 0, leading: Double = 0, bottom: Double = 0, trailing: Double = 0) {
        self.top = top; self.leading = leading; self.bottom = bottom; self.trailing = trailing
    }

    public static let none = KeyTouchGrowth()
}

public enum KeyTouchArea {
    /// The size a touch area grows towards (Apple's least comfortable target).
    public static let target = 44.0
    /// Between the areas of two keys that act on different safety devices (a lock, a door, the alarm).
    public static let safetyGap = 4.0

    /// How far a key drawn at `drawn` grows before and after itself towards `target`, inside `room`:
    /// evenly, then into whichever side still has room. Never negative, so never less than it draws.
    public static func grow(_ drawn: ClosedRange<Double>, in room: ClosedRange<Double>,
                            target: Double = target) -> (before: Double, after: Double) {
        let roomBefore = max(0, drawn.lowerBound - room.lowerBound)
        let roomAfter = max(0, room.upperBound - drawn.upperBound)
        let wanted = min(max(0, target - (drawn.upperBound - drawn.lowerBound)), roomBefore + roomAfter)
        let after = min(max(wanted / 2, wanted - roomBefore), roomAfter)
        return (wanted - after, after)
    }

    static func range(_ a: Double, _ b: Double) -> ClosedRange<Double> { min(a, b)...max(a, b) }
}

// MARK: - The Alarm card

/// The areas of the Alarm card's keys: the front door's, the garage's (nil on the single row) and the arm keys'.
public struct AlarmKeyTouch: Equatable, Sendable {
    public let door: KeyTouchGrowth
    public let garage: KeyTouchGrowth?
    public let arm: KeyTouchGrowth
}

public enum AlarmSingleDoorKeyMetrics {
    public static let keyHeight = 32.0
    /// Empty above and below the key inside its row at least (the row's own padding, wrapped text or not).
    public static let rowRoom = 6.0
}

/// `available`: from the header's bottom edge to the arm keys' top edge. y runs down from the header.
/// Two rows: the door's and the garage's areas share what is left between the header's gap and the arm keys' evenly.
public func alarmKeyTouch(available: Double, rows: AlarmDoorRowsLayout?) -> AlarmKeyTouch {
    // The arm keys take all of the body's bottom padding, and the rest of 44 above.
    let below = PanelLayout.bodyBottomPadding
    let above = max(0, KeyTouchArea.target - PanelLayout.keyHeight - below)
    let gap = KeyTouchArea.safetyGap
    // Beside the key only its row's end padding is free: the status text is on the other side.
    let end = AlarmDoorRowsMetrics.rowHorizontalPadding

    guard let rows else {
        let half = AlarmSingleDoorKeyMetrics.keyHeight / 2, middle = available / 2
        let up = min(above, max(0, available - (middle + half) - gap))
        let grown = KeyTouchArea.grow(KeyTouchArea.range(middle - half, middle + half), in: KeyTouchArea.range(
            max(gap, middle - half - AlarmSingleDoorKeyMetrics.rowRoom),
            min(available - up - gap, middle + half + AlarmSingleDoorKeyMetrics.rowRoom)))
        return AlarmKeyTouch(door: KeyTouchGrowth(top: grown.before, bottom: grown.after, trailing: end), garage: nil,
                             arm: KeyTouchGrowth(top: up, bottom: below))
    }
    let top = (available - rows.contentHeight) / 2, inset = (rows.rowHeight - rows.buttonHeight) / 2
    let door = KeyTouchArea.range(top + inset, top + inset + rows.buttonHeight)
    let step = rows.rowHeight + rows.rowSpacing
    let garage = KeyTouchArea.range(door.lowerBound + step, door.upperBound + step)
    // Half of the gap is each neighbour's to give.
    let up = min(max(0, above - gap / 2), max(0, available - garage.upperBound - gap))
    let bottom = available - up - gap
    let doorEnd = min(max(bottom / 2, door.upperBound), garage.lowerBound - gap)
    let first = KeyTouchArea.grow(door, in: KeyTouchArea.range(gap, max(gap, doorEnd)))
    let second = KeyTouchArea.grow(garage, in: KeyTouchArea.range(doorEnd + gap, max(doorEnd + gap, bottom)))
    return AlarmKeyTouch(door: KeyTouchGrowth(top: first.before, bottom: first.after, trailing: end),
                         garage: KeyTouchGrowth(top: second.before, bottom: second.after, trailing: end),
                         arm: KeyTouchGrowth(top: up, bottom: below))
}

// MARK: - The medium Thermostat's − / +

/// The setpoint rows' fixed parts, shared by the view and the areas.
public enum SetpointRowMetrics {
    /// The − / + symbol's point size, and the square it draws (measured).
    public static let symbolSize = 26.0
    public static let keySize = 31.0
    /// Two setpoint rows need more than a prompt's well.
    public static let wellHeight = 92.0
    /// Between the row's parts, and the least width of the value between − and +.
    public static let spacing = PanelLayout.sectionGap
    public static let valueMinimumWidth = 36.0
    public static let labelSpacer = 2.0
}

/// One setpoint row's − and +.
public struct SetpointKeyTouch: Equatable, Sendable {
    public let minus: KeyTouchGrowth
    public let plus: KeyTouchGrowth
}

/// `available`: from the header's bottom edge to the Mode / Fan / Resume keys' top edge. The rows are spread
/// evenly in a well centred there; two rows' areas meet half-way between them (they act on one device).
public func setpointKeyTouch(available: Double, rows: Int, index: Int) -> SetpointKeyTouch {
    typealias Metrics = SetpointRowMetrics
    let size = Metrics.keySize, count = Double(max(rows, 1))
    let well = max(0, min(Metrics.wellHeight, available - 2 * PanelLayout.middlePadding))
    let space = max(0, well - count * size) / (count + 1)
    let top = (available - count * size - (count - 1) * space) / 2 + Double(index) * (size + space)
    let vertical = KeyTouchArea.grow(KeyTouchArea.range(top, top + size), in: KeyTouchArea.range(
        index == 0 ? min(KeyTouchArea.safetyGap, top) : top - space / 2,
        index == rows - 1 ? max(available, top + size) : top + size + space / 2))
    // Beside the value only the gap before its box is free; the rest of 44 goes the other way.
    let inner = Metrics.spacing, outer = max(0, KeyTouchArea.target - size - inner)
    return SetpointKeyTouch(
        minus: KeyTouchGrowth(top: vertical.before, leading: outer, bottom: vertical.after, trailing: inner),
        plus: KeyTouchGrowth(top: vertical.before, leading: inner, bottom: vertical.after, trailing: outer))
}
