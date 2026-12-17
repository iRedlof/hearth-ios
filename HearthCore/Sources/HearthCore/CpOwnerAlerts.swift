import Foundation

// The alerts the owner answers or acts on themselves, in the words the brain, the iPhone and
// Android share (2026-12-16 QA sweep). Auto's own announcements keep `cpAlertContent`'s copy.

/// An offer with Auto off (QA-01): the owner answers it, with Accept or Snooze. `charger`: its
/// short name, or "your charger"; `by`: the deadline's clock ("2:15 PM"), or "the deadline";
/// `snoozesLeft`: ChargePoint's count, left out when it is not known. `second`: the offer after the
/// pass is spent (its own switch, `CpAlertPrefs.second`, and its own id).
public func cpOfferYoursAlert(charger: String, by: String, snoozesLeft: Int?, second: Bool = false) -> CpAlertContent {
    let snoozes = switch snoozesLeft {
    case .some(let left) where left == 0: " · no snoozes left"
    case .some(let left) where left == 1: " · 1 snooze left"
    case .some(let left) where left > 1: " · \(left) snoozes left"
    default: ""
    }
    return CpAlertContent(title: "You're up at \(charger)", body: "Accept by \(by)\(snoozes)",
                          id: second ? "cp.second" : "cp.offer")
}

/// An offer that ran out unanswered with Auto off, and ChargePoint took you out of the line
/// (QA-10). Always sent, as Auto's own "Offer missed": losing the place is never silent. `site`:
/// the saved location's name.
public func cpOfferRanOutAlert(site: String?) -> CpAlertContent {
    let place = site.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
    return CpAlertContent(title: "Offer ran out",
                          body: place.map { "You're out of the line at \($0)." } ?? "You're out of the line.",
                          id: "cp.offerRanOut")
}

/// The session finished charging (QA-07): once per session, when the move alerts are on
/// (`CpAlertPrefs.move`). `moveBy`: the clock to move by ("6:40 PM"), when one is known.
public func cpChargingDoneAlert(moveBy: String?) -> CpAlertContent {
    CpAlertContent(title: "Charging done",
                   body: moveBy.map { "Move your car by \($0)" } ?? "Move your car to free the charger.",
                   id: "cp.doneCharging")
}

/// Drive now (2026-12-17): the spot is held and Auto will not snooze it. One alert, in place of the
/// accept's (its id), never "Accepted" and then "Drive now". `noSnoozesLeft`: say so only when that
/// is why (the pass is spent, or ChargePoint's count is 0), not after a snooze that failed.
public func cpDriveNowAlert(charger: String, by: String, noSnoozesLeft: Bool) -> CpAlertContent {
    CpAlertContent(title: "Drive now · \(charger)",
                   body: "Spot held · plug in by \(by)" + (noSnoozesLeft ? " · no snoozes left" : ""),
                   id: "cp.accepted")
}

/// An offer that went unanswered with Auto off, and ChargePoint kept you in line on its pass
/// (2026-12-17). Always sent, once. `site`: the saved location's name.
public func cpOfferMissedAlert(site: String?) -> CpAlertContent {
    let place = site.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
    return CpAlertContent(title: "Offer missed",
                          body: place.map { "You're still in line at \($0)." } ?? "You're still in line.",
                          id: "cp.missedOffer")
}

/// The session finished and whether the car is still plugged in is not known (it went straight
/// out of line, 2026-12-17): no move line. Once per session, when the move alerts are on.
public func cpChargingFinishedAlert(charger: String) -> CpAlertContent {
    CpAlertContent(title: "Charging done", body: "Charging finished at \(charger).", id: "cp.doneCharging")
}
