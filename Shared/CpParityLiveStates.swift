import SwiftUI
import HearthKit

/// ChargePoint cards the live widget draws beyond the catalog's plain mappings: each goes through
/// the same functions the widget runs (`cpApplyReadingOverlays`, `cpOwnedOperationDisplay`,
/// `cpSnoozeNowFirst`, `CpBrainNotice`, `CpBrainCard`), so a parity capture shows what the owner
/// sees, not a fixture that skips the overlays (parity review, 2026-12-08).
@MainActor enum CpParityLiveStates {
    private static let scope = "parity-fixture"

    static func cards(now: Date) -> [CpParityCard] {
        let offer = state("ACCEPT_PENDING", snoozes: 1, now: now)
        let held = state("PENDING_PLUG_IN", snoozes: 1, now: now)
        let snoozed = state("PASS", snoozes: nil, now: now)
        let idle = state(nil, snoozes: nil, now: now)
        let charging = state("CHARGING", snoozes: nil, now: now, charging: true)
        var signedOut = idle; signedOut.signedOut = true; signedOut.location = nil
        signedOut.account = cpAccount(hasSession: false, expired: false)
        var noLocation = idle; noLocation.location = nil
        var autoOffer = offer; autoOffer.autoOn = true
        var autoHeld = held; autoHeld.autoOn = true
        var expiredCharging = charging; expiredCharging.signedOut = true
        expiredCharging.account = cpAccount(hasSession: true, expired: true)
        var unread = idle; unread.now = nil
        // Past their time; each card's body says what ran out from its state, as the widget's
        // timeline entry carries it (`cpElapsedKind`, F-89 item 9).
        let expired: [String: CpState] = [
            "live_expired_offer": state("ACCEPT_PENDING", snoozes: 1, now: now, until: -60),
            "live_expired_held": state("PENDING_PLUG_IN", snoozes: 1, now: now, until: -60),
            "live_expired_snoozed": state("PASS", snoozes: nil, now: now, until: -60),
            "live_expired_overstayed": state("OVER_STAYED", snoozes: nil, now: now, until: -60),
            "live_expired_done": state("PENDING_PLUG_OUT", snoozes: nil, now: now, until: -60),
            "live_expired_fault": state("CHARGING_FAULT", snoozes: nil, now: now, until: -60),
            "live_expired_fault_session": state("CHARGING_FAULT", snoozes: nil, now: now, until: -60, charging: true),
            "live_expired_unplugged": state("DIB_PLUG_OUT", snoozes: nil, now: now, until: -60),
        ]
        let cards: [(String, CpSnapshot, CpState?)] = [
            ("live_check_failed", failedCheck(idle, now: now), idle),
            ("live_offer_check_failed", failedCheck(offer, now: now), offer),
            ("live_held_check_failed", failedCheck(held, now: now), held),
            ("live_working_accept", cpOwnedOperationDisplay(overlaid(offer, now: now), action: .accept, stage: .admitted), offer),
            ("live_expired_offer", overlaid(expired["live_expired_offer"]!, now: now), expired["live_expired_offer"]),
            ("live_expired_held", overlaid(expired["live_expired_held"]!, now: now), expired["live_expired_held"]),
            ("live_expired_snoozed", overlaid(expired["live_expired_snoozed"]!, now: now), expired["live_expired_snoozed"]),
            // QA-65 / F-86a / F-86b: the move and question states past their time, as drawn.
            ("live_expired_overstayed", overlaid(expired["live_expired_overstayed"]!, now: now), expired["live_expired_overstayed"]),
            ("live_expired_done", overlaid(expired["live_expired_done"]!, now: now), expired["live_expired_done"]),
            ("live_expired_fault", overlaid(expired["live_expired_fault"]!, now: now), expired["live_expired_fault"]),
            ("live_expired_fault_session", overlaid(expired["live_expired_fault_session"]!, now: now), expired["live_expired_fault_session"]),
            ("live_expired_unplugged", overlaid(expired["live_expired_unplugged"]!, now: now), expired["live_expired_unplugged"]),
            ("live_unactionable_offer", overlaid(offer, now: now, actionable: false), offer),
            ("live_before_reading", overlaid(unread, now: now, read: false), unread),
            ("live_auto_offer", overlaid(autoOffer, now: now), autoOffer),
            ("live_auto_snooze_failed", { var card = overlaid(autoHeld, now: now); card.keys = cpSnoozeNowFirst(card.keys); return card }(), autoHeld),
            ("live_charging_expired", phone(expiredCharging, now: now), expiredCharging),
            ("brain_available", brain(idle, now: now), idle),
            ("brain_offer", brain(offer, now: now), offer),
            ("brain_held", brain(held, now: now), held),
            ("brain_snoozed", brain(snoozed, now: now), snoozed),
            ("brain_charging", brain(charging, now: now), charging),
            ("brain_charging_stop", brain(charging, now: now, canStop: true), charging),
            ("brain_signed_out", brain(signedOut, now: now), signedOut),
            ("brain_no_location", brain(noLocation, now: now), noLocation),
            ("brain_unreachable", unreachable(offer, now: now), offer),
        ]
        // The commands running on these cards, from the operations that draw them.
        let running = ["live_working_accept": cpRunningCommand(action: .accept, stage: .admitted)]
        return cards.map {
            CpParityCard(id: $0.0, card: $0.1, state: $0.2, running: running[$0.0] ?? nil,
                         autoSnoozeFailed: $0.0 == "live_auto_snooze_failed", brain: $0.0.hasPrefix("brain_"))
        }
    }

