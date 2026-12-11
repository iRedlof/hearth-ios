import Foundation
import HearthCore

/// The notes Android posts for the run's lifecycle (ChargePointNotify.kt `CpAutoEvent`, `cpAutoNote`): an offer or
/// hold that ran out while you stay in line, and the run's end out of line (`cpEndEvent`). All are Android's
/// always-sent (safety) notes, never one of the owner's alert switches (`cpAutoShouldNotify`). The brain's push has no
/// Join button, so each reads as Android posts it without one (`cpNoteForActions`): "Join again from the widget."
/// Ids follow HearthCore's `cp.<event>` (Android's are notification numbers: the event's ordinal + 4100).
enum BrainLineAlert: Sendable, Equatable, CaseIterable {
    case missedOffer, missedHold, lostPlace, outOfLine, offerRanOut, holdRanOut

    /// The note for a run that ended because you're out of line (Android `cpEndEvent`).
    static func ended(_ cause: CpRunEnd) -> BrainLineAlert {
        switch cause {
        case .lostAfterSnooze: .lostPlace
        case .offerRanOut: .offerRanOut
        case .holdRanOut: .holdRanOut
        case .removed: .outOfLine
        }
    }

    /// Android's words. `by`: the deadline's clock, or "the deadline". Android posts these with no charger, so its
    /// `who` is always "your charger".
    func content(by: String) -> CpAlertContent {
        let who = "your charger"
        let (title, text, id): (String, String, String) = switch self {
        case .missedOffer: ("Offer missed",
            "The offer ran out at \(by) without an answer. ChargePoint kept your place on a pass, which uses your one snooze.",
            "cp.missedOffer")
        case .missedHold: ("Hold missed", "The hold ran out at \(by). Check ChargePoint for where you are now.",
                           "cp.missedHold")
        case .lostPlace: ("You lost your place",
            "ChargePoint took you out of the line after the snooze. Tap Join to get back in.", "cp.lostPlace")
        case .outOfLine: ("Out of the waitlist",
            "ChargePoint no longer has you in line. Auto-run ended; tap Join to get back in.", "cp.outOfLine")
        case .offerRanOut: ("Offer missed",
            "The offer for \(who) ran out at \(by) and you're out of line. Auto-run ended; tap Join to get back in.",
            "cp.offerRanOut")
        case .holdRanOut: ("Hold ran out",
            "\(who) wasn't plugged in by \(by), so ChargePoint let it go. Auto-run ended; tap Join to get back in.",
            "cp.holdRanOut")
        }
        return CpAlertContent(title: title, body: Self.withoutJoinButton(text), id: id)
    }

    /// Android `cpNoteForActions` with no Join button: it can't say "tap Join", so it points at the widget.
    static func withoutJoinButton(_ text: String) -> String {
        text.replacingOccurrences(of: #"[;.] [Tt]ap Join to get back in\.$"#, with: ". Join again from the widget.",
                                  options: .regularExpression)
    }
}
