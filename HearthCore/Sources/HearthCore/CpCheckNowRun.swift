import Foundation

// MARK: - "Check ChargePoint now" runs (Diagnostics)

/// One run of the "Check ChargePoint now" action (Siri, Shortcuts, an automation), kept for the
/// ChargePoint Diagnostics block so a device shows whether an automation fired and what it did.
/// Secret-free by construction: an outcome, a time, a phase word, and a fixed short error text,
/// never a token, origin, account or site.
public struct CpCheckNowRun: Codable, Sendable, Equatable {
    public enum Outcome: String, Codable, Sendable {
        /// Auto-waitlist is off: the run only read ChargePoint.
        case readOnly
        /// Auto answered an offer with Accept during this run.
        case accepted
        /// Auto snoozed a hold during this run.
        case snoozed
        /// Auto is on and the read needed no step (`phase` says where the person was).
        case nothingToDo
        /// No ChargePoint session, or it needs signing in again.
        case notSignedIn
        /// The read, or Auto's step, failed (`error` says why).
        case failed
    }
    public let outcome: Outcome
    public let at: Date
    /// The waitlist phase the run found (`CpLivePhase` raw value, or "idle" when not in line).
    public let phase: String?
    public let error: String?

    public init(outcome: Outcome, at: Date, phase: String? = nil, error: String? = nil) {
        self.outcome = outcome; self.at = at; self.phase = phase
        self.error = error.map(cpLiveStartErrorText)
    }

    /// The run as the read found it. `state`: the stored state after the run, nil when it could
    /// not be read. `autoStep`: the step Auto took during this run, nil when it took none.
    /// `failure`: a fixed, secret-free reason when this run's read failed.
    public static func make(at: Date, state: CpState?, autoStep: CpActionRecord?,
                            failure: String?) -> CpCheckNowRun {
        guard let state else { return CpCheckNowRun(outcome: .failed, at: at, error: failure ?? "no ChargePoint state") }
        let phase = cpCheckNowPhase(state)
        if let failure { return CpCheckNowRun(outcome: .failed, at: at, phase: phase, error: failure) }
        if state.signedOut || !state.account.signedIn || state.account.needsReauth {
            return CpCheckNowRun(outcome: .notSignedIn, at: at)
        }
        if let autoStep { return autoStepRun(autoStep, at: at, phase: phase) }
        guard state.autoOn else { return CpCheckNowRun(outcome: .readOnly, at: at, phase: phase) }
        return CpCheckNowRun(outcome: .nothingToDo, at: at, phase: phase)
    }

    private static func autoStepRun(_ step: CpActionRecord, at: Date, phase: String) -> CpCheckNowRun {
        switch (step.action, step.outcome) {
        case (CpOwnedAction.accept.rawValue, cpActionOutcomeText(.success, action: .accept)):
            return CpCheckNowRun(outcome: .accepted, at: at, phase: phase)
        case (CpOwnedAction.snooze.rawValue, cpActionOutcomeText(.success, action: .snooze)):
            return CpCheckNowRun(outcome: .snoozed, at: at, phase: phase)
        default:
            return CpCheckNowRun(outcome: .failed, at: at, phase: phase, error: "Auto \(step.action): \(step.outcome)")
        }
    }

    /// One line for Diagnostics ("9:41 AM · nothing to do (in_line)").
    public var text: String {
        let time = HearthTimeFormatter.shortTime(at)
        switch outcome {
        case .readOnly: return "\(time) · read only (Auto off)"
        case .accepted: return "\(time) · accepted"
        case .snoozed: return "\(time) · snoozed"
        case .nothingToDo: return "\(time) · nothing to do (\(phase ?? "unknown"))"
        case .notSignedIn: return "\(time) · not signed in"
        case .failed: return "\(time) · failed: \(error ?? "unknown error")"
        }
    }
}

/// How many runs Diagnostics keeps.
public let CP_CHECK_NOW_RUNS_KEPT = 5

/// `runs` with `run` added: newest first, at most `CP_CHECK_NOW_RUNS_KEPT`.
public func cpCheckNowRuns(adding run: CpCheckNowRun, to runs: [CpCheckNowRun]) -> [CpCheckNowRun] {
    let newestFirst = ([run] + runs).sorted { $0.at > $1.at }
    return Array(newestFirst.prefix(CP_CHECK_NOW_RUNS_KEPT))
}

/// The phase word for a run: the Live Activity's phase while in line or charging, else "idle".
func cpCheckNowPhase(_ state: CpState) -> String {
    cpLiveContent(state)?.phase.rawValue ?? "idle"
}
