import Foundation

// MARK: - QA-73 / F-97: the Lock Screen widgets' words, from the one card
//
// #243's rectangular, circular and inline accessories (reverted until the App ID is provisioned),
// drawn from the same `CpCardModel` as the Live Activity and the widget, with the tracker. Lock
// Screen accessories are monochrome: a marker is a glyph, never a colour (F-92a: overdue = "!").
// Their numbers come from the rail's facts (place, kWh, kW), never from the rail's words.

public struct CpLockAccessoryCopy: Equatable, Sendable {
    /// The rectangle's title: the milestone in capitals ("YOUR TURN").
    public let title: String
    /// The marker's SF Symbol after the title, and in the tracker; nil: none.
    public let markerSymbol: String?
    /// The key fact, longest form first ("Accept by 8:09 AM").
    public let body: [String]
    /// The line under it, longest form first.
    public let sub: [String]
    /// The circle's centre: a number, or an SF Symbol when `centreIsSymbol`.
    public let centre: String
    public let centreIsSymbol: Bool
    public let unit: String
    /// The inline line's forms, longest first.
    public let inline: [String]
    /// Nil: no tracker (F-98).
    public let tracker: CpTrackerState?
    public let spoken: String
}

/// The marker's monochrome glyph.
public func cpLockMarkerSymbol(_ marker: CpTrackerMarker?) -> String? {
    switch marker {
    case .snoozed?: "clock"
    case .expired?: "hourglass"
    case .attention?, .overdue?, .warning?: "exclamationmark"
    case nil: nil
    }
}

public extension CpLockAccessoryCopy {
    init(card: CpCardModel, now: Date) {
        let tracker = card.tracker
        let left = card.deadline.map { max(0, Int(($0.timeIntervalSince(now) / 60).rounded(.up))) }
        // F-94: a time never shows without AM/PM.
        let time = card.deadline.map { HearthTimeFormatter.shortTime($0) }
        let hero: String? = { if case .hero(let text, let detail) = card.body.kind {
            return [text, detail].compactMap { $0 }.joined(separator: " · ") }; return nil }()
        let place = card.rail.place.map { "#\($0)" }
        // Past its move-by (or overdue): the F-86b words, never a clock.
        let pastMoveBy = card.phase == .done
            && (tracker?.marker == .overdue || (card.deadline.map { $0 <= now } ?? false))
        var body: [String], sub: [String], centre: String, unit: String, symbol = false
        switch (card.phase, card.elapsed) {
        case (_, let elapsed?):
            body = [elapsed.title.replacingOccurrences(of: "\u{00A0}", with: " ")]
            sub = [cpElapsedBodyLine.replacingOccurrences(of: "\u{00A0}", with: " ")]
            centre = "hourglass"; unit = "ENDED"; symbol = true
        case (.inLine, _):
            body = [place ?? "Waiting"]
            let chargers = card.rail.note ?? ""
            sub = [(card.rail.autoOn ? "Auto on · " : "") + chargers, chargers]
            if let place { centre = place } else { centre = "hourglass"; symbol = true }
            unit = "LINE"
        case (.offer, _) where card.offerExcluded:
            body = ["Letting it lapse"]; sub = ["Excluded charger"]; centre = "xmark"; unit = "SKIP"; symbol = true
        case (.offer, _):
            body = ["Accept by \(time ?? "")", "Accept now"]
            sub = [[hero, left.map { "\($0) min left" }].compactMap { $0 }.joined(separator: " · "), hero ?? ""]
            centre = left.map(String.init) ?? "–"; unit = "MIN"
        case (.snoozed, _):
            body = ["Back at \(time ?? "")", "Snoozed"]; sub = ["Place kept"]
            centre = left.map(String.init) ?? "–"; unit = "SNOOZE"
        case (.held, _) where tracker?.marker == .attention:
            body = [card.rail.word]; sub = ["Still need to charge?", "Needs an answer"]
            centre = "exclamationmark"; unit = "OPEN"; symbol = true
        case (.held, _):
            body = ["Plug in by \(time ?? "")", "Plug in"]
            sub = [[hero, left.map { "\($0) min left" }].compactMap { $0 }.joined(separator: " · "), hero ?? ""]
            centre = left.map(String.init) ?? "–"; unit = "MIN"
        case (.charging, _):
            if let added = card.rail.kwhAdded, let kw = card.rail.sessionKw {
                let kwh = String(format: "%.1f", added)
                body = ["\(cpKwText(kw)) kW"]
                sub = ["\(kwh) kWh added", "\(kwh) kWh"]
                centre = kwh; unit = "kWh"
            } else if let kw = card.rail.sessionKw {
                // The power known, the energy not yet.
                body = ["\(cpKwText(kw)) kW"]; sub = [cpLiveReadingPendingLine]
                centre = "bolt.fill"; unit = "kW"; symbol = true
            } else {
                body = ["Charging"]; sub = [card.body.note == nil ? cpLiveReadingPendingLine : "Numbers unavailable"]
                centre = "bolt.fill"; unit = card.body.note == nil ? "kWh" : "N/A"; symbol = true
            }
        case (.done, _) where pastMoveBy:
            // F-86b: past its move-by, the done state's own word ("Complete", "Overdue") and Now,
            // never a clock or "0 min".
            body = ["\(card.rail.word) · Now", card.rail.word]; sub = [cpCardPastMoveByLine]
            centre = "exclamationmark"; unit = "NOW"; symbol = true
        case (.done, _):
            body = ["Move by \(time ?? "")", "Move car"]
            sub = [["Complete", left.map { "\($0) min left" }].compactMap { $0 }.joined(separator: " · "), "Complete"]
            centre = left.map(String.init) ?? "–"; unit = "MIN"
        }
        // No milestone (not started, or no tracker): the rail's own word names it.
        let milestone = tracker?.current?.title ?? card.rail.word
        let side = tracker?.marker.map(\.spoken)
        let timed = left != nil && card.elapsed == nil && tracker?.marker == nil && card.phase != .inLine
            && card.phase != .charging && !pastMoveBy
        let step = tracker?.current.map { "\($0.rawValue + 1) of \(CpTrackerMilestone.allCases.count)" }
        let state = side ?? (timed ? "\(left ?? 0) min" : step)
        self.init(title: milestone.uppercased(), markerSymbol: cpLockMarkerSymbol(tracker?.marker),
                  body: body, sub: sub.filter { !$0.isEmpty }, centre: centre, centreIsSymbol: symbol, unit: unit,
                  inline: [state.map { "\(milestone) · \($0)" }, milestone].compactMap { $0 },
                  tracker: tracker, spoken: card.spoken)
    }
}
