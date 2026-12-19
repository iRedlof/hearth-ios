import Foundation
import HearthKit

/// SCRATCH: the facts each stage's surfaces draw, as words, for the card-unify mock (its proposed
/// design is HTML built from these, so it says exactly what the app says today).
enum LAStageFacts {
    static func facts(_ stage: LAStage, now: Date) -> [String: Any] {
        let c = stage.content
        let card = stage.card
        var facts: [String: Any] = [
            "phase": c.phase.rawValue, "word": c.word, "site": c.site, "autoOn": c.autoOn,
            "unitLine": c.unitLine ?? "", "railByLine": c.railByLine ?? "", "byLine": c.byLine ?? "",
            "noteLine": c.noteLine ?? "", "goToLabel": c.goToLabel, "goToLabelIsStatus": c.goToLabelIsStatus,
            "bodyHero": c.bodyHero ?? "", "bodyDetail": c.bodyDetail ?? "", "level": c.level ?? "",
            "charger": c.charger ?? "", "checked": c.checkedTime ?? "", "place": c.place ?? 0,
            "chargers": c.chargers ?? 0, "kwh": c.kwh.map { String(format: "%.1f", $0) } ?? "",
            "liveKeys": c.keys.map(\.label),
            "widgetKeys": card.keys.map(\.label), "widgetRailNotes": card.railNotes,
            "widgetStatusLine": card.statusLine ?? "", "widgetBig": card.bigAnswer,
            "floors": card.floors.map { ["level": $0.level, "free": $0.free, "total": $0.total] },
        ]
        if c.isTimed, let deadline = c.deadline {
            let left = max(0, Int(deadline.timeIntervalSince(now).rounded(.down)))
            facts["clock"] = String(format: "%d:%02d", left / 60, left % 60)
        }
        if let note = c.portNote { facts["portNote"] = ["text": note.text, "slowed": note.slowed] }
        if let charging = stage.input.state.charging {
            facts["elapsed"] = charging.minutes.map { String(format: "%dh %02dm", $0 / 60, $0 % 60) } ?? ""
            facts["kw"] = charging.powerKw.map { cpKwText($0) } ?? ""
        }
        if let confirm = stage.confirm {
            facts["widgetStep"] = ["title": confirm.step.content.title, "message": confirm.step.content.message,
                                   "eyebrow": confirm.step.content.eyebrow,
                                   "buttons": cpPendingConfirmButtons(confirm.step.content).map(\.title)]
        }
        return facts
    }
}
