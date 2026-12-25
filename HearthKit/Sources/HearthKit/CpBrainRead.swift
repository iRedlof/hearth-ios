import Foundation

/// Owner lines for a brain answer the card cannot draw as a ChargePoint view. None is a prompt
/// for the phone's own ChargePoint sign-in or location setup.
public enum CpBrainText {
    public static let unreachable = HaBrainText.unreachable
    public static let notAllowed = HaBrainText.notAllowed
    public static let updateHearth = "Update Hearth to use this Hearth Brain"
    public static let updateBrain = "Update Hearth Brain to use it on this iPhone"
    public static let notReadYet = "Hearth Brain hasn’t read ChargePoint yet"
    public static let haSignIn = "Home Assistant signed out: sign in again in Hearth"
    public static let brainSignedOut = "Hearth Brain is signed out of ChargePoint — sign in on the Hearth Brain page"
    public static let brainNoLocation = "Choose a location on the Hearth Brain page first"
    /// The brain has no account for this install (409 `not-bound`): set it up in Settings.
    public static let notLinked = HaBrainText.notBound
    /// The brain's note on a command ChargePoint confirmed when no read could then show the result
    /// (`ReReadRetry.couldNotConfirm`, brain 0.3.14): the command itself went through. Matched exactly.
    static let confirmedNotRead = "Couldn't confirm with ChargePoint · check the card"
    /// The rail's line on the last card when the brain can't be read (the phone's failed check).
    public static let unreachableLine = "No answer · Refresh to retry"
    public static let notAllowedLine = "Not allowed · Refresh to retry"

    /// Every notice line: those cards keep the "Checked" time in their header.
    public static let notices: Set<String> = [unreachable, notAllowed, updateHearth, updateBrain, notReadYet,
                                              haSignIn, brainSignedOut, brainNoLocation, notLinked]
}

/// Fixed, secret-free reasons for "Check ChargePoint now"'s record (Diagnostics).
public enum CpBrainFailure {
    public static let unreachable = "Hearth Brain not answering"
    public static let notAllowed = "Hearth Brain refused this Home Assistant user"
    public static let signedOut = "Home Assistant signed out"
    public static let noView = "Hearth Brain has no ChargePoint view"
    public static let unreadable = "Hearth Brain view unreadable"
    public static let notLinked = "Hearth Brain has no account for this iPhone"
}

/// One brain read for the card, the widget and "Check ChargePoint now".
public struct CpBrainReadResult: Sendable, Equatable {
    /// What the card draws.
    public let display: CpSnapshot
    /// What the answer says about the brain, for the brain-mode verdict (as `brainProbe` would).
    public let probe: HaBrainProbe
    /// The state the card's answer carries; on a failed read, the last one known.
    public let state: CpState?
    /// Set when this read produced no current view.
    public let failure: String?
    /// The offer the card shows, for its keys to send (`CpBrainViewRecord.target`).
    public let target: HaBrainTarget?
    /// The brain takes `stop` (`capabilities.stop`).
    public let canStop: Bool
    /// The session Stop names (the snapshot's `stopTarget`); nil when none is stoppable.
    public let stopTarget: HaBrainStopTarget?
    /// The answer this result was drawn from: the one in force after this read, or, after a failed
    /// read, the kept one its card and state are; nil when none (a notice with no answer). Its
    /// facts beside the state (the session's power, a lapse, Auto's failed snooze) are this
    /// answer's, never a later write's (QA-73 PR 5, #278 review).
    public let record: CpBrainViewRecord?
    /// The card drawn from this read says that nobody knows how the last command ended (QA-416): set where it is drawn,
    /// from the same feedback (`CpBrainCard.unanswered`), so the entry's stage never reads it a second time.
    public var unanswered = false

    public init(display: CpSnapshot, probe: HaBrainProbe, state: CpState?, failure: String?,
                target: HaBrainTarget? = nil, canStop: Bool = false, stopTarget: HaBrainStopTarget? = nil,
                record: CpBrainViewRecord? = nil) {
        self.display = display; self.probe = probe; self.state = state; self.failure = failure; self.target = target
        self.canStop = canStop; self.stopTarget = stopTarget; self.record = record
    }
}

