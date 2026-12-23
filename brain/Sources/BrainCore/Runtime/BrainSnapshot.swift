import Foundation
import HearthCore

/// A place in line the map read shows (the dashboard's `QueueSpot`). In phase 1 it is always
/// "seen, not owned": joined elsewhere (the phone or the ChargePoint app), never acted on.
public struct SeenSpot: Sendable, Equatable {
    /// ChargePoint's waitlist state, e.g. `WAITING`, `ACCEPT_PENDING`.
    public let state: String
    /// The place in line, from the account host's inline status (read with each map read while
    /// in line). Nil until a place-in-line read has answered; a failed read keeps the last one.
    public let position: Int?
    /// The site code of the waitlisted chargers (e.g. "MG"); empty when the reply names none.
    public let building: String
    /// How many chargers the waitlist covers.
    public let chargers: Int
    /// When the brain first saw this place in line (it cannot know when it was joined).
    public let seenSince: Date
    /// The offered charger, while a charger is offered.
    public let offerCharger: String?
    /// When the offer runs out, while a charger is offered.
    public let offerUntil: Date?
    /// When the offer's window opened, when ChargePoint says.
    public let offerStart: Date?
    /// Whether the brain owns the run. Always false in phase 1.
    public let owned: Bool

    /// The spot in a `user_status` reply (and the place-in-line reply, when one answered), or nil
    /// when not in line. `previous` keeps `seenSince`, and the position when `inlineJson` is nil.
    static func from(statusJson: String, inlineJson: String?, previous: SeenSpot?, at now: Date) -> SeenSpot? {
        guard case let .inLine(read, state, stations, offer, _) = cpWaitlistFrom(statusJson, inlineJson) else {
            return nil
        }
        let place = inlineJson == nil ? previous?.position : read
        let charger = offer.map(\.charger).flatMap { $0.isEmpty ? nil : $0 }
        let untilMs = offer.map(\.untilMs) ?? 0
        return SeenSpot(
            state: state, position: place, building: cpWaitlistSite(statusJson), chargers: stations,
            seenSince: previous?.seenSince ?? now, offerCharger: charger,
            offerUntil: untilMs > 0 ? Date(timeIntervalSince1970: TimeInterval(untilMs) / 1000) : nil,
            offerStart: (offer?.startMs ?? 0) > 0 ? Date(timeIntervalSince1970: TimeInterval(offer?.startMs ?? 0) / 1000) : nil,
            owned: false)
    }
}

/// The site code of a waitlist's chargers: the first word of the first named station
/// ("MG MG-29 P3" → "MG"). Empty when the reply names no station.
func cpWaitlistSite(_ statusJson: String) -> String {
    // `try?`: an unparseable reply simply names no site; `cpWaitlistFrom` already read the state.
    guard let root = try? JSONSerialization.jsonObject(with: Data(statusJson.utf8)) as? [String: Any],
          let status = root["user_status"] as? [String: Any],
          let waitlist = status["waitlist"] as? [String: Any],
          let stations = waitlist["stations"] as? [[String: Any]] else { return "" }
    let name = stations.lazy.compactMap { $0["name"] as? String }.first { !$0.isEmpty } ?? ""
    return name.split(separator: " ").first.map(String.init) ?? ""
}

/// Whether a reply names waitlist stations but no state for them (one that isn't text is none).
func cpStationsWithoutState(_ statusJson: String) -> Bool {
    // `try?`: the reply has been read before this; one that can't be parsed names no stations.
    guard let root = try? JSONSerialization.jsonObject(with: Data(statusJson.utf8)) as? [String: Any],
          let waitlist = (root["user_status"] as? [String: Any])?["waitlist"] as? [String: Any],
          (waitlist["stations"] as? [Any])?.isEmpty == false else { return false }
    // The state as text is ChargePoint's explicit "NOT_QUEUED" (`cpOwnedObservation`).
    let state = waitlist["state"] as? String ?? (waitlist["state"] as? [String: Any])?["state"] as? String
    return (state ?? "").isEmpty
}

/// What the API (Task 6) serves as the dashboard's `BrainSnapshot` (brainTypes.ts), plus the
/// sign-in health it needs for the HA sensor. Dates are `Date`; the JSON and ISO-8601 encoding is
/// Task 6's job. Optional fields are nil where brainTypes.ts has no value yet.
public struct BrainSnapshotDTO: Sendable, Equatable {
    public struct Totals: Sendable, Equatable {
        public let today: RequestTotals
        /// The 7 local days ending today.
        public let week: RequestTotals
    }

    public let now: Date
    public let spot: SeenSpot?
    /// When the current ChargePoint session began; nil when signed out.
    public let sessionStart: Date?
    public let watchOnlySince: Date
    /// The run's initiating device; nil with no run, or when the run does not know it.
    public let runDevice: String?
    public let totals: Totals
    public let signIn: SignInStatsRow
    public let calls: CallStatsRow
    /// Newest first, at most `ReadPolicy.snapshotRequests`.
    public let requests: [RequestRow]

