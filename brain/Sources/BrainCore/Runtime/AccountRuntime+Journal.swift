import Foundation
import HearthCore

// The journal's lines for the run and the readings (`EventJournal`). The requests, the
// ChargePoint calls (`CpCallJournal`), the pushes (`PushCenter`) and the store's events
// (`record`) are logged where they happen.

/// What the journal logs of a reading: a `state` line is written whenever one of these changes.
struct JournalReading: Equatable, Sendable {
    /// ChargePoint's waitlist state (`NOT_QUEUED`, `IN_QUEUE`, `ACCEPT_PENDING`, `PENDING_PLUG_IN`, ...).
    let waitlist: String
    let position: Int?
    /// The offer's or hold's deadline, while one is known.
    let deadline: Date?
    /// Whether a charging session is on.
    let charging: Bool

    init(identity: CpObservedIdentity?, spot: SeenSpot?) {
        waitlist = identity?.phase ?? spot?.state ?? "NOT_QUEUED"
        position = spot?.position
        deadline = identity?.deadlineMs.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) } ?? spot?.offerUntil
        charging = identity?.sessionID != nil
    }

    init(waitlist: String, position: Int? = nil, deadline: Date? = nil, charging: Bool = false) {
        self.waitlist = waitlist
        self.position = position
        self.deadline = deadline
        self.charging = charging
    }
}

extension AccountRuntime {
    /// A `state` line when the reading differs from the last one logged.
    /// QA-56: in the middle of a charge, a reply that did not map (`mapped` false) says nothing of it,
    /// and one still CHARGING with no session needs the next to agree before the charge has ended.
    func journalReadingIfChanged(_ reading: JournalReading, mapped: Bool = true) async {
        if journalReading?.charging == true, !reading.charging {
            guard mapped else { return }
            if reading.waitlist == "CHARGING" {
                journalSessionMissing += 1
                guard journalSessionMissing > 1 else { return }
            }
        }
        if mapped { journalSessionMissing = 0 }
        guard reading != journalReading else { return }
        // An offer is due an alert only when the run has a phone to tell: a run from the dashboard
        // with no phone registered has none. Looked up first (the one suspension), then the change
        // is checked, recorded and logged with none, so two readings never log out of order.
        var owned = false
        if reading.waitlist == "ACCEPT_PENDING", let record = runRecord { owned = await hasRunPhone(record) }
        let previous = journalReading
        guard reading != previous else { return }
        journalReading = reading
        let alertOn = offerAlertOn
        journal.log(JournalEntry(t: clock.now(), kind: .state).with {
            $0.from = previous?.waitlist
            $0.to = reading.waitlist
            $0.position = reading.position
            $0.deadline = reading.deadline
            $0.charging = reading.charging
            $0.note = previous.map { Self.journalChange(from: $0, to: reading) }
            if reading.waitlist == "ACCEPT_PENDING" {
                $0.offerAlert = alertOn
                $0.owned = owned
            }
        })
    }

    /// Status replies that did not map leave the last reading as it was, and no line. When they go on
    /// that is said once, at the third in a row, and once more when one maps again (#312's review).
    func journalUnreadable(_ unreadable: Bool) {
        let before = unreadableReplies
        unreadableReplies = unreadable ? before + 1 : 0
        if unreadableReplies == Self.unreadableTold {
            journal.log(JournalEntry(t: clock.now(), kind: .error).with {
                $0.note = "ChargePoint's status could not be read \(Self.unreadableTold) times in a row; the last one is kept"
            })
        } else if !unreadable, before >= Self.unreadableTold {
            journal.log(JournalEntry(t: clock.now(), kind: .journal).with {
                $0.note = "ChargePoint's status can be read again, after \(before) replies"
            })
        }
    }

    private static let unreadableTold = 3

    /// How often ChargePoint names stations without a state isn't known (QA-268): a line at the first such
    /// reply and one with the count when they end. Nothing of the reply itself.
    func logStationsWithoutState(_ seen: Bool) async {
        let before = stationsWithoutState
        stationsWithoutState = seen ? before + 1 : 0
        if seen, before == 0 { await log.info("Reply shape stations-without-state: 1") }
        if !seen, before > 0 { await log.info("Reply shape stations-without-state: ended after \(before)") }
    }