/// Reads ChargePoint from Hearth Brain. It never reaches ChargePoint, never signs in to it and
/// never runs Auto: a silent brain is said so, with the ChargePoint app to open (Review Focus 1).
public enum CpBrainRead {
    /// `since`: the verdict's latest move into brain mode (`CpBrainVerdict.enteredAt`); an answer
    /// from an earlier stint is never drawn. `clock`: device time.
    public static func read(scope: String, store: CpBrainViewStore?, since: Date?, clock: () -> Date = Date.init,
                            snapshotJson: () async throws -> Data) async -> CpBrainReadResult {
        let requestedAt = clock()
        let cached = store?.current(scope: scope, since: since)
        let data: Data
        do { data = try await snapshotJson() } catch {
            let failedAt = clock()
            do { try store?.markFailed(scope: scope, at: failedAt) } catch {
                // Not recorded: the Live Activity also stops following the answer by its age.
            }
            if isNotLinked(error) { return notLinked(checkedAt: failedAt) }
            return failed(HaClient.brainProbe(for: error), cached: cached, checkedAt: failedAt)
        }
        let receivedAt = clock()
        let last = cached?.display
        let plugsCheckedAt = CpBrainViewDecoder.plugsCheckedAt(data)
        let account = CpBrainSnapshotRead(json: data).account
        let acceptMode = account?.acceptMode
        // The Join step counts what a join sends: the manual list and Avoid shared's (0.3.9).
        let excludedChargers = account?.effectiveExcluded
        func record(_ now: Date, _ state: CpState?, _ display: CpSnapshot, _ observedAt: Date? = nil,
                    target: HaBrainTarget? = nil, canStop: Bool? = nil,
                    stopTarget: HaBrainStopTarget? = nil, liveUpdatedAt: Date? = nil,
                    offerExcluded: Bool? = nil, sessionKw: Double? = nil,
                    signInLapsed: Bool? = nil, autoSnoozeFailed: Bool? = nil) -> CpBrainViewRecord {
            CpBrainViewRecord(scope: scope, brainNow: now, state: state, display: display, observedAt: observedAt,
                              requestedAt: requestedAt, receivedAt: receivedAt, target: target,
                              plugsCheckedAt: plugsCheckedAt, canStop: canStop, stopTarget: stopTarget,
                              acceptMode: acceptMode, liveUpdatedAt: liveUpdatedAt, excludedChargers: excludedChargers,
                              offerExcluded: offerExcluded, readingAfter: CpBrainViewDecoder.readingAfter(data),
                              corrected: CpBrainViewDecoder.corrected(data), sessionKw: sessionKw,
                              signInLapsed: signInLapsed, autoSnoozeFailed: autoSnoozeFailed)
        }
        let answer: CpBrainViewRecord
        switch CpBrainViewDecoder.decode(data) {
        case .view(let now, let view):
            answer = record(now, view.state, CpBrainNotice.card(for: view, checkedAt: receivedAt), view.observedAt,
                            target: CpBrainViewDecoder.target(data), canStop: CpBrainViewDecoder.canStop(data),
                            stopTarget: HaBrainStopTarget(snapshot: data), liveUpdatedAt: view.updatedAt,
                            offerExcluded: view.offerExcluded == true ? true : nil,
                            sessionKw: view.charging?.kw, signInLapsed: view.signInLapsed == true ? true : nil,
                            autoSnoozeFailed: view.autoSnoozeFailed == true ? true : nil)
        case .notReadYet(let now):
            answer = record(now, nil, CpBrainNotice.notReadYet(from: last, checkedAt: receivedAt))
        case .unsupportedVersion(let now):
            answer = record(now, nil, CpBrainNotice.updateHearth(from: last, checkedAt: receivedAt))
        case .brainTooOld(let now):
            answer = record(now, nil, CpBrainNotice.updateBrain(from: last, checkedAt: receivedAt))
        case .malformed:
            // Unreadable: the stored answer stops driving the Live Activity, as after any failure.
            do { try store?.markFailed(scope: scope, at: receivedAt) } catch {
                // Not recorded: the Live Activity also stops following the answer by its age.
            }
            return CpBrainReadResult(display: CpBrainNotice.updateHearth(from: last, checkedAt: receivedAt),
                                     probe: .present, state: nil, failure: CpBrainFailure.unreadable)
        }
        let inForce: CpBrainViewRecord
        do { inForce = try store?.apply(answer, since: since, deviceNow: receivedAt) ?? answer } catch {
            // The shared record could not be written: this caller still draws what it read.
            inForce = answer
        }
        return CpBrainReadResult(display: inForce.display, probe: .present, state: inForce.state,
                                 failure: inForce.state == nil ? CpBrainFailure.noView : nil, target: inForce.target,
                                 canStop: inForce.canStop == true, stopTarget: inForce.stopTarget, record: inForce)
    }

