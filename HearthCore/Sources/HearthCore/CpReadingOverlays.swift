import Foundation

// The parts of the iPhone's card that come from a kept reading alone, shared with Hearth Brain
// (ruling R22): the state assembled from a reading (`CpStoreSnapshot.viewState`), whether the
// reading names something to act on, and the overlays `CpStoreSnapshot.displaySnapshot` puts on
// the drawn card for it (an aged place in line, a failed check, an elapsed offer). The brain calls these same functions, so its `phone` view is
// drawn as the app draws its own.

public extension CpStoredReading {
    /// A reading kept outside the app's store (Hearth Brain's own).
    init(_ provider: CpProviderReading, observedAt: Date) {
        self.init(provider: provider, observedAt: observedAt)
    }
}

/// The state the card is drawn from, from a kept reading (nil before the first one). `joinExpired`
/// is the session's: the account host refused Join. While in line or charging the card keeps
/// showing that (Android `cantJoin` only replaces the idle card). `passSpent`: the run knows its one
/// pass is spent (`CpRun.snoozeUsed`). Snoozed (`PASS`) ChargePoint gives no count, so the card
/// would say "Unknown"; with the pass spent it says 0, as Android's card does (`cpCardSnoozes`).
public func cpViewState(reading: CpProviderReading?, signedIn: Bool, hasCredential: Bool, expired: Bool,
                        joinExpired: Bool, location: CpLocation?, autoOn: Bool,
                        passSpent: Bool = false) -> CpState {
    var joinNeedsSignIn = joinExpired
    if joinExpired, let reading {
        if reading.charging != nil { joinNeedsSignIn = false }
        if case .inLine = reading.waitlist { joinNeedsSignIn = false }
    }
    return CpState(signedOut: !signedIn,
                   account: cpAccount(hasSession: hasCredential, expired: expired, joinExpired: joinNeedsSignIn),
                   location: location, now: reading?.availability, waitlist: reading?.waitlist ?? .notQueued,
                   charging: reading?.charging, autoOn: autoOn,
                   floors: reading?.floors ?? [], snoozesLeft: cpSnoozesShown(reading, passSpent: passSpent))
}

/// The snoozes left the card shows: ChargePoint's own count, or 0 while snoozed once the run has
/// spent its pass (ChargePoint reads none then). An offer or a hold keeps ChargePoint's count.
func cpSnoozesShown(_ reading: CpProviderReading?, passSpent: Bool) -> Int? {
    if passSpent, case .inLine(_, "PASS", _, _, _) = reading?.waitlist { return reading?.snoozesLeft ?? 0 }
    return reading?.snoozesLeft
}

/// Whether a reading names something to act on (with no operation pending): a known queue entry
/// at a chosen site naming a charger, or a session ChargePoint lets this account stop.
public func cpReadingActionable(_ observation: CpObservation, hasLocation: Bool) -> Bool {
    (observation.identity.queueKnown && hasLocation && cpHasActionableQueue(observation))
        || observation.provider.charging?.canStop == true
}

/// The kept reading's place in line and when it was read, once it is too old to repeat.
public func cpAgedPlace(_ reading: CpStoredReading?, now: Date) -> (place: Int, checked: Date)? {
    guard let reading, case .inLine(let place?, _, _, _, _) = reading.provider.waitlist,
          now.timeIntervalSince(reading.observedAt) >= CP_PLACE_STALE_SECONDS else { return nil }
    return (place, reading.observedAt)
}

/// The reading's overlays on a signed-in card, in `displaySnapshot`'s order. `providerActionable`
/// is nil before the first observation, else `cpReadingActionable` with no operation pending.
/// `operationPending`, `autoArmed` and `signedIn` no longer change the card (Android keeps its
/// keys and its Auto pill in those cases); they stay in the signature Hearth Brain calls.
public func cpApplyReadingOverlays(_ drawn: CpSnapshot, reading: CpStoredReading?, failure: CpStateFailure?,
                                   providerActionable: Bool?, operationPending: Bool, autoArmed: Bool,
                                   signedIn: Bool, now: Date) -> CpSnapshot {
    var display = drawn
    if let aged = cpAgedPlace(reading, now: now), display.bigAnswer == "#\(aged.place)" {
        // The line moves. A place nobody has confirmed for this long is not shown as today's.
        display.bigAnswer = "In line"; display.unit = ""; display.heroKind = CpHeroKind.words.rawValue
        display.sub = "Last checked \(cpClockString(aged.checked))"
        display.statusDescription = "Place in line not confirmed since \(cpClockString(aged.checked)). Refresh to check."
    }
    if let failure {
        // Keep what failed: show the real reason instead of a generic "Couldn't check".
        display.stale = true
        display.sub = failure.presentation.line
        // The reason takes the deadline's line, wrapped as a reason, not set as a deadline.
        display.subIsDeadline = false
        display.statusDescription = failure.presentation.statusDescription
    }
    if providerActionable != nil, reading?.provider.charging == nil,
       case .inLine(_, let phase, _, let offer?, _) = reading?.provider.waitlist, cpElapsingStates.contains(phase),
       offer.untilMs > 0, Double(offer.untilMs) <= now.timeIntervalSince1970 * 1_000 {
        // Android's elapsed card (`cpBeaconView`, unavailableTime): the body clears, and the way on
        // is ChargePoint's app or leaving the line. Its Auto pill does not look at the clock. Only
        // the timed states (QA-65, F-86a): an overdue card keeps its move body.
        display.deadline = nil; display.goTo = nil
        display.keys = CP_ASKING_STATES.contains(phase) ? cpAskingElapsedKeys : cpElapsedKeys
        display.primaryAction = nil // keys again: no one action
        display.bigAnswer = "—"; display.unit = ""; display.heroKind = CpHeroKind.count.rawValue
        display.railNotes = []; display.sub = cpTimeElapsedLine
        // The rail keeps ChargePoint's state word over the dash ("You're up / — / Time elapsed").
        display.railHeadline = cpRailHeadline(phase); display.subIsDeadline = false
        display.statusDescription = "Time elapsed. Refresh to check."
    }
    // A reading that can't be acted on, or a command still running, keeps its keys, as Android's
    // card does: the runtime's own origin check refuses a tap on a card that has changed, and
    // records it (Android's "ChargePoint changed — refresh to check").
    return display
}

/// The timed states whose body clears once their time passes (QA-65, F-86a): Android's `timedQueue`
/// (ACCEPT_PENDING, held, PASS), plus the fault / plug-out prompts with a deadline, whose Keep
/// charging / I'm done the rules refuse past it. PENDING_PLUG_OUT and OVER_STAYED keep their move
/// body ("Past move-by" with "Overdue" / "Complete", F-86b).
let cpElapsingStates: Set<String> = CP_HELD.union(["ACCEPT_PENDING", "PASS"]).union(CP_ASKING_STATES)

/// The rail's line once an offer's, hold's or snooze's deadline has passed (Android).
let cpTimeElapsedLine = "Time elapsed"

/// The keys of an offer, a hold or a snooze whose deadline has passed (Android `cpBeaconView`).
public let cpElapsedKeys = [CpKey(command: "open", label: cpOpenAppKeyLabel), CpKey(command: "leave", label: "Leave")]

/// A fault / plug-out prompt past its time (F-86c): ChargePoint's app only. Its own answers are
/// refused past the deadline, and nothing shows ChargePoint takes a leave in those phases.
public let cpAskingElapsedKeys = [CpKey(command: "open", label: cpOpenAppKeyLabel)]
