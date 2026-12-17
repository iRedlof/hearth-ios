import Foundation
import HearthCore

// Android's run lifecycle (ChargePointAutoLifecycle.kt `cpTrackPhase`), ported line for line.
// Android's `CpRun` carries the lifecycle fields itself; HearthCore's `CpRun` (shared with the
// iPhone) does not, so the brain keeps them beside it, in the run's `RunTrack` (run.json).
// Not ported: Android's plug-aware end (`cpPluggedAtEnd`, "Hold ran out · car was plugged in"):
// the brain's run has no car reading.

/// The lifecycle fields of Android's `CpRun`: [phase]/[phaseUntil], the last queued phase (and its
/// deadline) a live read showed this run, to tell how it left it; [outReads], consecutive reads
/// showing you out of line (one odd empty reply must not end a run); [lastAct], a snooze
/// (`CP_ACT_SNOOZE`) or a Leave (`CP_ACT_LEAVE`) was sent in [phase], else ""; [notice], the last
/// one-shot alert's key. The brain's own: [lastReadAt], when a reading last parsed (epoch ms, kept
/// to `CP_TRACK_READ_STEP_MS`), so a reading after a long gap is not taken as a miss; nil before
/// any.
public struct RunTrack: Codable, Sendable, Equatable {
    public var phase: String
    public var phaseUntil: Int64?
    public var outReads: Int
    public var lastAct: String
    public var notice: String
    public var lastReadAt: Int64?

    public init(phase: String = "", phaseUntil: Int64? = nil, outReads: Int = 0, lastAct: String = "",
                notice: String = "", lastReadAt: Int64? = nil) {
        self.phase = phase
        self.phaseUntil = phaseUntil
        self.outReads = outReads
        self.lastAct = lastAct
        self.notice = notice
        self.lastReadAt = lastReadAt
    }

    private enum CodingKeys: String, CodingKey { case phase, phaseUntil, outReads, lastAct, notice, lastReadAt }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        phase = try c.decodeIfPresent(String.self, forKey: .phase) ?? ""
        phaseUntil = try c.decodeIfPresent(Int64.self, forKey: .phaseUntil)
        outReads = try c.decodeIfPresent(Int.self, forKey: .outReads) ?? 0
        lastAct = try c.decodeIfPresent(String.self, forKey: .lastAct) ?? ""
        notice = try c.decodeIfPresent(String.self, forKey: .notice) ?? ""
        lastReadAt = try c.decodeIfPresent(Int64.self, forKey: .lastReadAt)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(phase, forKey: .phase)
        try c.encodeExplicitly(phaseUntil, forKey: .phaseUntil)
        try c.encode(outReads, forKey: .outReads)
        try c.encode(lastAct, forKey: .lastAct)
        try c.encode(notice, forKey: .notice)
        try c.encodeExplicitly(lastReadAt, forKey: .lastReadAt)
    }
}

/// A snooze was sent from the run's current phase (manual or Auto).
let CP_ACT_SNOOZE = "snooze"
/// A Leave was sent for the run (its reply may have been unclear): the line it empties is the owner's doing.
let CP_ACT_LEAVE = "leave"
/// A reading this long after the last one is not taken as a miss. The slowest run cadence is 5 min
/// (`RunCadence.activeRange`), so a longer gap means the brain was down or ChargePoint refused
/// reads, and what became of the offer or hold meanwhile is unknown (another phone may have answered it).
let CP_TRACK_STALE_MS: Int64 = 600_000
/// `lastReadAt` moves at most this often, so run.json is not rewritten at every 5 s deadline read;
/// small against `CP_TRACK_STALE_MS`.
let CP_TRACK_READ_STEP_MS: Int64 = 60_000
/// Re-read this soon after the first read that shows you out of line, before ending the run.
let CP_AUTO_OUT_CONFIRM_MS: Int64 = 20_000
/// A pass that began this long before the offer's deadline was a snooze (on some phone), not ChargePoint's timeout.
private let CP_PASS_EARLY_MS: Int64 = 5_000
/// ChargePoint's own pass after an unanswered offer is exactly 30 min (live 2026-11-05); a snooze reports its length + 1 s.
let CP_TIMEOUT_PASS_S: Int64 = 1800
/// Android `CP_QUEUE_PHASES` (ChargePointControl.kt).
let CP_QUEUE_PHASES: Set<String> = ["WAITING", "PENDING", "ACCEPT_PENDING", "PENDING_PLUG_IN",
                                    "DIB_PENDING_PLUG_IN", "PASS", "BLOCKED", "CHARGING", "CHARGING_FAULT",
                                    "DIB_PLUG_OUT", "PENDING_PLUG_OUT", "OVER_STAYED"]
/// Phases with the car plugged in (charging, a fault that keeps the session from starting, done, overstayed): the
/// hold was taken, so never a missed hold, session or not.
let CP_PLUGGED_PHASES: Set<String> = ["CHARGING", "CHARGING_FAULT", "DIB_PLUG_OUT", "PENDING_PLUG_OUT", "OVER_STAYED"]
/// Phases where you wait in line with no offer of your own (a PASS out of one means an offer came and went unseen).
private let CP_LINE_WAIT: Set<String> = ["WAITING", "PENDING"]