    /// 409 `not-bound` on the phone route: the brain answers, but not for this install.
    static func isNotLinked(_ error: Error) -> Bool {
        guard let ha = error as? HaError else { return false }
        return ha.code == 409 && ha.message == HaBrainText.notBound
    }

    /// No account for this install yet: the set-up card. Still brain mode; the last card (from the
    /// legacy route, or another account) is not drawn, and nothing on the notice can act.
    private static func notLinked(checkedAt: Date) -> CpBrainReadResult {
        // The last card may be another account's (the legacy route's first-bound one): none of its
        // names are carried over.
        CpBrainReadResult(display: CpBrainNotice.notLinked(from: nil, checkedAt: checkedAt),
                          probe: .present, state: nil, failure: CpBrainFailure.notLinked)
    }

    /// A failed read never falls back to the phone: whatever the answer, the card says so. Leaving
    /// brain mode is the verdict's decision alone. Unreachable or refused, the last card of this
    /// stint stays with Android's failed-check look and its keys (the brain refuses anything stale).
    private static func failed(_ probe: HaBrainProbe, cached: CpBrainViewRecord?, checkedAt: Date) -> CpBrainReadResult {
        let last = cached?.display
        let (display, failure): (CpSnapshot, String) = switch probe {
        case .notAllowed: (CpBrainNotice.notAllowed(from: last, checkedAt: checkedAt), CpBrainFailure.notAllowed)
        case .signedOut: (CpBrainNotice.haSignIn(from: last, checkedAt: checkedAt), CpBrainFailure.signedOut)
        case .unreachable, .noAnswer, .notInstalled, .present:
            (CpBrainNotice.unreachable(from: last, checkedAt: checkedAt), CpBrainFailure.unreachable)
        }
        return CpBrainReadResult(display: display, probe: probe, state: cached?.state, failure: failure,
                                 target: cached?.target, canStop: cached?.canStop == true, stopTarget: cached?.stopTarget,
                                 record: cached)
    }
}

/// The cards for a brain answer the phone can't draw as a ChargePoint view. Each keeps the last
/// site and account names and the "Checked" time, and drops everything that could be acted on: no
/// keys, no offer, no countdown, no Auto control. An unreachable or refusing brain keeps its last
/// real card instead, as Android keeps its card after a failed check.
public enum CpBrainNotice {
    /// The card's "Open" action links to ChargePoint's own app (`chargepoint://`).
    static let openChargePoint = CpPrimaryAction.open.label
    /// A plain label: the card's tap opens Hearth, where Home Assistant's sign-in lives.
    static let openHearth = CpPrimaryAction.openHearth.label

    /// The brain's view, as Android draws it: signed out and with no location too keep their
    /// own cards ("Sign in", "Set up"); in brain mode those keys open the Hearth Brain page
    /// (`cpPrimaryKeyRoute`), where the brain's sign-in and location live.
    public static func card(for view: CpBrainPhoneView, checkedAt: Date) -> CpSnapshot {
        var card = view.display
        // Every charger excluded (brain 0.3.9): no "Join" over the plugs free; the status line says why.
        if card.zeroIncluded == true, card.railHeadline == "Join" { card.railHeadline = nil }
        return card
    }

    public static func unreachable(from last: CpSnapshot?, checkedAt: Date) -> CpSnapshot {
        if let last, last.isBrainCard {
            return checkFailed(last, line: CpBrainText.unreachableLine, sentence: CpBrainText.unreachable)
        }
        return notice(CpBrainText.unreachable, hero: "No answer", action: .open, from: last, checkedAt: checkedAt)
    }
    public static func notAllowed(from last: CpSnapshot?, checkedAt: Date) -> CpSnapshot {
        if let last, last.isBrainCard {
            return checkFailed(last, line: CpBrainText.notAllowedLine, sentence: CpBrainText.notAllowed)
        }
        return notice(CpBrainText.notAllowed, hero: "Not allowed", action: .open, from: last, checkedAt: checkedAt)
    }

