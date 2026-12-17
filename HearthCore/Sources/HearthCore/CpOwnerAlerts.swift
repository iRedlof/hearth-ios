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