    private static func state(_ status: String?, snoozes: Int?, now: Date, until: TimeInterval = 1690,
                              charging: Bool = false) -> CpState {
        let location = CpLocation(name: CpParityData.site, address: "", deviceIds: Array(1...43).map(Int64.init),
                                  bounds: cpBounds(lat: 0, lon: 0))
        let offer = CpOffer(deviceId: 1, port: 1, charger: CpParityData.charger,
                            untilMs: Int64(now.addingTimeInterval(until).timeIntervalSince1970 * 1000),
                            startMs: Int64(now.addingTimeInterval(600).timeIntervalSince1970 * 1000))
        let floors = zip(["P2", "P3", "P4", "P5", "P6"], [14, 18, 22, 22, 10]).enumerated().map { index, pair in
            CpFloor(level: pair.0, free: status == nil ? [8, 17, 22, 21, 10][index] : 0, total: pair.1)
        }
        let session = charging ? CpCharging(sessionId: 9, powerKw: 6.6, energyKwh: 7.4, minutes: 65, canStop: true,
                                            miles: 24, vehicle: "Tesla Model Y", charger: CpParityData.charger) : nil
        return CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                       location: location, now: CpNow(free: 78, inUse: 7, offline: 1, stations: 43),
                       waitlist: status.map { .inLine(place: $0 == "WAITING" ? 3 : nil, state: $0, stations: 43,
                                                      offer: offer, auto: false) } ?? .notQueued,
                       charging: session, autoOn: false, floors: floors, snoozesLeft: snoozes)
    }

    private static func phone(_ s: CpState, now: Date) -> CpSnapshot {
        var snap = cpSnapshot(s, email: CpParityData.email, checkedAt: CpParityData.checked, now: now)
        snap.origin = CpParityData.origin
        return snap
    }

    /// `displaySnapshot`'s overlays for a signed-in card with a kept reading.
    private static func overlaid(_ s: CpState, now: Date, actionable: Bool = true, read: Bool = true,
                                 failure: CpStateFailure? = nil) -> CpSnapshot {
        let reading = read ? CpStoredReading(CpProviderReading(waitlist: s.waitlist, charging: s.charging,
                                                               availability: s.now, floors: s.floors,
                                                               snoozesLeft: s.snoozesLeft), observedAt: now) : nil
        return cpApplyReadingOverlays(phone(s, now: now), reading: reading, failure: failure,
                                      providerActionable: read ? actionable : nil, operationPending: false,
                                      autoArmed: s.autoOn, signedIn: true, now: now)
    }

    private static func failedCheck(_ s: CpState, now: Date) -> CpSnapshot {
        overlaid(s, now: now, failure: CpStateFailure(message: "No connection", attemptedAt: now, kind: .network))
    }

    private static func brainRead(_ s: CpState, now: Date, canStop: Bool) -> CpBrainReadResult {
        let view = CpBrainPhoneView(state: s, display: cpSnapshot(s, email: CpParityData.email,
                                                                  checkedAt: CpParityData.checked, now: now), observedAt: now)
        let stop = canStop ? HaBrainStopTarget(snapshot: Data(#"{"stopTarget":{"sessionId":9}}"#.utf8)) : nil
        return CpBrainReadResult(display: CpBrainNotice.card(for: view, checkedAt: now), probe: .present, state: s,
                                 failure: nil, target: nil, canStop: canStop, stopTarget: stop)
    }

    private static func brain(_ s: CpState, now: Date, canStop: Bool = false) -> CpSnapshot {
        CpBrainCard.actionable(brainRead(s, now: now, canStop: canStop), scope: scope, feedback: nil, now: now)
    }

    /// The brain stopped answering after this card was read: Android's failed check on it.
    private static func unreachable(_ s: CpState, now: Date) -> CpSnapshot {
        let last = brainRead(s, now: now, canStop: false)
        let failed = CpBrainReadResult(display: CpBrainNotice.unreachable(from: last.display, checkedAt: now),
                                       probe: .unreachable, state: s, failure: CpBrainFailure.unreachable)
        return CpBrainCard.actionable(failed, scope: scope, feedback: nil, now: now)
    }
}
