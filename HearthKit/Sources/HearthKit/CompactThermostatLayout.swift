import CoreGraphics

/// The compact Thermostat's slot geometry, from the approved mock (`TsmDSmall`, `TsmDMedium`,
/// `TsmModes`): the padding, the mode row's inset and the medium split, each giving way on a
/// narrow slot so every key stays at least `touch` (44 pt, the mock's `TsmScale.touch`) wide.
public enum CompactLayout {
    /// Apple's minimum hit target, and every key's least width and height.
    public static let touch: CGFloat = 44
    /// The slot height the Home Screen layouts are designed at.
    public static let homeReference: CGFloat = 170
    private static let smallPad: CGFloat = 8
    private static let mediumPad: CGFloat = 10
    private static let rowInset: CGFloat = 3

    /// The small square's padding: the mock's 8 pt (scaled), less where `keys` keys of 44 pt would
    /// not fit across.
    public static func smallPad(_ slot: CGSize, keys: Int) -> CGFloat {
        min(smallPad * slot.height / homeReference, spare(slot.width, keys: keys))
    }

    /// The mode row's inset: the mock's 3 pt (scaled), less where its keys would go under 44 pt.
    public static func modeInset(rowWidth: CGFloat, keys: Int, scale: CGFloat) -> CGFloat {
        min(rowInset * scale, spare(rowWidth, keys: keys))
    }

    /// One mode key's width in a row `rowWidth` wide.
    public static func modeSegment(rowWidth: CGFloat, keys: Int, scale: CGFloat) -> CGFloat {
        (rowWidth - 2 * modeInset(rowWidth: rowWidth, keys: keys, scale: scale)) / CGFloat(max(1, keys))
    }

    /// The medium card's right column (status, bar, keys): 62% of the inner width with four keys,
    /// else 53% (the mock's split), and never narrower than its keys.
    public static func mediumControlsWidth(_ slot: CGSize, keys: Int) -> CGFloat {
        let inner = slot.width - 2 * mediumPad * slot.height / homeReference
        let share = (inner * (keys >= 4 ? 0.62 : 0.53)).rounded()
        return max(share, CGFloat(max(1, keys)) * touch)
    }

    /// Half of what `width` has over `keys` keys of `touch`, rounded down to a third of a point so
    /// the keys never come out a rounding error under it.
    private static func spare(_ width: CGFloat, keys: Int) -> CGFloat {
        max(0, ((width - CGFloat(max(1, keys)) * touch) / 2 * 3).rounded(.down) / 3)
    }
}

/// The weights the setpoint bar's centre is measured in.
public enum CompactTextWeight: Sendable { case medium, bold }

/// How the setpoint bar's centre is drawn in the room between − and +.
public enum CompactBarCentre: Sendable, Equatable {
    /// "Heat to 70°" (or "Off") on one line.
    case line(String, size: CGFloat)
    /// The mock's two-line form: "Auto" over "68–74°", the value fitted.
    case twoLines(label: String, labelSize: CGFloat, value: String, valueSize: CGFloat)
    /// A range too wide for one line even at the floor: its ends stacked, "21.5–" over "24.5°".
    case ends(top: String, bottom: String, size: CGFloat)
}

/// The setpoint bar's centre, fitted in code once per layout: one line; else the label over the
/// value (its largest size up to `valueSize`); else the value without its degree sign; else, for a
/// range, its two ends stacked. Nothing goes under `floor` unless the role is already smaller.
public func compactBarCentre(label: String, value: String?, width: CGFloat, lineSize: CGFloat,
                             labelSize: CGFloat, valueSize: CGFloat, floor: CGFloat,
                             measure: (String, CGFloat, CompactTextWeight) -> CGFloat) -> CompactBarCentre {
    func fitted(_ text: String, _ maximum: CGFloat, _ weight: CompactTextWeight) -> CGFloat {
        let measured = measure(text, maximum, weight)
        return measured <= width ? maximum : (maximum * width / measured).rounded(.down)
    }
    func atLeastFloor(_ size: CGFloat, _ role: CGFloat) -> CGFloat { max(size, min(floor, role)) }
    guard let value else { return .line(label, size: atLeastFloor(fitted(label, lineSize, .bold), lineSize)) }
    let whole = "\(label) \(value)"
    if measure(whole, lineSize, .bold) <= width { return .line(whole, size: lineSize) }
    let labelFit = atLeastFloor(fitted(label, labelSize, .medium), labelSize)
    let bare = value.hasSuffix("°") ? String(value.dropLast()) : value
    for candidate in [value, bare] {
        let size = fitted(candidate, valueSize, .bold)
        if size >= min(floor, valueSize) {
            return .twoLines(label: label, labelSize: labelFit, value: candidate, valueSize: size)
        }
    }
    if let dash = value.firstIndex(of: "–") {
        let top = String(value[...dash]), bottom = String(value[value.index(after: dash)...])
        let size = min(fitted(top, lineSize, .bold), fitted(bottom, lineSize, .bold))
        return .ends(top: top, bottom: bottom, size: atLeastFloor(size, lineSize))
    }
    return .twoLines(label: label, labelSize: labelFit, value: bare, valueSize: min(floor, valueSize))
}
