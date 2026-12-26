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
    /// Nobody knows how the last command ended (QA-416): the card says it may still go through.
    public var unanswered: Bool

    public init(state: CpState?, sessionKw: Double?, autoSnoozeFailed: Bool, signInLapsed: Bool, keyOrigin: String,
                brainMode: Bool, unanswered: Bool = false) {
        self.state = state; self.sessionKw = sessionKw; self.autoSnoozeFailed = autoSnoozeFailed
        self.signInLapsed = signInLapsed; self.keyOrigin = keyOrigin; self.brainMode = brainMode; self.unanswered = unanswered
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

// MARK: - Where a stage comes from (one read, #278 review)

public extension CpWidgetCardStage {
    /// From a brain read: its own state and its own answer's facts (`CpBrainReadResult.record`),
    /// never a second read of the cache, which a later write may have changed.
    static func brain(_ read: CpBrainReadResult, keyOrigin: String) -> CpWidgetCardStage {
        CpWidgetCardStage(state: read.state, sessionKw: read.record?.sessionKw,
                          autoSnoozeFailed: read.record?.autoSnoozeFailed == true,
                          signInLapsed: read.record?.signInLapsed == true, keyOrigin: keyOrigin, brainMode: true,
                          unanswered: read.unanswered)
    }

    /// This stage, saying what its snapshot says of the last command (QA-416): `unanswered` from the same feedback and moment.
    func saying(unanswered: Bool) -> CpWidgetCardStage {
        var stage = self
        stage.unanswered = unanswered
        return stage
    }

    /// From a kept brain answer (an entry drawn without reading the brain again).
    static func brain(_ record: CpBrainViewRecord, keyOrigin: String) -> CpWidgetCardStage {
        CpWidgetCardStage(state: record.state, sessionKw: record.sessionKw,
                          autoSnoozeFailed: record.autoSnoozeFailed == true, signInLapsed: record.signInLapsed == true,
                          keyOrigin: keyOrigin, brainMode: true)
    }

    /// From the phone's stored reading: its state (none: the Beacon card) and Auto's failed snooze.
    static func phone(_ stored: CpStoreSnapshot, keyOrigin: String) -> CpWidgetCardStage {
        let state: CpState?
        do { state = try stored.viewState } catch { state = nil }   // no view state: the Beacon card
        return CpWidgetCardStage(state: state, sessionKw: nil, autoSnoozeFailed: stored.autoSnoozeFailed,
                                 signInLapsed: false, keyOrigin: keyOrigin, brainMode: false)
    }
}

/// A fetched widget entry's snapshot and stage, from ONE read (#278 review, F-99a / F-101): a write
/// landing between the fetch and the stage can never pair one answer's snapshot (its keys' origin)
/// with another's state.
public enum CpWidgetEntryRead {
    /// `snapshot`, `storeFailed`, `brain`: the fetch's (`CpLiveSnapshot.fetchReporting`). Brain mode
    /// (`brain` set): the stage from that read itself. Phone mode: the store read once (`readStore`)
    /// for both, the snapshot being its display as the fetch's own is (`CpOwnedRuntime.refresh`).
    /// A store that couldn't be read: the fetch's card (already the unavailable one), with no stage;
    /// a store the fetch read but this read can't: `unavailable`, never a run card with no stage,
    /// which only the one card draws (QA-73 PR 6), and `fellBack` says so (#282 review): the widget
    /// then reads again at the failure pace and logs a failed read, as for the fetch's own failure.
    public static func entry(snapshot: CpSnapshot, storeFailed: Bool, brain: CpBrainReadResult?, now: Date,
                             unavailable: CpSnapshot, readStore: () throws -> CpStoreSnapshot,
                             keyOrigin: (CpSnapshot) -> String)
        -> (snap: CpSnapshot, stage: CpWidgetCardStage?, fellBack: Bool) {
        if storeFailed { return (snapshot, nil, false) }
        if let brain { return (snapshot, .brain(brain, keyOrigin: keyOrigin(snapshot)), false) }
        do {
            let stored = try readStore()
            let snap = try stored.displaySnapshot(now: now)
            return (snap, .phone(stored, keyOrigin: keyOrigin(snap)), false)
        } catch {
            return (unavailable, nil, true)   // unreadable now: the store's unavailable card, reported
        }
    }
}
