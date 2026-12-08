import Foundation

/// Owner lines for a brain answer that has no view to draw. None is a ChargePoint sign-in prompt.
public enum CpBrainText {
    public static let unreachable = HaBrainText.unreachable
    public static let notAllowed = HaBrainText.notAllowed
    public static let updateHearth = "Update Hearth to use this Hearth Brain"
    public static let updateBrain = "Update Hearth Brain to use it on this iPhone"
    public static let notReadYet = "Hearth Brain hasn’t read ChargePoint yet"
    public static let haSignIn = "Home Assistant signed out: sign in again in Hearth"
}

/// Fixed, secret-free reasons for "Check ChargePoint now"'s record (Diagnostics).
public enum CpBrainFailure {
    public static let unreachable = "Hearth Brain not answering"
    public static let notAllowed = "Hearth Brain refused this Home Assistant user"
    public static let signedOut = "Home Assistant signed out"
    public static let noView = "Hearth Brain has no ChargePoint view"
    public static let unreadable = "Hearth Brain view unreadable"
}

/// One brain read for the card, the widget and "Check ChargePoint now".
public struct CpBrainReadResult: Sendable, Equatable {
    /// What the card draws; nil only when Home Assistant says Hearth Brain is not installed, so
    /// the caller leaves brain mode.
    public let display: CpSnapshot?
    /// What the answer says about the brain, for the brain-mode verdict (as `brainProbe` would).
    public let probe: HaBrainProbe
    /// The state the card's answer carries; on a failed read, the last one known.
    public let state: CpState?
    /// Set when this read produced no current view.
    public let failure: String?
}

/// Reads ChargePoint from Hearth Brain. It never reaches ChargePoint, never signs in to it and
/// never runs Auto: a silent brain is said so, with the ChargePoint app to open (Review Focus 1).
public enum CpBrainRead {
    public static func read(scope: String, store: CpBrainViewStore?,
                            snapshotJson: () async throws -> Data) async -> CpBrainReadResult {
        let cached = store?.current(scope: scope)
        let data: Data
        do { data = try await snapshotJson() } catch {
            return failed(HaClient.brainProbe(for: error), cached: cached)
        }
        let last = cached?.display
        let record: CpBrainViewRecord
        switch CpBrainViewDecoder.decode(data) {
        case .view(let now, let view):
            record = CpBrainViewRecord(scope: scope, brainNow: now, state: view.state, display: view.display,
                                       observedAt: view.observedAt)
        case .notReadYet(let now):
            record = CpBrainViewRecord(scope: scope, brainNow: now, state: nil,
                                       display: CpBrainNotice.notReadYet(from: last))
        case .unsupportedVersion(let now):
            record = CpBrainViewRecord(scope: scope, brainNow: now, state: nil,
                                       display: CpBrainNotice.updateHearth(from: last))
        case .brainTooOld(let now):
            record = CpBrainViewRecord(scope: scope, brainNow: now, state: nil,
                                       display: CpBrainNotice.updateBrain(from: last))
        case .malformed:
            return CpBrainReadResult(display: CpBrainNotice.updateHearth(from: last), probe: .present,
                                     state: nil, failure: CpBrainFailure.unreadable)
        }
        let inForce: CpBrainViewRecord
        do { inForce = try store?.apply(record) ?? record } catch {
            // The shared record could not be written: this caller still draws what it read.
            inForce = record
        }
        return CpBrainReadResult(display: inForce.display, probe: .present, state: inForce.state,
                                 failure: inForce.state == nil ? CpBrainFailure.noView : nil)
    }

    private static func failed(_ probe: HaBrainProbe, cached: CpBrainViewRecord?) -> CpBrainReadResult {
        let last = cached?.display
        let (display, failure): (CpSnapshot?, String?) = switch probe {
        case .notInstalled: (nil, nil)
        case .notAllowed: (CpBrainNotice.notAllowed(from: last), CpBrainFailure.notAllowed)
        case .signedOut: (CpBrainNotice.haSignIn(from: last), CpBrainFailure.signedOut)
        case .unreachable, .noAnswer, .present: (CpBrainNotice.unreachable(from: last), CpBrainFailure.unreachable)
        }
        return CpBrainReadResult(display: display, probe: probe, state: cached?.state, failure: failure)
    }
}

/// The card for a brain answer with no view. It keeps the last site and account names and drops
/// everything that could be acted on: no keys, no offer, no countdown, no Auto control.
public enum CpBrainNotice {
    /// The card's "Open" action links to ChargePoint's own app (`chargepoint://`).
    static let openChargePoint = "Open"
    /// A plain label: the card's tap opens Hearth, where Home Assistant's sign-in lives.
    static let openHearth = "Open Hearth"

    public static func unreachable(from last: CpSnapshot?) -> CpSnapshot {
        notice(CpBrainText.unreachable, hero: "No answer", action: openChargePoint, from: last)
    }
    public static func notAllowed(from last: CpSnapshot?) -> CpSnapshot {
        notice(CpBrainText.notAllowed, hero: "Not allowed", action: openChargePoint, from: last)
    }
    public static func updateHearth(from last: CpSnapshot?) -> CpSnapshot {
        notice(CpBrainText.updateHearth, hero: "Update", action: openChargePoint, from: last)
    }
    public static func updateBrain(from last: CpSnapshot?) -> CpSnapshot {
        notice(CpBrainText.updateBrain, hero: "Update", action: openChargePoint, from: last)
    }
    public static func notReadYet(from last: CpSnapshot?) -> CpSnapshot {
        notice(CpBrainText.notReadYet, hero: "Waiting", action: openChargePoint, from: last)
    }
    public static func haSignIn(from last: CpSnapshot?) -> CpSnapshot {
        notice(CpBrainText.haSignIn, hero: "Sign in", action: openHearth, from: last)
    }

    private static func notice(_ sentence: String, hero: String, action: String, from last: CpSnapshot?) -> CpSnapshot {
        var snapshot = CpSnapshot(site: last?.site ?? "ChargePoint", account: last?.account ?? "Hearth Brain",
                                  bigAnswer: hero, unit: "", sub: "", plugsFree: nil, autoOn: false,
                                  actionLabel: action, stale: true, autoControl: .disabled)
        snapshot.accountName = last?.accountName
        snapshot.setupSentence = sentence
        snapshot.statusDescription = sentence
        return snapshot
    }
}

/// The one switch between the brain and today's path. In brain mode only the brain is read; the
/// phone's own path runs only outside it, or when this read found the integration gone.
public enum CpReadRoute {
    public static func run<T>(brainMode: Bool, brain: () async -> T?,
                              phone: (_ leftBrainMode: Bool) async -> T) async -> T {
        guard brainMode else { return await phone(false) }
        if let answer = await brain() { return answer }
        return await phone(true)
    }
}