    /// Whether the run has a phone to push to, as `runPushDevice` would find it, read-only: it never
    /// chooses or ties a phone, and never writes run.json (a log line must change nothing).
    private func hasRunPhone(_ record: RunRecord) async -> Bool {
        let sameRun = pushTrack.run == record.startedAt
        let tied = (sameRun ? pushTrack.device : nil) ?? record.deviceId
        if let tied, await pushes.device(tied) != nil { return true }
        guard tied != nil || record.source != BrainRequestSource.iphone.rawValue else { return false }
        return await pushes.offPhoneDevice() != nil
    }

    /// Whether the owner's alert for an offer now is on: the offer alert, or the second-offer alert
    /// once the run's snooze is spent (the alert `AccountRuntime+Auto` would choose).
    private var offerAlertOn: Bool {
        let alert: CpAlert = runRecord?.run.snoozeUsed == true ? .secondOffer : .offer
        return cpAlertAllowed(alert, prefs: settings.alerts.cpPrefs)
    }

    /// What changed, in words: "position 3 → 1", "charging started", ...
    private static func journalChange(from old: JournalReading, to new: JournalReading) -> String {
        var parts: [String] = []
        if old.waitlist != new.waitlist { parts.append("\(old.waitlist) → \(new.waitlist)") }
        if old.position != new.position {
            parts.append("position \(old.position.map(String.init) ?? "-") → \(new.position.map(String.init) ?? "-")")
        }
        if old.deadline != new.deadline { parts.append(new.deadline == nil ? "deadline cleared" : "new deadline") }
        if old.charging != new.charging { parts.append(new.charging ? "charging started" : "charging ended") }
        return parts.joined(separator: "; ")
    }

    /// The run's start, end and Auto changes (from `runRecord`'s `didSet`). A joinAuto's run start
    /// waits for its Auto (QA-74), so its one line says the Auto the run has (`releaseHeldRunStart`).
    func journalRunChange(from old: RunRecord?) {
        let now = clock.now()
        switch (old, runRecord) {
        case (nil, let started?):
            if holdingRunStart {
                heldRunStart = started
                return
            }
            journalRunStart(started, at: now)
        case (_?, nil):
            // A held start is told before its end: the timeline never has an end with no start.
            flushHeldRunStart()
            journal.log(JournalEntry(t: now, kind: .run).with {
                $0.outcome = "ended"
                $0.note = runEndReason
            })
            runEndReason = nil
        case (let before?, let after?):
            if before.startedAt != after.startedAt {
                flushHeldRunStart()
                journal.log(JournalEntry(t: now, kind: .run).with {
                    $0.outcome = "replaced"
                    $0.source = after.source
                    $0.autoOn = after.run.armed
                })
            } else if before.run.armed != after.run.armed {
                // Its held start line will say it (QA-74): the joinAuto's Auto is no second line.
                if heldRunStart?.startedAt == after.startedAt { return }
                journal.log(JournalEntry(t: now, kind: .auto).with { $0.autoOn = after.run.armed })
            }
        case (nil, nil):
            break
        }
    }

    /// The run's start line, with the Auto it has now.
    private func journalRunStart(_ started: RunRecord, at now: Date) {
        journal.log(JournalEntry(t: now, kind: .run).with {
            $0.outcome = "started"
            $0.source = started.source
            $0.autoOn = runRecord?.startedAt == started.startedAt ? runRecord?.run.armed : started.run.armed
            $0.device = started.deviceId.map(PushDevice.shortId)
        })
    }

    /// A joinAuto's run start is no longer held (QA-74): its line is told, with the Auto it has.
    func releaseHeldRunStart() {
        holdingRunStart = false
        flushHeldRunStart()
    }

    /// The held run start's line, now (its Auto known, or its run ending first).
    private func flushHeldRunStart() {
        guard let held = heldRunStart else { return }
        heldRunStart = nil
        journalRunStart(held, at: clock.now())
    }
}
