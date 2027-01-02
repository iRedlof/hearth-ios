import CoreGraphics
import Foundation
@testable import HearthKit

let roomsT0 = Date(timeIntervalSince1970: 1_797_962_400)
func roomsAt(_ seconds: TimeInterval) -> Date { roomsT0.addingTimeInterval(seconds) }

let denRoom = LightRoomID.area("Den"), kitchenRoom = LightRoomID.area("Kitchen"), primaryRoom = LightRoomID.area("Painted Theatre")

/// A new, empty directory; nothing exists in it, not even itself.
func emptyLightsDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("lights-\(UUID().uuidString)")
}

// MARK: - Homes

/// a and b in the Den, k in the Kitchen, x in no room.
func smallHouse(on: String, offline: String = "") -> [Light] {
    [("a", "Den"), ("b", "Den"), ("k", "Kitchen"), ("x", nil)].map { name, area in
        roomLight(name, area: area, on: on.contains(name), percent: on.contains(name) && name != "b" ? 80 : nil,
                  available: !offline.contains(name))
    }
}

/// The approved pictures' house: 8 rooms with 35 lights, 3 on and 3 offline.
func picturedHouse() -> [Light] {
    [("Kitchen", 6), ("Living", 6), ("Office", 4), ("Bedroom", 5), ("Dining", 3), ("Garage", 4), ("Hall", 4), ("Porch", 3)].flatMap { room, count in
        (0..<count).map { index in
            let on = index == 0 && ["Kitchen", "Living", "Office"].contains(room), offline = index == count - 1 && ["Bedroom", "Garage", "Hall"].contains(room)
            return Light(id: "light.\(room)_\(index)", name: "Lamp \(index)", on: on, percent: on ? 80 : nil, since: nil, available: !offline, area: room)
        }
    }
}

/// Twelve rooms with long names; the Painted Theatre has 14 lights, two of them offline.
func bigHouse(allOff: Bool = false) -> [Light] {
    let rooms = ["Barn Attic", "Dancer Room", "Flower Room", "Front Tower", "Garage", "Grand Pavilion", "Hallway", "Kitchen", "Library Room",
                 "Lounge Room", "Office", "Painted Theatre"]
    let names = ["Arctic Strip", "Big Uplight Left", "Big Uplight Right", "Cascade", "Copper Rail", "Cube Lights", "Drummer Lamp", "Flora Lamp",
                 "Ivy Go", "Left Cabinet Lamp", "Painter Loft Lamp", "Right Cabinet Lamp", "Velvet Mirror", "Winter Candles"]
    return rooms.flatMap { room -> [Light] in
        let isPrimary = room == "Painted Theatre"
        return names.prefix(isPrimary ? 14 : 3).enumerated().map { index, name in
            let isLit = isPrimary ? [3, 9].contains(index) : index == 0 && !["Garage", "Hallway", "Office", "Library Room"].contains(room)
            let on = isLit && !allOff
            return Light(id: "light.\(room)_\(index)", name: name, on: on, percent: on ? 60 : nil, since: nil,
                         available: !(isPrimary && [4, 12].contains(index)), area: room)
        }
    }
}

// MARK: - Readings and drawings

/// A good reading of `lights`, asked for at second `at`.
func lightsReading(_ lights: [Light], at seconds: TimeInterval = 0) -> LightsSnapshot {
    LightsSnapshot(summary: lightsSummary(lights, now: roomsAt(seconds)), checkedAt: "10:00 AM", state: lights.isEmpty ? .empty : .ready,
                   lights: lights, lastReading: LightsLastReading(lights: lights, askedAt: roomsAt(seconds)))
}

/// A failed read after `lightsReading(lights)`, as `mapLightsSnapshot` makes it.
func failedReading(_ lights: [Light], _ error: String = "Can't reach Home Assistant") -> LightsSnapshot {
    let known = lights.isEmpty ? nil : lightsReading(lights)
    return LightsSnapshot(summary: lightsSummary([], now: roomsT0), checkedAt: "", state: .failed, error: error,
                          lights: lightsLastKnown(known), lastReading: known?.lastReading)
}

/// A place somebody tapped at second `at`.
func openPlace(_ view: LightsPlace.View, page: Int = 0, order: [LightRoomID] = [], rows: [String] = [], at seconds: TimeInterval = 0) -> LightsPlace {
    LightsPlace(view: view, page: page, roomsPage: 0, roomOrder: order, roomRows: rows, touchedAt: roomsAt(seconds))
}

