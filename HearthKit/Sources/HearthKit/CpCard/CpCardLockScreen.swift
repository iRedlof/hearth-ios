import Foundation

// MARK: - The Live Activity's card on the Lock Screen: nothing to tap

/// Said on the card where a key used to say it, in words Hearth already uses: the Home Screen card's
/// sign-in key, the key that opens Hearth, the details' word for an offer with no deadline, and a failed
/// snooze's own words ("Couldn't snooze").
public let cpLockScreenSignInLine = "Sign in to ChargePoint"
public let cpLockScreenElapsedLine = CpBrainNotice.openHearth
let cpLockScreenNoDeadlineLine = "Deadline unknown"
let cpLockScreenAutoSnoozeFailedLine = cpConfirmFailedTitle(.perform("snooze"))

public extension CpCardModel {
    /// The Live Activity's card as the Lock Screen draws it: the state, times and numbers of `live`, and no key
    /// at any stage, so a touch on the card can't start anything; a tap opens Hearth. The Dynamic Island keeps
    /// its keys (`cpLiveIslandKeys`). A running command and how it ended stay as the caption line; a question
    /// asked in the island isn't repeated here, where it has no answers.
    static func lockScreen(_ c: CpLiveContent, account: String?, now: Date) -> CpCardModel {
        var card: CpCardModel
        if let running = cpLiveWorkingLabel(c) {
            card = live(c, account: account, now: now)
            card.caption = CpCardCaption(text: running, warn: false)
        } else if let failed = cpLiveFailedButtons(c) {
            card = live(c, account: account, now: now)
            // "Try again" is a key's word: what happened, without it.
            let unanswered = cpLiveStepChoice(c, prefix: cpLiveNoAnswerKindPrefix) != nil
            card.caption = CpCardCaption(text: unanswered ? cpCardNoAnswerCaption : failed.title, warn: true)
        } else {
            var resting = c
            resting.pendingStep = nil
            card = live(resting, account: account, now: now)
            card.caption = lockScreenLine(c, keys: card.keys).map { CpCardCaption(text: $0, warn: true) }
        }
        if case .status(let title, _) = card.body.kind {
            card.body.kind = .status(title: title, line: cpLockScreenElapsedLine)
        }
        card.working = nil
        card.keys = []
        return card
    }

    /// What `keys` alone would have told: a lapsed sign-in ("Sign in"), an offer whose deadline isn't known
    /// ("Check again"), and that Auto's snooze failed ("Snooze now"); nil when the card says it all.
    private static func lockScreenLine(_ c: CpLiveContent, keys: [CpCardKey]) -> String? {
        func shows(_ command: String) -> Bool { keys.contains { $0.command == command } }
        if shows(cpCardSignInCommand) { return cpLockScreenSignInLine }
        if shows(cpCheckAgainCommand) { return cpLockScreenNoDeadlineLine }
        if c.autoSnoozeFailed == true, shows("snooze") { return cpLockScreenAutoSnoozeFailedLine }
        return nil
    }
}
