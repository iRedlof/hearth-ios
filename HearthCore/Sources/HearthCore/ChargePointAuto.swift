import Foundation

// The ChargePoint auto-waitlist engine — ported 1:1 from Android `ChargePointAuto.kt`. This is the
// PURE decision layer (the "auto state movement"): it decides what to do (accept / snooze-once /
// drive-now alert / wake later / done) from the current waitlist state. The *runtime* that acts on
// these steps is best-effort on iOS (see ChargePointRun / notes) — but this logic is exact.

public let CP_AUTO_MARGIN_MS: Int64 = 120_000      // act 2 min before each deadline
/// "Right away": a lead longer than any offer, so an offer that is seen is acted on in that same
/// run — including one whose deadline ChargePoint did not send.
public let CP_AUTO_MARGIN_RIGHT_AWAY_MS: Int64 = .max
/// How far past its deadline an offer is still tried, for clock drift between the phone and ChargePoint.
public let CP_ACCEPT_LATE_GRACE_MS: Int64 = 30_000
/// Whether an offer names a real charger Hearth could accept blind: a positive device id and port.
/// One rule for the engine and the widget's reload timing, so they never disagree.
public func cpChargerKnown(deviceId: Int64?, port: Int?) -> Bool {
    (deviceId ?? 0) > 0 && (port ?? 0) > 0
}
public let CP_AUTO_SNOOZE_SECONDS = 3600           // auto-snooze length (60 min)
/// The snooze lengths ChargePoint's own app offers, in minutes: the picker's choices (Android
/// `ChargePointConfirmActivity`).
public let CP_SNOOZE_CHOICE_MINUTES = [10, 30, 60]
public let CP_HELD: Set<String> = ["PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN"]

/// A command the user or engine can issue. Carries the snooze length where relevant.
public enum CpCommand: Sendable, Equatable {
    case join, leave, accept, snooze(Int), unsnooze, start, stop, still, done, open, signin, location, auto, stopauto
}

/// What the engine decides to do this tick.
public enum CpAlert: Sendable, Equatable {
    case offer, secondOffer, accepted, snoozed   // user-gated (CpAlertPrefs)
    case driveNow, failed, signedOut, done        // operational — always sent
    case doneCharging                             // every charge, gated by `CpAlertPrefs.move`
    case pluggedIn                                // plug-aware Auto held off a snooze — always sent
}
public enum CpAutoStep: Sendable, Equatable {
    case accept(CpRun)
    case snooze(CpRun)
    case wakeAt(Int64)              // ms-since-epoch to re-run the engine
    case alert(CpAlert, CpRun)
    case done
    case idle
}

/// The persisted auto-run record (Android `CpRun`). `startedAt` identifies a run so a late async
/// result can't rearm a paused/replaced run; `failedState`/`failedUntil` park a run after repeated
/// command failure so it isn't retried every poll until the user recovers it manually.
public struct CpRun: Sendable, Equatable {
    public var armed: Bool
    public var snoozeUsed: Bool
    public var drivePushed: Bool
    public var startedAt: Int64
    public var offerPushed: Bool
    public var failedState: String
    public var failedUntil: Int64?
    public var failedReason: String

    public init(armed: Bool = false, snoozeUsed: Bool = false, drivePushed: Bool = false,
                startedAt: Int64 = 0, offerPushed: Bool = false, failedState: String = "",
                failedUntil: Int64? = nil, failedReason: String = "") {
        self.armed = armed; self.snoozeUsed = snoozeUsed; self.drivePushed = drivePushed
        self.startedAt = startedAt; self.offerPushed = offerPushed; self.failedState = failedState
        self.failedUntil = failedUntil; self.failedReason = failedReason
    }
}

/// When Auto accepts an offer. Android accepts in the last two minutes and relies on an exact alarm
/// to wake then; an iPhone cannot promise a wake at a set time, so there the default is to accept
/// as soon as the offer is seen (two offers in a row ran out on a real account, 2026-11-28).
public enum CpAcceptMode: String, Sendable, Equatable, CaseIterable, Codable {
    case rightAway
    case lastTwoMinutes

    /// What a phone that has never been asked uses.
    public static let iosDefault: CpAcceptMode = .rightAway