    /// The last card with the phone's failed-check look (`cpApplyReadingOverlays`): kept data,
    /// its reading's time, the reason on the rail, keys and Auto as they were.
    static func checkFailed(_ last: CpSnapshot, line: String, sentence: String) -> CpSnapshot {
        var card = last
        card.stale = true
        card.sub = line
        card.subIsDeadline = false
        card.statusDescription = sentence
        return card
    }
    public static func updateHearth(from last: CpSnapshot?, checkedAt: Date) -> CpSnapshot {
        // Its key updates Hearth (TestFlight / App Store), never the ChargePoint app (QA-105).
        notice(CpBrainText.updateHearth, hero: "Update", action: .updateHearth, from: last, checkedAt: checkedAt)
    }
    /// The brain is too old for this Hearth: its key opens the Hearth Brain page, where the brain
    /// is updated, never the ChargePoint app (F-105 Q10, QA-105).
    public static func updateBrain(from last: CpSnapshot?, checkedAt: Date) -> CpSnapshot {
        notice(CpBrainText.updateBrain, hero: "Update", action: .brainPage, from: last, checkedAt: checkedAt)
    }
    public static func notReadYet(from last: CpSnapshot?, checkedAt: Date) -> CpSnapshot {
        notice(CpBrainText.notReadYet, hero: "Waiting", action: .open, from: last, checkedAt: checkedAt)
    }
    /// No account for this install: the tap opens Hearth, where Settings sets it up. Never the
    /// phone's "Set up" hero, which routes to the location or the Hearth Brain page.
    public static func notLinked(from last: CpSnapshot?, checkedAt: Date) -> CpSnapshot {
        notice(CpBrainText.notLinked, hero: "Not linked", action: .openHearth, from: last, checkedAt: checkedAt)
    }
    public static func haSignIn(from last: CpSnapshot?, checkedAt: Date) -> CpSnapshot {
        notice(CpBrainText.haSignIn, hero: "Sign in", action: .openHearth, from: last, checkedAt: checkedAt)
    }

    /// Each notice says its hero's kind (words) and its one action by kind (QA-73, F-98b), the
    /// action's words from `CpPrimaryAction`'s one table.
    private static func notice(_ sentence: String, hero: String, action: CpPrimaryAction, from last: CpSnapshot?,
                               checkedAt: Date) -> CpSnapshot {
        var snapshot = CpSnapshot(site: last?.site ?? "ChargePoint", account: last?.account ?? "Hearth Brain",
                                  bigAnswer: hero, unit: "", sub: "", plugsFree: nil, autoOn: false,
                                  actionLabel: action.label, checkedAt: HearthTimeFormatter.shortTime(checkedAt),
                                  stale: true, autoControl: .disabled)
        snapshot.heroKind = CpHeroKind.words.rawValue
        snapshot.setPrimaryAction(action)
        snapshot.accountName = last?.accountName
        snapshot.setupSentence = sentence
        snapshot.statusDescription = sentence
        return snapshot
    }
}

/// The action that opens the Hearth Brain page in Home Assistant (`hearth://brain-page`, which the
/// app turns into `<Home Assistant>/dashboard/brain`).
public let cpBrainPageActionLabel = CpPrimaryAction.brainPage.label
public let cpBrainPageLink = URL(string: "hearth://brain-page")!

/// True for the app's own link to the Hearth Brain page.
public func cpIsBrainPageLink(_ url: URL) -> Bool { url.absoluteString == cpBrainPageLink.absoluteString }

/// `<Home Assistant>/dashboard/brain`; nil without a usable https or http Home Assistant address.
public func cpBrainPageURL(baseUrl: String) -> URL? {
    guard var parts = URLComponents(string: baseUrl.trimmedTrailingSlash),
          let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
          parts.host?.isEmpty == false else { return nil }
    parts.path = (parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path) + "/dashboard/brain"
    parts.query = nil; parts.fragment = nil
    return parts.url
}

/// What the ChargePoint card's header shows beside its title: what the card has, ↻ without the time, or neither.
public enum CpHeaderForm: String, CaseIterable, Sendable { case full, reload, bare }

public extension CpSnapshot {
    /// Whether the header shows the "Checked" time and the reload: hidden on the phone's own setup
    /// cards (nothing to check yet), shown on a brain notice (the time Hearth last asked). A card
    /// from the brain's view shows both even with no place chosen (QA-399): its setup is done on the
    /// Hearth Brain page, so only a read brings it here. `brainOrigin` tells it from the phone's own:
    /// `CpBrainCard.actionable` sets it on every such card, and nothing does outside brain mode.
    var showsFreshness: Bool { brainOrigin != nil || (setupSentence.map { CpBrainText.notices.contains($0) } ?? true) }