func roomPanel(_ snapshot: LightsSnapshot, hidden: Set<String> = [], pending: [String: LightPending] = [:], place: LightsPlace? = nil,
               perPage: Int = 6, at seconds: TimeInterval = 1) -> LightsRoomPanel {
    LightsRoomContent(LightsRoomInput(snapshot: snapshot, hidden: hidden, pending: pending, place: place), now: roomsAt(seconds)).panel(perPage: perPage)
}

extension LightsRoomPanel {
    /// "Den: 2 on", one per tile.
    var words: [String] { tiles.map(\.words) }
    func tile(_ name: String) -> LightsRoomTile? { tiles.first { $0.name == name } }
}

extension LightsRoomTile {
    var words: String { "\(name): \(readings[0])" }
    var opens: LightRoomID? { if case .open(let room, _) = tap { room } else { nil } }
}

// MARK: - Planning

/// Text as wide as its letters are many. `type` is how much the phone's text size grows it, `card` what the card's own does.
struct LetterMeasure: LightsTextMeasure {
    let type: CGFloat, card: CGFloat

    func width(_ text: String, _ style: LightsTextStyle, scale: CGFloat) -> CGFloat {
        CGFloat(text.count) * points(style, scale) * (style == .reading ? 0.5 : 0.54)
    }
    func lineHeight(_ style: LightsTextStyle, scale: CGFloat) -> CGFloat { points(style, scale) * 1.17 }
    func titleWidth(_ text: String, size: CGFloat) -> CGFloat { CGFloat(text.count) * size * card * 0.56 }
    func titleLineHeight(size: CGFloat) -> CGFloat { size * card * 1.19 }

    private func points(_ style: LightsTextStyle, _ scale: CGFloat) -> CGFloat { (style == .name ? 12 : 11) * card * type * scale }
}

/// The phone's text sizes the widget is checked at.
enum PlanType: CGFloat, CaseIterable {
    case large = 1, xxxLarge = 1.36, ax1 = 1.7, ax3 = 2.3, ax5 = 3.1
    /// The header stops growing at xxxLarge.
    var header: CGFloat { min(rawValue, PlanType.xxxLarge.rawValue) }
}

extension LightsRoomMetrics {
    /// The numbers the view draws with (`PanelMetrics`, `LightsMetrics`).
    static let test = LightsRoomMetrics(growth: 1, gap: 6, tilePadding: 8, disk: 14, diskGap: 4, lineGap: 1, roomGap: 3, chevron: 12,
                                        pillHorizontal: 6, pillVertical: 2, pagerKey: 22, pagerGap: 4, headerHeight: 26, titleChevron: 12,
                                        titleGap: 7, countGap: 4, headerGap: 4, stampGap: 6)
}

/// The medium widget at one text size.
struct PlanRig: CustomStringConvertible {
    let type: PlanType, card: CGFloat
    let measure: LetterMeasure, headerMeasure: LetterMeasure
    let metrics = LightsRoomMetrics.test
    /// The card without its padding.
    let area: CGSize

    /// `widget`: the whole card in points, when it isn't the approved pictures'.
    init(_ type: PlanType = .large, card: CGFloat = 1, widget: CGSize = CGSize(width: 350, height: 164)) {
        self.type = type; self.card = card
        measure = LetterMeasure(type: type.rawValue, card: card)
        headerMeasure = LetterMeasure(type: type.header, card: card)
        area = CGSize(width: widget.width - 26, height: widget.height - 15)
    }

    var description: String { "\(type), card \(card), \(area.width) × \(area.height)" }

    func plan(_ snapshot: LightsSnapshot, hidden: Set<String> = [], pending: [String: LightPending] = [:], place: LightsPlace? = nil,
              at seconds: TimeInterval = 1, reserved: CGFloat = 5) -> LightsRoomPlan {
        lightsRoomPlan(LightsRoomInput(snapshot: snapshot, hidden: hidden, pending: pending, place: place), size: area, reserved: reserved,
                       metrics: metrics, measure: measure, headerMeasure: headerMeasure, now: roomsAt(seconds))
    }

    static let usual = PlanType.allCases.flatMap { type in [0.9, 1, 1.12].map { PlanRig(type, card: $0) } }
    /// The smallest medium widget iOS makes (QA-384).
    static let smallest = PlanType.allCases.flatMap { type in [1, 1.12].map { PlanRig(type, card: $0, widget: CGSize(width: 292, height: 141)) } }
    static let all = usual + smallest
}
