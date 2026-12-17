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
}

extension AccountRuntime {
    /// A `state` line when the reading differs from the last one logged.
    func journalReadingIfChanged(_ reading: JournalReading) {
        let previous = journalReading
        guard reading != previous else { return }
        journalReading = reading
        journal.log(JournalEntry(t: clock.now(), kind: .state).with {
            $0.from = previous?.waitlist
            $0.to = reading.waitlist
            $0.position = reading.position
            $0.deadline = reading.deadline
            $0.charging = reading.charging
            $0.note = previous.map { Self.journalChange(from: $0, to: reading) }
        })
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

    /// The run's start, end and Auto changes (from `runRecord`'s `didSet`).
    func journalRunChange(from old: RunRecord?) {
        let now = clock.now()
        switch (old, runRecord) {
        case (nil, let started?):
            journal.log(JournalEntry(t: now, kind: .run).with {
                $0.outcome = "started"
                $0.source = started.source
                $0.autoOn = started.run.armed
                $0.device = started.deviceId.map(PushDevice.shortId)
            })
        case (_?, nil):
            journal.log(JournalEntry(t: now, kind: .run).with {
                $0.outcome = "ended"
                $0.note = runEndReason
            })
            runEndReason = nil
        case (let before?, let after?):
            if before.startedAt != after.startedAt {
                journal.log(JournalEntry(t: now, kind: .run).with {
                    $0.outcome = "replaced"
                    $0.source = after.source
                    $0.autoOn = after.run.armed
                })
            } else if before.run.armed != after.run.armed {
                journal.log(JournalEntry(t: now, kind: .auto).with { $0.autoOn = after.run.armed })
            }
        case (nil, nil):
            break
        }
    }
}