    /// Whether the header marks the last check as failed: never on the phone's own setup cards or a
    /// notice, which say themselves what is wrong.
    var showsFailedCheck: Bool { stale && (setupSentence == nil || brainOrigin != nil) }

    /// The header's forms, fullest first; the first that leaves the sentence and the keys their room is drawn. The
    /// brain's setup card gives up the "Checked" time, then ↻ too, before its key is cut (QA-399): the last form is the
    /// header it had before. Every other card has one.
    var headerForms: [CpHeaderForm] {
        setupSentence != nil && brainOrigin != nil ? CpHeaderForm.allCases : [.full]
    }

    /// A ChargePoint card drawn from a view, not one of `CpBrainNotice`'s notices.
    var isBrainCard: Bool { !(setupSentence.map { CpBrainText.notices.contains($0) } ?? false) }
}

/// The one switch between the brain and today's path. In brain mode only the brain is read; the
/// phone's own path runs only outside it, or when the verdict left brain mode during this read.
public enum CpReadRoute {
    public static func run<T>(brainMode: Bool, brain: () async -> T?,
                              phone: (_ leftBrainMode: Bool) async -> T) async -> T {
        guard brainMode else { return await phone(false) }
        if let answer = await brain() { return answer }
        return await phone(true)
    }
}

/// Outside brain mode the app asks, now and then, whether Hearth Brain has arrived. The check
/// never holds a fetch back: it runs unawaited, in the app's process only (the widget extension
/// may be suspended the moment its timeline is handed over), at most once per interval counted
/// from the last attempt, whatever its answer.
public enum CpBrainBackgroundCheck {
    public static let interval: TimeInterval = CP_RELOAD_IDLE_SECONDS

    public static func due(lastAttempt: Date?, now: Date) -> Bool {
        guard let lastAttempt else { return true }
        let elapsed = now.timeIntervalSince(lastAttempt)
        return elapsed >= interval || elapsed < -interval   // a clock set back far: ask again
    }

    /// Records the attempt, then starts `check` without waiting for it. Returns the task (nil when
    /// not due or in the extension).
    @discardableResult
    public static func startIfDue(inExtension: Bool, now: Date, lastAttempt: Date?,
                                  recordAttempt: (Date) -> Void,
                                  check: @escaping @Sendable () async -> Void) -> Task<Void, Never>? {
        guard !inExtension, due(lastAttempt: lastAttempt, now: now) else { return nil }
        recordAttempt(now)
        return Task { await check() }
    }
}

/// Whether Hearth Brain runs ChargePoint, for a read about to choose its path (QA-09). A kept
/// verdict decides. With none for the account in force (a new install or sign-in the app has not
/// probed yet), Home Assistant is asked once, in whichever process reads (the widget too), so the
/// widget never falls to the phone's own path, and its "Shared storage unavailable" card, only
/// because the app has not run.
public enum CpBrainModeResolve {
    /// After a card that could not be read, the widget reads again this soon (not at the idle pace).
    public static let failedCardRetry: TimeInterval = 60

    /// `canProbe`: a real Home Assistant is signed in (never in the DEBUG harnesses). `backoff`:
    /// the account's last failed probe (`CpBrainModeProbeBackoff`), kept across processes; while it
    /// holds nothing is asked. `keepBackoff` keeps the next one (nil: an answer came).
    public static func runsChargePoint(cached: CpBrainVerdict?, canProbe: Bool, scope: String, now: Date,
                                       backoff: CpBrainModeProbeBackoff?,
                                       keepBackoff: (CpBrainModeProbeBackoff?) -> Void,
                                       probe: () async -> CpBrainVerdict?) async -> Bool {
        if let cached { return cached.runsChargePoint }
        guard canProbe, !(backoff?.holds(scope: scope, now: now) ?? false) else { return false }
        // A refresh joined in flight may answer for the account signed in before: no answer here.
        guard let verdict = await probe(), verdict.scope == scope else {
            keepBackoff(CpBrainModeProbeBackoff.after(backoff, scope: scope, now: now))
            return false
        }
        if backoff != nil { keepBackoff(nil) }
        return verdict.runsChargePoint
    }

