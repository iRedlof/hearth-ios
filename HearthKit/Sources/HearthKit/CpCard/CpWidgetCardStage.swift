import Foundation

// MARK: - QA-73 PR 5: what a widget timeline entry carries for the one card

/// The stage a medium widget's timeline entry is drawn from: the state its snapshot was made from
/// and the facts beside it, read once when the entry is made (Hearth Brain's kept answer in brain
/// mode, else the phone's stored reading), never while the widget draws. With the entry's snapshot,
/// open step and date it is everything `CpCardModel.widget(_:stage:confirm:confirmPhase:now:)` needs.
public struct CpWidgetCardStage: Equatable, Sendable {
    /// The state the snapshot was drawn from; nil when there is none (not read, signed out): the
    /// widget then draws `CpBeaconView`.
    public var state: CpState?
    /// The brain's own read of the session's power (brain 0.3.40), when ChargePoint's reading has none.
    public var sessionKw: Double?
    /// Auto's snooze of this hold failed (`cpAutoSnoozeFailed`, F-99a): Snooze now leads.
    public var autoSnoozeFailed: Bool
    /// The brain says the sign-in lapsed, with no good reading since (F-98b).
    public var signInLapsed: Bool
    /// The target the card's keys send (`CpCardSource.keyOrigin`); empty: none.
    public var keyOrigin: String
    /// Hearth Brain runs ChargePoint: its keys answer through the brain.
    public var brainMode: Bool

    public init(state: CpState?, sessionKw: Double?, autoSnoozeFailed: Bool, signInLapsed: Bool, keyOrigin: String,
                brainMode: Bool) {
        self.state = state; self.sessionKw = sessionKw; self.autoSnoozeFailed = autoSnoozeFailed
        self.signInLapsed = signInLapsed; self.keyOrigin = keyOrigin; self.brainMode = brainMode
    }
}

public extension CpWidgetCardStage {
    /// The widget gallery's sample (WidgetKit's preview, the app's gallery): an offer at a made-up
    /// garage, drawn as the one card like every run state. Its keys carry no target.
    static func sample(now: Date) -> (snap: CpSnapshot, stage: CpWidgetCardStage) {
        let deadline = now.addingTimeInterval(165)
        let offer = CpOffer(deviceId: 1, port: 1, charger: "MG-29 P3",
                            untilMs: Int64(deadline.timeIntervalSince1970 * 1000))
        let state = CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                            location: CpLocation(name: "Main garage", address: "", deviceIds: [1, 2],
                                                 bounds: cpBounds(lat: 0, lon: 0)),
                            now: nil, waitlist: .inLine(place: 1, state: "ACCEPT_PENDING", stations: 2, offer: offer, auto: true),
                            charging: nil, autoOn: true, floors: [], snoozesLeft: 1)
        let snap = cpSnapshot(state, email: "driver", checkedAt: HearthTimeFormatter.shortTime(now), now: now)
        return (snap, CpWidgetCardStage(state: state, sessionKw: nil, autoSnoozeFailed: false, signInLapsed: false,
                                        keyOrigin: "", brainMode: false))
    }
}