    // Beyond brainTypes.ts:
    /// Nil until the clock is synchronized and the brain has booted.
    public let health: SignInHealth?
    public let nextSignInAt: Date?
    /// Password sign-ins are held until then: after a damaged state file, or after a sign-in
    /// blocked by DataDome (`BlockHold`; health is then `blocked`).
    public let signInHeldUntil: Date?
    /// False until the system clock is NTP-synchronized (no ChargePoint call is made before).
    public let clockSynced: Bool
    /// The last alert the brain raised (phase 1 has no push), else how the owner's last action
    /// ended ("Joined MG1", "Couldn’t accept — check the ChargePoint app").
    public let alert: String?
    /// Set when the event store could not be read; the store's figures are then zero.
    public let storeProblem: String?
    /// The owner's settings (the defaults, so watch-only, before boot).
    public let settings: BrainSettings
    public let run: RunStatus
    /// The iPhone's own view models, built with its mapping (ruling R22); nil until the first
    /// map read has been mapped.
    public let phone: BrainPhoneView?
    /// The current actionable entry, for acting commands to name (`CommandTarget`); nil while
    /// nothing is actionable.
    public let target: CommandTarget?
    /// The session `stop` may name (`{sessionId}`); nil unless a stoppable session was read.
    public let stopTarget: StopTarget?
    /// The saved site's last plug counts (an owner's check or a run's read), dated; nil before any.
    public let plugs: PlugCounts?
    /// When the brain last had a good ChargePoint reading (map or account host); nil before one.
    public let lastReadAt: Date?
    /// The saved account's email, masked (`AccountHint`); nil with no saved credentials.
    public let accountHint: String?
    /// The add-on's `retention_days`: how many days of history the brain keeps.
    public let historyDays: Int
    /// When each client last read the snapshot (this process only).
    public let clients: [SnapshotClient: Date]
    /// Whether the APNs key is set, how many phones registered for pushes (Phase 3b), and the
    /// phone they go to (0.2.8).
    public let push: PushStatus
    /// The admin paused the account (0.3, `PATCH /v1/accounts/{id}`).
    public var accountPaused = false
    /// The account is dormant: no phone call for 7 days and no run (0.3, `DormancyPolicy`).
    public var accountIdle = false
    /// What ChargePoint queued at the last reading, and how many of those are excluded (0.3.6);
    /// nil while not in line.
    public var stations: QueuedStations?
    /// "Avoid shared chargers" at the saved site now (0.3.9, `SharedSiteView`).
    public var shared = SharedSiteView.none
    /// Whether "Full speed only" is available (F-44): the snapshot shows the setting only then.
    public var fullSpeedEnabled = FullSpeedPolicy.fullSpeedEnabled
    /// 0.3.12: the owner command whose row is done while the re-read after ChargePoint's answer
    /// still runs (`AccountRuntime.readingAfter`); nil otherwise.
    public var readingAfter: UUID?
    /// 0.3.12: a confirmed owner command whose re-read did not bear it out (`BrainCorrection`).
    public var corrected: BrainCorrection?
    /// 0.3.42 (QA-29): the owner's last refresh, when a reading just made answered it; nil otherwise.
    public var refreshed: RefreshAnswer?
}

/// An owner's refresh during a run that read nothing, the run having just read (within
/// `LiveReadPolicy.refreshGap`): that reading answers it (QA-29), so the phone can say so.
public struct RefreshAnswer: Sendable, Equatable {
    static let justNow = "Updated just now"
    /// How old its reading may get and still be "just now", as the phone words it (under a minute).
    static let shownFor: TimeInterval = 60

    public let requestId: UUID
    /// When the reading that answers it was made.
    public let readAt: Date
    public let note: String

    func shown(at now: Date) -> RefreshAnswer? {
        now >= readAt && now.timeIntervalSince(readAt) < Self.shownFor ? self : nil
    }
}

/// An owner command ChargePoint confirmed but whose re-read did not show it ("Join didn't take ·
/// Try again"). The row stays as ChargePoint answered (a finished row never changes); the phone
/// shows this on the request's step instead. Kept until the next owner command.
public struct BrainCorrection: Sendable, Equatable {
    public let requestId: UUID
    public let note: String
    public let at: Date
}

/// The saved site's shared chargers as the settings show them (0.3.9): which ones Avoid-shared
/// leaves out now, how many of the site's chargers the station detail has answered for and when it
/// last did, and whether every charger is excluded.
public struct SharedSiteView: Sendable, Equatable {
    /// Shared, not switched back on, not in the manual list; empty with the setting off.
    public let autoExcluded: [Int64]
    /// How many of the site's chargers the station detail has answered for.
    public let read: Int
    /// The newest such answer; nil before any.
    public let checkedAt: Date?
    /// Every charger at the site is excluded (manual and auto): a join is refused.
    public let zeroIncluded: Bool

    public static let none = SharedSiteView(autoExcluded: [], read: 0, checkedAt: nil, zeroIncluded: false)
}

