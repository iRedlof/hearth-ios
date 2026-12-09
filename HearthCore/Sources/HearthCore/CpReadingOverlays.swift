import Foundation

// The parts of the iPhone's card that come from a kept reading alone, shared with Hearth Brain
// (ruling R22): the state assembled from a reading (`CpStoreSnapshot.viewState`), whether the
// reading names something to act on, and the overlays `CpStoreSnapshot.displaySnapshot` puts on
// the drawn card for it (an aged place in line, a failed check, an elapsed offer, keys cleared
// while nothing is actionable). The brain calls these same functions, so its `phone` view is
// drawn as the app draws its own.

public extension CpStoredReading {
    /// A reading kept outside the app's store (Hearth Brain's own).
    init(_ provider: CpProviderReading, observedAt: Date) {
        self.init(provider: provider, observedAt: observedAt)
    }
}

/// The state the card is drawn from, from a kept reading (nil before the first one). `joinExpired`
/// is the session's: the account host refused Join. While in line or charging the card keeps
/// showing that (Android `cantJoin` only replaces the idle card).
public func cpViewState(reading: CpProviderReading?, signedIn: Bool, hasCredential: Bool, expired: Bool,
                        joinExpired: Bool, location: CpLocation?, autoOn: Bool) -> CpState {
    var joinNeedsSignIn = joinExpired
    if joinExpired, let reading {
        if reading.charging != nil { joinNeedsSignIn = false }
        if case .inLine = reading.waitlist { joinNeedsSignIn = false }
    }
    return CpState(signedOut: !signedIn,
                   account: cpAccount(hasSession: hasCredential, expired: expired, joinExpired: joinNeedsSignIn),
                   location: location, now: reading?.availability, waitlist: reading?.waitlist ?? .notQueued,
                   charging: reading?.charging, autoOn: autoOn,
                   floors: reading?.floors ?? [], snoozesLeft: reading?.snoozesLeft)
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
public func cpApplyReadingOverlays(_ drawn: CpSnapshot, reading: CpStoredReading?, failure: CpStateFailure?,
                                   providerActionable: Bool?, operationPending: Bool, autoArmed: Bool,
                                   signedIn: Bool, now: Date) -> CpSnapshot {
    var display = drawn
    if let aged = cpAgedPlace(reading, now: now), display.bigAnswer == "#\(aged.place)" {
        // The line moves. A place nobody has confirmed for this long is not shown as today's.
        display.bigAnswer = "In line"; display.unit = ""
        display.sub = "Last checked \(cpClockString(aged.checked))"
        display.statusDescription = "Place in line not confirmed since \(cpClockString(aged.checked)). Refresh to check."
    }
    if let failure {
        // Keep what failed: show the real reason instead of a generic "Couldn't check".
        display.stale = true
        display.sub = failure.presentation.line
        display.statusDescription = failure.presentation.statusDescription
    }
    if providerActionable != nil, reading?.provider.charging == nil,
       case .inLine(_, _, _, let offer?, _) = reading?.provider.waitlist,
       offer.untilMs > 0, Double(offer.untilMs) <= now.timeIntervalSince1970 * 1_000 {
        display.deadline = nil; display.goTo = nil; display.keys = []
        display.bigAnswer = "—"; display.unit = ""
        display.railNotes = []; display.sub = "Time\nelapsed"
        display.statusDescription = "Time elapsed. Refresh to check."
        if !autoArmed { display.autoControl = .disabled }
    }
    if providerActionable == false || operationPending {
        display.keys = []
        if display.actionLabel == "Join" { display.actionLabel = "Open"; display.showOpen = false }
        if !autoArmed, signedIn { display.autoControl = .disabled }
    }
    return display
}