/// How a run's waitlist session ended (you're out of line, so the run disarms): after a snooze ChargePoint didn't keep,
/// an offer or a hold that ran out, or any other removal (ChargePoint's app, another phone, ChargePoint itself).
enum CpRunEnd: Sendable, Equatable { case lostAfterSnooze, offerRanOut, holdRanOut, removed }

/// What a live read means for the run's lifecycle, before the next step is decided.
enum CpTrackEvent: Sendable, Equatable {
    case none
    /// The first read showing you out of line: read again soon to confirm before ending the run.
    case confirmOut
    /// Out of line during a hold whose plug-in deadline `untilMs` is ahead: the car may be plugged in before
    /// ChargePoint shows its session, so the run neither ends nor alerts; Auto takes no step.
    case awaitPlugIn(untilMs: Int64)
    /// Out of line twice in a row: the run is over. `alert` unless it was only paused; `untilMs` is the last phase's
    /// deadline.
    case ended(CpRunEnd, alert: Bool, untilMs: Int64?)
    /// An offer or hold ran out unanswered while you stay in line (ChargePoint's own pass, usually).
    case missed(BrainLineAlert, untilMs: Int64?)
    /// Out of line twice in a row after an offer ran out unanswered, with Auto off (QA-10): the run
    /// is over, and the owner, who was to answer it, is told they lost the place.
    case ranOutWithAutoOff(untilMs: Int64?)
    /// With Auto off, an offer ran out unanswered and ChargePoint kept you in line on its pass
    /// (2026-12-17): told once, in the shared words. A missed hold with Auto off stays silent.
    case missedWithAutoOff(untilMs: Int64?)
}

struct CpTrack: Sendable, Equatable {
    let run: CpRun
    let track: RunTrack
    let event: CpTrackEvent
}

/// Follow the run through ChargePoint's live read. Pure. `live` is the queued phase (nil when not in line), `liveUntil`
/// its deadline, `liveStart` its start; `outOfQueue` is true only when the reply parsed and shows no queue (an
/// unreadable reply is neither); `charging`, a live session shows. Armed or not (so a later Resume knows): a seen PASS,
/// an offer or hold that ran out, or a new offer straight after a hold spends the session's pass (ChargePoint's count
/// can still say 1); leaving the queue ends the run (after a second read agrees). An armed run's missed offer or hold
/// is reported once.
///
/// The brain's own guards beside Android's: a live session or a plugged-in phase is never a miss; a
/// reading after a gap over `CP_TRACK_STALE_MS` is never a miss; a track from before 0.2.16 (no phase) keeps the
/// one-shot flags its run already had; an open hold waits for its plug-in (`cpTrackOut`).
func cpTrackPhase(_ run: CpRun, _ track: RunTrack, live: String?, liveUntil: Int64?, liveStart: Int64?,
                  outOfQueue: Bool, charging: Bool = false, now: Int64) -> CpTrack {
    guard let live else { return cpTrackOut(run, track, outOfQueue: outOfQueue, now: now) }
    let same = live == track.phase && liveUntil == track.phaseUntil
    let stale = track.lastReadAt.map { now - $0 > CP_TRACK_STALE_MS } ?? false
    let missed = !same && !charging && !stale ? cpMissed(track, live, liveStart, liveUntil, now) : nil
    let passed = live == "PASS" || missed != nil || cpPassedUnseen(track.phase, live)
    // A run.json from before 0.2.16 has no phase: the offer or hold it was announcing is not a new one
    let restored = track.phase.isEmpty
    var next = run
    next.snoozeUsed = run.snoozeUsed || passed
    // Drive now is per hold: a later hold (after a pass) gets its own
    next.drivePushed = run.drivePushed && (restored || (CP_HELD.contains(live) && liveUntil == track.phaseUntil))
    next.offerPushed = run.offerPushed && (restored || (live == "ACCEPT_PENDING" && same))
    var nextTrack = RunTrack(phase: live, phaseUntil: liveUntil, outReads: 0, lastAct: same ? track.lastAct : "",
                             notice: track.notice, lastReadAt: cpReadStamp(track.lastReadAt, now: now))
    // an offer missed between reads has no deadline of its own: its pass's start (when it ran out) keys and dates it
    let missedAt = track.phaseUntil ?? liveStart.flatMap { $0 > 0 ? $0 : nil }
    let key = "missed:\(track.phase):\(missedAt ?? 0)"
    guard let missed, track.notice != key, run.armed || missed == .missedOffer else {
        return CpTrack(run: next, track: nextTrack, event: .none)
    }
    nextTrack.notice = key
    let event: CpTrackEvent = run.armed ? .missed(missed, untilMs: missedAt) : .missedWithAutoOff(untilMs: missedAt)
    return CpTrack(run: next, track: nextTrack, event: event)
}

