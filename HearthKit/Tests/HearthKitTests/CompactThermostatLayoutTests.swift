import CoreGraphics
import Testing
@testable import HearthKit

/// The compact Thermostat's key geometry: every key at least 44 pt (the mock's `TsmScale.touch`)
/// on every iPhone slot, and the setpoint bar's centre never cut or under the 11 pt floor.
@Suite("Compact Thermostat layout")
struct CompactThermostatLayoutTests {
    /// The square slots iPhones give a small widget (pt).
    static let smallSides: [CGFloat] = [148, 155, 158, 170]
    /// The medium slots (pt).
    static let mediums = [CGSize(width: 321, height: 148), CGSize(width: 329, height: 155),
                          CGSize(width: 338, height: 158), CGSize(width: 364, height: 170)]

    @Test("Every small mode key is at least 44 pt wide", arguments: smallSides, [1, 2, 3])
    func smallKeysAreTouchSized(side: CGFloat, keys: Int) {
        let slot = CGSize(width: side, height: side)
        let row = slot.width - 2 * CompactLayout.smallPad(slot, keys: keys)
        #expect(CompactLayout.modeSegment(rowWidth: row, keys: keys, scale: side / 170) >= CompactLayout.touch)
        #expect(CompactLayout.modeInset(rowWidth: row, keys: keys, scale: side / 170) >= 0)
    }

    @Test("The 170 pt square keeps the mock's padding and inset")
    func designSlotIsTheMock() {
        let slot = CGSize(width: 170, height: 170)
        #expect(CompactLayout.smallPad(slot, keys: 3) == 8)
        #expect(CompactLayout.modeInset(rowWidth: 154, keys: 3, scale: 1) == 3)
    }

    @Test("Every medium mode key is at least 44 pt wide", arguments: mediums, [2, 3, 4])
    func mediumKeysAreTouchSized(slot: CGSize, keys: Int) {
        let scale = slot.height / 170
        let row = CompactLayout.mediumControlsWidth(slot, keys: keys)
        #expect(CompactLayout.modeSegment(rowWidth: row, keys: keys, scale: scale) >= CompactLayout.touch)
    }

    @Test("The medium split is the mock's at 364 × 170")
    func mediumSplitIsTheMock() {
        let slot = CGSize(width: 364, height: 170)
        #expect(CompactLayout.mediumControlsWidth(slot, keys: 4) == (344 * 0.62).rounded())
        #expect(CompactLayout.mediumControlsWidth(slot, keys: 3) == (344 * 0.53).rounded())
    }

    // MARK: The setpoint bar's centre

    /// A stand-in for Roboto Flex: every character half the size wide (bold a little wider).
    static func measure(_ text: String, _ size: CGFloat, _ weight: CompactTextWeight) -> CGFloat {
        CGFloat(text.count) * size * (weight == .bold ? 0.55 : 0.5)
    }

    static func centre(_ label: String, _ value: String?, width: CGFloat) -> CompactBarCentre {
        compactBarCentre(label: label, value: value, width: width, lineSize: 17, labelSize: 11, valueSize: 19, floor: 11,
                         measure: measure)
    }

    @Test("One line when it fits")
    func oneLine() {
        #expect(Self.centre("Heat to", "70°", width: 200) == .line("Heat to 70°", size: 17))
    }

    @Test("Else the label over the value, the value fitted")
    func twoLines() {
        guard case .twoLines(let label, _, let value, let size) = Self.centre("Auto", "68–74°", width: 62) else {
            Issue.record("expected two lines"); return
        }
        #expect(label == "Auto")
        #expect(value == "68–74°")
        #expect(size >= 11 && size <= 19)
    }

    @Test("A half-degree range drops its degree sign before going under the floor (I5)")
    func metricRangeDropsTheDegree() {
        // "21.5–24.5°" is 10 × 0.55 × 11 = 60.5 at the floor; without the sign 54.45.
        guard case .twoLines(_, _, let value, let size) = Self.centre("Auto", "21.5–24.5°", width: 56) else {
            Issue.record("expected two lines"); return
        }
        #expect(value == "21.5–24.5")
        #expect(size >= 11)
    }

    @Test("A range still too wide stacks its two ends, at or over the floor (I5)")
    func metricRangeStacksItsEnds() {
        guard case .ends(let top, let bottom, let size) = Self.centre("Auto", "21.5–24.5°", width: 42) else {
            Issue.record("expected the ends stacked"); return
        }
        #expect(top == "21.5–")
        #expect(bottom == "24.5°")
        #expect(size >= 11)
        #expect(Self.measure(top, size, .bold) <= 42 && Self.measure(bottom, size, .bold) <= 42)
    }

    @Test("A mode with no setpoint is its name, fitted")
    func labelOnly() {
        #expect(Self.centre("Off", nil, width: 60) == .line("Off", size: 17))
    }

    @Test("Nothing is ever drawn under the floor", arguments: [30, 42, 50, 62, 80, 120] as [CGFloat])
    func neverUnderTheFloor(width: CGFloat) {
        for (label, value) in [("Auto", "21.5–24.5°"), ("Auto", "68–74°"), ("Heat to", "70°"), ("Heat to", "21.5°")] {
            switch Self.centre(label, value, width: width) {
            case .line(_, let size): #expect(size >= 11)
            case .twoLines(_, let labelSize, _, let valueSize): #expect(labelSize >= 11 && valueSize >= 11)
            case .ends(_, _, let size): #expect(size >= 11)
            }
        }
    }
}