    /// The lead `cpAutoDecide` gives an offer.
    public var marginMs: Int64 {
        switch self {
        case .rightAway: return CP_AUTO_MARGIN_RIGHT_AWAY_MS
        case .lastTwoMinutes: return CP_AUTO_MARGIN_MS
        }
    }

    public var title: String {
        switch self {
        case .rightAway: return "Right away"
        case .lastTwoMinutes: return "In the last 2 minutes"
        }
    }

    public var detail: String {
        switch self {
        case .rightAway: return "As soon as Hearth sees the offer"
        case .lastTwoMinutes: return "Just before the offer runs out"
        }
    }

    /// A stored value this build does not know reads as the default, never as a broken record.
    public init(stored: String?) { self = stored.flatMap(CpAcceptMode.init(rawValue:)) ?? .iosDefault }
}

/// The core decision. Ported from `cpAutoDecide` (ChargePointAuto.kt:40-58): `marginMs` is
/// Android's one lead for every step. `acceptMarginMs`, when given, is the lead for accepting an
/// offer alone (`CpAcceptMode.marginMs`); snoozing a hold and the drive alert keep `marginMs`.
/// `chargerKnown` says the offer names its charger and port (`deviceId` and `portNo`): "Right away"
/// accepts an offer with no deadline blind only then (shared rule with Android).
public func cpAutoDecide(_ run: CpRun, state: String, untilMs: Int64?, snoozesLeft: Int?,
                         charging: Bool, now: Int64, marginMs: Int64 = CP_AUTO_MARGIN_MS,
                         acceptMarginMs: Int64? = nil, chargerKnown: Bool = true) -> CpAutoStep {
    if !run.armed { return .idle }
    if charging || state == "CHARGING" { return .done }
    if run.failedState == state && run.failedUntil == untilMs { return .idle }

    // act now if within the margin of the deadline, else schedule a wake just before it
    func timed(_ act: CpAutoStep, margin: Int64) -> CpAutoStep {
        if margin == CP_AUTO_MARGIN_RIGHT_AWAY_MS {
            // An offer well past its deadline can't be taken; ChargePoint would refuse it. A few seconds
            // past is still tried: the phone's clock and ChargePoint's can differ (shared rule with Android).
            if let until = untilMs, now - until > CP_ACCEPT_LATE_GRACE_MS { return .idle }
            return act
        }
        guard let until = untilMs else { return .idle }
        return (until - now <= margin) ? act : .wakeAt(until - margin)
    }

    switch state {
    case "ACCEPT_PENDING":
        let margin = acceptMarginMs ?? marginMs
        // ChargePoint sent neither a deadline nor a charger: nothing says this offer is still the
        // one an accept would answer, and a reply that keeps repeating it would be re-accepted every
        // poll. Tell the person once instead, as "In the last 2 minutes" announces an offer.
        if margin == CP_AUTO_MARGIN_RIGHT_AWAY_MS, untilMs == nil, !chargerKnown { return cpOfferHeadsUp(run) }
        return timed(.accept(run), margin: margin)
    case let s where CP_HELD.contains(s):
        // Android's rule (ChargePointAuto.kt): the session's pass spent, or Drive now already
        // sent, never snoozes. An unknown count (nil) is not 0: the snooze is tried, and its
        // admission re-read must not show an explicit 0 (`cpPermits`, QA-104). Only a known 0 skips it.
        if snoozesLeft != 0 && !run.snoozeUsed && !run.drivePushed {
            var r = run; r.snoozeUsed = true
            return timed(.snooze(r), margin: marginMs)
        } else if run.drivePushed {
            return .idle
        } else {
            var r = run; r.drivePushed = true
            return .alert(.driveNow, r)
        }
    default:
        return .idle
    }
}

/// The one-shot "your turn" alert for the current offer (second offer once the snooze is spent).
private func cpOfferHeadsUp(_ run: CpRun) -> CpAutoStep {
    if run.offerPushed { return .idle }
    var r = run; r.offerPushed = true
    return .alert(r.snoozeUsed ? .secondOffer : .offer, r)
}

// ── Persisted-state helpers (all pure) ───────────────────────────────────────

/// The run to keep after acting on a step: on success the step carries the new run; on failure keep `before`.
public func cpAfterAct(_ before: CpRun, _ step: CpAutoStep, _ success: Bool) -> CpRun {
    guard success else { return before }
    switch step {
    case .accept(let r), .snooze(let r), .alert(_, let r): return r
    default: return before
    }
}