/// A client that names itself when it reads the snapshot (`GET /v1/snapshot?client=`).
public enum SnapshotClient: String, Sendable, CaseIterable {
    case iphone, dashboard
}

/// The run as the snapshot shows it. With no run, `active` is false and the rest is nil.
public struct RunStatus: Sendable, Equatable {
    public let active: Bool
    public let startedAt: Date?
    /// Who started it (a request source).
    public let source: String?
    /// ChargePoint's waitlist state at the last read (e.g. `WAITING`, `ACCEPT_PENDING`); nil while
    /// not in line.
    public let state: String?
    /// When the current offer runs out; nil without one.
    public let deadline: Date?
    /// Whether Auto is armed for the run.
    public let auto: Bool

    static let none = RunStatus(active: false, startedAt: nil, source: nil, state: nil, deadline: nil, auto: false)

    static func from(_ record: RunRecord?, spot: SeenSpot?) -> RunStatus {
        guard let record else { return .none }
        return RunStatus(active: true, startedAt: record.startedAt, source: record.source, state: spot?.state,
                         deadline: spot?.offerUntil, auto: record.run.armed)
    }
}

extension AccountRuntime {
    /// The dashboard's view of the brain now. Reads only; never calls ChargePoint. `client`, when
    /// given, is remembered as having read it now (the owner can see the iPhone is connected).
    public func snapshot(client: SnapshotClient? = nil) async -> BrainSnapshotDTO {
        let now = clock.now()
        if let client { clientReads[client] = now }
        if client == .iphone { phonesMayDraw(phoneView(at: now)) }
        let machine = signInState?.machine
        let figures: StoreFigures
        var problem: String?
        do {
            figures = try await StoreFigures.load(store, days: days, now: now)
        } catch {
            await log.error("The snapshot could not read the event store: \(error)")
            figures = .zero
            problem = "The event store could not be read"
        }
        return BrainSnapshotDTO(
            now: now, spot: spot, sessionStart: machine?.sessionStartedAt,
            watchOnlySince: config.watchOnlySince ?? bootedAt ?? now, runDevice: runRecord?.device,
            totals: .init(today: figures.today, week: figures.week), signIn: figures.signIn,
            calls: figures.calls, requests: figures.requests,
            health: machine?.health, nextSignInAt: machine?.nextSignInAt,
            signInHeldUntil: signInState?.holdUntil ?? machine?.heldUntil(at: now), clockSynced: signInState != nil,
            alert: visibleAlert(health: machine?.health) ?? actionAlert, storeProblem: problem,
            settings: settings, run: .from(runRecord, spot: spot), phone: phoneView(at: now),
            target: currentTarget(), stopTarget: currentStopTarget(), plugs: plugCounts(), lastReadAt: lastReadAt,
            accountHint: saved.map { AccountHint.mask($0.email) }, historyDays: config.retentionDays,
            clients: clientReads, push: await pushStatus(), accountPaused: context.pause.isOn,
            accountIdle: isDormant(at: now),
            stations: QueuedStations.from(auto.lastIdentity, excluded: effectiveExcluded()),
            shared: sharedSiteView(), fullSpeedEnabled: fullSpeedEnabled, readingAfter: readingAfter,
            corrected: correction, refreshed: refreshAnswer?.shown(at: now))
    }
}

/// The store's part of the snapshot.
private struct StoreFigures {
    let today: RequestTotals
    let week: RequestTotals
    let signIn: SignInStatsRow
    let calls: CallStatsRow
    let requests: [RequestRow]

    static let zero = StoreFigures(
        today: .zero, week: .zero,
        signIn: SignInStatsRow(loginsToday: 0, failedLoginsToday: 0, logoutsToday: 0, longestEndedMin: 0,
                               typicalMin: 0, lastSignIn: nil, sessions: [], marks: []),
        calls: CallStatsRow(calls: 0, refusedSignedOut: 0, blocked: 0, errors: 0, pushesSent: 0, pushesFailed: 0),
        requests: [])

    static func load(_ store: EventStore, days: LocalDays, now: Date) async throws -> StoreFigures {
        var week = RequestTotals.zero
        var day = now
        for _ in 0..<7 {
            week = week + (try await store.totals(day: day))
            day = days.bounds(for: day).start - 1
        }
        return StoreFigures(
            today: try await store.totals(day: now), week: week,
            signIn: try await store.signInStats(day: now), calls: try await store.callStats(day: now),
            requests: try await store.requests(filter: nil, limit: ReadPolicy.snapshotRequests))
    }
}

extension RequestTotals {
    static let zero = RequestTotals(requests: 0, finished: 0, failed: 0, dropped: 0)

    static func + (a: RequestTotals, b: RequestTotals) -> RequestTotals {
        RequestTotals(requests: a.requests + b.requests, finished: a.finished + b.finished,
                      failed: a.failed + b.failed, dropped: a.dropped + b.dropped)
    }
}