    /// After this many failed probes in a row the widget goes back to its usual pace.
    public static let failedProbesBeforeIdlePace = 3

    /// The widget's next reload after a card it could not read: 60 s, or the backoff's end if later;
    /// from the third failed probe in a row, `nextReload` (its usual pace).
    /// Only the signed-in account's (`scope`) backoff counts, and the wait is never past now + 5
    /// minutes (a clock set back).
    public static func reloadAfterFailure(now: Date, scope: String, backoff: CpBrainModeProbeBackoff?,
                                          nextReload: Date) -> Date {
        let backoff = backoff?.scope == scope ? backoff : nil
        if let backoff, backoff.failures >= failedProbesBeforeIdlePace { return nextReload }
        let longest = now.addingTimeInterval(CpBrainModeProbeBackoff.steps.last ?? failedCardRetry)
        return max(now.addingTimeInterval(failedCardRetry), min(backoff?.retryAt ?? now, longest))
    }

    /// The ChargePoint page's quiet line while the phone's Auto is held for want of a verdict
    /// (Home Assistant signed in, no brain-mode answer kept): nil otherwise. Never on widgets.
    public static func autoWaitsLine(verdict: CpBrainVerdict?, haConfigured: Bool) -> String? {
        haConfigured && verdict == nil ? cpAutoWaitsForHaLine : nil
    }

    /// Whether the phone's own Auto may act on this read: only when a kept verdict says the phone
    /// runs ChargePoint, or there is no Home Assistant (so no brain). With no verdict (a new sign-in,
    /// a backoff holding) the brain may own the account, and both would act.
    public static func phoneMayRunAuto(verdict: CpBrainVerdict?, haConfigured: Bool) -> Bool {
        guard haConfigured else { return true }
        return verdict?.runsChargePoint == false
    }
}

/// A probe for an account with no verdict that Home Assistant did not answer (review of QA-09):
/// kept in the App Group, so no process asks again before `retryAt`: 1, 2, then every 5 minutes.
public struct CpBrainModeProbeBackoff: Codable, Sendable, Equatable {
    public static let steps: [TimeInterval] = [60, 120, 300]

    public let scope: String
    public let failures: Int
    public let retryAt: Date

    public init(scope: String, failures: Int, retryAt: Date) {
        self.scope = scope; self.failures = failures; self.retryAt = retryAt
    }

    /// The backoff after one more failed probe for `scope` at `now`.
    public static func after(_ previous: CpBrainModeProbeBackoff?, scope: String, now: Date) -> CpBrainModeProbeBackoff {
        let failures = (previous?.scope == scope ? previous?.failures ?? 0 : 0) + 1
        return CpBrainModeProbeBackoff(scope: scope, failures: failures,
                                       retryAt: now.addingTimeInterval(steps[min(failures, steps.count) - 1]))
    }

    /// What to keep when `incoming` is written over `stored` (the app and the widget both write):
    /// for the same account never less than either holds; an answer (nil) clears it.
    /// A stored one more than 5 minutes ahead of `now` (a clock set back) is dropped, not kept.
    public static func merged(stored: CpBrainModeProbeBackoff?, incoming: CpBrainModeProbeBackoff?,
                              now: Date) -> CpBrainModeProbeBackoff? {
        guard let incoming else { return nil }
        guard let stored, stored.scope == incoming.scope,
              stored.retryAt.timeIntervalSince(now) <= steps.last ?? 0 else { return incoming }
        return CpBrainModeProbeBackoff(scope: incoming.scope, failures: max(stored.failures, incoming.failures),
                                       retryAt: max(stored.retryAt, incoming.retryAt))
    }

    /// No probe for `scope` yet (a clock set far back asks again).
    public func holds(scope: String, now: Date) -> Bool {
        self.scope == scope && now < retryAt && retryAt.timeIntervalSince(now) <= Self.steps.last ?? 0
    }
}

/// The ChargePoint page's line while the phone's Auto waits for a brain-mode answer.
public let cpAutoWaitsForHaLine = "Auto waits for Home Assistant"

/// Logs the phone's Auto hold once per hold (`note` true: log now); a run of Auto ends the hold.
public struct CpAutoHoldLog: Sendable {
    private var holding = false
    public init() {}

    public mutating func note(held: Bool) -> Bool {
        defer { holding = held }
        return held && !holding
    }
}