/// A read showing no queue. A hold whose plug-in deadline is ahead waits: the car may be plugged in before ChargePoint
/// shows its session, so empty readings alone neither end the run nor alert, and count nothing toward the end (from the
/// deadline on, Android's two readings). Not after our own snooze or Leave, which empties the line itself (Android's
/// "You lost your place" stands); a run whose Leave was sent ends silently: the empty line is the owner's doing.
private func cpTrackOut(_ run: CpRun, _ track: RunTrack, outOfQueue: Bool, now: Int64) -> CpTrack {
    guard outOfQueue, CP_QUEUE_PHASES.contains(track.phase) else { return CpTrack(run: run, track: track, event: .none) }
    var nextTrack = track
    nextTrack.lastReadAt = cpReadStamp(track.lastReadAt, now: now)
    let left = track.lastAct == CP_ACT_LEAVE
    if CP_HELD.contains(track.phase), track.lastAct.isEmpty, let until = track.phaseUntil, until > now {
        return CpTrack(run: run, track: nextTrack, event: .awaitPlugIn(untilMs: until))
    }
    if track.outReads == 0 {
        nextTrack.outReads = 1
        return CpTrack(run: run, track: nextTrack, event: .confirmOut)
    }
    let cause = cpRunEndCause(track, now: now)
    // QA-10: with Auto off the offer was the owner's to answer; losing the place to it is never silent.
    if !run.armed, !left, cause == .offerRanOut {
        return CpTrack(run: CpRun(), track: RunTrack(), event: .ranOutWithAutoOff(untilMs: track.phaseUntil))
    }
    // cpRunAfterEnd: none (the plug-aware "ran out" note is not ported)
    return CpTrack(run: CpRun(), track: RunTrack(),
                   event: .ended(cause, alert: run.armed && !left, untilMs: track.phaseUntil))
}

/// `lastReadAt` after a read at `now`: moved on once `CP_TRACK_READ_STEP_MS` has passed (or the clock went back).
private func cpReadStamp(_ last: Int64?, now: Int64) -> Int64 {
    guard let last, now >= last, now - last < CP_TRACK_READ_STEP_MS else { return now }
    return last
}

/// A pass happened that this run never saw as PASS: a new offer straight after a hold (a snooze somewhere, or
/// ChargePoint's timeout), or a hold or offer that went straight back to waiting in line (another phone snoozed it while
/// this one had no signal, and the pass ended before it read again). Counting it spent is the safe side: a snooze on a
/// spent pass drops you from the line, a skipped one only sends Drive now.
func cpPassedUnseen(_ was: String, _ live: String) -> Bool {
    (CP_HELD.contains(was) && live == "ACCEPT_PENDING")
        || ((CP_HELD.contains(was) || was == "ACCEPT_PENDING") && CP_LINE_WAIT.contains(live))
}

/// The run's last offer or hold ran out (its deadline passed) and ChargePoint moved on without you taking it.
private func cpMissed(_ track: RunTrack, _ live: String, _ liveStart: Int64?, _ liveUntil: Int64?,
                      _ now: Int64) -> BrainLineAlert? {
    // waiting in line, then a PASS: an offer came and went between reads. Missed only if it's ChargePoint's timeout pass;
    // any other length is a snooze another phone or ChargePoint's app sent (an unknown length still alerts)
    if CP_LINE_WAIT.contains(track.phase), live == "PASS" {
        var lengthS: Int64?
        if let liveStart, liveStart > 0, let liveUntil, liveUntil > liveStart { lengthS = (liveUntil - liveStart) / 1000 }
        return track.lastAct == CP_ACT_SNOOZE || (lengthS != nil && lengthS != CP_TIMEOUT_PASS_S) ? nil : .missedOffer
    }
    guard let until = track.phaseUntil else { return nil }
    if until > now || track.lastAct == CP_ACT_SNOOZE || CP_PLUGGED_PHASES.contains(live) { return nil }
    // a pass that began well before the deadline was somebody's snooze (another phone, ChargePoint's app), not a miss
    if live == "PASS", let liveStart, liveStart > 0, liveStart < until - CP_PASS_EARLY_MS { return nil }
    switch track.phase {
    case "ACCEPT_PENDING": return CP_HELD.contains(live) ? nil : .missedOffer
    case let phase where CP_HELD.contains(phase): return .missedHold
    default: return nil
    }
}

func cpRunEndCause(_ track: RunTrack, now: Int64) -> CpRunEnd {
    let ranOut = track.phaseUntil.map { $0 <= now } == true
    if track.lastAct == CP_ACT_SNOOZE { return .lostAfterSnooze }
    if track.phase == "ACCEPT_PENDING", ranOut { return .offerRanOut }
    if CP_HELD.contains(track.phase), ranOut { return .holdRanOut }
    return .removed
}

/// Names for logs, spelled out.
func cpRunEndName(_ cause: CpRunEnd) -> String {
    switch cause {
    case .lostAfterSnooze: "lost after snooze"
    case .offerRanOut: "offer ran out"
    case .holdRanOut: "hold ran out"
    case .removed: "removed"
    }
}