/// Only explicit Join-with-Auto resumes the run; manual choices preserve its mode and history.
public func cpArmForCommand(_ run: CpRun, _ command: CpCommand, autoRun: Bool, now: Int64) -> CpRun {
    if command == .join && autoRun { return cpResumeRun(run, nil, now) }
    return run
}

/// Manual waitlist commands preserve Auto. Pause and completed charging end unattended work.
public func cpManualEndsRun(_ command: CpCommand) -> Bool { false }

/// Pause keeps the run's history (so it can resume), just disarms it.
public func cpPauseRun(_ run: CpRun) -> CpRun { var r = run; r.armed = false; return r }

/// Resume: clear any parked failure, re-arm, and honour a spent snooze (from history or CP's count).
public func cpResumeRun(_ run: CpRun, _ snoozesLeft: Int?, _ now: Int64) -> CpRun {
    var r = clearedFailure(run)
    r.armed = true
    r.snoozeUsed = run.snoozeUsed || (snoozesLeft == 0)
    r.startedAt = run.startedAt == 0 ? now : run.startedAt
    return r
}

/// Fold a manual command into the run: Snooze spends the snooze; manual commands preserve mode/history.
/// A failed command (success == false) changes nothing.
public func cpAfterManual(_ run: CpRun, _ command: CpCommand, _ success: Bool) -> CpRun {
    guard success else { return run }
    switch command {
    case .snooze: var r = clearedFailure(run); r.snoozeUsed = true; return r
    default: return clearedFailure(run)
    }
}

/// Park the run after a command kept failing at this phase, so the engine stops retrying it.
public func cpRecordAutoFailure(_ run: CpRun, _ state: String, _ until: Int64?, _ reason: String) -> CpRun {
    var r = run; r.failedState = state; r.failedUntil = until; r.failedReason = reason; return r
}

/// Merge a (possibly late) auto result back onto the current run: ignore it if the run was paused to
/// a different identity or already reset; otherwise apply the step's result but keep the current
/// armed state (so a pause that happened meanwhile sticks).
public func cpMergeAutoResult(_ before: CpRun, _ current: CpRun, _ step: CpAutoStep, _ success: Bool) -> CpRun {
    cpMergeRunUpdate(before, current, cpAfterAct(before, step, success))
}

/// Merge an asynchronous refresh result without replacing newer user mode/history.
public func cpMergeRunUpdate(_ before: CpRun, _ current: CpRun, _ result: CpRun) -> CpRun {
    guard current.startedAt == before.startedAt, current != CpRun() else { return current }
    var merged = result
    merged.armed = current.armed && result.armed
    merged.snoozeUsed = merged.snoozeUsed || current.snoozeUsed
    merged.drivePushed = merged.drivePushed || current.drivePushed
    // Unlike snooze history, this flag resets between offer episodes.
    if current.offerPushed != before.offerPushed { merged.offerPushed = current.offerPushed }
    if current.failedState != before.failedState || current.failedUntil != before.failedUntil {
        merged.failedState = current.failedState
        merged.failedUntil = current.failedUntil
        merged.failedReason = current.failedReason
    }
    return merged
}

private func clearedFailure(_ run: CpRun) -> CpRun {
    var r = run; r.failedState = ""; r.failedUntil = nil; r.failedReason = ""; return r
}

// ── Wire format (persist a CpRun as one string) ──────────────────────────────

public func cpRunToWire(_ r: CpRun) -> String {
    [r.armed ? "1" : "0", r.snoozeUsed ? "1" : "0", r.drivePushed ? "1" : "0", String(r.startedAt),
     r.offerPushed ? "1" : "0", r.failedState, r.failedUntil.map(String.init) ?? "", r.failedReason]
        .joined(separator: "|")
}

public func cpRunFromWire(_ s: String) -> CpRun {
    if s.isEmpty { return CpRun() }
    let p = s.split(separator: "|", maxSplits: 7, omittingEmptySubsequences: false).map(String.init)
    guard p.count == 8 else { return CpRun() }
    return CpRun(armed: p[0] == "1", snoozeUsed: p[1] == "1", drivePushed: p[2] == "1",
                 startedAt: Int64(p[3]) ?? 0, offerPushed: p[4] == "1", failedState: p[5],
                 failedUntil: p[6].isEmpty ? nil : Int64(p[6]), failedReason: p[7])
}
